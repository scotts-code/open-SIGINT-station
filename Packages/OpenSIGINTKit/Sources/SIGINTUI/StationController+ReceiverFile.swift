// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTProfiles
import SIGINTSources
import SIGINTStation

/// What a receiver's file holds, in a few words.
enum ReceiverFileSummary {
    static func text(_ file: ReceiverFile) -> String {
        func count(_ number: Int, _ one: String, _ many: String) -> String? { number == 0 ? nil : "\(number) \(number == 1 ? one : many)" }
        let parts: [String?] = [
            count(file.ownLines.count, "birdie", "birdies"),
            count(file.patterns.count, "clock pattern", "clock patterns"),
            file.frequencyReference?.correction == nil ? nil : "a frequency correction",
            file.frequencyReference != nil && file.frequencyReference?.correction == nil ? "a frequency reference" : nil,
            count(file.levelCalibrations.count, "level calibration", "level calibrations"),
            count(file.passbandResponses.count, "roll-off measurement", "roll-off measurements"),
            count(file.notches.count, "notch", "notches"),
            file.antennas.isEmpty && file.chains.isEmpty ? nil : "the antenna and signal chain on each input",
        ]
        let text = parts.compactMap { $0 }.joined(separator: ", ")
        return text.isEmpty ? "Nothing measured yet" : text.prefix(1).uppercased() + text.dropFirst()
    }
}

extension ReceiverFilePart {
    var title: String {
        switch self {
        case .birdies: return "Birdies"
        case .clockPatterns: return "Clock patterns"
        case .frequencyReference: return "Frequency reference"
        case .levelCalibrations: return "Level calibration"
        case .rollOff: return "Roll-off at the edges"
        case .notches: return "My Notches"
        case .connections: return "Antenna and signal chain"
        }
    }

    /// What forgetting it means, for the question before it.
    var ifForgotten: String {
        switch self {
        case .birdies: return "Lines the receiver makes itself are no longer marked until you record them again."
        case .clockPatterns: return "Lines these patterns foretell are no longer labeled."
        case .frequencyReference: return "Frequencies are no longer corrected, and the accuracy is the model’s."
        case .levelCalibrations: return "Levels are no longer shown in dBm until you calibrate again."
        case .rollOff: return "The edges of the span are no longer leveled until you measure them again."
        case .notches: return "The notches you placed are removed."
        case .connections: return "No antenna or signal chain is assigned to its inputs. The antennas and chains themselves stay."
        }
    }
}

extension ReceiverFileSummary {
    /// "3, measured Dec 20, 2026 to Jan 2, 2027".
    static func detail(_ part: ReceiverFilePart, of file: ReceiverFile) -> String {
        func day(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .omitted) }
        var what: String
        switch part {
        case .frequencyReference:
            what = file.frequencyReference?.label ?? ""
            if let high = file.frequencyReference?.correction?.offsetPPM {
                what += String(format: ", reads %.3f ppm ", abs(high)) + (high < 0 ? "low" : "high")
            }
        case .connections:
            let count = file.count(part)
            what = "On \(count) input\(count == 1 ? "" : "s")"
        default:
            what = "\(file.count(part))"
        }
        if let measured = file.measured(part) {
            let first = day(measured.lowerBound), last = day(measured.upperBound)
            return what + ", measured " + (first == last ? last : "\(first) to \(last)")
        }
        return file.changed[part.rawValue].map { what + ", changed " + day($0) } ?? what
    }
}

extension StationController {
    // MARK: The Receivers tab of the Settings window

    func isInUse(_ file: ReceiverFile) -> Bool { receiver != nil && receivers.openID == file.id }

    /// "SDRplay RSPduo, in use now".
    func receiverFileNote(_ file: ReceiverFile) -> String {
        let model = receiverFileModel(file)
        if isInUse(file) { return model + ", in use now" }
        return file.lastOpened.map { model + ", last used " + $0.formatted(date: .abbreviated, time: .omitted) } ?? model
    }

    /// Changes one receiver's file, in use or not.
    /// - Returns: what went wrong, if it could not be saved.
    private func changeReceiverFile(_ id: ReceiverFile.ID, _ change: (inout ReceiverFile) -> Void) -> String? {
        errorMessage = nil
        receivers.update(id, change)
        if receivers.openID == id {
            receiverFileChanged()
        } else if let file = receivers.file(id), receivers.file(model: file.profileID)?.id == id {
            // Recordings of its model use its notches.
            notches.load(file)
        }
        return errorMessage
    }

