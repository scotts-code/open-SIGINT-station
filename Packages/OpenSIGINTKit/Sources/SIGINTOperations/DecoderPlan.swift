// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTDecode
import SIGINTStation
import SIGINTMesh

/// What the Decode menu runs while a receiver streams. Saved in
/// decoders.json beside the session file. Everything is off by default.
public struct DecoderSettings: Codable, Equatable, Sendable {
    /// FT8 on every standard FT8 frequency inside the capture, each 15 s slot.
    public var ft8Live = false
    /// FT4 on every standard FT4 frequency inside the capture, each 7.5 s slot.
    public var ft4Live = false
    /// WSPR on every standard WSPR frequency inside the capture, each even minute.
    public var wsprLive = false
    /// Meshtastic on the chosen presets' channels, continuously.
    public var meshLive = false
    /// D-STAR callsigns and messages on the Listen frequency, continuously.
    public var dstarLive = false
    /// P25 talkgroups and radio IDs on the Listen frequency, continuously.
    public var p25Live = false
    /// System Fusion call signs on the Listen frequency, continuously.
    public var fusionLive = false
    /// Morse code on the Listen frequency as text, continuously.
    public var cwLive = false
    /// Aircraft (ADS-B and Mode S) on 1090 MHz, continuously.
    public var adsbLive = false
    /// Radioteletype in the Listen filter as text, continuously.
    public var rttyLive = false
    /// Shift, speed and bits of any two-tone signal in the Listen filter, continuously.
    public var fskLive = false
    /// Speed, shift and sense for radioteletype, live and in a box.
    public var rtty = RTTYChoice()
    /// PSK31 in the Listen filter as text, continuously.
    public var psk31Live = false
    /// MFSK16 in the Listen filter as text, continuously.
    public var mfsk16Live = false
    /// APRS packets on 144.390 and 145.825 MHz inside the capture and on the Listen frequency.
    public var aprsLive = false
    /// SSTV pictures on their standard frequencies, and in the Listen filter.
    public var sstvLive = false
    /// Weather balloons (radiosondes) anywhere on 400-406 MHz inside the capture, continuously.
    public var sondeLive = false
    /// SELCAL calls to aircraft, in the HF aeronautical route bands inside the capture.
    public var selcalLive = false
    /// Also decode digital voice modes in the MARS and CAP bands.
    public var marsAndCAP = false
    /// The nrsc5 program the user chose for HD Radio; nil looks in the usual folders.
    public var nrsc5Path: String?
    public var meshPresets: [MeshtasticPreset] = [.longFast]
    /// "US" (902-928 MHz) or "EU_868".
    public var meshRegion = "US"
    /// Meshtastic's frequency slot; 0 picks it from the primary channel name.
    public var meshFrequencySlot = 0
    /// The mesh's primary channel name; empty uses the preset's name (the
    /// firmware default), which sets the default slot.
    public var meshPrimaryChannelName = ""
    /// List LoRa packets that were heard but did not decode.
    public var showUndecodedLoRa = true

    public init() {}

    /// Where each live decoder looks, by its key ("ft8"), when it is not its usual place.
    public var places: [String: DecoderPlace] = [:]

    public var anyLive: Bool { meshLive || adsbLive || sondeLive || PlacedDecoder.all.contains { self[keyPath: $0.isLive] } }
    /// Whether any live decoder works on the Listen frequency or in its filter.
    public var onListenFrequency: Bool { PlacedDecoder.all.contains { self[keyPath: $0.isLive] && $0.usesListen(at: place(of: $0)) } }
    /// Whether any live decoder searches the Listen filter.
    public var inListenFilter: Bool {
        PlacedDecoder.all.contains { self[keyPath: $0.isLive] && $0.usesListen(at: place(of: $0)) && $0.searchesFilter }
    }
    /// Whether any live decoder looks in the analysis band.
    public var usesAnalysisBand: Bool { PlacedDecoder.all.contains { self[keyPath: $0.isLive] && place(of: $0) == .analysis } }

    /// Where a decoder looks.
    public func place(of decoder: PlacedDecoder) -> DecoderPlace {
        guard let place = places[decoder.id], decoder.places.contains(place) else { return decoder.places[0] }
        return place
    }

    package func place(_ id: String) -> DecoderPlace { PlacedDecoder.all.first { $0.id == id }.map { place(of: $0) } ?? .usual }

    public var region: MeshtasticRegion { meshRegion == MeshtasticRegion.eu868.name ? .eu868 : .us }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DecoderSettings()
        // By name, so a place this version does not know is the usual one.
        places = (try c.decodeIfPresent([String: String].self, forKey: .places) ?? [:]).compactMapValues(DecoderPlace.init)
        ft8Live = try c.decodeIfPresent(Bool.self, forKey: .ft8Live) ?? d.ft8Live
        ft4Live = try c.decodeIfPresent(Bool.self, forKey: .ft4Live) ?? d.ft4Live
        wsprLive = try c.decodeIfPresent(Bool.self, forKey: .wsprLive) ?? d.wsprLive
        meshLive = try c.decodeIfPresent(Bool.self, forKey: .meshLive) ?? d.meshLive
        dstarLive = try c.decodeIfPresent(Bool.self, forKey: .dstarLive) ?? d.dstarLive
        p25Live = try c.decodeIfPresent(Bool.self, forKey: .p25Live) ?? d.p25Live
        fusionLive = try c.decodeIfPresent(Bool.self, forKey: .fusionLive) ?? d.fusionLive
        cwLive = try c.decodeIfPresent(Bool.self, forKey: .cwLive) ?? d.cwLive
        adsbLive = try c.decodeIfPresent(Bool.self, forKey: .adsbLive) ?? d.adsbLive
        rttyLive = try c.decodeIfPresent(Bool.self, forKey: .rttyLive) ?? d.rttyLive
        fskLive = try c.decodeIfPresent(Bool.self, forKey: .fskLive) ?? d.fskLive
        psk31Live = try c.decodeIfPresent(Bool.self, forKey: .psk31Live) ?? d.psk31Live
        mfsk16Live = try c.decodeIfPresent(Bool.self, forKey: .mfsk16Live) ?? d.mfsk16Live
        aprsLive = try c.decodeIfPresent(Bool.self, forKey: .aprsLive) ?? d.aprsLive
        sstvLive = try c.decodeIfPresent(Bool.self, forKey: .sstvLive) ?? d.sstvLive
        sondeLive = try c.decodeIfPresent(Bool.self, forKey: .sondeLive) ?? d.sondeLive
        selcalLive = try c.decodeIfPresent(Bool.self, forKey: .selcalLive) ?? d.selcalLive
        rtty = try c.decodeIfPresent(RTTYChoice.self, forKey: .rtty) ?? d.rtty
        marsAndCAP = try c.decodeIfPresent(Bool.self, forKey: .marsAndCAP) ?? d.marsAndCAP
        nrsc5Path = try c.decodeIfPresent(String.self, forKey: .nrsc5Path)
        meshPresets = try c.decodeIfPresent([MeshtasticPreset].self, forKey: .meshPresets) ?? d.meshPresets
        meshRegion = try c.decodeIfPresent(String.self, forKey: .meshRegion) ?? d.meshRegion
        meshFrequencySlot = try c.decodeIfPresent(Int.self, forKey: .meshFrequencySlot) ?? d.meshFrequencySlot
        meshPrimaryChannelName = try c.decodeIfPresent(String.self, forKey: .meshPrimaryChannelName) ?? d.meshPrimaryChannelName
        showUndecodedLoRa = try c.decodeIfPresent(Bool.self, forKey: .showUndecodedLoRa) ?? d.showUndecodedLoRa
    }
}

