// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation
import SIGINTAudio
import SIGINTCore
import SIGINTIdentify
import SIGINTProfiles
import SIGINTSources

/// What the Band Plan window shows. Browsing never moves a receiver; only
/// Tune Here and Listen Here do.
@MainActor
@Observable
final class BandPlanWindowModel {
    @ObservationIgnored let controller: StationController
    var view = BandPlanView()
    var search = BandPlanSearch()
    private(set) var selectedID: String?
    /// Where Tune Here and Listen Here go.
    private(set) var hertz = 14.175e6
    var draft: BandPlanDraft?
    /// Why the draft was not saved.
    private(set) var draftProblem: String?
    var status = "The band plan is a guide to what to expect, not a record of what was received."
    /// What the pointer is on.
    var hover: String?
    /// The entry last under the pointer in the picture, for its context menu.
    var pointed: BandBarEntry?
    /// The attached receivers and what they tune, from `refreshReceivers()`.
    private(set) var attached: [BandPlanReceiver] = []

    /// Searches that were used, the newest first.
    private(set) var recentSearches: [String]
    @ObservationIgnored private let defaults: UserDefaults
    /// The scheme is a display setting, shared with the bars.
    var colors: BandPlanColors { controller.displayChoices.bandPlanColors }

    /// Leaves out what no attached receiver can tune. Has no effect while
    /// none is attached.
    var onlyInRange: Bool { didSet { defaults.set(onlyInRange, forKey: Self.inRangeKey) } }
    /// Lists only results in the stretch shown in the window.
    var onlyInView: Bool { didSet { defaults.set(onlyInView, forKey: Self.inViewKey) } }
    private static let inViewKey = "bandPlan.onlyInView"
    private static let inRangeKey = "bandPlan.onlyInRange"
    private static let recentsKey = "bandPlan.recentSearches"
    static let recentsLimit = 10

    init(controller: StationController, defaults: UserDefaults = .standard) {
        self.controller = controller
        self.defaults = defaults
        onlyInRange = defaults.bool(forKey: Self.inRangeKey)
        onlyInView = defaults.bool(forKey: Self.inViewKey)
        recentSearches = defaults.stringArray(forKey: Self.recentsKey) ?? []
    }

    var store: BandPlanStore { controller.bandPlan }
    var plan: BandBarPlan { store.bars }

    // MARK: Search

    var result: BandPlanSearch.Result {
        let receivers = receivers
        return search.result(in: plan, words: store.table.tags ?? [:], view: view.range,
                             inRangeOf: onlyInRange && !receivers.isEmpty ? receivers : nil, onlyInView: onlyInView)
    }

    /// Keeps the search in the recent ones. Called when it was used (Return,
    /// or a result was opened), not for every letter typed.
    func rememberSearch() {
        let text = search.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let others = recentSearches.filter { $0.caseInsensitiveCompare(text) != .orderedSame }
        recentSearches = Array(([text] + others).prefix(Self.recentsLimit))
        defaults.set(recentSearches, forKey: Self.recentsKey)
    }

    /// Searches for `text` again, in everything.
    func searchAgain(_ text: String) {
        search.text = text
        search.tag = .all
        rememberSearch()
    }

    func clearRecentSearches() {
        recentSearches = []
        defaults.removeObject(forKey: Self.recentsKey)
    }

    /// Shows everything with `tag`.
    func pick(tag: String) {
        search.text = ""
        search.tag = .tag(tag)
    }

    // MARK: Selection

    var selected: BandBarEntry? {
        guard let selectedID else { return nil }
        return plan.all.first { $0.id == selectedID }
    }

    /// Selects `entry`; `place` is where it was clicked.
    func select(_ entry: BandBarEntry, at place: Double? = nil) {
        guard draft == nil else { return }
        selectedID = entry.id
        hertz = Self.hertz(for: entry, at: place)
    }

