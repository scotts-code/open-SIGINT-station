// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CHackRFShim
import Foundation
import SIGINTCore
import SIGINTProfiles
import SIGINTSources

// Receive only. This module drives the HackRF's receive path through
// libhackrf (BSD-3-Clause), loaded at run time. The shim's function table has
// no transmit entry, so nothing here can key the transmitter.

/// Finds and opens HackRF One receivers through libhackrf.
public struct HackRFDriver: ReceiverDriver {
    public let name = "HackRF"

    /// Where Homebrew, MacPorts and Linux packages put libhackrf.
    public static let libraryPaths = [
        "/opt/homebrew/lib/libhackrf.dylib",
        "/opt/homebrew/lib/libhackrf.0.dylib",
        "/usr/local/lib/libhackrf.dylib",
        "/usr/local/lib/libhackrf.0.dylib",
        "/opt/local/lib/libhackrf.dylib",
        "/usr/lib/x86_64-linux-gnu/libhackrf.so.0",
        "/usr/lib/aarch64-linux-gnu/libhackrf.so.0",
        "/usr/local/lib/libhackrf.so.0",
        "libhackrf.so.0",
        "libhackrf.dylib",
    ]

    /// libhackrf's USB board ID for the HackRF One.
    public static let hackrfOneUSBBoardID: Int32 = 0x6089

    public init() {}

    /// Loads libhackrf once; later calls return the first result. A table
    /// installed with `oss_hackrf_install_api` (tests) counts as loaded.
    static func load() -> String? {
        if oss_hackrf_is_loaded() != 0 { return nil }
        return loadResult
    }

    private static let loadResult: String? = {
        var error = [CChar](repeating: 0, count: 512)
        let copies = libraryPaths.map { strdup($0) }
        defer { copies.forEach { free($0) } }
        let pointers = copies.map { UnsafePointer<CChar>($0) }
        let status = pointers.withUnsafeBufferPointer { paths in
            oss_hackrf_load(paths.baseAddress, Int32(paths.count), &error, Int32(error.count))
        }
        return status == 0 ? nil : String(cString: error)
    }()

    /// libhackrf's version, or nil when it is not loaded.
    public static var libraryVersion: String? {
        guard load() == nil else { return nil }
        let version = String(cString: oss_hackrf_library_version())
        return version.isEmpty ? nil : version
    }

    public var unavailableReason: String? { Self.load() }

    public func devices() throws -> [ReceiverDeviceInfo] {
        if let reason = Self.load() { throw ReceiverError.driverUnavailable(reason) }
        var found = [oss_hackrf_device_info](repeating: oss_hackrf_device_info(), count: Int(OSS_HACKRF_MAX_DEVICES))
        var error = [CChar](repeating: 0, count: 512)
        let count = oss_hackrf_list(&found, Int32(found.count), &error, Int32(error.count))
        guard count >= 0 else { throw ReceiverError.hardware(String(cString: error)) }
        return found.prefix(Int(count)).enumerated().map { index, device in
            let serial = withUnsafeBytes(of: device.serial) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            let isOne = device.usb_board_id == Self.hackrfOneUSBBoardID
            return ReceiverDeviceInfo(
                id: serial.isEmpty ? "hackrf-\(index)" : serial, driverName: name,
                name: isOne ? "HackRF One" : Self.boardName(Int(device.usb_board_id)),
                serialNumber: serial.isEmpty ? nil : serial,
                profileID: isOne ? ReceiverProfile.hackrfOne.id : String(format: "hackrf-usb-%04x", Int(device.usb_board_id))
            )
        }
    }

    public func open(_ device: ReceiverDeviceInfo, settings: [ReceiverSettings], profile: ReceiverProfile?) throws -> any ReceiverSource {
        if let reason = Self.load() { throw ReceiverError.driverUnavailable(reason) }
        guard device.driverName == name else { throw ReceiverError.deviceNotFound(device.name) }
        guard device.profileID == ReceiverProfile.hackrfOne.id || profile != nil else {
            throw ReceiverError.unsupported("\(device.name) has no receiver profile yet; only the HackRF One is supported so far.")
        }
        return try HackRFReceiver(device: device, profile: profile ?? .hackrfOne, settings: settings)
    }

    /// Names by libhackrf USB board ID (hackrf.h, hackrf_usb_board_id).
    static func boardName(_ id: Int) -> String {
        switch id {
        case 0x604B: return "Jawbreaker"
        case 0x6089: return "HackRF One"
        case 0xCC15: return "rad1o"
        default: return String(format: "HackRF board %04X", id)
        }
    }
}

/// A HackRF One receiving through libhackrf.
///
/// Streaming starts with `makeBlockStream()`. Frequency, gains, the RF amp
/// and antenna power change in place; a new sample rate or baseband filter
/// restarts the stream. When the profile carries an external frequency
/// reference, the stream checks that the HackRF actually found a clock on
/// CLKIN (`clockInputDetected`) and reports a mismatch in `referenceWarning`.
public final class HackRFReceiver: ReceiverSource, OverloadReporting, @unchecked Sendable {
    public let device: ReceiverDeviceInfo
    public let profile: ReceiverProfile

