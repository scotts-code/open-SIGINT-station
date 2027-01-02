// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Starting components to copy into the user's library and edit. Templates
/// carry round, typical figures and say so in their notes; replace them with
/// the datasheet of the part you own, or better, a Touchstone sweep.
public enum ComponentLibrary {
    public static var starters: [ChainComponent] {
        [mwBroadcastReject, fmBroadcastStop, hfPreamp, attenuator10dB, splitter2Way, lmr400(lengthMeters: 10)]
    }

    public static let mwBroadcastReject = ChainComponent(
        id: "template-mw-reject", name: "MW broadcast reject filter (template)", kind: .filter,
        datasheet: DatasheetResponse(
            passbandGainDB: -0.5,
            stopbands: [Stopband(range: FrequencyRange(lowerHz: 530e3, upperHz: 1_700e3), rejectionDB: 40, label: "MW broadcast")]
        ),
        notes: "Template: a typical AM broadcast band-stop. Enter your filter's stopband edges, rejection and insertion loss."
    )

    public static let fmBroadcastStop = ChainComponent(
        id: "template-fm-stop", name: "FM broadcast band-stop (template)", kind: .filter,
        datasheet: DatasheetResponse(
            passbandGainDB: -0.5,
            stopbands: [Stopband(range: FrequencyRange(lowerHz: 88e6, upperHz: 108e6), rejectionDB: 40, label: "FM broadcast")]
        ),
        notes: "Template: a typical 88-108 MHz band-stop. Enter your filter's figures."
    )

    public static let hfPreamp = ChainComponent(
        id: "template-hf-preamp", name: "HF preamp (template)", kind: .preamp,
        datasheet: DatasheetResponse(passbandGainDB: 20, noiseFigureDB: 3, passbands: [FrequencyRange(lowerHz: 1e6, upperHz: 30e6)],
                                     outOfBandRejectionDB: 10),
        notes: "Template: 20 dB gain, 3 dB noise figure, 1 to 30 MHz. Enter your preamp's figures."
    )

    public static let attenuator10dB = ChainComponent(
        id: "template-attenuator-10db", name: "10 dB attenuator", kind: .attenuator,
        datasheet: DatasheetResponse(passbandGainDB: -10, uncertaintyDB: 0.3),
        notes: "Fixed pad. Typical tolerance is a few tenths of a dB up to its rated frequency."
    )

    public static let splitter2Way = ChainComponent(
        id: "template-splitter-2way", name: "2-way splitter (template)", kind: .splitter,
        datasheet: DatasheetResponse(passbandGainDB: -3.5),
        notes: "3 dB split plus about 0.5 dB excess loss. Enter your splitter's figures."
    )

    /// LMR-400 coax. Attenuation in dB per 100 ft from the Times Microwave
    /// LMR-400 datasheet (30 MHz 0.7, 50 MHz 0.9, 150 MHz 1.5, 220 MHz 1.8,
    /// 450 MHz 2.7, 900 MHz 3.9, 1.5 GHz 5.1, 2.5 GHz 6.8), converted to
    /// dB per 100 m (x 3.281).
    public static func lmr400(lengthMeters: Double) -> ChainComponent {
        let perFoot: [(Double, Double)] = [(30e6, 0.7), (50e6, 0.9), (150e6, 1.5), (220e6, 1.8), (450e6, 2.7),
                                           (900e6, 3.9), (1.5e9, 5.1), (2.5e9, 6.8)]
        let table = perFoot.map { FrequencyPoint(frequencyHz: $0.0, value: $0.1 * 3.281) }
        return ChainComponent(
            id: "lmr-400", name: "LMR-400 coax, \(Int(lengthMeters)) m", kind: .cable,
            cable: CableSpec(lengthMeters: lengthMeters, lossDBPer100m: table),
            notes: "Check against your cable's datasheet. Below 30 MHz the loss is held at the 30 MHz figure, which overstates it slightly."
        )
    }
}

/// The read-only library of real parts that ships with the app
/// (`Resources/component-library.json`): common coax, preamps (LNAs),
/// filters, bias-Ts, splitters and attenuators, with figures read from the
/// makers' published datasheets. Each entry names its source and revision;
/// entries whose source is not a datasheet, or that hold a placeholder,
/// have `source.verified == false`.
///
/// Built-in parts are never written to the user's profile folder: the
/// app copies one into the user's library (`*.component.json`) to edit it.
/// Add parts by editing the JSON file; `validate()` is run by the tests.
public struct BuiltInComponentLibrary: Codable, Sendable, Equatable {
    public static let format = "oss-component-library"
    public static let resourceName = "component-library"

    public var format: String
    public var version: Int
    public var name: String
    public var summary: String
    public var components: [ChainComponent]

    public enum LoadError: Error, CustomStringConvertible {
        case missingResource(String)
        case wrongFormat(String)
        case invalid([String])

        public var description: String {
            switch self {
            case .missingResource(let name): return "The built-in component library \(name) is missing from the app."
            case .wrongFormat(let format): return "Not a component library (format \(format))."
            case .invalid(let problems): return "The built-in component library has problems: " + problems.joined(separator: "; ")
            }
        }
    }