/// A Meshtastic channel the user is a member of: its name and key as the
/// Meshtastic apps show them. Kept in mesh-channels.json (owner-only file
/// permissions) in Application Support, never in the repository.
public struct MeshChannelSetting: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    /// Base64 PSK, for example "AQ==" for the default key.
    public var psk: String

    public init(name: String, psk: String) {
        self.name = name
        self.psk = psk
    }

    public var id: String { name + "\u{1F}" + psk }

    public var channel: MeshtasticChannel? { MeshtasticChannel(name: name, base64PSK: psk) }
}

/// Standard dial frequencies (USB dial, hertz), as WSJT-X lists them for
/// region 2. The signals sit 200-3000 Hz (FT8, FT4) and 1400-1600 Hz (WSPR)
/// above the dial.
public enum DecoderFrequencies {
    public static let ft8Dials: [Double] = [
        1.840, 3.573, 5.357, 7.074, 10.136, 14.074, 18.100, 21.074, 24.915, 28.074, 50.313, 50.323, 144.174, 222.065, 432.065,
    ].map { $0 * 1e6 }
    public static let ft4Dials: [Double] = [
        3.575, 7.0475, 10.140, 14.080, 18.104, 21.140, 24.919, 28.180, 50.318, 144.170,
    ].map { $0 * 1e6 }
    public static let wsprDials: [Double] = [
        0.136, 0.4742, 1.8366, 3.5686, 5.2872, 7.0386, 10.1387, 14.0956, 18.1046, 21.0946, 24.9246, 28.1246, 50.293, 144.489, 432.300,
    ].map { $0 * 1e6 }

    /// Audio passband searched above the dial for FT8, and for FT4.
    public static let ft8Audio = 100.0 ... 3_100.0
    /// WSPR's 200 Hz window above the dial, with a little margin.
    public static let wsprAudio = 1_390.0 ... 1_610.0
    /// Width of the channel searched around the Listen frequency for D-STAR.
    public static let dstarChannelHz = 12_500.0
    /// Width searched around the Listen frequency for Morse, as wide as the usual CW filter.
    public static let cwChannelHz = 500.0
    /// Where APRS is always looked for: the North American channel, and the
    /// space station and other satellites that repeat packets.
    public static let aprs: [Double] = [144.390e6, 145.825e6]
    /// Width of an APRS channel's filter.
    public static let aprsChannelHz = 15_000.0
    /// Below this, packets are sent another way (300 baud on sideband).
    public static let aprsLowestHz = 28e6
    /// The space station's SSTV pictures, sent on FM.
    public static let sstvSpaceStation = 145.800e6
    /// Where amateurs send SSTV on HF (sideband dial frequencies, North America).
    public static let sstvDials: [Double] = [3.845, 7.171, 14.230, 21.340, 28.680].map { $0 * 1e6 }
    /// What is searched at each, from the dial frequency towards its
    /// sideband: wide enough for senders who are off by a kilohertz.
    package static let sstvDialReach = -500.0 ... 3_800.0
    /// With Listen this near a dial frequency, that one's search covers the Listen filter too.
    package static let sstvDialNear = -600.0 ... 1_000.0

    /// The band searched at a standard dial frequency: upper sideband from 10 MHz up, lower below.
    package static func sstvBand(dial: Double) -> ClosedRange<Double> {
        dial >= 10e6 ? (dial + sstvDialReach.lowerBound) ... (dial + sstvDialReach.upperBound)
            : (dial - sstvDialReach.upperBound) ... (dial - sstvDialReach.lowerBound)
    }

    /// Whether an SSTV job is on a standard frequency, and so does not move with Listen.
    package static func isStandardSSTV(_ jobID: String) -> Bool { jobID == "sstv@space" || jobID.hasPrefix("sstv@dial") }

    /// Width searched for SSTV on an FM channel, with room for Doppler, and on sideband.
    public static let sstvChannelHz = 22_000.0, sstvLeastHz = 2_600.0

    /// The band searched for SSTV, from the Listen frequency: the filter, or
    /// with one as wide as FM needs, the whole channel. Below 28 MHz pictures
    /// come on sideband, so a wide filter there means the usual sideband.
    public static func sstvBand(filter: ClosedRange<Double>, listenHz: Double) -> ClosedRange<Double> {
        guard filter.upperBound - filter.lowerBound >= 7_000 else { return textBand(filter: filter, least: sstvLeastHz) }
        if listenHz >= 28e6 { return -sstvChannelHz / 2 ... sstvChannelHz / 2 }
        return listenHz >= 10e6 ? 100 ... 3_000 : -3_000 ... -100
    }
    /// Least width searched for weather balloons: one of them, and noise beside it.
    public static let sondeLeastHz = 20_000.0
    /// The HF bands of airliners on their routes, where SELCAL is used: ITU
    /// Radio Regulations, Appendix 27, for the Americas.
    public static let airRoutes: [ClosedRange<Double>] = [
        2_850e3 ... 3_025e3, 3_400e3 ... 3_500e3, 4_650e3 ... 4_700e3, 5_450e3 ... 5_680e3, 6_525e3 ... 6_685e3, 8_815e3 ... 8_965e3,
        10_005e3 ... 10_100e3, 11_275e3 ... 11_400e3, 13_260e3 ... 13_360e3, 17_900e3 ... 17_970e3, 21_924e3 ... 22_000e3,
    ]
    /// What is searched for SELCAL around a dial frequency: the carrier is
    /// there, and the tones are up to 1.5 kHz above it.
    package static let selcalReach = -500.0 ... 2_200.0
    /// The widest band searched for SELCAL at once.
    package static let selcalMostHz = 250_000.0
    /// Filter width for ADS-B, whose pulses last 0.5 microseconds.
    public static let adsbFilterHz = 2.4e6

