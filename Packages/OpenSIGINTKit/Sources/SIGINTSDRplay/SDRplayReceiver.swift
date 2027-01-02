// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CSDRplayShim
import Foundation
import SIGINTCore
import SIGINTProfiles
import SIGINTSources

// Driver isolation (CONTRIBUTING.md): this module loads the proprietary
// SDRplay API and is the only one that does. It hands IQ
// samples to the rest of the app only through `ReceiverSource`.

/// Finds and opens SDRplay receivers through the SDRplay API, which is
/// loaded at run time. Phase 1 supports the RSPduo; other RSPs are listed
/// but need their own profile and input mapping before they can be opened.
public struct SDRplayDriver: ReceiverDriver {
    public let name = "SDRplay"

    /// Where SDRplay's installers put the API library. The macOS and Linux
    /// installers both name it `libsdrplay_api.so.3`.
    public static let libraryPaths = [
        "/usr/local/lib/libsdrplay_api.so.3",
        "/usr/local/lib/libsdrplay_api.so",
        "/usr/local/lib/libsdrplay_api.dylib",
        "/opt/homebrew/lib/libsdrplay_api.so.3",
        "libsdrplay_api.so.3",
    ]

    public init() {}

    /// Closes and reopens the connection to the SDRplay API service, which
    /// can break across a system sleep (the API then logs heartbeat errors).
    public func resetConnection() throws {
        guard Self.load() == nil else { return }
        try Self.reset()
    }

    private static func reset() throws {
        // Longer than other calls: after a stall it first waits up to 5 s for
        // the service check.
        let message = try ServiceCall.run(timeout: 10) { () -> String? in
            var error = [CChar](repeating: 0, count: 512)
            return oss_sdrplay_reset(&error, Int32(error.count)) != 0 ? String(cString: error) : nil
        }
        if let message { throw ReceiverError.driverUnavailable(message) }
    }

    /// After a stall, finds out whether the service is well before the
    /// library is used again.
    static func checkAfterStall() throws {
        if oss_sdrplay_needs_check() != 0 { try reset() }
    }

    /// The argument that makes the app run as the service check.
    static let checkArgument = "--check-sdrplay-service"

    /// Call first thing at launch. After a stall the app starts itself a
    /// second time, without a window, to try the SDRplay service: a service
    /// that has gone bad crashes the SDRplay library, and then only that
    /// second process. In that process this does the check and does not
    /// return.
    public static func prepareServiceCheck() {
        if CommandLine.arguments.dropFirst().first == checkArgument {
            exit(withCStrings(libraryPaths) { oss_sdrplay_check_service($0.baseAddress, Int32($0.count)) })
        }
        if let program = Bundle.main.executablePath { oss_sdrplay_set_checker(program, checkArgument) }
    }

    /// True when this build has the SDRplay code compiled in (the API
    /// headers were installed when it was built).
    public static var isCompiledIn: Bool { oss_sdrplay_compiled_with_api() != 0 }

    /// Loads and opens the API once; later calls return the first result.
    /// Opening talks to the SDRplay service, so it runs with a time limit:
    /// a hung service must not freeze the app at launch.
    static func load() -> String? {
        if let known = loadLock.withLock({ loadOutcome }) { return known }
        do {
            let outcome = try ServiceCall.run { loadResult }
            loadLock.withLock { loadOutcome = .some(outcome) }
            return outcome
        } catch {
            return error.localizedDescription
        }
    }

    private static let loadLock = NSLock()
    /// The load's result once it has finished, so later calls need no thread.
    nonisolated(unsafe) private static var loadOutcome: String?? = nil

    private static let loadResult: String? = {
        var error = [CChar](repeating: 0, count: 512)
        let status = withCStrings(libraryPaths) { paths in
            oss_sdrplay_load(paths.baseAddress, Int32(paths.count), &error, Int32(error.count))
        }
        return status == 0 ? nil : String(cString: error)
    }()

    /// Version of the loaded API, or nil when it is not loaded.
    public static var apiVersion: Float? {
        load() == nil ? oss_sdrplay_api_version() : nil
    }

    public var unavailableReason: String? { Self.load() }

