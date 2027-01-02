// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTDecode
import SIGINTStation

/// How a link that sends a channel to another program is doing.
public enum ChannelLinkState: Equatable, Sendable {
    case off
    /// On, but nothing is sent, and why.
    case waiting(String)
    case sending(frequencyHz: Double, programs: Int)
}

/// Cuts a channel out of the raw IQ buffer and gives it to the server. Each
/// has its own port, tuner and frequency, so several can run at once.
package actor ChannelLinkEngine {
    package struct StepResult: Sendable {
        package var state: ChannelLinkState
        package var sampleRate: Double?

        package init(state: ChannelLinkState, sampleRate: Double? = nil) {
            self.state = state
            self.sampleRate = sampleRate
        }
    }

    /// Wide enough for every mode offered (TETRA is 25 kHz).
    package static let bandwidthHz = 30_000.0
    package static let minimumRate = 48_000.0
    /// For the privacy policy: raw signal of any mode.
    package static let descriptor = DecoderDescriptor(id: "outside", name: "Another program", modes: ["raw-iq"], minimumSampleRate: minimumRate,
                                              summary: "The channel's raw signal, for a decoder the user installed")

    private let server: LocalSampleServer
    private var tap: NarrowbandTap?
    private var plan: (channel: Int, centerHz: Double, rate: Double, listenHz: Double)?
    private var follower: RingFollower?
    private var sent = 0

    package init(server: LocalSampleServer) { self.server = server }

    /// The largest decimation that leaves a whole number of samples a
    /// second, at least `minimumRate`: programs take the rate in whole hertz.
    package static func decimation(sampleRate: Double) -> Int? {
        guard sampleRate >= minimumRate, sampleRate == sampleRate.rounded() else { return nil }
        var d = Int(sampleRate / minimumRate)
        while d > 1, Int(sampleRate) % d != 0 { d -= 1 }
        return d
    }

    /// Nothing to send; still answers programs that connect.
    package func idle() {
        tap = nil
        follower = nil
        server.acceptWaiting()
        server.send(Data())
    }

    package func step(capture: SourceEngine, channel: Int, listenHz: Double, usableHalfWidth: Double, policy: PrivacyPolicy) -> StepResult {
        guard let tuning = capture.tuning(channel: channel) else {
            idle()
            return StepResult(state: .waiting("Waiting for a receiver."))
        }
        let range = tuning.range, fc = tuning.centerFrequency, rate = tuning.sampleRate
        let lo = listenHz - Self.bandwidthHz / 2, hi = listenHz + Self.bandwidthHz / 2
        // Checked on every step, so moving into a private band stops it.
        if case let .blocked(reasons) = policy.check(Self.descriptor, lowerHz: lo, upperHz: hi) {
            idle()
            return StepResult(state: .waiting("Not sent: " + reasons.joined(separator: "; ") + "."))
        }
        guard lo >= fc - usableHalfWidth, hi <= fc + usableHalfWidth else {
            idle()
            return StepResult(state: .waiting("The Listen frequency is outside what the receiver hears."))
        }
        guard let d = Self.decimation(sampleRate: rate) else {
            idle()
            return StepResult(state: .waiting("The sample rate must be a whole number of at least 48,000 samples a second."))
        }
        server.acceptWaiting()
        let outputRate = rate / Double(d)
        if follower == nil || follower?.engine !== capture || plan.map({ $0 == (channel, fc, rate, listenHz) }) != true {
            // Lost samples are sent as silence: programs count on the rate.
            follower = RingFollower(engine: capture, tuner: channel, maximumLag: 2, startLag: 0.1, gaps: .silence)
            tap = nil
            plan = (channel, fc, rate, listenHz)
        }
        var out = Data()
        while let block = follower?.next() {
            guard block.centerFrequency == fc, block.sampleRate == rate else {
                // From before the last retune, or from after one that came
                // meanwhile: the next step checks that tuning first.
                tap = nil
                if block.startIndex + block.count > range.upperBound { break }
                continue
            }
            if tap == nil || follower?.continues != true {
                tap = NarrowbandTap(inputRate: rate, offsetHz: listenHz - fc, bandwidthHz: Self.bandwidthHz, decimation: d, keepSeconds: 3)
                sent = 0
            }
            guard let tap, tap.append(block.samples, startIndex: block.startIndex) else {
                self.tap = nil
                continue
            }
            if let (samples, start) = tap.samples(sent ..< tap.outputEnd) {
                sent = start + samples.count / 2
                // Mac and PC processors are little-endian, as programs expect.
                samples.withUnsafeBytes { out.append(contentsOf: $0) }
            }
            // Samples that came in meanwhile are for the next step.
            if block.startIndex + block.count >= range.upperBound { break }
        }
        server.send(out)
        guard tap != nil else { return StepResult(state: .waiting("Starting."), sampleRate: outputRate) }
        return StepResult(state: .sending(frequencyHz: listenHz, programs: server.clientCount), sampleRate: outputRate)
    }
}
