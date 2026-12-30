// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

// Commands to the station (core engine refactor plan, contract 7).
//
// Every change to the station goes in as a command value saying who sent it.
// One entry point can then write the System Log, record steps for a
// workflow, check who holds a tuner, and later carry the same values over a
// network to an iPad. Commands are plain values with no UI types in them.
//
// This first set covers tuning, recording and channels; more cases are added
// as each part of the engine moves over. Phase 1 defines them only: nothing
// sends or handles them yet.

/// Who sent a command.
public enum CommandOrigin: String, Codable, Sendable, CaseIterable {
    /// The person at the Mac, through the window or a menu.
    case user
    /// The automatic scanner.
    case scanner
    /// A monitoring schedule.
    case schedule
    /// A running workflow or lesson.
    case workflow
    /// The radio itself, for sources that follow the radio's own dial.
    case radio
    /// Another device on the network, such as an iPad (after v1).
    case remote
    /// The station itself: restoring a session, recovering after a stall.
    case station
}

/// A change to the station.
public enum StationCommand: Codable, Sendable, Equatable {
    /// Moves a tuner's centre frequency.
    case tune(TunerRef, centerFrequencyHz: Double)
    /// Changes a tuner's sample rate.
    case setSampleRate(TunerRef, Double)
    /// Starts recording a tuner, optionally including the last seconds from
    /// its sample ring.
    case startRecording(TunerRef, fromBufferSeconds: Double?)
    case stopRecording(TunerRef)
    /// Opens a channel (a tuned slice) under the given ID.
    case openChannel(ChannelID, ChannelSpec)
    /// Moves or resizes an open channel.
    case updateChannel(ChannelID, ChannelSpec)
    case closeChannel(ChannelID)

    /// A short line for the System Log.
    public var summary: String {
        switch self {
        case .tune(let tuner, let hz):
            return "Tune \(tuner) to \(FrequencyFormatting.string(hertz: hz))"
        case .setSampleRate(let tuner, let rate):
            return "Sample rate of \(tuner) to \(FrequencyFormatting.sampleRate(rate))"
        case .startRecording(let tuner, let seconds):
            if let seconds { return "Record \(tuner), including the last \(Int(seconds.rounded())) s" }
            return "Record \(tuner)"
        case .stopRecording(let tuner):
            return "Stop recording \(tuner)"
        case .openChannel(let id, let spec):
            return "Open channel \(id) at \(FrequencyFormatting.string(hertz: spec.centerFrequencyHz))"
        case .updateChannel(let id, let spec):
            return "Move channel \(id) to \(FrequencyFormatting.string(hertz: spec.centerFrequencyHz))"
        case .closeChannel(let id):
            return "Close channel \(id)"
        }
    }

    /// The tuner the command steers, for tuner leases (contract 8); nil for
    /// commands that don't move a tuner.
    public var steeredTuner: TunerRef? {
        switch self {
        case .tune(let tuner, _), .setSampleRate(let tuner, _): return tuner
        default: return nil
        }
    }
}

/// A command with its sender and when it was sent, as the command log and
/// a workflow recorder keep it.
public struct CommandEnvelope: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var time: Date
    public var origin: CommandOrigin
    public var command: StationCommand

    public init(_ command: StationCommand, origin: CommandOrigin, id: UUID = UUID(), time: Date = Date()) {
        self.id = id
        self.time = time
        self.origin = origin
        self.command = command
    }
}