    /// Where Tune Here goes for `entry`: a channel's own frequency, else the
    /// place clicked, else the middle.
    static func hertz(for entry: BandBarEntry, at place: Double? = nil) -> Double {
        if let channel = entry.channelHertz { return channel }
        let wanted = place ?? (entry.lowerHz + entry.upperHz) / 2
        return min(max(BandPlanDraft.rounded(wanted), entry.lowerHz), entry.upperHz)
    }

    func deselect() {
        guard draft == nil else { return }
        selectedID = nil
    }

    /// Brings `entry` into view.
    func show(_ entry: BandBarEntry) { view.show(BandPlanView.range(around: entry)) }

    /// A click on a list row. While the list follows the view, the view stays
    /// put, or each click would shorten the list.
    func open(_ entry: BandBarEntry) {
        guard draft == nil else { return }
        rememberSearch()
        select(entry, at: result.hertz)
        if !onlyInView { show(entry) }
    }

    // MARK: Editing

    /// Private bands' limits come from the privacy policy, and nothing here
    /// may change them.
    func canEdit(_ entry: BandBarEntry) -> Bool { entry.bandKind != "private" && !entry.id.hasSuffix("/modes") }

    func startAdding(_ kind: BandPlanEdit.Kind) {
        draft = BandPlanDraft(new: kind, view: view)
        draftProblem = nil
    }

    func startEditing(_ entry: BandBarEntry) {
        guard canEdit(entry) else { return }
        draft = BandPlanDraft(editing: entry)
        draftProblem = nil
    }

    func cancelDraft() {
        draft = nil
        draftProblem = nil
    }

    func saveDraft() {
        guard let draft else { return }
        let edit = draft.edit(knownTags: store.tagNames)
        if let problem = edit.problem {
            draftProblem = problem
            return
        }
        store.save(edit)
        cancelDraft()
        selectedID = edit.id
        if let entry = selected { select(entry) }
        status = store.problem ?? "Saved. The bars above the waterfall show it too."
    }

    /// The entry whose deletion, or return to the built-in one, waits for a
    /// yes.
    var toRemove: BandBarEntry?

    /// Asks first: what the user typed can't be brought back.
    func askToRemove(_ entry: BandBarEntry) {
        guard entry.isOwn, draft == nil else { return }
        toRemove = entry
    }

    static func removeTitle(_ entry: BandBarEntry) -> String { entry.isAdded ? "Delete" : "Revert to Built-In" }

    static func removeQuestion(_ entry: BandBarEntry) -> String {
        let name = "\u{201C}\(BandPlanSearch.title(of: entry))\u{201D}"
        return entry.isAdded ? "Delete \(name)?" : "Revert \(name) to the built-in entry?"
    }

    static func removeWarning(_ entry: BandBarEntry) -> String {
        entry.isAdded ? "This entry of yours, \(rangeText(entry)), is deleted for good." : "Your changes to it are lost."
    }

    /// Deletes an added entry, or brings the built-in one back.
    func revert(_ entry: BandBarEntry) {
        guard entry.isOwn else { return }
        store.remove(id: entry.id)
        if selectedID == entry.id {
            if let builtIn = selected { select(builtIn) } else { selectedID = nil }
        }
        status = store.problem ?? (entry.isAdded ? "Entry deleted." : "The built-in entry is back.")
    }

    /// What the built-in entry said, for a changed one.
    func builtInText(for entry: BandBarEntry) -> String? {
        guard entry.isOwn, !Self.isAdded(entry) else { return nil }
        let all = BandBarPlan.us.all
        guard let old = all.first(where: { $0.id == entry.id }) else {
            return "Changed by you. The built-in plan no longer has this entry."
        }
        return "Changed by you. Built in: \(old.name), \(Self.rangeText(old))"
    }

    static func isAdded(_ entry: BandBarEntry) -> Bool { entry.isAdded }

    static func rangeText(_ entry: BandBarEntry) -> String {
        if let hertz = entry.channelHertz { return BandPlanView.label(hertz) }
        return BandPlanView.label(entry.lowerHz) + " to " + BandPlanView.label(entry.upperHz)
    }