    public static func load(from data: Data) throws -> BuiltInComponentLibrary {
        let library = try JSONDecoder.profiles.decode(BuiltInComponentLibrary.self, from: data)
        guard library.format == format else { throw LoadError.wrongFormat(library.format) }
        let problems = library.validate()
        guard problems.isEmpty else { throw LoadError.invalid(problems) }
        return library
    }

    /// The library bundled with the app.
    public static func bundled() throws -> BuiltInComponentLibrary {
        guard let url = Bundle.module.url(forResource: resourceName, withExtension: "json") else {
            throw LoadError.missingResource(resourceName + ".json")
        }
        return try load(from: Data(contentsOf: url))
    }

    /// The bundled parts, or none if the file cannot be read.
    public static let parts: [ChainComponent] = (try? bundled().components) ?? []

    /// True for an id that belongs to a built-in part.
    public static func isBuiltInID(_ id: String) -> Bool { id.hasPrefix("lib-") }

    /// Problems that make an entry unusable or untraceable.
    public func validate() -> [String] {
        var problems: [String] = []
        var seen = Set<String>()
        for part in components {
            let id = part.id
            if !Self.isBuiltInID(id) { problems.append("\(id): built-in ids start with lib-") }
            if !seen.insert(id).inserted { problems.append("duplicate id \(id)") }
            if part.name.isEmpty { problems.append("\(id): no name") }
            if part.manufacturer?.isEmpty ?? true { problems.append("\(id): no manufacturer") }
            if part.serialNumber != nil { problems.append("\(id): a built-in part has no serial number") }
            guard let source = part.source else {
                problems.append("\(id): no source")
                continue
            }
            if !source.url.hasPrefix("https://") { problems.append("\(id): source is not an https link") }
            if source.title.isEmpty { problems.append("\(id): source has no title") }
            if source.kind == .datasheet && source.revision == nil { problems.append("\(id): datasheet without a revision") }
            if part.kind == .cable {
                guard let cable = part.cable, cable.lossDBPer100m.count >= 2 else {
                    problems.append("\(id): a cable needs a loss table")
                    continue
                }
                let frequencies = cable.lossDBPer100m.map(\.frequencyHz)
                if frequencies != frequencies.sorted() { problems.append("\(id): loss table out of order") }
                if cable.lossDBPer100m.contains(where: { $0.value <= 0 }) { problems.append("\(id): loss must be positive") }
            } else if part.kind == .preamp {
                if part.datasheet.passbandGainDB <= 0 { problems.append("\(id): a preamp needs a gain") }
            } else if part.datasheet.passbandGainDB > 0 {
                problems.append("\(id): a passive part cannot have gain")
            }
            for stop in part.datasheet.stopbands where stop.rejectionDB <= 0 || stop.range.widthHz <= 0 {
                problems.append("\(id): empty stopband")
            }
        }
        return problems
    }
}

/// Which chain is in front of each receiver input.
public struct ChainAssignments: Codable, Sendable, Equatable {
    /// Chain id by "receiver id/input name".
    public private(set) var byInput: [String: String]

    public init() { byInput = [:] }

    private static func key(receiverID: String, inputName: String?) -> String {
        receiverID + "/" + (inputName ?? "")
    }

    public mutating func assign(chainID: String?, receiverID: String, inputName: String?) {
        byInput[Self.key(receiverID: receiverID, inputName: inputName)] = chainID
    }

    public func chainID(receiverID: String, inputName: String?) -> String? {
        byInput[Self.key(receiverID: receiverID, inputName: inputName)]
    }

    public mutating func removeChain(id: String) {
        byInput = byInput.filter { $0.value != id }
    }
}

/// Signal chains, components, level calibrations and chain assignments,
/// stored next to the receiver and antenna profiles:
///
///     <id>.component.json        one per library component
///     <id>.chain.json            one per signal chain
///     chain-assignments.json     which chain is on which input
///     level-calibrations.json    every level calibration
///     passband-responses.json    measured band-edge roll-off per sample rate
///
/// All of these are user files, never part of the repository.
extension ProfileStore {
    static let componentSuffix = ".component.json"
    static let chainSuffix = ".chain.json"
    static let chainAssignmentsFile = "chain-assignments.json"
    static let levelCalibrationsFile = "level-calibrations.json"
    static let passbandResponsesFile = "passband-responses.json"

    // MARK: Components

    public func save(_ component: ChainComponent) throws {
        try write(component, id: component.id, suffix: Self.componentSuffix)
    }

    public func component(id: String) throws -> ChainComponent {
        try read(ChainComponent.self, id: id, suffix: Self.componentSuffix, supported: ChainComponent.currentSchemaVersion)
    }

    public func components() throws -> [ChainComponent] {
        try ids(suffix: Self.componentSuffix).compactMap { try? component(id: $0) }
    }

    public func deleteComponent(id: String) throws {
        try delete(id: id, suffix: Self.componentSuffix)
    }

    // MARK: Chains

    public func save(_ chain: SignalChain) throws {
        try write(chain, id: chain.id, suffix: Self.chainSuffix)
    }