    public func devices() throws -> [ReceiverDeviceInfo] {
        if let reason = Self.load() { throw ReceiverError.driverUnavailable(reason) }
        try Self.checkAfterStall()
        let listed = try ServiceCall.run { () -> Result<[oss_sdrplay_device_info], ReceiverError> in
            var found = [oss_sdrplay_device_info](repeating: oss_sdrplay_device_info(), count: Int(OSS_SDRPLAY_MAX_DEVICES))
            var error = [CChar](repeating: 0, count: 512)
            let count = oss_sdrplay_list(&found, Int32(found.count), &error, Int32(error.count))
            guard count >= 0 else { return .failure(.hardware(String(cString: error))) }
            return .success(Array(found.prefix(Int(count))))
        }
        return try listed.get().map { device in
            let serial = withUnsafeBytes(of: device.serial) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            let model = Self.modelName(hardwareID: Int(device.hardware_id))
            return ReceiverDeviceInfo(
                id: serial, driverName: name, name: "SDRplay \(model)", serialNumber: serial,
                profileID: device.hardware_id == 3 ? ReceiverProfile.rspduo.id : "sdrplay-hw\(device.hardware_id)"
            )
        }
    }

    public func open(_ device: ReceiverDeviceInfo, settings: [ReceiverSettings], profile: ReceiverProfile?) throws -> any ReceiverSource {
        if let reason = Self.load() { throw ReceiverError.driverUnavailable(reason) }
        guard device.driverName == name else { throw ReceiverError.deviceNotFound(device.name) }
        guard device.profileID == ReceiverProfile.rspduo.id || profile != nil else {
            throw ReceiverError.unsupported("\(device.name) has no receiver profile yet; only the RSPduo is supported so far.")
        }
        return try SDRplayReceiver(device: device, profile: profile ?? .rspduo, settings: settings)
    }

    /// Model names by SDRplay hardware ID (SDRplay API Specification v3,
    /// `SDRPLAY_*_ID`).
    static func modelName(hardwareID: Int) -> String {
        switch hardwareID {
        case 1: return "RSP1"
        case 2: return "RSP2"
        case 3: return "RSPduo"
        case 4: return "RSPdx"
        case 6: return "RSP1B"
        case 7: return "RSPdx-R2"
        case 255: return "RSP1A"
        default: return "RSP (hardware \(hardwareID))"
        }
    }
}

