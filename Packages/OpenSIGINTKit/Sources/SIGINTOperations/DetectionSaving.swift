// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDisplay
import SIGINTSources
import SIGINTStation

/// The signal around an event, waiting for the seconds after it to arrive.
struct PendingEventSave: Sendable {
    var channel: Int
    var samples: Range<Int>
    var sampleRate: Double
    var kind: SpectrumEventKind
}

/// A carrier save waiting for its last second of signal to arrive.
struct PendingCarrierSave: Sendable {
    var carrierID: Int
    var channel: Int
    var samples: Range<Int>
    var sampleRate: Double
    var frequency: ClosedRange<Double>
    var time: ClosedRange<Double>
    var label: String
    var iq: Bool
    var image: Bool
}

extension DetectionRunner {
    /// Writes the saves whose signal has all arrived. Called a few times a second.
    package func runSaves() {
        runEventSaves()
        runCarrierSaves()
    }

    // MARK: Events

    func scheduleSave(of event: SpectrumEvent) {
        guard event.sampleRate > 0 else { return }
        let before = Int(settings.saveSecondsBefore * event.sampleRate)
        let after = Int(settings.saveSecondsAfter * event.sampleRate)
        let wanted = (event.firstSample - before) ..< (event.lastSample + after)
        // Join a save that overlaps (a long or repeated event).
        if let i = pendingEventSaves.firstIndex(where: { $0.channel == event.channel && $0.samples.overlaps(wanted) }) {
            pendingEventSaves[i].samples = min(pendingEventSaves[i].samples.lowerBound, wanted.lowerBound)
                ..< max(pendingEventSaves[i].samples.upperBound, wanted.upperBound)
            return
        }
        guard event.isOpen else { return }
        pendingEventSaves.append(PendingEventSave(channel: event.channel, samples: wanted, sampleRate: event.sampleRate, kind: event.kind))
    }

    private func runEventSaves() {
        guard !pendingEventSaves.isEmpty, let station else { return }
        let now = nowSeconds
        eventSaveTimes.removeAll { now - $0 > 3_600 }
        let signal = station.bufferedSignal
        var waiting: [PendingEventSave] = []
        for pending in pendingEventSaves {
            guard let range = signal.sampleRange(channel: pending.channel) else { continue }
            guard range.upperBound >= pending.samples.upperBound else {
                waiting.append(pending)
                continue
            }
            guard eventSaveTimes.count < DetectionSettings.maximumSavesPerHour else { continue }
            eventSaveTimes.append(now)
            write(pending, from: signal, on: station)
        }
        pendingEventSaves = waiting
    }

