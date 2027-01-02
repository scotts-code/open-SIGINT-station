// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// What saving asks of a drive. Streaming a recording needs a steady speed,
/// set by the sample rate. Everything else is written in one go and works
/// on any drive, only slower.
enum StorageCheck {
    /// Recordings hold two 32-bit floats a sample.
    static let bytesPerSample = 8.0

    enum Rating: Equatable, Sendable {
        case ok
        /// Fast enough, with little to spare when the disk is busy or fills up.
        case tight
        case tooSlow

        var name: String {
            switch self {
            case .ok: return "OK"
            case .tight: return "Tight"
            case .tooSlow: return "Too slow"
            }
        }
    }

    static func streamRate(sampleRate: Double) -> Double { sampleRate * bytesPerSample }

    /// Rates a measured write speed. Hard disks lose about half their speed
    /// toward the end of the disk, hence twice the need for "OK".
    static func rating(measured: Double, sampleRate: Double) -> Rating {
        let need = streamRate(sampleRate: sampleRate)
        if measured >= 2 * need { return .ok }
        return measured >= 1.1 * need ? .tight : .tooSlow
    }

    /// "16 MB/s", "1,600 MB/s".
    static func speed(_ bytesPerSecond: Double) -> String {
        let value = bytesPerSecond / 1e6
        if value < 9.95 { return String(format: "%.1f MB/s", value) }
        let whole = Int(value.rounded())
        return whole < 1_000 ? "\(whole) MB/s" : String(format: "%d,%03d MB/s", whole / 1_000, whole % 1_000)
    }

    /// "under a minute", "about 25 min", "about 3 h 49 min", "about 12 h".
    /// Rounded down, so the room is never overstated.
    static func length(_ seconds: Double) -> String {
        if seconds < 60 { return "under a minute" }
        if seconds < 90 * 60 { return "about \(Int(seconds / 60)) min" }
        if seconds < 10 * 3_600 { return "about \(Int(seconds / 3_600)) h \(Int(seconds / 60) % 60) min" }
        if seconds < 100 * 3_600 { return "about \(Int(seconds / 3_600)) h" }
        return "over 100 h"
    }

    /// Writes a file in `folder` for up to about two seconds and returns the
    /// speed in bytes a second. The file is removed again. Not for the main
    /// thread.
    static func measureWriteSpeed(in folder: URL, seconds: Double = 2, maximumBytes: Int = 1 << 30) throws -> Double {
        let file = folder.appendingPathComponent(".sigint-speed-test-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw CocoaError(.fileWriteNoPermission) }
        defer { try? FileManager.default.removeItem(at: file) }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        #if canImport(Darwin)
        // Straight to the disk: memory would make any drive look fast.
        _ = fcntl(handle.fileDescriptor, F_NOCACHE, 1)
        #endif
        // Noise, for drives that compress what they store.
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        let words = (0 ..< (4 << 20) / 8).map { _ -> UInt64 in
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return state
        }
        let chunk = words.withUnsafeBufferPointer { Data(buffer: $0) }
        // Wakes a sleeping disk before the clock starts.
        try handle.write(contentsOf: chunk)
        try handle.synchronize()
        let start = ContinuousClock.now
        var written = 0
        while written < maximumBytes, ContinuousClock.now - start < .seconds(seconds) {
            try handle.write(contentsOf: chunk)
            written += chunk.count
        }
        try handle.synchronize()
        let elapsed = ContinuousClock.now - start
        let took = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
        return Double(written) / max(took, 1e-6)
    }
}

/// Runs work that waits for a disk on a thread of its own. Swift's shared
/// threads are few, and the receiver's samples need them.
func onDiskThread<T: Sendable>(qos: DispatchQoS.QoSClass = .utility, _ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: qos).async { continuation.resume(returning: work()) }
    }
}

/// The room on a folder's drive.
struct DriveSpace: Equatable, Sendable {
    /// Includes `purgeable`.
    var free: Double
    var total: Double
    /// The drive the user's home folder is on. macOS needs room there.
    var isHomeDrive: Bool
    /// Largest file the drive's format can hold, when that is small (FAT32).
    var fileLimit: Double?
    /// What macOS would clear by itself when room is needed.
    var purgeable = 0.0
    /// As Finder shows it, such as "Macintosh HD".
    var name: String?

    /// Recording stops with this much left.
    var reserve: Double { isHomeDrive ? 5e9 : min(2e9, total * 0.1) }

    /// "5 GB", "0.8 GB".
    var reserveText: String { String(format: "%g GB", (reserve / 1e8).rounded() / 10) }

    /// Seconds of recording that fit, and whether the format, rather than
    /// the free space, is what limits them.
    func recordingTime(sampleRate: Double) -> (seconds: Double, limitedByFormat: Bool) {
        let rate = max(StorageCheck.streamRate(sampleRate: sampleRate), 1)
        let room = max(free - reserve, 0) / rate
        if let fileLimit, fileLimit / rate < room { return (fileLimit / rate, true) }
        return (room, false)
    }

    /// With this much free, `purgeable` need not be asked for again.
    static let plenty = 20e9

    /// Looks at the drive `folder` is on, or its nearest folder that exists.
    /// Asking macOS what it can clear can take seconds: pass the figure from
    /// before as `purgeable`, and it is asked only when room is short.
    static func read(at folder: URL, purgeable known: Double? = nil) -> DriveSpace? {
        let files = FileManager.default
        var path = folder.standardizedFileURL
        while !files.fileExists(atPath: path.path), path.pathComponents.count > 1 { path.deleteLastPathComponent() }
        guard let attributes = try? files.attributesOfFileSystem(forPath: path.path),
              let free = (attributes[.systemFreeSize] as? NSNumber)?.doubleValue,
              let total = (attributes[.systemSize] as? NSNumber)?.doubleValue else { return nil }
        let home = try? files.attributesOfFileSystem(forPath: NSHomeDirectory())
        let number = attributes[.systemNumber] as? NSNumber
        let isHomeDrive = number != nil && number == home?[.systemNumber] as? NSNumber
        var purgeable = known ?? 0
        #if canImport(Darwin)
        if isHomeDrive, known == nil || free < plenty,
           let important = try? URL(fileURLWithPath: path.path).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage { purgeable = max(Double(important) - free, 0) }
        #endif
        if !isHomeDrive { purgeable = 0 }
        var name: String?
        #if canImport(Darwin)
        name = try? URL(fileURLWithPath: path.path).resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName
        #endif
        return DriveSpace(free: free + purgeable, total: total, isHomeDrive: isHomeDrive,
                          fileLimit: isFAT(path.path) ? 4_294_967_295 : nil, purgeable: purgeable, name: name)
    }

    private static func isFAT(_ path: String) -> Bool {
        #if canImport(Darwin)
        var info = statfs()
        guard statfs(path, &info) == 0 else { return false }
        return withUnsafeBytes(of: info.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } == "msdos"
        #else
        return false
        #endif
    }
}
