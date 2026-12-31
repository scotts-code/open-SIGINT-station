// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTDecode

/// What is being heard, for the screen.
public struct FreeDVStatus: Equatable, Sendable {
    /// Nil while no FreeDV signal is locked.
    public var version: FreeDVVersion?
    /// Signal to noise in 3 kHz, dB.
    public var snrDB: Double?
    /// The middle of the signal, Hz from the listening frequency.
    public var centerHz: Double?
    /// The other station's call sign, once this transmission has given it.
    public var callSign: String?

    public init() {}
}

/// One transmission that ended, or its call sign as soon as it is known.
public struct FreeDVTransmission: Equatable, Sendable {
    public var version: FreeDVVersion
    public var callSign: String?
    /// Seconds of input since the decoder started, when it began.
    public var start: Double
    /// Seconds it lasted; nil while it goes on.
    public var length: Double?
    /// The average while it was heard, dB in 3 kHz.
    public var snrDB: Double
    /// The middle of the signal, Hz from the listening frequency.
    public var centerHz: Double
}

/// Turns a FreeDV RADE signal into speech and a call sign. It listens for V1
/// and V2 at once and finds the middle of the signal by itself. Not
/// thread-safe.
public final class FreeDVDecoder {
    /// Input rate: complex samples per second, the listening (dial) frequency
    /// at 0 Hz.
    public static let inputRate = FreeDVReceiver.inputRate
    /// Speech rate, mono.
    public static let speechRate = FreeDVReceiver.speechRate
    /// The narrowest channel that holds the signal wherever it may be, Hz each
    /// side of the listening frequency.
    public static let halfWidthHz = 3_000.0

    /// The privacy policy is asked about this before anything is decoded.
    public static let descriptor = DecoderDescriptor(id: "freedv", name: "FreeDV", modes: ["freedv"], minimumSampleRate: inputRate,
                                                     summary: "FreeDV digital voice (RADE V1 and V2): speech and call signs")

    /// Speech and news from one call to `process`.
    public struct Output: Sendable {
        /// 16 kHz mono, about -1 to 1.
        public var speech: [Float] = []
        public var transmissions: [FreeDVTransmission] = []
    }

    private final class Listener {
        let version: FreeDVVersion
        /// The signal is on the lower side of the dial.
        let mirrored: Bool
        let models: FreeDVModels
        var receiver: FreeDVReceiver
        var centering = FreeDVCentering()
        var sinceCheck = 0.0
        /// Checks in a row that found the signal somewhere else.
        var elsewhere = 0
        var synced = false
        var start = 0.0
        var snrSum = 0.0
        var snrCount = 0.0
        var offsetHz = 0.0
        var callSign: String?

        init?(version: FreeDVVersion, mirrored: Bool, models: FreeDVModels) {
            guard let receiver = FreeDVReceiver(version: version, centerHz: FreeDVReceiver.nominalCenterHz, models: models) else { return nil }
            self.version = version
            self.mirrored = mirrored
            self.models = models
            self.receiver = receiver
        }

        var centerHz: Double { (mirrored ? -1 : 1) * (receiver.centerHz + offsetHz) }
        var snrDB: Double { snrCount > 0 ? snrSum / snrCount : 0 }
    }

    /// Seconds between looks at where the signal is.
    static let checkEvery = 0.5
    /// A fit this good is a RADE signal. Speech on sideband stays under 0.77
    /// for V2 and 0.5 for V1.
    static let enoughScore: [FreeDVVersion: Double] = [.v1: 0.62, .v2: 0.8]
    /// Farther off than this, the receiver has to move. V2's carriers are
    /// 62.5 Hz apart, and it follows a signal within about 30 Hz itself.
    static let mostOffHz = 25.0
    /// Shorter ones with no call sign are left out: a false lock takes about a second.
    static let shortest = 3.0

    private let listeners: [Listener]
    private var clock = 0.0
    public private(set) var status = FreeDVStatus()

    /// - Parameter dialHz: the listening frequency. V1 is on the lower side
    ///   below 10 MHz, as sideband voice is, except in the 60 m band; V2 is
    ///   always on the upper side.
    public convenience init?(dialHz: Double) {
        guard let models = FreeDVModels.shared else { return nil }
        self.init(dialHz: dialHz, models: models)
    }

