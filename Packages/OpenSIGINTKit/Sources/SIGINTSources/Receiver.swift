// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTProfiles

/// A live receiver: a signal source that can be tuned and whose limits are
/// described by a capability profile (requirements R-01 and R-05).
///
/// Every receiver driver (the SDRplay RSPduo, the simulated receiver, and
/// later RTL-SDR, HackRF or a network receiver) implements this protocol, so
/// the waterfall, the recorder and the measurement engine never depend on a
/// particular piece of hardware.
///
/// A receiver delivers one or more channels. Single-tuner modes have one;
/// the RSPduo's dual-tuner mode has two, and its blocks carry
/// `IQBlock.channel` 0 or 1.
public protocol ReceiverSource: SignalSource {
    /// What the hardware can do. Measurement uncertainties come from this.
    var profile: ReceiverProfile { get }

    /// The settings in force, one entry per channel being delivered.
    var channelSettings: [ReceiverSettings] { get }

    var state: ReceiverState { get }

    /// Changes the settings, while streaming or not. The number of entries
    /// must match the channels of the chosen operating mode. Throws
    /// `ReceiverError.invalidSettings` without changing anything if the
    /// profile rules the settings out.
    func apply(_ channelSettings: [ReceiverSettings]) throws

    /// Stops streaming and releases the device. The receiver cannot be used
    /// afterwards.
    func close()
}

extension ReceiverSource {
    /// Settings of the first (or only) channel.
    public var settings: ReceiverSettings {
        channelSettings.first ?? ReceiverSettings(sampleRate: info.sampleRate, centerFrequencyHz: info.centerFrequency ?? 0)
    }

    /// Retunes one channel, keeping everything else.
    public func tune(to frequencyHz: Double, channel: Int = 0) throws {
        var all = channelSettings
        guard all.indices.contains(channel) else { throw ReceiverError.noSuchChannel(channel) }
        all[channel].centerFrequencyHz = frequencyHz
        try apply(all)
    }

    /// Changes one channel's gain, keeping everything else.
    public func setGain(_ gain: GainSetting, channel: Int = 0) throws {
        var all = channelSettings
        guard all.indices.contains(channel) else { throw ReceiverError.noSuchChannel(channel) }
        all[channel].gain = gain
        try apply(all)
    }
}

/// Where a receiver is in its life.
public enum ReceiverState: Equatable, Sendable {
    /// Open but not streaming.
    case idle
    case streaming
    /// Streaming stopped because of an error, such as the device being
    /// unplugged. The message is for the user.
    case failed(String)
    /// Closed; the device has been released.
    case closed
}

/// A receiver a driver found, before it is opened.
public struct ReceiverDeviceInfo: Sendable, Equatable, Hashable, Identifiable {
    /// Unique within the driver, stable while the device stays plugged in.
    public var id: String
    public var driverName: String
    /// Human-readable name, such as "SDRplay RSPduo".
    public var name: String
    /// Kept for telling identical receivers apart on screen. Private: never
    /// written into recordings unless the user asks (see `ProfileMetadata`).
    public var serialNumber: String?
    /// The reference profile to start from (see `ReceiverProfile`).
    public var profileID: String

    public init(id: String, driverName: String, name: String, serialNumber: String? = nil, profileID: String) {
        self.id = id
        self.driverName = driverName
        self.name = name
        self.serialNumber = serialNumber
        self.profileID = profileID
    }
}

/// Finds and opens receivers of one kind.
public protocol ReceiverDriver: Sendable {
    var name: String { get }

    /// Why the driver cannot be used on this machine (for example "The
    /// SDRplay API is not installed"), or nil when it can.
    var unavailableReason: String? { get }

    /// Receivers attached now.
    func devices() throws -> [ReceiverDeviceInfo]

    /// Opens a receiver with its starting settings, one entry per channel.
    /// `profile` overrides the driver's reference profile, for example with
    /// the user's calibrated copy.
    func open(_ device: ReceiverDeviceInfo, settings: [ReceiverSettings], profile: ReceiverProfile?) throws -> any ReceiverSource

    /// Rebuilds the driver's connection to its hardware service after it
    /// broke, for example across a system sleep. Call with no receiver of
    /// this driver open. Throws a message for the user if it fails.
    func resetConnection() throws
}

extension ReceiverDriver {
    /// Drivers without a separate service have nothing to reset.
    public func resetConnection() throws {}
}

/// Errors from receivers and their drivers. Descriptions are written for
/// the user.
public enum ReceiverError: LocalizedError, Equatable {
    case driverUnavailable(String)
    case deviceNotFound(String)
    case deviceBusy(String)
    case invalidSettings([SettingsIssue])
    case wrongChannelCount(expected: Int, got: Int)
    case noSuchChannel(Int)
    case unsupported(String)
    case hardware(String)
    case closed

