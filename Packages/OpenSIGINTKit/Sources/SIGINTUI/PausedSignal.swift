// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTStation

/// Raw signal kept for a paused waterfall. The IQ buffer moves on while the
/// view stands still, so without it a box drawn a while after pausing would
/// have only the picture.
struct PausedSignal: Sendable {
    var channel: Int
    /// The run of sample indices it belongs to (`StationController.streamSession`).
    var session: Int
    var ring: SampleRing
    var reception: SignalReception

    func contains(_ range: Range<Int>) -> Bool {
        let held = ring.indexRange
        return held.lowerBound <= range.lowerBound && held.upperBound >= range.upperBound
    }
}

/// Why only part of a paused view's raw signal was kept.
enum PausedShortfall: Sendable, Equatable {
    /// The limit in the settings.
    case limit
    /// The drive is nearly full.
    case drive
    /// It may not go to disk, and there is no more memory for it.
    case memory
}

/// How much of the signal to keep, and where.
struct PausedSignalPlan: Equatable {
    var range: Range<Int>
    var onDisk: Bool
    var shortfall: PausedShortfall?

    /// - Parameters:
    ///   - whole: the samples the IQ buffer has.
    ///   - visible: those of the lines on screen, which come first.
    ///   - limit: bytes left under the limit in the settings.
    ///   - disk: bytes the drive can spare, nil when the signal may not be
    ///     written to disk.
    ///   - memory: bytes of memory left for this.
    init(whole: Range<Int>, visible: Range<Int>, bytesPerSample: Int, limit: Int, disk: Int?, memory: Int) {
        let wanted = whole.count * bytesPerSample
        let allowed = min(wanted, max(limit, 0))
        onDisk = disk.map { $0 >= allowed || $0 >= memory } ?? false
        let bytes = min(allowed, max(onDisk ? disk ?? 0 : memory, 0))
        range = Self.part(of: whole, around: visible, count: bytes / bytesPerSample)
        if bytes < allowed {
            shortfall = disk == nil ? .memory : .drive
        } else if allowed < wanted {
            shortfall = .limit
        }
    }

    /// `count` samples of `whole`: the visible ones, then older ones, which
    /// leave the buffer first, then newer ones.
    static func part(of whole: Range<Int>, around visible: Range<Int>, count: Int) -> Range<Int> {
        guard count < whole.count else { return whole }
        let seen = visible.clamped(to: whole)
        guard count > seen.count else { return seen.upperBound - max(count, 0) ..< seen.upperBound }
        let spare = count - seen.count
        let older = min(spare, seen.lowerBound - whole.lowerBound)
        return seen.lowerBound - older ..< min(whole.upperBound, seen.upperBound + spare - older)
    }
}

extension StationController {
    /// Most the raw signal of a paused view may take, bytes. There is always
    /// a limit; 0 keeps none.
    var pausedSignalLimit: Int { Int(historySettings.pausedLimitGB * 1e9) }

    /// Most of it that may stay in memory, when it can't go to disk.
    private var pausedMemoryLimit: Int { capture.maximumBytesPerTuner / 4 }

    /// Space the paused view's raw signal takes.
    var pausedSignalBytes: Int { pausedSignals.reduce(0) { $0 + $1.ring.bytes } }

    /// "Paused view: 480 MB of raw signal kept", for the sidebar.
    var pausedSignalText: String? {
        guard !isFollowingLive, !pausedSignals.isEmpty else { return nil }
        return "Paused view: \(Self.megabytes(pausedSignalBytes)) of raw signal kept"
    }

    /// Why some of the paused view has no raw signal, or nil.
    var pausedShortfallText: String? {
        switch pausedShortfall {
        case nil: return nil
        case .limit: return "The \(HistorySettings.pausedLimitText(historySettings.pausedLimitGB)) limit for a paused view was reached."
        case .drive: return "This Mac's drive is nearly full, so not all of the paused view's raw signal was kept."
        case .memory: return "This signal can't be written to disk, and there was no memory to keep all of it while paused."
        }
    }