    /// The band searched for SELCAL in a box or an analysis band. A narrow one
    /// may show the tones and leave out the carrier, or the other way round.
    package static func selcalBand(_ band: ClosedRange<Double>) -> ClosedRange<Double> {
        guard band.upperBound - band.lowerBound < 3_600 else { return band }
        let center = (band.lowerBound + band.upperBound) / 2
        return center - 1_800 ... center + 1_800
    }

    /// The band searched for radioteletype, from the Listen frequency: the
    /// Listen filter, made wide enough for both tones and the noise beside
    /// them, and no wider than a voice channel.
    /// - Parameter filter: the filter's edges from the Listen frequency.
    public static func rttyBand(filter: ClosedRange<Double>, shiftHz: Double?) -> ClosedRange<Double> {
        textBand(filter: filter, least: max(600, (shiftHz ?? 0) + 350))
    }

    /// The band searched for any two-tone signal. Wider than a voice channel,
    /// because the tones may be several kilohertz apart.
    public static func fskBand(filter: ClosedRange<Double>) -> ClosedRange<Double> {
        textBand(filter: filter, least: 1_500, most: fskMostHz)
    }

    /// The widest band searched for two-tone signals while receiving: one narrow FM channel.
    public static let fskMostHz = 16_000.0

    /// Least width searched for PSK31 and MFSK16: the signal, and noise beside it.
    public static let psk31LeastHz = 200.0, mfsk16LeastHz = 500.0

    /// The Listen filter, from the Listen frequency, but at least `least`
    /// and at most `most` wide, which is a voice channel.
    public static func textBand(filter: ClosedRange<Double>, least: Double, most: Double = 3_000) -> ClosedRange<Double> {
        let center = (filter.lowerBound + filter.upperBound) / 2
        let half = min(max(filter.upperBound - filter.lowerBound, least), most) / 2
        return (center - half) ... (center + half)
    }
}

/// When a decoder looks at its band.
public enum DecodeTiming: Equatable, Sendable {
    /// Fixed UTC slots: a window from `preroll` seconds before each slot
    /// start (a multiple of `period` since 1970) lasting `length` seconds.
    case slotted(period: Double, preroll: Double, length: Double)
    /// Packets at any time: windows overlapping by the longest packet.
    case continuous(longest: Double, preamble: Double)
}

/// One band one decoder watches.
public struct DecodeJob: Equatable, Sendable, Identifiable {
    public var id: String
    public var decoderID: String
    /// Shown in the Decoders window, "FT8 14.074 MHz".
    public var label: String
    /// The band given to the decoder (and checked by the privacy policy).
    public var lowerHz: Double
    public var upperHz: Double
    /// The band cut out of the capture: center and filter width.
    public var tapCenterHz: Double
    public var tapBandwidthHz: Double
    /// Integer decimation from the capture rate.
    public var decimation: Int
    public var timing: DecodeTiming
    /// Seconds of narrowband signal to keep.
    public var keepSeconds: Double
    /// Continuous jobs: seconds of signal already decoded that each window
    /// takes in again, for what builds up over a transmission.
    public var lookback = 0.0
    /// Continuous jobs: seconds of new signal before the next window is decoded.
    public var every = 1.0
    /// Its band comes from the Listen frequency or filter.
    public var followsListen = false

    /// The decoder's key in `PlacedDecoder`: the ID up to the "@".
    package static func key(_ id: String) -> String { String(id.prefix { $0 != "@" }) }
}

/// The jobs for a capture, and why other bands were left out.
public struct DecoderPlan: Equatable, Sendable {
    public var jobs: [DecodeJob]
    /// Bands the privacy policy refused, with the reasons.
    public var blocked: [(label: String, reasons: [String])]
    /// Problems worth showing, such as a sample rate Meshtastic cannot use.
    public var notes: [String]

    public static func == (a: DecoderPlan, b: DecoderPlan) -> Bool {
        a.jobs == b.jobs && a.notes == b.notes && a.blocked.map(\.label) == b.blocked.map(\.label)
    }

    /// At most this many bands at once, so a wide capture does not load
    /// the Mac with a dozen filters.
    public static let maximumJobs = 8
    /// A Listen filter or analysis band up to this wide is searched whole for
    /// FT8, FT4 and WSPR; in a wider one, only the standard frequencies are.
    package static let searchAllHz = 6_000.0
    package static let noBand = "no analysis band is set. Drag across the spectrum to set one."
    /// The sample rate that ADS-B needs, for the notes.
    package static let adsbRate = "5 MS/s or more (8 MS/s or more with a HackRF)"

    /// How many samples to hand over at once, at most: 5 s of them. A job
    /// keeps little more than it needs, so a longer piece of a narrow
    /// capture would push out transmissions that were not decoded yet.
    package static func pieceLength(sampleRate: Double, atMost limit: Int) -> Int {
        min(limit, max(1, Int(5 * sampleRate)))
    }