    public var errorDescription: String? {
        switch self {
        case .driverUnavailable(let why): return why
        case .deviceNotFound(let name): return "\(name) is no longer attached."
        case .deviceBusy(let name): return "\(name) is in use by another program."
        case .invalidSettings(let issues): return issues.map(\.description).joined(separator: " ")
        case .wrongChannelCount(let expected, let got):
            return "This mode delivers \(expected) channel\(expected == 1 ? "" : "s"), but settings were given for \(got)."
        case .noSuchChannel(let channel): return "The receiver has no channel \(channel)."
        case .unsupported(let what): return what
        case .hardware(let message): return "The receiver reported an error: \(message)"
        case .closed: return "The receiver has been closed."
        }
    }
}

extension ReceiverProfile {
    /// Checks settings for every channel against the profile and the
    /// operating mode, and throws if any would stop a capture. Warnings (AGC
    /// on) are allowed through: `issues(with:)` reports them for display.
    public func validate(_ channelSettings: [ReceiverSettings]) throws {
        guard let first = channelSettings.first else { throw ReceiverError.wrongChannelCount(expected: 1, got: 0) }
        guard let mode = mode(named: first.modeName) else {
            throw ReceiverError.invalidSettings([.unknownMode(first.modeName ?? "default")])
        }
        guard channelSettings.count == mode.channels else {
            throw ReceiverError.wrongChannelCount(expected: mode.channels, got: channelSettings.count)
        }
        var errors: [SettingsIssue] = []
        for settings in channelSettings {
            errors += issues(with: settings).filter(\.isError)
            // Channels of one capture share the mode and the sample clock.
            if settings.modeName != first.modeName { errors.append(.unknownMode(settings.modeName ?? "default")) }
            if settings.sampleRate != first.sampleRate {
                errors.append(.sampleRateNotSupported(rate: settings.sampleRate, mode: mode.name))
            }
        }
        if !errors.isEmpty { throw ReceiverError.invalidSettings(errors) }
    }
}

/// The receiver drivers available to the app.
public struct ReceiverCatalog: Sendable {
    public var drivers: [any ReceiverDriver]

    public init(drivers: [any ReceiverDriver]) {
        self.drivers = drivers
    }

    /// One entry per driver: its devices, or why it has none.
    public struct Entry: Sendable {
        public var driverName: String
        public var devices: [ReceiverDeviceInfo]
        /// Set when the driver is unavailable or listing failed.
        public var problem: String?
    }

    public func scan() -> [Entry] {
        drivers.map { driver in
            if let reason = driver.unavailableReason {
                return Entry(driverName: driver.name, devices: [], problem: reason)
            }
            do {
                return Entry(driverName: driver.name, devices: try driver.devices(), problem: nil)
            } catch {
                return Entry(driverName: driver.name, devices: [], problem: error.localizedDescription)
            }
        }
    }

    public func driver(named name: String) -> (any ReceiverDriver)? {
        drivers.first { $0.name == name }
    }
}

/// A receiver that can tell when its input overloads (the ADC clips).
/// Measurements made while overloaded are not trustworthy.
public protocol OverloadReporting: AnyObject {
    /// Channels whose input is overloaded now.
    var overloadedChannels: Set<Int> { get }
    /// Overloads reported since the stream began, for the event log: brief
    /// ones come and go between two reads of `overloadedChannels`.
    var overloadReports: Int { get }
}

extension OverloadReporting {
    public var overloadReports: Int { 0 }
}

/// How long the receiver took over its last gain change, for the event log.
public struct GainChangeTiming: Sendable, Equatable {
    /// Milliseconds the driver call took.
    public var updateMS: Int
    /// Milliseconds then spent waiting for the receiver to confirm it.
    public var confirmMS: Int
    /// The confirmation never came within the wait.
    public var timedOut: Bool

    public init(updateMS: Int, confirmMS: Int, timedOut: Bool) {
        self.updateMS = updateMS
        self.confirmMS = confirmMS
        self.timedOut = timedOut
    }

    public var totalMS: Int { updateMS + confirmMS }
}

/// A driver that keeps a trace of its calls to the hardware, for the event log.
public protocol DriverTracing: AnyObject {
    /// The trace lines since the last call.
    func drainDriverTrace() -> [String]
}

/// A receiver that times its gain changes.
public protocol GainTimingReporting: AnyObject {
    var lastGainChangeTiming: GainChangeTiming? { get }
}

/// A receiver that reports its gain from the input to the samples.
public protocol SystemGainReporting: AnyObject {
    /// dB, per channel. Empty until the receiver reports it.
    var systemGainDB: [Int: Double] { get }
}

/// A receiver whose own AGC reports the gain it sets.
public protocol AGCGainReporting: AnyObject {
    /// The IF gain reduction (dB less than full IF gain) the receiver's AGC
    /// last set, per channel. Empty until the AGC reports a change.
    var agcGainReductionDB: [Int: Double] { get }
}