    /// Keeps the raw signal of a paused view, and lets it go when the view is
    /// live again. Called with the status refresh (five times a second).
    func updatePausedSignal(now: Date = Date()) {
        guard let anchor = historyAnchor, pausedSignalLimit > 0 else { return releasePausedSignal() }
        if pausedAnchor?.line != anchor {
            pausedAnchor = (anchor, now, false)
            return
        }
        // Not for a view that is only passing by.
        guard let since = pausedAnchor, !since.settled, now.timeIntervalSince(since.date) >= Self.pausedSettleSeconds,
              pausedTask == nil, pausedShortfall == nil else { return }
        pausedAnchor?.settled = true
        keepPausedSignal(anchor: anchor)
    }

    nonisolated static let pausedSettleSeconds = 0.5

    /// Frees the paused view's raw signal. Boxes drawn on it have their own copy.
    func releasePausedSignal() {
        pausedAnchor = nil
        pausedTask?.cancel()
        pausedTask = nil
        if !pausedSignals.isEmpty { pausedSignals = [] }
        if pausedShortfall != nil { pausedShortfall = nil }
    }

    private func keepPausedSignal(anchor: Int) {
        guard let visible = visibleSamples(top: anchor), let ring = capture.ring(channel: visible.channel) else { return }
        let held = ring.indexRange
        let seen = visible.range.clamped(to: held)
        // Nothing on screen is left in the buffer, or all of it is kept.
        guard !seen.isEmpty, !pausedSignals.contains(where: {
            $0.session == streamSession && $0.channel == visible.channel && $0.contains(seen)
        }) else { return }
        // On pausing, all the buffer has, so scrolling about works as well;
        // after moving on, from the lines on screen to the newest.
        let whole = pausedSignals.isEmpty ? held : seen.lowerBound ..< held.upperBound
        let directory = mayWriteToDisk(ring, whole) ? heldSignalDirectory : nil
        let plan = PausedSignalPlan(whole: whole, visible: seen, bytesPerSample: ring.storage.bytesPerSample,
                                    limit: pausedSignalLimit - pausedSignalBytes,
                                    disk: directory.map { spareRoom ?? Self.spareRoom(in: $0) },
                                    memory: pausedMemoryLimit - pausedSignals.filter { !$0.ring.isInFile }.reduce(0) { $0 + $1.ring.bytes })
        pausedShortfall = plan.shortfall
        guard !plan.range.isEmpty else { return }
        let session = streamSession
        let reception = currentReception(sampleRate: visible.sampleRate)
        pausedTask = Task { [weak self] in
            let copy = await Task.detached(priority: .userInitiated) {
                try? ring.copy(of: plan.range, inFileAt: plan.onDisk ? directory : nil)
            }.value
            // Live again meanwhile: the copy goes.
            guard let self, !Task.isCancelled else { return }
            self.pausedTask = nil
            guard let copy else {
                if plan.onDisk { self.pausedShortfall = .drive }
                return
            }
            let added = PausedSignal(channel: visible.channel, session: session, ring: copy, reception: reception)
            self.pausedSignals.removeAll { $0.session == session && $0.channel == added.channel && added.contains($0.ring.indexRange) }
            self.pausedSignals.append(added)
        }
    }

    /// The samples of the lines on screen that belong to the stream coming in now.
    private func visibleSamples(top: Int) -> (channel: Int, range: Range<Int>, sampleRate: Double)? {
        let lines = displayHistory.lines(from: top, count: linesOnScreen).filter { $0.session == streamSession && $0.samplesPerLine > 0 }
        guard let newest = lines.first else { return nil }
        let same = lines.prefix { $0.channel == newest.channel }
        guard let oldest = same.last else { return nil }
        let start = max(oldest.sampleIndex - oldest.samplesPerLine, 0)
        return (newest.channel, start ..< max(newest.sampleIndex, start), newest.sampleRate)
    }

    /// The samples kept for the paused view, for lines of one stream.
    func pausedRanges(session: Int, channel: Int) -> [Range<Int>] {
        pausedSignals.filter { $0.session == session && $0.channel == channel }.map(\.ring.indexRange)
    }
}
#endif