    public func chain(id: String) throws -> SignalChain {
        try read(SignalChain.self, id: id, suffix: Self.chainSuffix, supported: SignalChain.currentSchemaVersion)
    }

    public func chains() throws -> [SignalChain] {
        try ids(suffix: Self.chainSuffix).compactMap { try? chain(id: $0) }
    }

    public func deleteChain(id: String) throws {
        try delete(id: id, suffix: Self.chainSuffix)
        var assignments = try chainAssignments()
        assignments.removeChain(id: id)
        try save(assignments)
    }

    public func chainAssignments() throws -> ChainAssignments {
        try readFile(ChainAssignments.self, name: Self.chainAssignmentsFile) ?? ChainAssignments()
    }

    public func save(_ assignments: ChainAssignments) throws {
        try writeFile(assignments, name: Self.chainAssignmentsFile)
    }

    /// The chain in front of a receiver input, if one is assigned and exists.
    public func activeChain(receiverID: String, inputName: String?) throws -> SignalChain? {
        guard let id = try chainAssignments().chainID(receiverID: receiverID, inputName: inputName) else { return nil }
        return try? chain(id: id)
    }

    // MARK: Level calibrations

    public func levelCalibrations() throws -> [LevelCalibration] {
        try readFile([LevelCalibration].self, name: Self.levelCalibrationsFile) ?? []
    }

    /// Saves a calibration, replacing any of the same tier made under the
    /// same conditions.
    public func save(_ calibration: LevelCalibration) throws {
        var all = try levelCalibrations()
        all.keep(calibration)
        try writeFile(all, name: Self.levelCalibrationsFile)
    }

    public func deleteLevelCalibration(id: UUID) throws {
        var all = try levelCalibrations()
        all.removeAll { $0.id == id }
        try writeFile(all, name: Self.levelCalibrationsFile)
    }

    /// The best calibration (highest tier, then newest) for some conditions.
    /// A calibration made at the receiver input with no chain recorded (as
    /// the guided calibration saves them) holds whatever chain is in front.
    public func bestLevelCalibration(for conditions: CalibrationConditions) throws -> LevelCalibration? {
        try levelCalibrations().best(for: conditions)
    }

    // MARK: Passband responses

    public func passbandResponses() throws -> [PassbandResponse] {
        try readFile([PassbandResponse].self, name: Self.passbandResponsesFile) ?? []
    }

    /// Saves a passband response, replacing any for the same settings.
    public func save(_ response: PassbandResponse) throws {
        var all = try passbandResponses()
        all.keep(response)
        try writeFile(all, name: Self.passbandResponsesFile)
    }

    public func deletePassbandResponse(id: UUID) throws {
        var all = try passbandResponses()
        all.removeAll { $0.id == id }
        try writeFile(all, name: Self.passbandResponsesFile)
    }

    // MARK: Frequency references

    /// A receiver's frequency reference with a shared one followed to the
    /// profile it names (one hop; a chain of shares or a missing profile
    /// falls back to the receiver's own rating).
    public func resolvedReference(for profile: ReceiverProfile) -> FrequencyReference {
        let reference = profile.effectiveFrequencyReference
        guard reference.source == .shared, let other = reference.sharedWithReceiverID, other != profile.id else { return reference }
        if let owner = try? receiver(id: other), let theirs = owner.frequencyReference, theirs.source != .shared { return theirs }
        if other == ReceiverProfile.rspduo.id, let theirs = ReceiverProfile.rspduo.frequencyReference { return theirs }
        return .internalOscillator(ppm: profile.referenceAccuracyPPM, label: "Internal oscillator (shared reference not found)")
    }

    // MARK: Plain files

    private func readFile<T: Decodable>(_ type: T.Type, name: String) throws -> T? {
        let url = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder.profiles.decode(type, from: Data(contentsOf: url))
    }

    private func writeFile<T: Encodable>(_ value: T, name: String) throws {
        try createDirectory()
        try JSONEncoder.profiles.encode(value).write(to: directory.appendingPathComponent(name), options: .atomic)
    }
}

extension Array where Element == LevelCalibration {
    /// Adds a calibration in place of any of the same tier made under the
    /// same conditions.
    public mutating func keep(_ calibration: LevelCalibration) {
        removeAll { $0.id == calibration.id || ($0.tier == calibration.tier && $0.conditions.matches(calibration.conditions)) }
        append(calibration)
    }

    /// The best one (highest tier, then newest) for some conditions.
    public func best(for conditions: CalibrationConditions) -> LevelCalibration? {
        filter { $0.applies(to: conditions) }.max { a, b in
            if a.tier != b.tier { return a.tier < b.tier }
            return (a.date ?? .distantPast) < (b.date ?? .distantPast)
        }
    }
}

extension Array where Element == PassbandResponse {
    /// Adds a response in place of any for the same settings.
    public mutating func keep(_ response: PassbandResponse) {
        removeAll {
            $0.id == response.id || $0.matches(receiverID: response.receiverID, inputName: response.inputName,
                                               sampleRate: response.sampleRate, bandwidthKHz: response.bandwidthKHz)
        }
        append(response)
    }
}