    /// - Parameters:
    ///   - centerHz, sampleRate: the capture.
    ///   - usableHalfWidth: clean spectrum either side of the center.
    ///   - listenHz: the Listen frequency, where D-STAR and Morse are decoded; nil for a recording.
    ///   - listenFilter: the Listen filter's edges from that frequency, for radioteletype, any two-tone FSK, PSK31 and MFSK16.
    ///   - analysisBand: the analysis band, for the decoders that look there; nil when none is set.
    ///   - mostJobs: how many bands at once; a recording has all the time it needs, and no limit.
    public static func make(settings: DecoderSettings, centerHz: Double, sampleRate: Double, usableHalfWidth: Double? = nil,
                            listenHz: Double? = nil, listenFilter: ClosedRange<Double> = -300 ... 300,
                            analysisBand: ClosedRange<Double>? = nil, mostJobs: Int = maximumJobs, registry: DecoderRegistry) -> DecoderPlan {
        var plan = DecoderPlan(jobs: [], blocked: [], notes: [])
        guard sampleRate > 0 else { return plan }
        let half = usableHalfWidth ?? 0.45 * sampleRate
        func inside(_ lo: Double, _ hi: Double) -> Bool { lo >= centerHz - half && hi <= centerHz + half }
        func allowed(_ decoderID: String, _ label: String, _ lo: Double, _ hi: Double) -> Bool {
            guard let descriptor = registry.decoders[decoderID]?.descriptor else { return false }
            if case let .blocked(reasons) = registry.policy.check(descriptor, lowerHz: lo, upperHz: hi) {
                plan.blocked.append((label, reasons))
                return false
            }
            return true
        }
        // At least 2.5 times the band, and a multiple of as many 2s as the
        // channel's half-band stages can use (a short last filter).
        func autoDecimation(_ bandwidth: Double) -> Int { ChannelTap.preferredDecimation(inputRate: sampleRate, bandwidth: bandwidth) }

        let listen = listenHz.map { ListenPlace(hertz: $0, filter: listenFilter) }
        /// The place of a decoder that reads one signal: the Listen frequency
        /// and filter, or the middle of the analysis band and its edges.
        /// Nil, with a note, where it cannot look.
        func place(_ id: String, _ name: String, mostHz: Double) -> ListenPlace? {
            guard settings.place(id) == .analysis else { return listen }
            guard let band = analysisBand else {
                plan.notes.append("\(name): \(Self.noBand)")
                return nil
            }
            let width = band.upperBound - band.lowerBound
            guard width <= mostHz else {
                plan.notes.append("\(name) can search \(FrequencyLabel.khz(mostHz)) at most. The analysis band is "
                    + FrequencyFormatting.compact(hertz: width) + " wide: make it narrower.")
                return nil
            }
            return ListenPlace(hertz: (band.lowerBound + band.upperBound) / 2, filter: -width / 2 ... width / 2)
        }
        /// Says why a decoder has nothing to do, for a receiver only.
        func noteOutside(_ label: String, _ id: String) {
            plan.notes.append(settings.place(id) == .analysis
                ? "\(label) is outside the capture: move the analysis band onto the signal."
                : "\(label) is outside the capture: move the Listen frequency onto the signal.")
        }
        /// The bands of a decoder with standard frequencies: those, or the
        /// Listen filter or analysis band. All of a narrow one is searched;
        /// in a wide one, only the standard frequencies.
        func addSlotted(_ id: String, _ name: String, dials: [Double], audio: ClosedRange<Double>, tapHz: Double,
                        timing: DecodeTiming, keepSeconds: Double) {
            func add(_ jobID: String, _ hz: Double, _ lo: Double, _ hi: Double) {
                let label = name + " " + FrequencyLabel.mhz(hz)
                guard allowed(id, label, lo, hi) else { return }
                let width = max(tapHz, hi - lo)
                plan.jobs.append(DecodeJob(id: jobID, decoderID: id, label: label, lowerHz: lo, upperHz: hi,
                                           tapCenterHz: (lo + hi) / 2, tapBandwidthHz: width, decimation: autoDecimation(width),
                                           timing: timing, keepSeconds: keepSeconds))
            }
            let chosen = settings.place(id)
            if chosen == .usual {
                let heard = dials.filter { inside($0 + audio.lowerBound, $0 + audio.upperBound) }
                for dial in heard { add("\(id)@\(Int(dial))", dial, dial + audio.lowerBound, dial + audio.upperBound) }
                // Said only for a receiver, as for ADS-B.
                if heard.isEmpty, usableHalfWidth != nil, let nearest = dials.min(by: { abs($0 - centerHz) < abs($1 - centerHz) }) {
                    plan.notes.append("\(name): no standard frequency is inside the capture. The nearest is \(FrequencyLabel.mhz(nearest)).")
                }
                return
            }
            let area: ClosedRange<Double>, areaName: String
            if chosen == .analysis {
                guard let band = analysisBand else {
                    plan.notes.append("\(name): \(Self.noBand)")
                    return
                }
                (area, areaName) = (band, "analysis band")
            } else {
                guard let listen else { return }
                (area, areaName) = (listen.band, "Listen filter")
            }
            let width = area.upperBound - area.lowerBound
            if width <= Self.searchAllHz {
                // Room for one signal at least.
                let half = max(width, 200) / 2, middle = (area.lowerBound + area.upperBound) / 2
                guard inside(middle - half, middle + half) else {
                    noteOutside(name + " " + FrequencyLabel.mhz(middle), id)
                    return
                }
                add("\(id)@\(Int(middle - half))-\(Int(middle + half))", middle, middle - half, middle + half)
                return
            }
            var found = false
            for dial in dials {
                let lo = max(dial + audio.lowerBound, area.lowerBound), hi = min(dial + audio.upperBound, area.upperBound)
                guard hi - lo >= 100, inside(lo, hi) else { continue }
                found = true
                add("\(id)@\(Int(lo))-\(Int(hi))", dial, lo, hi)
            }
            if !found {
                plan.notes.append("\(name): no standard frequency is in the \(areaName). Make it \(FrequencyLabel.khz(Self.searchAllHz)) or narrower to search all of it.")
            }
        }

        let ft8 = DecoderFrequencies.ft8Audio
        if settings.ft8Live {
            addSlotted("ft8", "FT8", dials: DecoderFrequencies.ft8Dials, audio: ft8, tapHz: 3_000,
                       timing: .slotted(period: 15, preroll: 1, length: 15), keepSeconds: 40)
        }
        if settings.ft4Live {
            // Each window starts where the one before ends.
            addSlotted(FT4Decoder.id, "FT4", dials: DecoderFrequencies.ft4Dials, audio: ft8, tapHz: 3_000,
                       timing: .slotted(period: 7.5, preroll: 1, length: 7.5), keepSeconds: 25)
        }
        if settings.wsprLive {
            addSlotted("wspr", "WSPR", dials: DecoderFrequencies.wsprDials, audio: DecoderFrequencies.wsprAudio, tapHz: 400,
                       timing: .slotted(period: 120, preroll: 1, length: 115), keepSeconds: 150)
        }
        if settings.dstarLive, let f = place("dstar", "D-STAR", mostHz: 25_000)?.hertz {
            let bw = DecoderFrequencies.dstarChannelHz
            let label = "D-STAR " + FrequencyLabel.mhz(f)
            if !inside(f - bw / 2, f + bw / 2) {
                noteOutside(label, "dstar")
            } else if allowed(DStarDecoder.id, label, f - bw / 2, f + bw / 2) {
                plan.jobs.append(DecodeJob(id: "dstar@\(Int(f))", decoderID: DStarDecoder.id, label: label,
                                           lowerHz: f - bw / 2, upperHz: f + bw / 2, tapCenterHz: f, tapBandwidthHz: bw,
                                           decimation: autoDecimation(bw),
                                           // Longer than anything read as one piece (a header and one
                                           // superframe), and a superframe before for the sync.
                                           timing: .continuous(longest: 1.5, preamble: 0.5), keepSeconds: 15,
                                           // Weak messages are put together from several copies.
                                           lookback: 6))
            }
        }
        for (isOn, id, name) in [(settings.p25Live, P25Decoder.id, "P25"), (settings.fusionLive, FusionDecoder.id, "System Fusion")] where isOn {
            guard let f = place(id, name, mostHz: 25_000)?.hertz else { continue }
            let bw = DecoderFrequencies.dstarChannelHz
            let label = name + " " + FrequencyLabel.mhz(f)
            if !inside(f - bw / 2, f + bw / 2) {
                noteOutside(label, id)
            } else if allowed(id, label, f - bw / 2, f + bw / 2) {
                plan.jobs.append(DecodeJob(id: "\(id)@\(Int(f))", decoderID: id, label: label,
                                           lowerHz: f - bw / 2, upperHz: f + bw / 2, tapCenterHz: f, tapBandwidthHz: bw,
                                           decimation: autoDecimation(bw),
                                           // Longer than a frame (0.18 s), with enough before it to
                                           // settle what a weak signal says.
                                           timing: .continuous(longest: 0.25, preamble: 0.1), keepSeconds: 10, lookback: 1))
            }
        }
        if settings.cwLive, let spot = place("cw", "CW", mostHz: 3_000) {
            // The strongest signal near the Listen frequency, or in the analysis band.
            let f = spot.hertz
            let bw = settings.place("cw") == .analysis ? max(spot.width, DecoderFrequencies.cwChannelHz) : DecoderFrequencies.cwChannelHz
            let label = "CW " + FrequencyLabel.mhz(f)
            if !inside(f - bw / 2, f + bw / 2) {
                noteOutside(label, "cw")
            } else if allowed(CWDecoder.liveID, label, f - bw / 2, f + bw / 2) {
                plan.jobs.append(DecodeJob(id: "cw@\(Int(f))", decoderID: CWDecoder.liveID, label: label,
                                           lowerHz: f - bw / 2, upperHz: f + bw / 2, tapCenterHz: f, tapBandwidthHz: bw,
                                           decimation: autoDecimation(bw),
                                           // Longer than any character at 6 words a minute, and enough
                                           // before it to know the speed.
                                           timing: .continuous(longest: 4.5, preamble: 9), keepSeconds: 20))
            }
        }
        if settings.adsbLive {
            let f = ADSBDecoder.frequencyHz, bw = DecoderFrequencies.adsbFilterHz
            let label = "ADS-B 1090 MHz"
            if !inside(f - 500e3, f + 500e3) || sampleRate < 1.95e6 {
                // Said only for a receiver: most recordings are of something else.
                if usableHalfWidth != nil {
                    plan.notes.append("\(label) is outside the capture: tune to it with Band > Aviation & marine > ADS-B 1090, at " + Self.adsbRate + ".")
                }
            } else if allowed(ADSBDecoder.id, label, ADSBDecoder.band.lowerBound, ADSBDecoder.band.upperBound) {
                if !inside(f - 1e6, f + 1e6) {
                    plan.notes.append("\(label): only the strongest aircraft can be read now, because the received band is too narrow. "
                        + "Tune to 1090 MHz at " + Self.adsbRate + ".")
                }
                plan.jobs.append(DecodeJob(id: "adsb@1090", decoderID: ADSBDecoder.id, label: label,
                                           lowerHz: ADSBDecoder.band.lowerBound, upperHz: ADSBDecoder.band.upperBound,
                                           tapCenterHz: f, tapBandwidthHz: bw, decimation: max(1, Int(sampleRate / 2.9e6)),
                                           // A message lasts 0.12 ms.
                                           timing: .continuous(longest: 0.001, preamble: 0), keepSeconds: 3))
            }
        }
        if settings.sondeLive {
            let band = RadiosondeDecoder.band
            let lo = max(band.lowerBound, centerHz - half), hi = min(band.upperBound, centerHz + half)
            if hi - lo < DecoderFrequencies.sondeLeastHz {
                // Said only for a receiver, as for ADS-B.
                if usableHalfWidth != nil {
                    plan.notes.append("Weather balloons are outside the capture: tune to 400-406 MHz with Band > ISM & data > Radiosondes.")
                }
            } else {
                let label = String(format: "Weather balloons %.2f-%.2f MHz", lo / 1e6, hi / 1e6)
                if allowed(RadiosondeDecoder.id, label, lo, hi) {
                    // A whole piece and the frame before it. No more: the whole band is 48 MB a second.
                    let piece = Double(pieceLength(sampleRate: sampleRate, atMost: 1 << 21)) / sampleRate
                    plan.jobs.append(DecodeJob(id: "radiosonde@\(Int(lo))", decoderID: RadiosondeDecoder.id, label: label, lowerHz: lo, upperHz: hi,
                                               tapCenterHz: (lo + hi) / 2, tapBandwidthHz: hi - lo, decimation: autoDecimation(hi - lo),
                                               timing: .continuous(longest: RadiosondeDecoder.longestSeconds, preamble: 0.02), keepSeconds: piece + 2))
                }
            }
        }
        if settings.rttyLive, let spot = place("rtty", "RTTY", mostHz: 3_000) {
            let f = spot.hertz, band = DecoderFrequencies.rttyBand(filter: spot.filter, shiftHz: settings.rtty.shiftHz)
            let lo = f + band.lowerBound, hi = f + band.upperBound
            let label = "RTTY " + FrequencyLabel.mhz(f)
            if !inside(lo, hi) {
                noteOutside(label, "rtty")
            } else if allowed(RTTYDecoder.liveID, label, lo, hi) {
                plan.jobs.append(DecodeJob(id: "rtty@\(Int(f))", decoderID: RTTYDecoder.liveID, label: label, lowerHz: lo, upperHz: hi,
                                           tapCenterHz: (lo + hi) / 2, tapBandwidthHz: hi - lo, decimation: autoDecimation(hi - lo),
                                           // Characters are judged with about 1 s on each side, and the
                                           // speed and tones found from what came before.
                                           timing: .continuous(longest: 2, preamble: 8), keepSeconds: 16))
            }
        }
        if settings.fskLive, let spot = place("fsk", "FSK", mostHz: DecoderFrequencies.fskMostHz) {
            let f = spot.hertz, band = DecoderFrequencies.fskBand(filter: spot.filter)
            let lo = f + band.lowerBound, hi = f + band.upperBound
            let label = "FSK " + FrequencyLabel.mhz(f)
            if !inside(lo, hi) {
                noteOutside(label, "fsk")
            } else if allowed(FSKDecoder.liveID, label, lo, hi) {
                // Each window takes in what came before, because slow signals
                // and sync patterns need many seconds; the decoder lists each bit once.
                let every = 5.0
                plan.jobs.append(DecodeJob(id: "fsk@\(Int(f))", decoderID: FSKDecoder.liveID, label: label, lowerHz: lo, upperHz: hi,
                                           tapCenterHz: (lo + hi) / 2, tapBandwidthHz: hi - lo, decimation: autoDecimation(hi - lo),
                                           timing: .continuous(longest: 0, preamble: 0), keepSeconds: FSKDecoder.liveSeconds + 2 * every,
                                           lookback: FSKDecoder.liveSeconds - every, every: every))
            }
        }
        // Characters are followed for 8 s before the newest ones, to know the
        // signal well.
        for (on, name, id, least, tail) in [
            (settings.psk31Live, "PSK31", PSK31Decoder.liveID, DecoderFrequencies.psk31LeastHz, PSK31Decoder.tail),
            (settings.mfsk16Live, "MFSK16", MFSK16Decoder.liveID, DecoderFrequencies.mfsk16LeastHz, MFSK16Decoder.tail),
        ] {
            guard on, let spot = place(name.lowercased(), name, mostHz: 3_000) else { continue }
            let f = spot.hertz, band = DecoderFrequencies.textBand(filter: spot.filter, least: least)
            let lo = f + band.lowerBound, hi = f + band.upperBound
            let label = name + " " + FrequencyLabel.mhz(f)
            if !inside(lo, hi) {
                noteOutside(label, name.lowercased())
            } else if allowed(id, label, lo, hi) {
                plan.jobs.append(DecodeJob(id: "\(name.lowercased())@\(Int(f))", decoderID: id, label: label, lowerHz: lo, upperHz: hi,
                                           tapCenterHz: (lo + hi) / 2, tapBandwidthHz: hi - lo, decimation: autoDecimation(max(hi - lo, 400)),
                                           timing: .continuous(longest: tail, preamble: 8), keepSeconds: 14 + tail))
            }
        }
        if settings.aprsLive {
            let bw = DecoderFrequencies.aprsChannelHz
            func add(_ f: Double) {
                let label = "APRS " + FrequencyLabel.mhz(f)
                guard allowed(APRSDecoder.id, label, f - bw / 2, f + bw / 2) else { return }
                plan.jobs.append(DecodeJob(id: "aprs@\(Int(f))", decoderID: APRSDecoder.id, label: label,
                                           lowerHz: f - bw / 2, upperHz: f + bw / 2, tapCenterHz: f, tapBandwidthHz: bw,
                                           decimation: autoDecimation(bw),
                                           timing: .continuous(longest: APRSDecoder.longestSeconds, preamble: 0.6), keepSeconds: 10,
                                           // Packets are listed as soon as they are read whole. What a busy
                                           // channel has held back (`APRSDecoder.busySeconds`) is still there.
                                           lookback: APRSDecoder.busySeconds, every: 0.5))
            }
            let chosen = settings.place("aprs")
            let isInBand = chosen == .analysis && analysisBand.map { $0.upperBound - $0.lowerBound <= 2 * bw } ?? true
            let standard = chosen == .listen ? [] : DecoderFrequencies.aprs.filter { f in
                inside(f - bw / 2, f + bw / 2) && (chosen == .usual || chosen == .standard || !isInBand && analysisBand?.contains(f) == true)
            }
            standard.forEach(add)
            // Other packet channels: only where the Listen frequency may be one.
            if chosen == .analysis {
                // One channel in a narrow band, the standard ones in a wide one.
                if isInBand, let f = place("aprs", "APRS", mostHz: 2 * bw)?.hertz {
                    if inside(f - bw / 2, f + bw / 2) { add(f) } else { noteOutside("APRS " + FrequencyLabel.mhz(f), "aprs") }
                } else if !isInBand, standard.isEmpty {
                    plan.notes.append("APRS: 144.390 and 145.825 MHz are not in the analysis band. Make it 30 kHz or narrower to read one channel in it.")
                }
            } else if chosen == .standard {
                // Said only for a receiver, as for FT8.
                if standard.isEmpty, usableHalfWidth != nil {
                    plan.notes.append("APRS: 144.390 and 145.825 MHz are outside the capture. Tune to 144.390 MHz (North America).")
                }
            } else if let f = listenHz, f >= DecoderFrequencies.aprsLowestHz, inside(f - bw / 2, f + bw / 2), !standard.contains(where: { abs($0 - f) < 5_000 }),
               standard.isEmpty || AmateurBands.unitedStates.contains(where: { $0.contains(f) }) {
                add(f)
            } else if chosen == .listen, let f = listenHz {
                plan.notes.append("APRS: \(FrequencyLabel.mhz(f)) is outside the capture, or below 28 MHz where APRS is sent another way. Move the Listen frequency onto a packet channel.")
            } else if standard.isEmpty {
                plan.notes.append("APRS: tune to 144.390 MHz (North America), or put the Listen frequency on another packet channel.")
            }
        }
        if settings.sstvLive {
            func add(_ id: String, _ label: String, _ lo: Double, _ hi: Double) {
                guard allowed(SSTVDecoder.liveID, label, lo, hi) else { return }
                plan.jobs.append(DecodeJob(id: id, decoderID: SSTVDecoder.liveID, label: label, lowerHz: lo, upperHz: hi,
                                           tapCenterHz: (lo + hi) / 2, tapBandwidthHz: hi - lo, decimation: autoDecimation(hi - lo),
                                           timing: .continuous(longest: 1, preamble: 0.5), keepSeconds: 8))
            }
            let space = DecoderFrequencies.sstvSpaceStation, half = DecoderFrequencies.sstvChannelHz / 2
            let chosen = settings.place("sstv")
            let usesStandard = chosen == .usual || chosen == .standard
            let hearsSpace = usesStandard && inside(space - half, space + half)
            if hearsSpace { add("sstv@space", "SSTV " + FrequencyLabel.mhz(space), space - half, space + half) }
            let dials = DecoderFrequencies.sstvDials.filter { dial in
                let band = DecoderFrequencies.sstvBand(dial: dial)
                return usesStandard && inside(band.lowerBound, band.upperBound)
            }
            for dial in dials {
                let band = DecoderFrequencies.sstvBand(dial: dial)
                add("sstv@dial\(Int(dial))", "SSTV " + FrequencyLabel.mhz(dial), band.lowerBound, band.upperBound)
            }
            let hearsStandard = hearsSpace || !dials.isEmpty
            let middle = analysisBand.map { ($0.lowerBound + $0.upperBound) / 2 } ?? 0
            if chosen == .standard {
                let all = DecoderFrequencies.sstvDials + [space]
                if !hearsStandard, usableHalfWidth != nil, let nearest = all.min(by: { abs($0 - centerHz) < abs($1 - centerHz) }) {
                    plan.notes.append("SSTV: no standard frequency is inside the capture. The nearest is \(FrequencyLabel.mhz(nearest)).")
                }
                // Sideband on HF; above, also a whole FM channel.
            } else if let spot = place("sstv", "SSTV", mostHz: middle < 28e6 ? 3_000 : 30_000) {
                let f = spot.hertz
                let isChannel = chosen == .analysis && spot.width > 3_000
                let band = isChannel ? -half ... half : DecoderFrequencies.sstvBand(filter: spot.filter, listenHz: f), label = "SSTV " + FrequencyLabel.mhz(f)
                // Near a standard frequency its own search is enough, and goes on when Listen moves.
                let isCovered = hearsSpace && abs(f - space) < 10_000
                    || dials.contains { DecoderFrequencies.sstvDialNear.contains($0 >= 10e6 ? f - $0 : $0 - f) }
                if isCovered {
                    // Nothing to add.
                } else if !inside(f + band.lowerBound, f + band.upperBound) {
                    if !hearsStandard { noteOutside(label, "sstv") }
                } else if // Listening elsewhere is no mistake while a standard frequency is watched.
                          !hearsStandard || AmateurBands.unitedStates.contains(where: { $0.contains(f) }) {
                    add("sstv@\(Int(f))", label, f + band.lowerBound, f + band.upperBound)
                }
            }
        }
        if settings.selcalLive {
            func add(_ id: String, _ label: String, _ lo: Double, _ hi: Double) {
                guard allowed(SELCALDecoder.id, label, lo, hi) else { return }
                // A whole route band is much to go over: at a lower rate, and less often.
                let isWide = hi - lo > 20_000
                var decimation = autoDecimation(hi - lo)
                while isWide, sampleRate / Double(2 * decimation) >= 1.6 * (hi - lo) { decimation *= 2 }
                plan.jobs.append(DecodeJob(id: id, decoderID: SELCALDecoder.id, label: label, lowerHz: lo, upperHz: hi,
                                           tapCenterHz: (lo + hi) / 2, tapBandwidthHz: hi - lo, decimation: decimation,
                                           timing: .continuous(longest: SELCALDecoder.longestSeconds, preamble: 1), keepSeconds: 12,
                                           every: isWide ? 2 : 1))
            }
            /// "SELCAL 8.815-8.965 MHz"
            func bandLabel(_ lo: Double, _ hi: Double) -> String { String(format: "SELCAL %.3f-%.3f MHz", lo / 1e6, hi / 1e6) }
            switch settings.place("selcal") {
            case .listen:
                if let f = listenHz {
                    let lo = f + DecoderFrequencies.selcalReach.lowerBound, hi = f + DecoderFrequencies.selcalReach.upperBound
                    let label = "SELCAL " + FrequencyLabel.mhz(f)
                    if inside(lo, hi) { add("selcal@\(Int(f))", label, lo, hi) } else { noteOutside(label, "selcal") }
                }
            case .analysis:
                if let spot = place("selcal", "SELCAL", mostHz: DecoderFrequencies.selcalMostHz) {
                    let band = DecoderFrequencies.selcalBand(spot.band)
                    let lo = band.lowerBound, hi = band.upperBound
                    if inside(lo, hi) {
                        add("selcal@\(Int(lo))-\(Int(hi))", bandLabel(lo, hi), lo, hi)
                    } else {
                        noteOutside("SELCAL " + FrequencyLabel.mhz(spot.hertz), "selcal")
                    }
                }
            case .usual, .standard:
                // As much of each band as the capture holds.
                let held = DecoderFrequencies.airRoutes.compactMap { band -> ClosedRange<Double>? in
                    let lo = max(band.lowerBound, centerHz - half), hi = min(band.upperBound, centerHz + half)
                    return hi - lo >= 2_700 ? lo ... hi : nil
                }
                for band in held {
                    add("selcal@\(Int(band.lowerBound))-\(Int(band.upperBound))", bandLabel(band.lowerBound, band.upperBound), band.lowerBound, band.upperBound)
                }
                // Said only for a receiver, as for FT8.
                if held.isEmpty, usableHalfWidth != nil,
                   let nearest = DecoderFrequencies.airRoutes.min(by: { abs($0.lowerBound - centerHz) < abs($1.lowerBound - centerHz) }) {
                    plan.notes.append(String(format: "SELCAL: no aircraft route band is inside the capture. The nearest is %.3f to %.3f MHz.",
                                             nearest.lowerBound / 1e6, nearest.upperBound / 1e6))
                }
            }
        }
        if settings.meshLive {
            let region = settings.region
            for preset in settings.meshPresets {
                let channel = region.channel(for: preset, channelName: settings.meshPrimaryChannelName,
                                             frequencySlot: settings.meshFrequencySlot)
                let f = region.frequencyHz(channel: channel, bandwidthHz: preset.bandwidthHz)
                let bw = preset.bandwidthHz
                let label = "Meshtastic \(preset.displayName) " + FrequencyLabel.mhz(f)
                guard inside(f - bw / 2, f + bw / 2) else {
                    plan.notes.append("\(label) is outside the capture: tune within \(FrequencyLabel.mhz(f)) to hear it.")
                    continue
                }
                guard let d = meshDecimation(sampleRate: sampleRate, bandwidthHz: bw) else {
                    plan.notes.append("\(label) needs a sample rate that is a whole multiple of "
                        + FrequencyLabel.khz(bw) + " (such as 2 MS/s).")
                    continue
                }
                guard allowed(meshID(preset), label, f - bw / 2, f + bw / 2) else { continue }
                plan.jobs.append(DecodeJob(id: "mesh@\(preset.displayName)", decoderID: meshID(preset), label: label,
                                           lowerHz: f - bw / 2, upperHz: f + bw / 2, tapCenterHz: f, tapBandwidthHz: bw, decimation: d,
                                           timing: .continuous(longest: preset.longestPacketSeconds, preamble: preset.preambleSeconds),
                                           keepSeconds: 2 * preset.longestPacketSeconds + 8))
            }
        }
        // By place, and for APRS and SSTV by whether the band is a standard one.
        let fixed = Set(DecoderFrequencies.aprs.map { "aprs@\(Int($0))" } + plan.jobs.map(\.id).filter(DecoderFrequencies.isStandardSSTV))
        for i in plan.jobs.indices {
            guard let decoder = PlacedDecoder.all.first(where: { $0.id == DecodeJob.key(plan.jobs[i].id) }) else { continue }
            let chosen = settings.place(of: decoder)
            plan.jobs[i].followsListen = decoder.usesListen(at: chosen) && (chosen == .listen || !fixed.contains(plan.jobs[i].id))
        }
        if plan.jobs.count > mostJobs {
            let all = plan.jobs
            // FT4 gives way first: most FT8 bands have an FT4 band beside
            // them, and together they would leave no room for the rest.
            while plan.jobs.count > mostJobs, let last = plan.jobs.lastIndex(where: { $0.decoderID == FT4Decoder.id }) {
                plan.jobs.remove(at: last)
            }
            plan.jobs = Array(plan.jobs.prefix(mostJobs))
            let kept = Set(plan.jobs.map(\.id))
            plan.notes.append("Only \(mostJobs) of \(all.count) bands are decoded; narrow the capture to pick. Left out: "
                + all.filter { !kept.contains($0.id) }.map(\.label).joined(separator: ", ") + ".")
        }
        return plan
    }