    /// No block for this long while streaming counts as a failure (the
    /// device was unplugged or its transfers stopped).
    public var stallTimeout: TimeInterval {
        get { lock.withLock { stallSeconds } }
        set { lock.withLock { stallSeconds = newValue } }
    }
    private var stallSeconds: TimeInterval = 2

    public var onOverloadChange: (@Sendable (_ channel: Int, _ overloaded: Bool) -> Void)? {
        get { sink.onOverloadChange }
        set { sink.onOverloadChange = newValue }
    }

    private let lock = NSLock()
    private var currentSettings: [ReceiverSettings]
    private var session: OpaquePointer?
    private var currentState: ReceiverState = .idle
    private var generation = 0
    private var clkin: Bool?
    private let sink: HackRFSink

    init(device: ReceiverDeviceInfo, profile: ReceiverProfile, settings: [ReceiverSettings]) throws {
        try profile.validate(settings)
        _ = try HackRFConfiguration.make(settings)
        self.device = device
        self.profile = profile
        currentSettings = settings
        sink = HackRFSink()
        sink.update(settings)
    }

    deinit {
        if let session { oss_hackrf_stop(session) }
        sink.finish()
    }

    public var info: SignalSourceInfo {
        let first = channelSettings.first
        return SignalSourceInfo(name: device.name, kind: .receiver, sampleRate: first?.sampleRate ?? 0,
                                centerFrequency: first?.centerFrequencyHz)
    }

    public var channelSettings: [ReceiverSettings] { lock.withLock { currentSettings } }

    public var state: ReceiverState {
        if let failure = sink.failure { return .failed(failure) }
        let (state, timeout) = lock.withLock { (currentState, stallSeconds) }
        if state == .streaming, let quiet = sink.secondsSinceLastBlock, quiet > timeout {
            return .failed("The HackRF stopped sending samples. Check the USB cable, then start again.")
        }
        return state
    }

    public var overloadedChannels: Set<Int> { sink.overloaded ? [0] : [] }

    /// Whether the HackRF found a clock on CLKIN when the stream started:
    /// nil before streaming or with firmware too old to say.
    public var clockInputDetected: Bool? { lock.withLock { clkin } }

    /// A message when the profile says an external reference feeds CLKIN
    /// but the HackRF found none (or the reverse), so frequencies would be
    /// judged against the wrong accuracy. nil when they agree or it's unknown.
    public var referenceWarning: String? {
        guard let detected = clockInputDetected else { return nil }
        let expectsExternal = profile.frequencyReference.map { $0.source != .internalOscillator } ?? false
        if expectsExternal && !detected {
            return "The profile uses an external reference, but the HackRF found no clock on CLKIN, so it is running on its own crystal (about 25 ppm). Check the 10 MHz cable and level, then restart the stream."
        }
        if !expectsExternal && detected {
            return "The HackRF is running from a clock on CLKIN, but the profile still uses its internal crystal. Set the reference in Calibration > Reference to get the better accuracy."
        }
        return nil
    }

    /// The input-limit warning for the current settings.
    public var inputLimitWarning: String {
        let amp = (channelSettings.first?.driverOptions?[HackRFConfiguration.Option.amp] ?? 0) != 0
        return HackRFConfiguration.inputLimitWarning(ampEnabled: amp)
    }

    public func makeBlockStream() -> AsyncStream<IQBlock> {
        stop()
        let (stream, continuation) = AsyncStream.makeStream(of: IQBlock.self, bufferingPolicy: .bufferingNewest(64))
        sink.attach(continuation)
        let generation = lock.withLock { () -> Int in
            self.generation += 1
            return self.generation
        }
        continuation.onTermination = { [weak self] _ in self?.stop(generation: generation) }
        do {
            try lock.withLock {
                if currentState == .closed { throw ReceiverError.closed }
                session = try start(currentSettings)
                currentState = .streaming
            }
        } catch {
            sink.fail(error.localizedDescription)
        }
        return stream
    }

    public func apply(_ channelSettings: [ReceiverSettings]) throws {
        try profile.validate(channelSettings)
        var config = try HackRFConfiguration.make(channelSettings)
        try lock.withLock {
            if currentState == .closed { throw ReceiverError.closed }
            if let session {
                var error = [CChar](repeating: 0, count: 512)
                switch oss_hackrf_update(session, &config, &error, Int32(error.count)) {
                case 0:
                    break
                case 1:
                    oss_hackrf_stop(session)
                    self.session = nil
                    sink.update(channelSettings)
                    self.session = try start(channelSettings)
                default:
                    throw ReceiverError.hardware(String(cString: error))
                }
            }
            currentSettings = channelSettings
            sink.update(channelSettings)
        }
    }

    public func stop() {
        stop(generation: nil)
    }

    private func stop(generation expected: Int?) {
        let old = lock.withLock { () -> OpaquePointer? in
            if let expected, expected != generation { return nil }
            defer { session = nil }
            if currentState == .streaming { currentState = .idle }
            return session
        }
        if let old { oss_hackrf_stop(old) }
        sink.finish()
    }

