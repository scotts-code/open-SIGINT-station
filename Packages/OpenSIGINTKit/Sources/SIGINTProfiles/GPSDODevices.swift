// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A receiver's external reference clock input, as its maker specifies it.
public struct ClockInput: Codable, Sendable, Equatable {
    /// Frequencies the input accepts, in hertz.
    public var frequenciesHz: [Double]
    public var connector: String
    /// Smallest signal that is detected, peak to peak, in volts.
    public var minimumVpp: Double?
    /// Largest signal allowed, peak to peak, in volts.
    public var maximumVpp: Double?
    /// True for a high-impedance input, false for 50 ohms, nil if not
    /// published. Decides which output amplitude of a GPSDO applies.
    public var highImpedance: Bool?
    public var notes: String?

    public init(frequenciesHz: [Double], connector: String, minimumVpp: Double? = nil, maximumVpp: Double? = nil,
                highImpedance: Bool? = nil, notes: String? = nil) {
        self.frequenciesHz = frequenciesHz
        self.connector = connector
        self.minimumVpp = minimumVpp
        self.maximumVpp = maximumVpp
        self.highImpedance = highImpedance
        self.notes = notes
    }

    /// RSPduo: 24 MHz on MCX, sine or square, 1 to 3.3 V peak to peak,
    /// switched in if present at power-up (RSPduo datasheet v0.5).
    public static let rspduo = ClockInput(
        frequenciesHz: [ReceiverProfile.rspduoExternalClockHz], connector: "MCX (REF IN)", minimumVpp: 1, maximumVpp: 3.3,
        notes: "Sine or square. Detected only at power-up: connect the reference before plugging in USB."
    )

    /// HackRF One CLKIN: 10 MHz on SMA, high impedance, a 0 V to 3.0-3.3 V
    /// square wave (sine works with more phase noise), never above 3.3 V or
    /// below 0 V. Switched in when a stream starts (Great Scott Gadgets,
    /// "External Clock Interface" and "Synchronization Checklist").
    public static let hackrfOne = ClockInput(
        frequenciesHz: [10e6], connector: "SMA (CLKIN)", minimumVpp: 3.0, maximumVpp: 3.3, highImpedance: true,
        notes: "Square wave from 0 V to 3.0-3.3 V; never above 3.3 V or below 0 V. A sine works but adds phase noise. Detection happens when a stream starts; check with hackrf_clock -i. Some clones have a dead CLKIN."
    )
}

/// One output of a reference source.
public struct ReferenceOutput: Codable, Sendable, Equatable {
    public var name: String
    public var range: FrequencyRange
    /// True if the output can be switched to a 1 PPS pulse instead.
    public var canOutputPPS: Bool
    public var waveform: String
    /// Peak-to-peak amplitude into a high impedance and into 50 ohms, in volts.
    public var amplitudeHighZVpp: Double
    public var amplitude50OhmVpp: Double
    /// The same in the output's low power mode, if it has one.
    public var lowPowerAmplitudeHighZVpp: Double?
    public var lowPowerAmplitude50OhmVpp: Double?

    public init(name: String, range: FrequencyRange, canOutputPPS: Bool = false, waveform: String,
                amplitudeHighZVpp: Double, amplitude50OhmVpp: Double,
                lowPowerAmplitudeHighZVpp: Double? = nil, lowPowerAmplitude50OhmVpp: Double? = nil) {
        self.name = name
        self.range = range
        self.canOutputPPS = canOutputPPS
        self.waveform = waveform
        self.amplitudeHighZVpp = amplitudeHighZVpp
        self.amplitude50OhmVpp = amplitude50OhmVpp
        self.lowPowerAmplitudeHighZVpp = lowPowerAmplitudeHighZVpp
        self.lowPowerAmplitude50OhmVpp = lowPowerAmplitude50OhmVpp
    }

    /// The amplitude an input sees: into high impedance, into 50 ohms, or
    /// the range of both when the input's impedance isn't published.
    func amplitudes(into input: ClockInput, lowPower: Bool) -> (low: Double, high: Double) {
        let highZ = lowPower ? (lowPowerAmplitudeHighZVpp ?? amplitudeHighZVpp) : amplitudeHighZVpp
        let fifty = lowPower ? (lowPowerAmplitude50OhmVpp ?? amplitude50OhmVpp) : amplitude50OhmVpp
        switch input.highImpedance {
        case true?: return (highZ, highZ)
        case false?: return (fifty, fifty)
        case nil: return (min(highZ, fifty), max(highZ, fifty))
        }
    }
}

