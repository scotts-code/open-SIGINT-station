// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation
import SIGINTProfiles
import SIGINTSources
import SIGINTStation

/// The user's receivers: one file for each (`ReceiverFile`), and which of
/// them is open.
///
/// A receiver it can't recognize gets a file of its own at once, marked
/// unconfirmed, so nothing measured is lost. The user is then asked which
/// receiver it is.
@MainActor
@Observable
public final class ReceiverDesk {
    /// The question "which receiver is this?", about the open receiver.
    public struct Question: Equatable {
        /// Its own file, or the unconfirmed one it was given.
        public var current: ReceiverFile
        /// The other receivers of its model.
        public var others: [ReceiverFile]
        /// The one to offer: a new receiver when nil.
        public var suggested: ReceiverFile.ID?
        public var suggestedName: String
    }

    public enum Answer: Equatable {
        /// A receiver without a file yet.
        case new(name: String, keepEarlierData: Bool)
        /// One that has a file, with its name, perhaps changed.
        case known(ReceiverFile.ID, name: String)
    }

    public private(set) var files: [ReceiverFile]
    /// The open receiver's, and the last one's after it was closed.
    public private(set) var openID: ReceiverFile.ID?
    public private(set) var question: Question?
    /// Shows the question.
    public var isAsking = false

    /// Called after another file came into use, or the same one with other content.
    @ObservationIgnored var onSwitch: () -> Void = {}
    @ObservationIgnored var onProblem: (String) -> Void = { _ in }
    /// Files that could not be read, for the log.
    @ObservationIgnored let unreadable: [String]

    @ObservationIgnored private let store: ReceiverFileStore
    @ObservationIgnored private let coder: ReceiverCode
    @ObservationIgnored private let earlier: (String) -> EarlierReceiverData
    @ObservationIgnored private var fileNames: [ReceiverFile.ID: String] = [:]
    @ObservationIgnored private var openDevice: ReceiverDeviceInfo?
    /// True when the open receiver's serial number can't tell it from another.
    @ObservationIgnored private var isAmbiguous = false
    /// What the user answered in this run, for receivers that can't be told
    /// apart by themselves.
    @ObservationIgnored private var answered: [String: ReceiverFile.ID] = [:]
    /// Receivers whose question was put off in this run.
    @ObservationIgnored private var putOff: Set<String> = []

