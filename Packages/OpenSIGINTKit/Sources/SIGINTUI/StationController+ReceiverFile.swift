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

extension StationController {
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
#endif