/// A GPS-disciplined reference source: its outputs and its accuracy. Use
/// `reference(frequencyHz:lockStatus:)` to get the `FrequencyReference` a
/// receiver fed from it should carry, and `plan(for:)` to check that one unit
/// can feed several receivers.
public struct GPSDODevice: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var manufacturer: String
    public var model: String
    public var outputs: [ReferenceOutput]
    /// True when each output can be set to its own frequency.
    public var independentOutputs: Bool
    /// Rated accuracy when GPS locked, in ppm.
    public var lockedAccuracyPPM: Double
    /// Rated accuracy in holdover, in ppm.
    public var holdoverAccuracyPPM: Double
    /// Accuracy before the first lock (the free-running oscillator), in ppm.
    public var freeRunningPPM: Double
    /// Frequency setting resolution, in hertz.
    public var resolutionHz: Double?
    public var notes: String?
    public var sources: [ProfileSource]
    /// Figures assumed rather than published, one sentence each.
    public var uncertainValues: [String]

    public init(id: String, name: String, manufacturer: String, model: String, outputs: [ReferenceOutput],
                independentOutputs: Bool, lockedAccuracyPPM: Double, holdoverAccuracyPPM: Double, freeRunningPPM: Double,
                resolutionHz: Double? = nil, notes: String? = nil, sources: [ProfileSource], uncertainValues: [String]) {
        self.id = id
        self.name = name
        self.manufacturer = manufacturer
        self.model = model
        self.outputs = outputs
        self.independentOutputs = independentOutputs
        self.lockedAccuracyPPM = lockedAccuracyPPM
        self.holdoverAccuracyPPM = holdoverAccuracyPPM
        self.freeRunningPPM = freeRunningPPM
        self.resolutionHz = resolutionHz
        self.notes = notes
        self.sources = sources
        self.uncertainValues = uncertainValues
    }

    /// The frequency reference of a receiver fed from this unit at
    /// `frequencyHz`.
    public func reference(frequencyHz: Double, lockStatus: FrequencyReference.LockStatus = .unknown) -> FrequencyReference {
        let mhz = String(format: "%g", frequencyHz / 1e6)
        return .gpsdo(clockFrequencyHz: frequencyHz, label: "\(name), \(mhz) MHz", lockedPPM: lockedAccuracyPPM,
                      holdoverPPM: holdoverAccuracyPPM, freeRunningPPM: freeRunningPPM, lockStatus: lockStatus)
    }

    /// Assigns one output to each receiver's clock input and checks the
    /// frequency and level. One output per receiver: feeding two inputs from
    /// one output through a splitter or a tee changes the level, so it is
    /// not planned here. Receivers without an external clock input are
    /// reported as problems.
    public func plan(for receivers: [ReceiverProfile], lowPower: Bool = false) -> GPSDOPlan {
        var plan = GPSDOPlan(deviceID: id)
        var free = outputs
        var commonFrequency: Double?
        // Receivers with the fewest usable outputs first.
        let wanted = receivers.compactMap { receiver -> (ReceiverProfile, ClockInput, [ReferenceOutput])? in
            guard let input = receiver.externalClockInput, let f = input.frequenciesHz.first else {
                plan.problems.append("\(receiver.name) has no external clock input.")
                return nil
            }
            return (receiver, input, outputs.filter { $0.range.contains(f) })
        }.sorted { $0.2.count < $1.2.count }

        for (receiver, input, _) in wanted {
            let f = input.frequenciesHz[0]
            if !independentOutputs, let common = commonFrequency, common != f {
                plan.problems.append(String(format: "%@ needs %g MHz, but the outputs share one frequency (%g MHz).",
                                            receiver.name, f / 1e6, common / 1e6))
                continue
            }
            guard let index = free.firstIndex(where: { $0.range.contains(f) }) else {
                plan.problems.append(String(format: "No free output can give %@ its %g MHz.", receiver.name, f / 1e6))
                continue
            }
            let output = free.remove(at: index)
            commonFrequency = f
            var warnings: [String] = []
            let level = output.amplitudes(into: input, lowPower: lowPower)
            if let minimum = input.minimumVpp, level.low < minimum {
                warnings.append(String(format: "%.2g V p-p may be below the %.2g V p-p the input needs.", level.low, minimum))
            }
            if let maximum = input.maximumVpp, level.high > maximum {
                warnings.append(String(format: "%.2g V p-p may exceed the %.2g V p-p the input allows.", level.high, maximum))
            }
            plan.assignments.append(GPSDOPlan.Assignment(receiverID: receiver.id, outputName: output.name, frequencyHz: f,
                                                         amplitudeVpp: level.high, warnings: warnings))
        }
        return plan
    }
}

/// Which GPSDO output feeds which receiver, and anything that won't work.
public struct GPSDOPlan: Sendable, Equatable {
    public struct Assignment: Sendable, Equatable {
        public var receiverID: String
        public var outputName: String
        public var frequencyHz: Double
        /// The largest amplitude the input can see, peak to peak.
        public var amplitudeVpp: Double
        public var warnings: [String]
    }

    public var deviceID: String
    public var assignments: [Assignment] = []
    public var problems: [String] = []

