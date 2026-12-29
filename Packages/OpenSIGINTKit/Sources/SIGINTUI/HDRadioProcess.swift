// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if os(macOS) || os(Linux)
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Finds nrsc5, the HD Radio decoder the user installs.
enum HDRadioLocator {
    /// Where Homebrew puts programs (Apple and Intel processors), and where
    /// a program built by hand goes. An app opened from the Finder does not
    /// get Terminal's search path.
    static let folders = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"]

    static func find(chosen: String?, folders: [String] = folders,
                     path: String? = ProcessInfo.processInfo.environment["PATH"]) -> URL? {
        if let chosen { return isProgram(chosen) ? URL(fileURLWithPath: chosen) : nil }
        let searched = folders + (path ?? "").split(separator: ":").map(String.init)
        return searched.map { $0 + "/nrsc5" }.first(where: isProgram).map { URL(fileURLWithPath: $0) }
    }

    private static func isProgram(_ path: String) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && !folder.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }
}

/// One run of nrsc5 as a separate program: the station's raw signal goes
/// in, and sound and its log come out. It runs confined (ConfinedProgram).
final class HDRadioProcess: @unchecked Sendable {
    /// The rate nrsc5 takes for FM, samples a second.
    static let sampleRate = 744_187.5
    /// Two seconds of signal: a decoder further behind cannot keep up.
    static let maximumWaiting = Int(2 * sampleRate) * 8

    /// nrsc5 uses about 12 MB; more than this means something is wrong.
    static let maximumMemory = 300_000_000
    /// How long it gets to quit by itself before it is ended.
    static let quitTime = 2.0

    private let process = Process()
    /// Our end of the connection to its input. A socket, not a pipe: writing
    /// to one whose reader has quit is an error instead of ending the app.
    private let input: Int32
    private let writer = DispatchQueue(label: "hdradio.input")
    private let lock = NSLock()
    private var waiting = 0
    private var stopped = false
    private var lines: [String] = []
    private var last = ""
    private var partial = Data()

    static func arguments(program: Int) -> [String] {
        ["-r", "-", "--iq-input-format", "cf32", "-t", "raw", "-o", "-", String(program)]
    }

    /// - Parameter audio: gets the sound (44.1 kHz, 16-bit, stereo) on a
    ///   background thread.
    /// - Parameter confined: false only for the tests' stand-in, a script
    ///   that runs other programs.
    init(executable: URL, program: Int, confined: Bool = true, audio: @escaping @Sendable (Data) -> Void) throws {
        var ends: [Int32] = [-1, -1]
        #if canImport(Darwin)
        let kind = SOCK_STREAM
        #else
        let kind = Int32(SOCK_STREAM.rawValue)
        #endif
        guard socketpair(AF_UNIX, kind, 0, &ends) == 0 else { throw POSIXError(.EMFILE) }
        input = ends[0]
        // The child must not hold our end open, or it never sees the end.
        _ = fcntl(ends[0], F_SETFD, FD_CLOEXEC)
        #if canImport(Darwin)
        var on: Int32 = 1
        setsockopt(ends[0], SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif
        var size: Int32 = 1 << 20
        setsockopt(ends[0], SOL_SOCKET, SO_SNDBUF, &size, socklen_t(MemoryLayout<Int32>.size))

        let sound = Pipe(), log = Pipe()
        var command = (executable: executable, arguments: Self.arguments(program: program))
        #if os(macOS)
        if confined { command = ConfinedProgram.command(executable, command.arguments) }
        #endif
        process.executableURL = command.executable
        process.arguments = command.arguments
        process.environment = ConfinedProgram.environment
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = FileHandle(fileDescriptor: ends[1], closeOnDealloc: false)
        process.standardOutput = sound
        process.standardError = log
        do {
            try process.run()
        } catch {
            close(ends[0])
            close(ends[1])
            throw error
        }
        close(ends[1])
        Self.read(sound.fileHandleForReading, name: "hdradio.sound", take: audio)
        Self.read(log.fileHandleForReading, name: "hdradio.log") { [weak self] in self?.addLog($0) }
    }

    deinit {
        stop()
        // After any write still in progress, which stop() has ended.
        let input = input
        writer.async { close(input) }
    }

    /// Reads to the end on a thread of its own.
    private static func read(_ handle: FileHandle, name: String, take: @escaping @Sendable (Data) -> Void) {
        let thread = Thread {
            while true {
                let data = handle.availableData
                if data.isEmpty { return }
                take(data)
            }
        }
        thread.name = name
        thread.start()
    }

    var isRunning: Bool { process.isRunning }

    var processID: Int32 { process.processIdentifier }

    /// It holds more memory than it should ever need.
    var usesTooMuchMemory: Bool {
        guard process.isRunning, let bytes = ConfinedProgram.memoryInUse(pid: process.processIdentifier) else { return false }
        return bytes > Self.maximumMemory
    }

    /// Gives it samples (cf32). False when it is too far behind to take them.
    func send(_ data: Data) -> Bool {
        let taken = lock.withLock { () -> Bool in
            guard !stopped, waiting + data.count <= Self.maximumWaiting else { return false }
            waiting += data.count
            return true
        }
        guard taken else { return false }
        writer.async { [weak self, input] in
            data.withUnsafeBytes { bytes in
                var sent = 0
                while sent < bytes.count {
                    #if canImport(Darwin)
                    let n = Darwin.send(input, bytes.baseAddress! + sent, bytes.count - sent, 0)
                    #else
                    let n = Glibc.send(input, bytes.baseAddress! + sent, bytes.count - sent, Int32(MSG_NOSIGNAL))
                    #endif
                    if n < 0, errno == EINTR { continue }
                    if n <= 0 { break }
                    sent += n
                }
            }
            if let self { self.lock.withLock { self.waiting -= data.count } }
        }
        return true
    }

    private func addLog(_ data: Data) {
        lock.withLock {
            partial.append(data)
            while let end = partial.firstIndex(of: 0x0A) {
                let line = String(decoding: partial[partial.startIndex ..< end], as: UTF8.self)
                partial = Data(partial[(end + 1)...])
                lines.append(line)
                if !line.isEmpty { last = line }
            }
            if partial.count > 65_536 { partial = Data() }
            if lines.count > 1_000 { lines.removeFirst(lines.count - 1_000) }
        }
    }

    /// Log lines since the last call.
    func newLines() -> [String] {
        lock.withLock {
            defer { lines = [] }
            return lines
        }
    }

    /// The newest log line, to say why it quit.
    var lastLine: String { lock.withLock { last } }

    func stop() {
        let first = lock.withLock { () -> Bool in
            defer { stopped = true }
            return !stopped
        }
        guard first else { return }
        shutdown(input, Int32(SHUT_RDWR))
        guard process.isRunning else { return }
        process.terminate()
        // One that hangs may not listen.
        let process = process
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.quitTime) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }
}
#endif
