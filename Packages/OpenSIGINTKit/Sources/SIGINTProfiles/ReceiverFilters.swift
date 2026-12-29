// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A filter built into a receiver that the user switches in and out, such
/// as the RSPduo's broadcast notches. It is part of the signal chain, at its
/// end, and its state comes from the receiver settings' driver options.
public struct ReceiverFilter: Codable, Sendable, Equatable, Identifiable {
    /// Short name, for example "FM notch".
    public var id: String
    public var name: String
    /// The `ReceiverSettings.driverOptions` key that turns it on (value 1).
    public var driverOption: String
    /// Inputs it applies to; empty means every input.
    public var inputNames: [String]
    /// What it rejects, with the datasheet's minimum rejection. Nested
    /// regions (">30 dB over this, >50 dB over that") are listed separately;
    /// the deepest one that covers a frequency applies.
    public var stopbands: [Stopband]
    /// Loss in its passband, if known, in dB (positive number).
    public var insertionLossDB: Double?
    public var notes: String?

    public init(id: String, name: String, driverOption: String, inputNames: [String] = [], stopbands: [Stopband],
                insertionLossDB: Double? = nil, notes: String? = nil) {
        self.id = id
        self.name = name
        self.driverOption = driverOption
        self.inputNames = inputNames
        self.stopbands = stopbands
        self.insertionLossDB = insertionLossDB
        self.notes = notes
    }

    public func applies(toInput input: String?) -> Bool {
        guard !inputNames.isEmpty else { return true }
        guard let input else { return false }
        return inputNames.contains(input)
    }

    public func isOn(in settings: ReceiverSettings) -> Bool {
        (settings.driverOptions?[driverOption] ?? 0) >= 0.5 && applies(toInput: settings.inputName)
    }

    /// The filter as a chain component, so it cascades like any other.
    public var asComponent: ChainComponent {
        ChainComponent(
            id: "internal-" + id, name: name, kind: .filter,
            datasheet: DatasheetResponse(passbandGainDB: -(insertionLossDB ?? 0), stopbands: stopbands),
            notes: notes ?? "Built into the receiver."
        )
    }
}

extension ReceiverProfile {
    /// Whether the manual gain setting counts dB taken away (the RSPduo's IF
    /// gain reduction), so a higher number means a weaker signal.
    public var gainIsReduction: Bool { id == ReceiverProfile.rspduo.id }

    /// The receiver's switchable filters that are on with these settings.
    public func activeFilters(for settings: ReceiverSettings) -> [ReceiverFilter] {
        (switchableFilters ?? []).filter { $0.isOn(in: settings) }
    }

    /// Typical noise figure at a frequency, in dB, if the profile has a table.
    public func noiseFigureDB(atHz frequency: Double) -> Double? {
        noiseFigureDB.interpolated(atHz: frequency)
    }
}