    /// - Parameter earlier: what older versions saved for a model.
    init(directory: URL, earlier: @escaping (String) -> EarlierReceiverData) {
        store = ReceiverFileStore(directory: directory)
        coder = ReceiverCode(directory: directory)
        self.earlier = earlier
        let found = store.load()
        files = found.files.values.sorted { $0.name < $1.name }
        unreadable = found.unreadable
        fileNames = Dictionary(found.files.map { ($0.value.id, $0.key) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Looking up

    public func file(_ id: ReceiverFile.ID?) -> ReceiverFile? { files.first { $0.id == id } }

    public var open: ReceiverFile? { file(openID) }

    /// The file to use for a model when no receiver is open, as for a
    /// recording: the one in use, or the one used last. The simulated
    /// receiver's counts only while it is the one in use.
    public func file(model profileID: String) -> ReceiverFile? {
        if let open, open.profileID == profileID { return open }
        return files.filter { $0.profileID == profileID && $0.driverName != Self.simulated }
            .max { ($0.lastOpened ?? .distantPast) < ($1.lastOpened ?? .distantPast) }
    }

    /// Its name in menus: with the user's own name for it, once there is one.
    public func label(_ device: ReceiverDeviceInfo) -> String {
        guard device.driverName != Self.simulated, let file = known(device, isAmbiguous: false), file.isConfirmed else { return device.name }
        return "\(device.name) (\(file.name))"
    }

    private static let simulated = SimulatedReceiverDriver().name
    private static func key(_ device: ReceiverDeviceInfo) -> String { device.driverName + "/" + device.id }
    private func code(_ device: ReceiverDeviceInfo) -> String? { coder.code(driverName: device.driverName, serialNumber: device.serialNumber) }
    private func sameModel(_ device: ReceiverDeviceInfo) -> [ReceiverFile] {
        files.filter { $0.driverName == device.driverName && $0.profileID == device.profileID }
    }

    /// The file of a receiver, when it is certain which one it is.
    private func known(_ device: ReceiverDeviceInfo, isAmbiguous: Bool) -> ReceiverFile? {
        let candidates = sameModel(device)
        if device.driverName == Self.simulated { return candidates.first }
        if let id = answered[Self.key(device)], let file = candidates.first(where: { $0.id == id }) { return file }
        guard !isAmbiguous, let code = code(device) else { return nil }
        let matching = candidates.filter { $0.isConfirmed && $0.code == code }
        return matching.count == 1 ? matching[0] : nil
    }

    // MARK: Opening

    /// The file a receiver would use, without keeping anything yet.
    /// - Parameters:
    ///   - isAmbiguous: another attached receiver has the same serial number.
    ///   - lastUse: how a receiver of this model was last used, as saved
    ///     before there were files.
    func identify(_ device: ReceiverDeviceInfo, isAmbiguous: Bool, lastUse: ReceiverFile.LastUse?) -> ReceiverFile {
        if let file = known(device, isAmbiguous: isAmbiguous) { return file }
        let candidates = sameModel(device)
        if let file = candidates.first(where: { !$0.isConfirmed && $0.code == code(device) }) { return file }
        var file = ReceiverFile(name: freeName(device), driverName: device.driverName, profileID: device.profileID)
        file.code = code(device)
        guard device.driverName != Self.simulated else {
            file.isConfirmed = true
            file.lastUse = lastUse
            return file
        }
        if !candidates.contains(where: \.tookEarlierData) {
            let earlier = earlier(device.profileID)
            if !earlier.isEmpty { file.take(earlier) }
        }
        if candidates.isEmpty { file.lastUse = lastUse }
        return file
    }

    /// Notes that a receiver was opened with the file `identify` gave, and
    /// asks which receiver it is if that is not certain.
    func opened(_ device: ReceiverDeviceInfo, file: ReceiverFile, isAmbiguous: Bool, mayAsk: Bool) {
        // Closing the receiver before may have changed it meanwhile.
        var file = self.file(file.id) ?? file
        file.lastOpened = Date()
        openDevice = device
        self.isAmbiguous = isAmbiguous
        openID = file.id
        put(file)
        question = nil
        isAsking = false
        if !file.isConfirmed {
            ask()
            isAsking = mayAsk && !putOff.contains(Self.key(device))
        }
        onSwitch()
    }

    private func freeName(_ device: ReceiverDeviceInfo) -> String {
        let model = device.name.replacingOccurrences(of: "SDRplay ", with: "")
        let taken = Set(files.map(\.name))
        var name = model, number = 2
        while taken.contains(name) {
            name = "\(model) \(number)"
            number += 1
        }
        return name
    }

    // MARK: The question

    /// False for the simulated receiver, which has no name to give.
    public var canAsk: Bool { open.map { $0.driverName != Self.simulated } ?? false }

    /// Asks which receiver the open one is (also to correct an answer, or to
    /// rename it). Does nothing for the simulated receiver.
    public func askAgain() {
        ask()
        isAsking = question != nil
    }

    private func ask() {
        guard let device = openDevice, device.driverName != Self.simulated, let current = open else { return }
        let others = sameModel(device).filter { $0.id != current.id && $0.isConfirmed }
            .sorted { ($0.lastOpened ?? .distantPast) > ($1.lastOpened ?? .distantPast) }
        // A new serial number means a new receiver, most likely. Without
        // one it is more likely the receiver used last.
        let suggested = current.isConfirmed ? current.id : (code(device) == nil || isAmbiguous ? others.first?.id : nil)
        question = Question(current: current, others: others, suggested: suggested,
                            suggestedName: current.isConfirmed ? freeName(device) : current.name)
    }

    /// "Ask Later": not again in this run. What is measured is kept.
    public func putOffQuestion() {
        if let device = openDevice { putOff.insert(Self.key(device)) }
        isAsking = false
    }

    /// - Returns: true when another receiver's file is in use now, so the
    ///   receiver should be opened again with that one's settings.
    @discardableResult
    func answer(_ answer: Answer) -> Bool {
        guard let device = openDevice, var current = open else { return false }
        isAsking = false
        question = nil
        let chosen: ReceiverFile, changes: Bool
        switch answer {
        case .new(let name, let keepEarlierData):
            if current.isConfirmed {
                current = ReceiverFile(name: name, driverName: device.driverName, profileID: device.profileID)
                changes = true
            } else {
                if !keepEarlierData, current.tookEarlierData { current.forgetEarlierData() }
                changes = false
            }
            current.name = name
            chosen = current
        case .known(let id, let name):
            guard var file = file(id) else { return false }
            file.name = name
            changes = id != current.id
            // What the unconfirmed file took over is free again for a later one.
            if changes, !current.isConfirmed { remove(current.id) }
            chosen = file
        }
        var file = chosen
        file.isConfirmed = true
        file.code = code(device)
        if changes { file.lastOpened = Date() }
        // One serial number, one file, unless receivers really share it.
        if !isAmbiguous, let code = file.code {
            for var other in files where other.id != file.id && other.code == code {
                other.code = nil
                put(other)
            }
        }
        answered[Self.key(device)] = file.id
        openID = file.id
        put(file)
        onSwitch()
        return changes
    }

    // MARK: Changing and saving

    /// Changes the open receiver's file.
    func updateOpen(_ change: (inout ReceiverFile) -> Void) {
        if let openID { update(openID, change) }
    }

    func update(_ id: ReceiverFile.ID, _ change: (inout ReceiverFile) -> Void) {
        guard let old = file(id) else { return }
        var new = old
        change(&new)
        guard new != old else { return }
        new.dateChanges(since: old, at: Date())
        put(new)
    }

    /// The simulated receiver has no name of its own, and one not yet named
    /// gets its name with the question.
    func canRename(_ file: ReceiverFile) -> Bool { file.driverName != Self.simulated && file.isConfirmed }

    /// Another receiver has this name.
    func isTaken(_ name: String, except id: ReceiverFile.ID) -> Bool {
        files.contains { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Takes a deleted signal chain off every receiver's inputs.
    func removeChain(_ chainID: String) {
        for file in files { update(file.id) { $0.chains = $0.chains.filter { $0.value != chainID } } }
    }

    private func put(_ file: ReceiverFile) {
        if let i = files.firstIndex(where: { $0.id == file.id }) { files[i] = file } else { files.append(file) }
        do {
            fileNames[file.id] = try store.save(file, previous: fileNames[file.id])
        } catch {
            onProblem("The file for \(file.name) could not be saved: \(error.localizedDescription)")
        }
    }

    private func remove(_ id: ReceiverFile.ID) {
        files.removeAll { $0.id == id }
        if let name = fileNames.removeValue(forKey: id) { try? store.delete(name) }
    }
}
#endif