    /// True when every receiver got an output and no level is out of range.
    public var works: Bool { problems.isEmpty && assignments.allSatisfy { $0.warnings.isEmpty } }

    public func assignment(for receiverID: String) -> Assignment? {
        assignments.first { $0.receiverID == receiverID }
    }
}

// MARK: - Library

extension GPSDODevice {
    /// Every built-in reference source.
    public static var library: [GPSDODevice] { [leoBodnarLBE1421] }

    public static func builtIn(id: String) -> GPSDODevice? {
        library.first { $0.id == id }
    }

    /// Leo Bodnar LBE-1421 GPSDO locked clock source, two outputs.
    ///
    /// OUT1 1 Hz to 800 MHz (or 1 PPS), OUT2 1 Hz to 1.4 GHz; 3.3 V CMOS
    /// square wave from a 50 ohm source: 3.3 V into high impedance, 1.65 V
    /// into 50 ohms; +11 dBm below 400 MHz, +6 dBm in low power mode;
    /// 1 uHz resolution; 1e-12 at 1000 s; factory default 10 MHz (LBE-1421
    /// datasheet v1.0). The two outputs are set independently (distributor
    /// listing; separate --f1 and --f2 settings in the lbe-142x tool).
    public static let leoBodnarLBE1421: GPSDODevice = {
        // Low power mode is 5 dB down (+6 against +11 dBm): amplitude x 10^(-5/20).
        let lowPower = Foundation.pow(10, -5.0 / 20)
        func output(_ name: String, upperHz: Double, pps: Bool) -> ReferenceOutput {
            ReferenceOutput(name: name, range: FrequencyRange(lowerHz: 1, upperHz: upperHz), canOutputPPS: pps,
                            waveform: "3.3 V CMOS square wave, 50 ohm source",
                            amplitudeHighZVpp: 3.3, amplitude50OhmVpp: 1.65,
                            lowPowerAmplitudeHighZVpp: 3.3 * lowPower, lowPowerAmplitude50OhmVpp: 1.65 * lowPower)
        }
        return GPSDODevice(
            id: "leo-bodnar-lbe-1421",
            name: "Leo Bodnar LBE-1421",
            manufacturer: "Leo Bodnar Electronics",
            model: "LBE-1421",
            outputs: [output("OUT1", upperHz: 800e6, pps: true), output("OUT2", upperHz: 1.4e9, pps: false)],
            independentOutputs: true,
            lockedAccuracyPPM: 1e-5,
            holdoverAccuracyPPM: 0.01,
            freeRunningPPM: 2,
            resolutionHz: 1e-6,
            notes: "Two SMA outputs, set over USB and stored in the unit. OUT1 can be switched to 1 PPS (100 ms pulse), which takes it away as a clock. USB-C powered (5 V, 250 mA); active or passive GPS antenna on SMA (3.3 V, 30 mA). GPS lock in about 30 s; about 1e-11 within a minute of lock and 1e-12 at 1000 s. Keep normal power for the RSPduo: low power mode into a 50 ohm load is about 0.93 V p-p, under its 1 V minimum.",
            sources: [
                ProfileSource(title: "Leo Bodnar LBE-1421 datasheet v1.0 (Batronix)",
                              url: "https://www.batronix.com/files/Leo-Bodnar-Electronics/LBE-1421-Datasheet.pdf",
                              supports: "output ranges, 1 PPS on OUT1, amplitude 3.3 V high-Z and 1.65 V into 50 ohms, output power and low power mode, 1 uHz resolution, 1e-12 at 1000 s"),
                ProfileSource(title: "Batronix LBE-1421 listing", url: "https://www.batronix.com/shop/frequency-references/GPSDO/LBE-1421.html",
                              supports: "outputs set independently, factory default 10 MHz, power, phase noise"),
                ProfileSource(title: "SDR-Kits LBE-1421 listing", url: "https://sdr-kits.net/LBE-1421-GPS-Clock",
                              supports: "+1e-11 within 1 min of lock, 30 s acquisition, holdover behavior, Linux configuration tools"),
                ProfileSource(title: "lbe-142x configuration tool (B. Vernoux)", url: "https://github.com/bvernoux/lbe-142x",
                              supports: "independent OUT1 and OUT2 frequency and power level settings, 1 PPS enable"),
            ],
            uncertainValues: [
                "holdoverAccuracyPPM: not published; 0.01 ppm (1e-8) is a planning figure for a TCXO-based unit over a day.",
                "freeRunningPPM: not published; 2 ppm assumed for the internal TCXO before the first lock.",
                "independentOutputs: stated by the distributor and the lbe-142x tool, not by the datasheet. 24 MHz and 10 MHz together also work if the outputs share one synthesizer with integer dividers (for example 720 MHz / 30 and / 72).",
                "Whether the outputs are DC-coupled (0 to 3.3 V) is not published; check with a scope before feeding the HackRF's CLKIN, which must not go below 0 V.",
            ]
        )
    }()
}