    /// Registry id of the Meshtastic decoder for a preset.
    public static func meshID(_ preset: MeshtasticPreset) -> String { "meshtastic-" + preset.displayName }

    /// The largest decimation that leaves a whole multiple (at least 2) of
    /// the LoRa bandwidth, as the LoRa demodulator needs; nil if none does.
    public static func meshDecimation(sampleRate: Double, bandwidthHz: Double) -> Int? {
        let ratio = sampleRate / bandwidthHz
        guard ratio >= 2 - 1e-9 else { return nil }
        var d = Int(ratio / 2)
        while d >= 1 {
            let k = ratio / Double(d)
            if abs(k - k.rounded()) < 1e-6, k.rounded() >= 2 { return d }
            d -= 1
        }
        return nil
    }
}

package enum FrequencyLabel {
    package static func mhz(_ hz: Double) -> String {
        // Four decimals, trailing zeros trimmed down to three: 14.074, 0.4742.
        var text = String(format: "%.4f", hz / 1e6)
        if text.hasSuffix("0") { text.removeLast() }
        return text + " MHz"
    }

    /// For a column: four decimals in every row, so that they line up.
    package static func column(_ hz: Double) -> String { String(format: "%.4f MHz", hz / 1e6) }

    package static func khz(_ hz: Double) -> String { String(format: "%g kHz", hz / 1e3) }
}