    func renameReceiver(_ id: ReceiverFile.ID, name: String, notes: String) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return changeReceiverFile(id) {
            if receivers.canRename($0) { $0.name = name }
            $0.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func forget(_ part: ReceiverFilePart, of id: ReceiverFile.ID) -> String? {
        if let name = receivers.file(id)?.name { log("Forgot for \(name): \(part.title)") }
        return changeReceiverFile(id) { $0.forget(part) }
    }

    /// Reads a copy to load into a receiver's file. Antennas and chains that
    /// this Mac doesn't have are left out.
    func receiverCopy(from data: Data, for file: ReceiverFile) throws -> ReceiverFile {
        var copy = try ReceiverFile.copy(from: data)
        guard copy.profileID == file.profileID else { throw ReceiverCopyProblem.otherModel(receiverFileModel(copy), receiverFileModel(file)) }
        let antennaIDs = Set(((try? profileStore.antennas()) ?? []).map(\.id)), chainIDs = Set(((try? profileStore.chains()) ?? []).map(\.id))
        copy.antennas = copy.antennas.filter { antennaIDs.contains($0.value) }
        copy.chains = copy.chains.filter { chainIDs.contains($0.value) }
        guard ReceiverFilePart.allCases.contains(where: copy.has) else { throw ReceiverCopyProblem.empty }
        return copy
    }

    private func receiverFileModel(_ file: ReceiverFile) -> String { ReceiverProfile.builtIn(id: file.profileID)?.name ?? file.profileID }

    /// The parts to offer first: all of the receiver's own copy, and from
    /// another receiver only what fits the model.
    static func partsToLoad(_ copy: ReceiverFile, into file: ReceiverFile) -> Set<ReceiverFilePart> {
        Set(ReceiverFilePart.allCases.filter { copy.has($0) && (copy.id == file.id || $0.fitsTheModel) })
    }

    func load(_ parts: Set<ReceiverFilePart>, from copy: ReceiverFile, into id: ReceiverFile.ID) -> String? {
        if let name = receivers.file(id)?.name { log("Loaded a copy into \(name): \(ReceiverFilePart.allCases.filter(parts.contains).map(\.title).joined(separator: ", "))") }
        return changeReceiverFile(id) { $0.take(parts, from: copy) }
    }

    /// Another attached receiver has the same serial number.
    func isAmbiguous(_ device: ReceiverDeviceInfo) -> Bool {
        guard let serial = device.serialNumber, !serial.isEmpty else { return false }
        return catalog.flatMap(\.devices).filter { $0.driverName == device.driverName && $0.serialNumber == serial }.count > 1
    }

    /// The open receiver is another one now, or its file was replaced.
    func receiverFileChanged() {
        let file = receivers.open
        interference.load(file)
        notches.load(file)
        if let file, guidedRun == nil { calibrationUnitName = file.name }
        refreshAntennas()
        updateSound()
    }

    func answerReceiverQuestion(_ answer: ReceiverDesk.Answer) {
        let isOther = receivers.answer(answer)
        if let name = receivers.open?.name { log("Receiver: \(name)") }
        // Another receiver's file: its own last settings apply.
        if isOther, let device = openDevice { open(device, savingLastUse: false) }
    }

    /// A clock shared with another receiver, followed to that receiver's own
    /// reference (one step only).
    func resolvedReference(for profile: ReceiverProfile) -> FrequencyReference {
        let reference = profile.effectiveFrequencyReference
        guard reference.source == .shared, let other = reference.sharedWithReceiverID else { return reference }
        // Receiver files are named by their id, and by model before there were any.
        let file = receivers.files.first { $0.id.uuidString == other } ?? receivers.file(model: other).flatMap { $0.id == receivers.openID ? nil : $0 }
        guard let file else { return profileStore.resolvedReference(for: profile) }
        let theirs = file.frequencyReference ?? ReceiverProfile.builtIn(id: file.profileID)?.effectiveFrequencyReference
        guard let theirs, theirs.source != .shared else {
            return .internalOscillator(ppm: profile.referenceAccuracyPPM, label: "Internal oscillator (shared reference not found)")
        }
        return theirs
    }

    /// Receivers whose clock this one can share, by what is saved for them.
    var clockOwners: [(id: String, name: String)] {
        let files = receivers.files.filter { $0.id != receivers.openID }
        var list = files.map { (id: $0.id.uuidString, name: $0.name) }
        // A reference saved by model in an older version keeps its name here.
        if let model = receivers.open?.frequencyReference?.sharedWithReceiverID, !list.contains(where: { $0.id == model }) {
            list.append((id: model, name: model))
        }
        return list
    }
}

enum ReceiverCopyProblem: Error, Equatable, LocalizedError {
    case otherModel(String, String), empty

    var errorDescription: String? {
        switch self {
        case .otherModel(let copy, let mine): return "This copy is of another model: \(copy), not \(mine)."
        case .empty: return "There is nothing in this copy that can be used here."
        }
    }
}
#endif