    public func close() {
        stop()
        lock.withLock { currentState = .closed }
    }

    /// Starts a session. Call with `lock` held.
    private func start(_ settings: [ReceiverSettings]) throws -> OpaquePointer {
        var config = try HackRFConfiguration.make(settings)
        var error = [CChar](repeating: 0, count: 512)
        let context = Unmanaged.passUnretained(sink).toOpaque()
        let serial = device.serialNumber ?? ""
        sink.clearFailure()
        sink.markStart()
        guard let session = oss_hackrf_start(serial, &config, hackrfBlock, hackrfEvent, context, &error, Int32(error.count)) else {
            throw ReceiverError.hardware(String(cString: error))
        }
        switch oss_hackrf_clkin_status(session) {
        case 1: clkin = true
        case 0: clkin = false
        default: clkin = nil
        }
        // A 10 MHz reference on CLKIN, as the HackRF reports it at start.
        if let clkin { sink.tagger.noteReferenceLock(channel: 0, clkin) }
        return session
    }
}

/// Receives the shim's callbacks on libhackrf's thread and passes blocks on.
final class HackRFSink: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncStream<IQBlock>.Continuation?
    private var frequency: Double?
    private var sampleRate = 0.0
    private var isOverloaded = false
    private var failureMessage: String?
    private var lastBlock: Date?
    private var overloadHandler: (@Sendable (Int, Bool) -> Void)?
    /// Stream tags for each block: retunes, setting changes, overload,
    /// dropped samples and time anchors.
    let tagger = StreamTagger()

    var onOverloadChange: (@Sendable (Int, Bool) -> Void)? {
        get { lock.withLock { overloadHandler } }
        set { lock.withLock { overloadHandler = newValue } }
    }

    var overloaded: Bool { lock.withLock { isOverloaded } }
    var failure: String? { lock.withLock { failureMessage } }
    var secondsSinceLastBlock: TimeInterval? { lock.withLock { lastBlock.map { Date().timeIntervalSince($0) } } }

    func attach(_ continuation: AsyncStream<IQBlock>.Continuation) {
        lock.withLock { self.continuation = continuation }
        tagger.reset()
    }

    func update(_ settings: [ReceiverSettings]) {
        lock.withLock {
            frequency = settings.first?.centerFrequencyHz
            sampleRate = settings.first?.sampleRate ?? 0
        }
        tagger.noteSettings(settings)
    }

    /// Starts the stall clock: the first block must come within the timeout.
    func markStart() {
        lock.withLock {
            lastBlock = Date()
            isOverloaded = false
        }
        tagger.reset()
    }

    func deliver(samples: UnsafeBufferPointer<Float>, startIndex: Int) {
        let (continuation, frequency, rate) = lock.withLock { () -> (AsyncStream<IQBlock>.Continuation?, Double?, Double) in
            lastBlock = Date()
            return (self.continuation, self.frequency, sampleRate)
        }
        guard let continuation else { return }
        let tags = tagger.tags(channel: 0, startIndex: startIndex, count: samples.count / 2,
                               centerFrequency: frequency, sampleRate: rate)
        continuation.yield(IQBlock(samples: Array(samples), sampleRate: rate, centerFrequency: frequency, startIndex: startIndex,
                                   channel: 0, tags: tags))
    }

    func overload(_ detected: Bool) {
        let handler = lock.withLock { () -> (@Sendable (Int, Bool) -> Void)? in
            isOverloaded = detected
            return overloadHandler
        }
        tagger.noteOverload(channel: 0, detected)
        handler?(0, detected)
    }

    func fail(_ message: String) {
        let continuation = lock.withLock { () -> AsyncStream<IQBlock>.Continuation? in
            failureMessage = message
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.finish()
    }

    func clearFailure() {
        lock.withLock { failureMessage = nil }
    }

    func finish() {
        let continuation = lock.withLock { () -> AsyncStream<IQBlock>.Continuation? in
            defer {
                self.continuation = nil
                lastBlock = nil
            }
            return self.continuation
        }
        continuation?.finish()
    }
}

private func hackrfBlock(context: UnsafeMutableRawPointer?, iq: UnsafePointer<Float>?, count: Int32, start: Int64) {
    guard let context, let iq, count > 0 else { return }
    let sink = Unmanaged<HackRFSink>.fromOpaque(context).takeUnretainedValue()
    sink.deliver(samples: UnsafeBufferPointer(start: iq, count: 2 * Int(count)), startIndex: Int(start))
}

private func hackrfEvent(context: UnsafeMutableRawPointer?, event: oss_hackrf_event, value: Int32) {
    guard let context else { return }
    let sink = Unmanaged<HackRFSink>.fromOpaque(context).takeUnretainedValue()
    switch event {
    case OSS_HACKRF_EVENT_OVERLOAD:
        sink.overload(value != 0)
    case OSS_HACKRF_EVENT_DEVICE_FAILURE:
        sink.fail("The HackRF stopped responding. Unplug it, plug it back in and start again.")
    default:
        break
    }
}