/// A Meshtastic decoder registered under its preset's id, so several
/// presets can run at once through one registry.
package struct PresetMeshtasticDecoder: SignalDecoder {
    package let inner: MeshtasticSignalDecoder

    package var descriptor: DecoderDescriptor {
        var d = inner.descriptor
        d.id = DecoderPlan.meshID(inner.preset)
        d.name = "Meshtastic \(inner.preset.displayName)"
        return d
    }

    package func decode(_ input: DecoderInput, clearance: DecodeClearance) throws -> [DecodedMessage] {
        try inner.decode(input, clearance: clearance)
    }
}

extension DecoderRegistry {
    /// FT8, FT4, WSPR, ALE addresses, D-STAR, P25, System Fusion, Morse, radioteletype, PSK31, MFSK16, APRS, SSTV, SELCAL, ADS-B, weather balloons and Meshtastic (every preset, with the
    /// user's keyring), and the checks for ALE and MIL-STD-188-110A, behind one privacy policy.
    package static func station(policy: PrivacyPolicy = .usDefault, keyring: MeshtasticKeyring, marsAndCAP: Bool = false,
                        rtty: RTTYChoice = RTTYChoice()) -> DecoderRegistry {
        var registry = DecoderRegistry(policy: policy, decoders: [FT8Decoder(), FT4Decoder(), WSPRDecoder(), ALEDecoder(), DStarDecoder(marsAndCAP: marsAndCAP),
                                                                           P25Decoder(), FusionDecoder(marsAndCAP: marsAndCAP),
                                                                           CWDecoder(), CWDecoder(byCharacter: true), ADSBDecoder(),
                                                                           RTTYDecoder(choice: rtty), RTTYDecoder(byCharacter: true, choice: rtty),
                                                                           FSKDecoder(), FSKDecoder(live: true),
                                                                           PSK31Decoder(), PSK31Decoder(byCharacter: true),
                                                                           MFSK16Decoder(), MFSK16Decoder(byCharacter: true),
                                                                           APRSDecoder(), SSTVDecoder(), SSTVDecoder(live: true), SELCALDecoder(),
                                                                           RadiosondeDecoder()],
                                       recognizers: [ALERecognizer(), SerialToneRecognizer()])
        for preset in MeshtasticPreset.allCases {
            registry.register(PresetMeshtasticDecoder(inner: MeshtasticSignalDecoder(preset: preset, keyring: keyring)))
        }
        return registry
    }
}