/// An SDRplay receiver streaming through the SDRplay API.
///
/// Streaming starts with `makeBlockStream()`. Frequency, gain, AGC, input
/// port, notches and bias-T change in place while streaming; a change of
/// mode, sample rate or filter restarts the stream, which shows as a jump in
/// `IQBlock.startIndex`.
public final class SDRplayReceiver: ReceiverSource, OverloadReporting, AGCGainReporting, SystemGainReporting, GainTimingReporting, DriverTracing,
    @unchecked Sendable {
    public let device: ReceiverDeviceInfo
    public let profile: ReceiverProfile

    /// Called on the API's thread when a channel's overload state changes.
    /// Measurements made while overloaded are not trustworthy.
    public var onOverloadChange: (@Sendable (_ channel: Int, _ overloaded: Bool) -> Void)? {
        get { sink.onOverloadChange }
        set { sink.onOverloadChange = newValue }
    }

    /// Held for each change to the session, which can wait on the SDRplay
    /// service for a while (one gain step at a time during a slider drag).
    private let lock = NSLock()
    /// Guards only the settings and state below, so reading them never waits
    /// for the service: the screen reads them on the main thread.
    private let readLock = NSLock()
    private var storedSettings: [ReceiverSettings]
    private var storedState: ReceiverState = .idle
    private var currentSettings: [ReceiverSettings] {
        get { readLock.withLock { storedSettings } }
        set { readLock.withLock { storedSettings = newValue } }
    }
    private var currentState: ReceiverState {
        get { readLock.withLock { storedState } }
        set { readLock.withLock { storedState = newValue } }
    }
    private var session: OpaquePointer?
    /// Counts streams, so a finished stream's termination handler cannot
    /// stop the stream that replaced it.
    private var generation = 0
    let sink: StreamSink

    init(device: ReceiverDeviceInfo, profile: ReceiverProfile, settings: [ReceiverSettings]) throws {
        try profile.validate(settings)
        _ = try SDRplayConfiguration.make(settings)
        self.device = device
        self.profile = profile
        storedSettings = settings
        sink = StreamSink()
        sink.update(settings)
    }

    deinit {
        if let session { oss_sdrplay_stop(session) }
        sink.finish()
    }

    public var info: SignalSourceInfo {
        let first = channelSettings.first
        return SignalSourceInfo(name: device.name, kind: .receiver, sampleRate: first?.sampleRate ?? 0,
                                centerFrequency: first?.centerFrequencyHz)
    }

    public var channelSettings: [ReceiverSettings] { currentSettings }

    public var state: ReceiverState {
        if let failure = sink.failure { return .failed(failure) }
        return currentState
    }

    /// Channels whose input is overloaded now.
    public var overloadedChannels: Set<Int> { sink.overloaded }
    public var overloadReports: Int { sink.overloadReports }
    public var agcGainReductionDB: [Int: Double] { sink.agcGainReduction }
    public var systemGainDB: [Int: Double] { sink.systemGain }

    public func makeBlockStream() -> AsyncStream<IQBlock> { blockStream() }

    public func deliver(to outlet: any BlockOutlet) {
        stop()
        sink.attach(outlet)
        let generation = lock.withLock { () -> Int in
            self.generation += 1
            return self.generation
        }
        outlet.onTermination { [weak self] in self?.stop(generation: generation) }
        do {
            try lock.withLock {
                if currentState == .closed { throw ReceiverError.closed }
                session = try start(currentSettings)
                currentState = .streaming
            }
        } catch {
            sink.fail(error.localizedDescription)
        }
    }

    public var lastGainChangeTiming: GainChangeTiming? {
        lock.withLock { () -> GainChangeTiming? in
            guard let session else { return nil }
            var update: Int32 = 0, confirm: Int32 = 0, timedOut: Int32 = 0
            oss_sdrplay_last_gain_timing(session, &update, &confirm, &timedOut)
            return GainChangeTiming(updateMS: Int(update), confirmMS: Int(confirm), timedOut: timedOut != 0)
        }
    }

    public func drainDriverTrace() -> [String] {
        var buffer = [CChar](repeating: 0, count: 64 * 1024)
        let used = oss_sdrplay_drain_trace(&buffer, Int32(buffer.count))
        guard used > 0 else { return [] }
        return String(cString: buffer).split(separator: "\n").map(String.init)
    }

    public func apply(_ channelSettings: [ReceiverSettings]) throws {
        try profile.validate(channelSettings)
        var config = try SDRplayConfiguration.make(channelSettings)
        // The shim's update may change the session, and a restart stops it,
        // which waits for the API's thread; that thread never takes `lock`.
        try lock.withLock {
            if currentState == .closed { throw ReceiverError.closed }
            if let session {
                var error = [CChar](repeating: 0, count: 512)
                switch oss_sdrplay_update(session, &config, &error, Int32(error.count)) {
                case 0:
                    break
                case 1:
                    oss_sdrplay_stop(session)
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
        if let old { oss_sdrplay_stop(old) }
        sink.finish()
    }

    public func close() {
        stop()
        lock.withLock { currentState = .closed }
    }

    /// Starts a session. Call with `lock` held.
    private func start(_ settings: [ReceiverSettings]) throws -> OpaquePointer {
        var config = try SDRplayConfiguration.make(settings)
        var error = [CChar](repeating: 0, count: 512)
        let context = Unmanaged.passUnretained(sink).toOpaque()
        let serial = device.serialNumber ?? device.id
        try SDRplayDriver.checkAfterStall()
        sink.sessionWillStart()
        // A start that finishes after the time limit is stopped again on its
        // own thread, so a late session never streams unseen.
        let started = try ServiceCall.run(abandoned: { (late: SessionHandle?) in
            if let late { oss_sdrplay_stop(late.pointer) }
        }) { () -> SessionHandle? in
            oss_sdrplay_start(serial, &config, sdrplayBlock, sdrplayEvent, context, &error, Int32(error.count)).map(SessionHandle.init)
        }
        guard let session = started?.pointer else {
            throw ReceiverError.hardware(String(cString: error))
        }
        sink.clearFailure()
        return session
    }
}

/// Receives the shim's callbacks on the API's thread and passes blocks on.
/// The receiver keeps it alive for as long as a session can call it.
final class StreamSink: @unchecked Sendable {
    private let lock = NSLock()
    private var outlet: (any BlockOutlet)?
    private var frequencies: [Double] = []
    private var sampleRate = 0.0
    private var overloadedSet: Set<Int> = []
    private var overloadCount = 0
    private var agcReduction: [Int: Double] = [:]
    private var gains: [Int: Double] = [:]
    private var failureMessage: String?
    private var overloadHandler: (@Sendable (Int, Bool) -> Void)?
    /// Stream tags for each block: retunes, setting changes, overload,
    /// dropped samples and time anchors.
    let tagger = StreamTagger()

    var onOverloadChange: (@Sendable (Int, Bool) -> Void)? {
        get { lock.withLock { overloadHandler } }
        set { lock.withLock { overloadHandler = newValue } }
    }

    var overloaded: Set<Int> { lock.withLock { overloadedSet } }
    var overloadReports: Int { lock.withLock { overloadCount } }
    var agcGainReduction: [Int: Double] { lock.withLock { agcReduction } }
    var systemGain: [Int: Double] { lock.withLock { gains } }
    var failure: String? { lock.withLock { failureMessage } }

    func attach(_ outlet: any BlockOutlet) {
        lock.withLock { self.outlet = outlet }
        tagger.reset()
    }

    /// Blocks are labeled with the settings in force when they arrive; the
    /// few milliseconds of samples in flight during a retune can carry the
    /// old frequency.
    func update(_ settings: [ReceiverSettings]) {
        lock.withLock {
            frequencies = settings.map(\.centerFrequencyHz)
            sampleRate = settings.first?.sampleRate ?? 0
        }
        tagger.noteSettings(settings)
    }

    func deliver(channel: Int, samples: UnsafeBufferPointer<Float>, startIndex: Int) {
        let (outlet, frequency, rate) = lock.withLock { () -> ((any BlockOutlet)?, Double?, Double) in
            (self.outlet, frequencies.indices.contains(channel) ? frequencies[channel] : nil, sampleRate)
        }
        guard let outlet else { return }
        let tags = tagger.tags(channel: channel, startIndex: startIndex, count: samples.count / 2,
                               centerFrequency: frequency, sampleRate: rate)
        outlet.yield(IQBlock(samples: Array(samples), sampleRate: rate, centerFrequency: frequency,
                             startIndex: startIndex, channel: channel, tags: tags))
    }

    func overload(channel: Int, detected: Bool) {
        let handler = lock.withLock { () -> (@Sendable (Int, Bool) -> Void)? in
            if detected {
                overloadedSet.insert(channel)
                overloadCount += 1
            } else {
                overloadedSet.remove(channel)
            }
            return overloadHandler
        }
        tagger.noteOverload(channel: channel, detected)
        handler?(channel, detected)
    }

    /// The API's gain change report: the IF gain reduction now in force.
    /// SDRplay sends one whenever the gain changes, which with Receiver AGC
    /// on is the AGC at work.
    func gainChanged(channel: Int, reductionDB: Int) {
        lock.withLock { agcReduction[channel] = Double(reductionDB) }
    }

    /// The API's figure for the whole gain, from the input to the samples.
    func systemGainChanged(channel: Int, dB: Double) {
        lock.withLock { gains[channel] = dB }
    }

    /// A new session reports only its own overloads: the end of one that the
    /// last session saw (on the other tuner, or at another rate) never comes.
    /// Called before the start, since the session can report while starting.
    func sessionWillStart() {
        lock.withLock {
            overloadedSet = []
            agcReduction = [:]
            gains = [:]
        }
    }

    func fail(_ message: String) {
        let outlet = lock.withLock { () -> (any BlockOutlet)? in
            failureMessage = message
            defer { self.outlet = nil }
            return self.outlet
        }
        outlet?.finish()
    }

    func clearFailure() {
        lock.withLock { failureMessage = nil }
        tagger.reset()
    }

    func finish() {
        let outlet = lock.withLock { () -> (any BlockOutlet)? in
            defer { self.outlet = nil }
            return self.outlet
        }
        outlet?.finish()
    }
}

private func sdrplayBlock(context: UnsafeMutableRawPointer?, channel: Int32, iq: UnsafePointer<Float>?, count: Int32, start: Int64) {
    guard let context, let iq, count > 0 else { return }
    let sink = Unmanaged<StreamSink>.fromOpaque(context).takeUnretainedValue()
    sink.deliver(channel: Int(channel), samples: UnsafeBufferPointer(start: iq, count: 2 * Int(count)), startIndex: Int(start))
}

private func sdrplayEvent(context: UnsafeMutableRawPointer?, event: oss_sdrplay_event, channel: Int32, value: Int32) {
    guard let context else { return }
    let sink = Unmanaged<StreamSink>.fromOpaque(context).takeUnretainedValue()
    switch event {
    case OSS_SDRPLAY_EVENT_OVERLOAD:
        sink.overload(channel: Int(channel), detected: value != 0)
    case OSS_SDRPLAY_EVENT_GAIN_CHANGED:
        sink.gainChanged(channel: Int(channel), reductionDB: Int(value))
    case OSS_SDRPLAY_EVENT_SYSTEM_GAIN:
        sink.systemGainChanged(channel: Int(channel), dB: Double(value) / 100)
    case OSS_SDRPLAY_EVENT_DEVICE_REMOVED:
        failOffAPIThread(sink, "The SDRplay receiver was unplugged.")
    case OSS_SDRPLAY_EVENT_DEVICE_FAILURE:
        failOffAPIThread(sink, "The SDRplay receiver stopped responding. Unplug it, plug it back in and start again.")
    default:
        break
    }
}

/// Ending the stream runs its termination handler, which stops the session
/// and takes the receiver's lock. Neither may happen on the API's thread: the
/// stop would tear down the thread it runs on (the crash on unplugging), and
/// a retune holding the lock waits for that thread. So the failure is
/// reported from another thread, and the closure keeps the sink alive.
private func failOffAPIThread(_ sink: StreamSink, _ message: String) {
    DispatchQueue.global(qos: .userInitiated).async { sink.fail(message) }
}

/// A session pointer that can cross to the thread that made it.
struct SessionHandle: @unchecked Sendable {
    let pointer: OpaquePointer
}

/// Runs calls into the SDRplay API, which wait on the SDRplay service, on a
/// thread of their own with a time limit. When the service hangs (after
/// "WaitForResponse ... timed out - suspect Service problem") a call can
/// block forever; the app then reports the service as not responding instead
/// of freezing. While a call is still stuck no new one starts, since the API
/// would only queue behind it.
enum ServiceCall {
    static let timeout: TimeInterval = 5

    static let notResponding = "The SDRplay service is not responding. Unplug the receiver, restart the service "
        + "(in Terminal: sudo killall sdrplay_apiService) or restart the Mac, then plug it back in."

    private static let lock = NSLock()
    /// Calls that ran past the time limit and have not returned yet.
    nonisolated(unsafe) private static var stuckCalls = 0

    /// Runs `body` and returns its result, or throws when the service does not
    /// answer within `timeout` or an earlier call is still stuck. If `body`
    /// finishes after the caller gave up, its result goes to `abandoned`.
    static func run<T>(timeout: TimeInterval = timeout, abandoned: (@Sendable (T) -> Void)? = nil,
                       _ body: @escaping () -> T) throws -> T {
        if lock.withLock({ stuckCalls > 0 }) { throw ReceiverError.driverUnavailable(notResponding) }
        let box = CallBox<T>()
        let done = DispatchSemaphore(value: 0)
        let work = UnsafeTransfer(body)
        let thread = Thread {
            let value = work.value()
            let late = lock.withLock { () -> Bool in
                box.value = value
                if box.gaveUp { stuckCalls -= 1 }
                return box.gaveUp
            }
            if late { abandoned?(value) }
            done.signal()
        }
        thread.name = "SDRplay API call"
        thread.start()
        if done.wait(timeout: .now() + timeout) == .success, let value = lock.withLock({ box.value }) {
            return value
        }
        // Gave up. If the call finished in the gap, use its result after all.
        let finished = lock.withLock { () -> T? in
            if let value = box.value { return value }
            box.gaveUp = true
            stuckCalls += 1
            return nil
        }
        if let finished { return finished }
        throw ReceiverError.driverUnavailable(notResponding)
    }
}

/// One call's result, shared between its thread and the caller under
/// `ServiceCall.lock`.
private final class CallBox<T>: @unchecked Sendable {
    var value: T?
    var gaveUp = false
}

/// Moves a non-Sendable closure to the thread that runs it once.
private struct UnsafeTransfer<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// Calls `body` with a C array of C strings that live for the call.
private func withCStrings<Result>(_ strings: [String], _ body: (UnsafeBufferPointer<UnsafePointer<CChar>?>) -> Result) -> Result {
    let copies = strings.map { strdup($0) }
    defer { copies.forEach { free($0) } }
    let pointers = copies.map { UnsafePointer<CChar>($0) }
    return pointers.withUnsafeBufferPointer(body)
}