    // MARK: Receivers

    /// Reads which receivers are attached and what they can tune. A
    /// simulated one only counts while it is open.
    func refreshReceivers() {
        attached = controller.catalog.flatMap(\.devices).filter { !$0.id.hasPrefix("simulated") }.compactMap { device in
            guard device != controller.openDevice,
                  let profile = (try? controller.profileStore.receiver(id: device.profileID)) ?? ReceiverProfile.builtIn(id: device.profileID)
            else { return nil }
            return BandPlanReceiver(id: device.driverName + "/" + device.id, name: device.name, ranges: Self.ranges(profile))
        }
    }

    /// The open receiver first, with what it receives now, then the others.
    var receivers: [BandPlanReceiver] {
        guard let receiver = controller.receiver else { return attached }
        let spans = controller.channelSettings.map { settings in
            settings.centerFrequencyHz - settings.sampleRate / 2 ... settings.centerFrequencyHz + settings.sampleRate / 2
        }
        return [BandPlanReceiver(id: "open", name: receiver.profile.name, ranges: Self.ranges(receiver.profile), receiving: spans)] + attached
    }

    /// Which attached receivers can't tune `entry`, or nil.
    func outOfRangeText(_ entry: BandBarEntry) -> String? {
        BandPlanReceiver.outOfRangeText(entry.lowerHz ... entry.upperHz, receivers)
    }

    private static func ranges(_ profile: ReceiverProfile) -> [ClosedRange<Double>] {
        profile.frequencyRanges.filter { $0.lowerHz < $0.upperHz }.map { $0.lowerHz ... $0.upperHz }
    }

    // MARK: Going there

    /// Why Tune Here would not work, or nil.
    var tuneRefusal: String? { tuneRefusal(at: hertz) }

    func tuneRefusal(at hertz: Double) -> String? {
        guard let receiver = controller.receiver else { return "Open a receiver to tune from here." }
        guard controller.receiverCanReach(hertz) else {
            let row = BandPlanReceiver(id: "", name: receiver.profile.name, ranges: Self.ranges(receiver.profile))
            return "\(row.name) tunes \(row.rangeText), so it can't reach this."
        }
        return nil
    }

    var listenRefusal: String? { controller.listenRefusal(at: hertz) }

    /// What the buttons will do, or why they can't.
    var goText: String {
        if let refusal = listenRefusal, controller.receiver == nil || tuneRefusal == nil { return tuneRefusal ?? refusal }
        if let refusal = tuneRefusal { return refusal }
        guard let usual = controller.usualListening(at: hertz) else {
            return "Listen Here keeps the mode you have now. The band plan has no usual mode here."
        }
        return "Listen Here uses \(usual.mode.name), as usual for \(usual.entry)."
    }

    func tuneHere() {
        guard tuneRefusal == nil else { return }
        controller.tune(to: controller.receiverCenter(toListenAt: hertz))
        status = "Receiver moved to \(BandPlanView.label(hertz))."
    }

    func listenHere() {
        guard listenRefusal == nil else { return }
        controller.listenAsExpected(at: hertz)
        status = "Listening at \(BandPlanView.label(hertz)) in \(controller.audio.demod.mode.name)."
    }

    /// The context menu's Tune Here and Listen Here: they select the entry too.
    func tune(to entry: BandBarEntry) {
        guard draft == nil else { return }
        select(entry)
        tuneHere()
    }

    func listen(to entry: BandBarEntry) {
        guard draft == nil else { return }
        select(entry)
        listenHere()
    }

    /// Shows what the open receiver receives, with some room around it.
    func showReceiver() {
        guard let span = receivers.first?.receiving.first else { return }
        let room = (span.upperBound - span.lowerBound) * 0.3
        view.show(max(span.lowerBound - room, BandPlanView.limits.lowerBound) ... span.upperBound + room)
    }
}
#endif