    private func write(_ pending: PendingEventSave, from signal: any BufferedSignal, on station: any DetectionStation) {
        let url: URL
        do {
            url = try station.newEventURL(prefix: "event-\(pending.kind == .impulse ? "impulse" : "carrier")")
        } catch {
            station.showDetectionProblem("Auto-save failed: \(error.localizedDescription)")
            return
        }
        let context = station.recordingContext(sampleRate: pending.sampleRate)
        let clock = SaveClock(signal: signal, station: station, now: nowSeconds)
        // The copy out of the buffer and the disk write happen off the
        // main thread; only the outcome comes back.
        Task { [weak self] in
            let outcome = await Task.detached(priority: .utility) { () -> Result<Bool, Error> in
                guard let slice = signal.slice(channel: pending.channel, range: pending.samples) else { return .success(false) }
                do {
                    var context = context
                    context.settings.sampleRate = slice.sampleRate
                    if let center = slice.centerFrequency { context.settings.centerFrequencyHz = center }
                    let start = clock.time(ofSample: slice.startIndex, channel: pending.channel, sampleRate: slice.sampleRate)
                    let recorder = try IQRecorder(baseURL: url, context: context, channel: pending.channel,
                                                  startDate: Date(timeIntervalSinceReferenceDate: start),
                                                  description: "Auto-saved around a \(pending.kind.name.lowercased())")
                    try recorder.append(IQBlock(samples: slice.samples, sampleRate: slice.sampleRate,
                                                centerFrequency: slice.centerFrequency, startIndex: slice.startIndex,
                                                channel: pending.channel))
                    try recorder.finish()
                    return .success(true)
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self else { return }
            switch outcome {
            case .success(true):
                self.lastEventSave = url
                self.eventSaveCount += 1
            case .success(false):
                break
            case .failure(let block as PrivacyBlock):
                // Not an error to interrupt anyone with: note it and carry on.
                self.station?.log("Event not auto-saved. \(block.localizedDescription)")
            case .failure(let error):
                self.station?.showDetectionProblem("Auto-save failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Carriers

    /// Saves a carrier's raw signal (narrowed to it) and a waterfall
    /// picture, once a second more of it has arrived.
    package func requestSave(of carrier: TrackedCarrier, iq: Bool, image: Bool, label: String) {
        guard carrierInfo[carrier.id]?.saveRequested != true, let station, let newest = station.newestDetectionLine,
              newest.sampleRate > 0, let range = station.bufferedSignal.sampleRange(channel: station.displayedChannel) else { return }
        carrierInfo[carrier.id]?.saveRequested = true
        let rate = newest.sampleRate
        // From a second before it came on (as far as the buffer reaches) to a second after now.
        let start = max(range.lowerBound, range.upperBound - Int((newest.time - carrier.firstSeen + 1) * rate))
        let end = range.upperBound + Int(rate)
        pendingCarrierSaves.append(PendingCarrierSave(carrierID: carrier.id, channel: station.displayedChannel,
                                                      samples: start ..< end, sampleRate: rate, frequency: carrier.frequency,
                                                      time: (carrier.firstSeen - 1) ... (newest.time + 1), label: label,
                                                      iq: iq, image: image))
    }

    private func runCarrierSaves() {
        guard !pendingCarrierSaves.isEmpty, let station else { return }
        let now = nowSeconds
        carrierSaveTimes.removeAll { now - $0 > 3_600 }
        let signal = station.bufferedSignal
        var waiting: [PendingCarrierSave] = []
        for pending in pendingCarrierSaves {
            guard let range = signal.sampleRange(channel: pending.channel) else { continue }
            guard range.upperBound >= pending.samples.upperBound else {
                waiting.append(pending)
                continue
            }
            guard carrierSaveTimes.count < DetectionSettings.maximumSavesPerHour else { continue }
            carrierSaveTimes.append(now)
            write(pending, from: signal, on: station)
        }
        pendingCarrierSaves = waiting
        enforceStorageLimit(in: station.carrierDataDirectory)
    }

    /// Writes the files, then notes them on the carrier. The waterfall
    /// picture comes from the station here; the raw signal is cut out of the
    /// buffer, filtered and written off the main thread.
    func write(_ pending: PendingCarrierSave, from signal: any BufferedSignal, on station: any DetectionStation) {
        station.checkSaveFolder()
        let directory = station.carrierDataDirectory
        let center = (pending.frequency.lowerBound + pending.frequency.upperBound) / 2
        let width = pending.frequency.upperBound - pending.frequency.lowerBound
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let stamp = formatter.string(from: Date(timeIntervalSinceReferenceDate: pending.time.lowerBound + 1))
        let base = directory.appendingPathComponent(String(format: "carrier_%@_%.3fkHz", stamp, center / 1e3))
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if pending.image {
                let margin = max(3 * width, 5_000)
                try station.waterfallPicture(frequency: (center - margin) ... (center + margin), time: pending.time)?
                    .write(to: base.appendingPathExtension("png"))
            }
        } catch {
            finished(pending, base: base, error: error)
            return
        }
        guard pending.iq else {
            finished(pending, base: base, error: nil)
            return
        }
        let context = station.recordingContext(sampleRate: pending.sampleRate)
        let clock = SaveClock(signal: signal, station: station, now: nowSeconds)
        Task { [weak self] in
            let error = await Task.detached(priority: .utility) { () -> Error? in
                // Cut with the station's channelizer (half-band stages, then
                // one short filter): several times less work than one long
                // filter.
                let tap = ChannelTap(tuner: pending.channel, centerFrequency: center, bandwidth: max(width * 2, 2_000))
                guard let slice = signal.slice(channel: pending.channel, range: pending.samples), let sliceCenter = slice.centerFrequency,
                      let narrow = tap.process(IQBlock(samples: slice.samples, sampleRate: slice.sampleRate, centerFrequency: sliceCenter,
                                                       startIndex: slice.startIndex, channel: pending.channel)),
                      !narrow.samples.isEmpty else { return nil }
                do {
                    var context = context
                    context.settings.sampleRate = narrow.sampleRate
                    context.settings.centerFrequencyHz = center
                    // The first narrow sample stands for this capture sample
                    // (the filters' delay before it).
                    let start = clock.time(ofSample: narrow.captureIndex, channel: pending.channel, sampleRate: slice.sampleRate)
                    let recorder = try IQRecorder(baseURL: base, context: context, channel: pending.channel,
                                                  startDate: Date(timeIntervalSinceReferenceDate: start),
                                                  description: "Carrier at \(FrequencyFormatting.string(hertz: center)) (\(pending.label))")
                    try recorder.append(IQBlock(samples: narrow.samples, sampleRate: narrow.sampleRate, centerFrequency: center,
                                                startIndex: 0, channel: pending.channel))
                    try recorder.finish()
                    return nil
                } catch {
                    return error
                }
            }.value
            self?.finished(pending, base: base, error: error)
        }
    }

    private func finished(_ pending: PendingCarrierSave, base: URL, error: Error?) {
        if let block = error as? PrivacyBlock {
            // A picture is still saved; the raw signal is not.
            station?.log("Carrier saved without its raw signal. \(block.localizedDescription)")
            guard pending.image else { return }
        } else if let error {
            station?.showDetectionProblem("Could not save carrier data: \(error.localizedDescription)")
            return
        }
        carrierInfo[pending.carrierID]?.saved = base
        carrierSaveCount += 1
    }

    /// Deletes the oldest saved carrier files while the folder is over its
    /// limit. Only files named as the app names them: the folder is the
    /// user's, and may hold other things.
    func enforceStorageLimit(in directory: URL) {
        let limit = Int64(settings.carrierStorageLimitMB * 1_048_576)
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
        var entries = files.compactMap { url -> (URL, Int64, Date)? in
            guard url.lastPathComponent.hasPrefix("carrier_"), let values = try? url.resourceValues(forKeys: Set(keys)),
                  let size = values.fileSize else { return nil }
            return (url, Int64(size), values.contentModificationDate ?? .distantPast)
        }.sorted { $0.2 < $1.2 }
        var total = entries.reduce(Int64(0)) { $0 + $1.1 }
        while total > limit, !entries.isEmpty {
            let (url, size, _) = entries.removeFirst()
            try? FileManager.default.removeItem(at: url)
            total -= size
        }
    }
}

/// Dates a saved sample: by the recording's own clock while one plays,
/// otherwise counted back from the newest line.
private struct SaveClock: Sendable {
    let signal: any BufferedSignal
    let recordingLength: Int?
    let newestTime: Double
    let newestIndex: Int?

    @MainActor
    init(signal: any BufferedSignal, station: any DetectionStation, now: Double) {
        self.signal = signal
        recordingLength = station.playedSampleCount
        let newest = station.newestDetectionLine
        newestTime = newest?.time ?? now
        newestIndex = newest?.sampleIndex
    }

    /// Seconds since 2001-01-01.
    func time(ofSample index: Int, channel: Int, sampleRate: Double) -> Double {
        if let anchor = signal.timeAnchor(channel: channel, near: index), anchor.source == .recording {
            return anchor.recordedTime(ofSample: index, length: recordingLength) - Date.timeIntervalBetween1970AndReferenceDate
        }
        return newestTime - Double((newestIndex ?? index) - index) / sampleRate
    }
}
#endif