    init?(dialHz: Double, models: FreeDVModels) {
        guard let v2 = Listener(version: .v2, mirrored: false, models: models),
              let v1 = Listener(version: .v1, mirrored: Self.usesLowerSideband(dialHz), models: models) else { return nil }
        listeners = [v2, v1]
    }

    /// Whether voice at this frequency is on the lower sideband by convention.
    static func usesLowerSideband(_ hertz: Double) -> Bool {
        hertz < 10e6 && !(5.3e6 ... 5.45e6).contains(hertz)
    }

    /// Takes interleaved I and Q at `inputRate`, any amount.
    public func process(_ iq: [Float]) -> Output {
        var output = Output()
        let seconds = Double(iq.count / 2) / Self.inputRate
        var speech: [[Float]] = []
        // Broken samples would stay in the filters and averages for good.
        let iq = iq.map { abs($0) < 1e6 ? $0 : 0 }
        for listener in listeners {
            var samples = iq
            if listener.mirrored { for k in stride(from: 1, to: samples.count, by: 2) { samples[k] = -samples[k] } }
            listener.centering.add(samples)
            speech.append(run(listener, samples, into: &output))
            recenter(listener, after: seconds)
        }
        clock += seconds
        // V2 first: a lock on the wrong version is rare, and only V1 has shown one.
        let heard = listeners.first { $0.synced }
        if let heard, let index = listeners.firstIndex(where: { $0 === heard }) {
            output.speech = speech[index]
        } else {
            output.speech = speech.first { !$0.isEmpty } ?? []
        }
        var now = FreeDVStatus()
        if let heard {
            now.version = heard.version
            now.snrDB = heard.snrDB
            now.centerHz = heard.centerHz
            now.callSign = heard.callSign
        }
        status = now
        return output
    }

    private func run(_ listener: Listener, _ iq: [Float], into output: inout Output) -> [Float] {
        var speech: [Float] = []
        var news: [FreeDVTransmission] = []
        listener.receiver.process(iq) { step in
            if step.synced, !listener.synced { begin(listener) }
            if step.synced {
                listener.snrSum += step.snrDB
                listener.snrCount += 1
                listener.offsetHz = step.offsetHz
            }
            speech += step.speech
            if let text = step.text, text != listener.callSign {
                listener.callSign = text
                news.append(transmission(listener, ended: false))
            }
            if !step.synced || step.ended, listener.synced { news += end(listener) }
        }
        output.transmissions += news
        return speech
    }

    private func begin(_ listener: Listener) {
        listener.synced = true
        listener.start = clock
        listener.snrSum = 0
        listener.snrCount = 0
        listener.callSign = nil
        listener.elsewhere = 0
    }

    private func end(_ listener: Listener) -> [FreeDVTransmission] {
        let last = transmission(listener, ended: true)
        listener.synced = false
        listener.offsetHz = 0
        return listener.callSign != nil || clock - listener.start >= Self.shortest ? [last] : []
    }

    private func transmission(_ listener: Listener, ended: Bool) -> FreeDVTransmission {
        FreeDVTransmission(version: listener.version, callSign: listener.callSign, start: listener.start,
                           length: ended ? clock - listener.start : nil, snrDB: listener.snrDB, centerHz: listener.centerHz)
    }

    /// Moves the receiver to where the signal is. A call sign that was read
    /// proves the place is right, so nothing moves after that.
    private func recenter(_ listener: Listener, after seconds: Double) {
        listener.sinceCheck += seconds
        guard listener.sinceCheck >= Self.checkEvery else { return }
        listener.sinceCheck = 0
        guard !(listener.synced && listener.callSign != nil), let fit = listener.centering.fit(listener.version),
              fit.score >= Self.enoughScore[listener.version] ?? 1,
              abs(fit.centerHz - listener.receiver.centerHz - listener.offsetHz) > Self.mostOffHz else {
            listener.elsewhere = 0
            return
        }
        listener.elsewhere += 1
        // Locked, it takes three looks in a row: fading can shift the fit by a carrier.
        guard listener.elsewhere >= (listener.synced ? 3 : 1),
              let receiver = FreeDVReceiver(version: listener.version, centerHz: fit.centerHz, models: listener.models) else { return }
        listener.elsewhere = 0
        // A lock in the wrong place was no transmission.
        listener.synced = false
        listener.offsetHz = 0
        listener.receiver = receiver
    }
}