extension ReceiverFilter {
    /// The RSPduo's broadcast notch filters, from its datasheet (v0.5,
    /// https://www.sdrplay.com/docs/RSPduoDatasheetV0.5.pdf, "Broadcast
    /// notch filters"):
    ///
    /// - 50-ohm ports, FM: >30 dB 77-115 MHz, >50 dB 85-107 MHz (and >3 dB
    ///   144-148 MHz, so the 2 m band loses a little).
    /// - 50-ohm ports, MW: >15 dB 400-1650 kHz, >30 dB 500-1530 kHz,
    ///   >40 dB 540-1490 kHz.
    /// - 50-ohm ports, DAB: >20 dB 155-235 MHz, >30 dB 160-230 MHz.
    /// - Hi-Z port, MW: >15 dB 490-1640 kHz, >30 dB 560-1470 kHz.
    ///
    /// The SDRplay API has one RF notch control for the 50-ohm ports, which
    /// switches the MW and FM notches together, a DAB notch control, and an
    /// AM notch control for the tuner 1 Hi-Z port (`sdrplay.rfNotch`,
    /// `sdrplay.dabNotch`, `sdrplay.amNotch`).
    public static let rspduoNotches: [ReceiverFilter] = [
        ReceiverFilter(
            id: "rspduo-broadcast-notch", name: "MW and FM broadcast notch", driverOption: "sdrplay.rfNotch",
            inputNames: ["Tuner 1 50 ohm", "Tuner 2 50 ohm"],
            stopbands: [
                Stopband(range: FrequencyRange(lowerHz: 77e6, upperHz: 115e6), rejectionDB: 30, label: "FM"),
                Stopband(range: FrequencyRange(lowerHz: 85e6, upperHz: 107e6), rejectionDB: 50, label: "FM"),
                Stopband(range: FrequencyRange(lowerHz: 144e6, upperHz: 148e6), rejectionDB: 3, label: "FM notch skirt (2 m)"),
                Stopband(range: FrequencyRange(lowerHz: 400e3, upperHz: 1_650e3), rejectionDB: 15, label: "MW"),
                Stopband(range: FrequencyRange(lowerHz: 500e3, upperHz: 1_530e3), rejectionDB: 30, label: "MW"),
                Stopband(range: FrequencyRange(lowerHz: 540e3, upperHz: 1_490e3), rejectionDB: 40, label: "MW"),
            ],
            notes: "RSPduo datasheet v0.5. One API control switches the MW and FM notches on the 50-ohm ports."
        ),
        ReceiverFilter(
            id: "rspduo-dab-notch", name: "DAB notch", driverOption: "sdrplay.dabNotch",
            inputNames: ["Tuner 1 50 ohm", "Tuner 2 50 ohm"],
            stopbands: [
                Stopband(range: FrequencyRange(lowerHz: 155e6, upperHz: 235e6), rejectionDB: 20, label: "DAB"),
                Stopband(range: FrequencyRange(lowerHz: 160e6, upperHz: 230e6), rejectionDB: 30, label: "DAB"),
            ],
            notes: "RSPduo datasheet v0.5."
        ),
        ReceiverFilter(
            id: "rspduo-hiz-mw-notch", name: "MW notch (Hi-Z)", driverOption: "sdrplay.amNotch",
            inputNames: ["Tuner 1 Hi-Z"],
            stopbands: [
                Stopband(range: FrequencyRange(lowerHz: 490e3, upperHz: 1_640e3), rejectionDB: 15, label: "MW"),
                Stopband(range: FrequencyRange(lowerHz: 560e3, upperHz: 1_470e3), rejectionDB: 30, label: "MW"),
            ],
            notes: "RSPduo datasheet v0.5, Hi-Z port."
        ),
    ]
}

/// A switched-on filter that cuts a frequency: what a notch warning names.
public struct NotchHit: Sendable, Equatable {
    public var filter: ReceiverFilter
    public var stopband: Stopband
}

extension ReceiverFilter {
    /// The deepest of its stopbands that covers `frequency`, if any.
    public func deepestStopband(covering frequency: Double) -> Stopband? {
        stopbands.filter { $0.range.contains(frequency) }.max { $0.rejectionDB < $1.rejectionDB }
    }

    /// Below this a stopband is only a skirt (the FM notch costs 2 m about
    /// 3 dB), not worth a warning.
    public static let warningRejectionDB = 10.0

    /// The filter among `filters` that is on with `settings` and cuts
    /// `frequency` by at least `warningRejectionDB`, the deepest first.
    public static func notch(covering frequency: Double, filters: [ReceiverFilter], settings: ReceiverSettings) -> NotchHit? {
        filters.filter { $0.isOn(in: settings) }
            .compactMap { filter in filter.deepestStopband(covering: frequency).map { NotchHit(filter: filter, stopband: $0) } }
            .filter { $0.stopband.rejectionDB >= warningRejectionDB }
            .max { $0.stopband.rejectionDB < $1.stopband.rejectionDB }
    }
}
