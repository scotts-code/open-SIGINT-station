// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMeasure

/// The Phase 2 "detect and measure externals" pipeline, from IQ samples to
/// one measurement report per emitter.
///
/// 1. Band: resolve the analysis band and time window (A-01 to A-03); a
///    manual band is cut out with the channelizer.
/// 2. Detect: spectrogram, per-bin noise floor and CFAR; each emission is
///    a time-frequency box (F-06).
/// 3. Sort by shape: boxes whose ridge moves in a straight line are sweeps;
///    short boxes across most of the band are impulsive; the rest are
///    grouped by overlapping frequency into candidates.
/// 4. Measure: each candidate is cut out with its own channel and its pulses
///    found in the time domain. Continuous signals get frequency, power,
///    bandwidth and amplitude-over-time; pulses are grouped into emitters
///    and get PDW statistics, PRI, scan and bandwidth; sweeps get rate,
///    extent and repetition.
/// 5. Classify each emitter by shape with the rule that decided it.
///
/// Every value carries a standard uncertainty from the accuracy model and
/// the data; anything not measured says why.
public struct SignalAnalyzer: Sendable {
    /// FFT size for detection; 0 picks one giving about 1 kHz bins, from 256 to 8192.
    public var fftSize = 0
    public var detector = EmissionDetector()
    public var extractor = PulseExtractor()
    public var grouper = PulseGrouper()
    public var priAnalyzer = PRIAnalyzer()
    public var scanAnalyzer = ScanAnalyzer()
    public var sweepAnalyzer = SweepAnalyzer()
    public var bandwidthEstimator = BandwidthEstimator()
    public var classifier = ShapeClassifier()
    /// Block length for the amplitude-over-time series of continuous signals.
    public var amplitudeBlockDuration = 1e-3
    /// Channel width for pulses, as a multiple of 1 / PW. Eight keeps the
    /// main lobe and three sidelobes each side, so edges are smeared by
    /// about an eighth of the pulse width at most.
    public var pulseBandwidthFactor = 8.0
    /// Systematic uncertainty of a pulse width from edge interpolation, in
    /// sample periods of the working signal.
    public var edgeInterpolationBias = 0.15
    /// Candidate grouping: least smoothed occupancy (cells per bin) for a
    /// frequency to hold a candidate, and the valley depth, as a fraction
    /// of the lower neighboring peak, that separates two candidates.
    public var minimumOccupancy = 1.5
    /// Fewest samples a pulse may span in the whole-band search for short
    /// pulses. One, so that a pulse shorter than a sample (a 50 ns marine
    /// radar pulse at 20 MS/s) is still found; its width is then only
    /// bounded.
    public var shortPulseMinimumSamples = 1
    /// Pulses shorter than this many samples (and too short for the
    /// accuracy model to measure) get an upper bound on their width.
    static let boundedWidthSamples = 4.0
    public var valleyFraction = 0.2

    /// A straight sweep found in the spectrogram (frequencies relative to
    /// the working signal's center): time span and line.
    struct SweepLine {
        var time: ClosedRange<Double>
        var fit: LineFit
        func frequency(at t: Double) -> Double { fit.intercept + fit.slope * t }
    }

    /// A pulse whose raw samples reach this fraction of full scale (1.0, in
    /// I or Q) at `clippedSamples` or more points is marked clipped. Only
    /// meaningful when `analyze` gets the receiver's raw samples; nil turns
    /// the check off.
    public var clipLevel: Float? = 0.99
    public var clippedSamples = 2

    /// The most work to spend on measuring candidates one by one.
    public var budget = AnalysisBudget()

    public init() {}

    public struct Output: Sendable {
        public var reports: [SignalReport]
        /// Every pulse found, in time order, for PDW export.
        public var pulses: [PulseDescriptor]
        /// The pulses behind each pulsed report, by report id, in time order.
        public var emitterPulses: [Int: [PulseDescriptor]] = [:]
        public var band: AnalysisBand.Resolved
        public var spectrogram: Spectrogram?
        public var emissions: [Emission]
        public var notes: [String]
        /// Frequencies with energy that were left unmeasured because the
        /// budget ran out (the notes say so too).
        public var unmeasuredCandidates = 0
        /// Pulses left out because they leaked in from outside the band.
        public var outsidePulses = 0
    }

    /// - Parameter noise: the noise level, when `samples` are already a
    ///   filtered cut-out: it can only be measured before the cut. Otherwise
    ///   it is measured here.
    /// - Parameter recorded: the part of the spectrum that holds something
    ///   real, in the same frequencies as `band`, when `samples` are a saved
    ///   region: the rest is only what a filter left. Nil for all of it.
    public func analyze<A: AccuracyModeling>(samples: [Float], sampleRate: Double, centerFrequency: Double?,
                                             band: AnalysisBand = .auto, usableBandwidth: Double? = nil,
                                             noise: NoiseReference? = nil, recorded: ClosedRange<Double>? = nil,
                                             accuracy: A) -> Result<Output, AnalysisBand.Problem> {
        let resolved: AnalysisBand.Resolved
        switch band.resolve(sampleRate: sampleRate, sampleCount: samples.count / 2,
                            centerFrequency: centerFrequency, usableBandwidth: usableBandwidth) {
        case let .success(r): resolved = r
        case let .failure(problem): return .failure(problem)
        }
        var notes = resolved.notes
        let center = centerFrequency ?? 0
        if centerFrequency == nil { notes.append("center frequency unknown: frequencies are offsets from the capture center") }
        let startTime = Double(resolved.samples.lowerBound) / sampleRate
        let slice = Array(samples[(2 * resolved.samples.lowerBound) ..< (2 * resolved.samples.upperBound)])
        let duration = Double(slice.count / 2) / sampleRate

        // 1. The working signal: the whole capture, or the chosen band.
        var work = slice
        var workRate = sampleRate
        var workOffset = 0.0
        // With some of the signal either side of the band: a short or coded
        // pulse is wider than its peak, and cut off at the band's edge it
        // would look like another radar at another frequency.
        // A cut-out holds nothing real beside its band.
        let half = 0.5 * sampleRate, reach = noise == nil ? 1.5 : 0.5
        var low = max(-half, resolved.offset - reach * resolved.width), high = min(half, resolved.offset + reach * resolved.width)
        var real = recorded.map { ($0.lowerBound - center) ... ($0.upperBound - center) }
        if let limits = real {
            if limits.lowerBound < high, limits.upperBound > low {
                (low, high) = (max(low, limits.lowerBound), min(high, limits.upperBound))
            } else {
                real = nil  // the band has none of it
            }
        }
        if high - low < 0.98 * sampleRate {
            guard let channel = Channel(from: slice, sampleRate: sampleRate, offset: (low + high) / 2, bandwidth: high - low) else {
                return .success(Output(reports: [], pulses: [], band: resolved, spectrogram: nil, emissions: [], notes: notes + ["no samples to analyze"]))
            }
            work = channel.samples
            workRate = channel.sampleRate
            workOffset = (low + high) / 2
        }
        // The detector takes the noise from the lower quartile of the
        // spectrum. Once a quarter of that is the channel filter's stopband,
        // the noise has to come from before the filter.
        var reference = noise
        if reference == nil, real != nil || high - low < 0.75 * workRate {
            let half = resolved.width / 2
            reference = NoiseReference(samples: slice, sampleRate: sampleRate, band: (resolved.offset - half) ... (resolved.offset + half),
                                       recorded: real)
        }
        let context = Context(center: center + workOffset, startTime: startTime, duration: duration,
                              band: resolved.frequencies, sampleRate: workRate,
                              noiseUncertaintyDB: reference?.uncertaintyDB ?? NoiseReference.minimumUncertaintyDB,
                              halfWidth: (high - low) / 2)

        // 2. Detect.
        let n = fftSize > 0 ? fftSize : Self.autoFFTSize(sampleRate: workRate)
        guard let spectrogram = Spectrogram(samples: work, sampleRate: workRate, fftSize: n, hop: n / 2, startTime: startTime) else {
            return .success(Output(reports: [], pulses: [], band: resolved, spectrogram: nil, emissions: [],
                                   notes: notes + ["fewer samples than one \(n)-point frame"]))
        }
        // In a box, signals that are on all the time are measured on their
        // own, and everything else has to stand out from them as well as
        // from the noise. Otherwise a station whose level swings breaks up
        // into hundreds of bursts and sweeps.
        var steady: [ClosedRange<Int>] = []
        var detection: EmissionDetector.Result
        if let reference {
            let floor = spectrogram.binPower(fromNoiseDensity: reference.density)
            let background = steadyBackground(spectrogram, noise: floor, halfWidth: context.halfWidth)
            steady = background.signals
            var flat = spectrogram
            for f in 0 ..< flat.frames {
                for k in 0 ..< flat.fftSize { flat.power[f * flat.fftSize + k] /= Float(background.ratio[k]) }
            }
            detection = detector.detect(flat, noiseDensity: reference.density)
            detection.noise = background.ratio.map { floor * $0 }
        } else {
            detection = detector.detect(spectrogram)
        }
        /// Mean power of a steady signal, full scale 1.
        func steadyPower(_ run: ClosedRange<Int>) -> Double { detection.noise[run].reduce(0, +) / Spectrogram.hannENBW }
        var steadyReports: [[SignalReport]] = steady.map { run in
            guard !Task.isCancelled, let report = measureSteady(run, noiseDensity: reference?.density ?? 0, spectrogram: spectrogram, work: work,
                                                                context: context, accuracy: accuracy) else { return [] }
            return [report]
        }
        // Signals that are on for a while, but not for the whole box, or too
        // weak for the detector's wide bins, are measured as one each.
        var transmissions: [Transmission] = []
        var transmissionReports: [SignalReport] = []
        if let reference {
            var spans = steady.map { run in
                let skirt = max(2, run.count / 4)
                return spectrogram.frequency(ofBin: Double(run.lowerBound - skirt)) ... spectrogram.frequency(ofBin: Double(run.upperBound + skirt))
            }
            // A lone line that is on all the time is looked for again in the
            // finer bins, which can tell whether it drifts, and over the
            // whole box: it may drift well away from where it mostly is.
            let lines = steady.indices.filter { steadyReports[$0].first?.shapeName == "carrier" }
            if !lines.isEmpty {
                let tracks = TransmissionFinder().find(samples: work, sampleRate: workRate, density: reference.density, halfWidth: context.halfWidth,
                                                       excluded: spans.indices.filter { !lines.contains($0) }.map { spans[$0] })
                for i in lines {
                    let own = tracks.filter { $0.isLine && $0.frequency.overlaps(spans[i]) }
                    let pieces = own.compactMap {
                        measureTransmission($0, noiseDensity: reference.density, work: work, context: context,
                                            accuracy: accuracy, frameDuration: spectrogram.frameDuration)
                    }
                    guard pieces.contains(where: { $0.drift != nil }) else { continue }
                    steadyReports[i] = pieces
                    spans += own.map(\.frequency)
                }
            }
            for t in TransmissionFinder().find(samples: work, sampleRate: workRate, density: reference.density, halfWidth: context.halfWidth, excluded: spans) {
                if isMadeOfSweeps(t, emissions: detection.emissions, spectrogram: spectrogram, startTime: startTime) { continue }
                guard let report = measureTransmission(t, noiseDensity: reference.density, work: work, context: context,
                                                       accuracy: accuracy, frameDuration: spectrogram.frameDuration) else { continue }
                transmissions.append(t)
                transmissionReports.append(report)
            }
        }
        /// Whether something no stronger than a transmission's own peaks is part of it.
        func isPart(time: ClosedRange<Double>, frequency: ClosedRange<Double>, power: Double, margin: Double) -> Bool {
            let time = (time.lowerBound - startTime) ... (time.upperBound - startTime)
            return zip(transmissions, transmissionReports).contains { t, report in
                guard let level = report.power.value?.value else { return false }
                return power < pow(10, (level + extractor.thresholdDB) / 10) && t.holds(time: time, frequency: frequency, margin: margin)
            }
        }
        // Signals beside the band are measured too, so that each pulse goes
        // to the signal it came from; only the band's own are reported.
        let inside = detection.emissions.indices.filter { i in
            let f = detection.emissions[i].frequency
            return f.upperBound > -context.halfWidth && f.lowerBound < context.halfWidth
        }.filter { i in
            // A steady signal can put all of its power in one bin for a
            // moment, as FM does when it sweeps by. Only what rises above
            // its whole power by the pulse threshold is something else.
            let e = detection.emissions[i]
            if isPart(time: e.time, frequency: e.frequency, power: pow(10, e.peakSNRDB / 10) * (detection.noise[e.bins].max() ?? 0),
                      margin: 2 * spectrogram.binWidth) { return false }
            guard let run = steady.first(where: { run in
                // Its skirts too, where it only passes now and then.
                let skirt = max(2, run.count / 8)
                return run.lowerBound - skirt <= e.bins.lowerBound && e.bins.upperBound <= run.upperBound + skirt
            }) else { return true }
            let peak = pow(10, e.peakSNRDB / 10) * (detection.noise[e.bins].max() ?? 0)
            return peak > steadyPower(run) * pow(10, extractor.thresholdDB / 10)
        }

        // 3. Sort boxes by shape into candidates.
        var sweeps: [Int] = [], impulsive: [Int] = [], narrow: [Int] = []
        let bandBins = resolved.width / spectrogram.binWidth
        for i in inside {
            let e = detection.emissions[i]
            if isSweep(e, spectrogram: spectrogram) {
                sweeps.append(i)
            } else if Double(e.binSpan) >= 0.5 * bandBins, e.frameSpan <= 2 {
                impulsive.append(i)
            } else {
                narrow.append(i)
            }
        }

        var reports: [SignalReport] = []
        var allPulses: [PulseDescriptor] = []
        // An FM station swings past its usual width now and then, and one
        // such swing looks like a short sweep right beside it.
        let sweepGroups = groupSweeps(sweeps, emissions: detection.emissions, spectrogram: spectrogram).filter { group in
            guard let run = steady.first(where: { isSwing(group.map { detection.emissions[$0] }, of: $0, power: steadyPower($0),
                                                          detection: detection, frames: spectrogram.frames) }) else { return true }
            let hertz = context.center + spectrogram.frequency(ofBin: 0.5 * Double(run.lowerBound + run.upperBound))
            notes.append(String(format: "a brief sweep beside the signal near %.3f MHz is taken as part of that signal", hertz / 1e6))
            return false
        }
        let sweepLines = sweepGroups.flatMap { group -> [SweepLine] in
            let pieces = group.flatMap { sweepPieces(detection.emissions[$0], spectrogram: spectrogram).map(\.ridge) }
            return SweepAnalyzer.joinCollinear(pieces, frequencyResolution: spectrogram.binWidth,
                                               timeResolution: Double(spectrogram.hop) / spectrogram.sampleRate)
                .compactMap { r in SweepAnalyzer.robustFit(r, trim: 0).map { SweepLine(time: r.first!.time ... r.last!.time, fit: $0) } }
        }
        let accuracyAtWork = accuracy.withSampleRate(workRate)

        // Each candidate is measured in its own channel. A strong short
        // pulse, or a coded one, spreads over many candidates' channels, so
        // the same pulse is found more than once; keep the copy measured
        // nearest the center of its own channel (the least filtered one).
        let candidates = groupByFrequency(narrow, emissions: detection.emissions, bins: spectrogram.fftSize)
        let results = budget.run(strengths: candidates.map { $0.reduce(0) { $0 + detection.emissions[$1].energy } },
                                 samples: work.count / 2) { index in
            var passes = 0
            let result = measureNarrow(candidates[index].map { detection.emissions[$0] }, detection: detection, spectrogram: spectrogram, work: work,
                                       context: context, sweepLines: sweepLines, accuracy: accuracy, passes: &passes)
            return (result, passes)
        }
        func stopped() -> Result<Output, AnalysisBand.Problem> {
            .success(Output(reports: [], pulses: [], band: resolved, spectrogram: nil, emissions: [],
                            notes: notes + ["stopped before it finished"]))
        }
        if Task.isCancelled { return stopped() }
        let unmeasured = results.filter { $0 == nil }.count
        if unmeasured > 0 { notes.append(AnalysisBudget.note(skipped: unmeasured, total: candidates.count)) }
        let limit = detector.limit(frames: spectrogram.frames)
        if detection.emissions.count >= limit {
            notes.append("More than \(limit) separate patches of energy were found. Only the strongest \(limit) were used.")
        }
        var copies: [PulseCopy] = []
        var perCandidate: [Int] = []
        var faint = 0
        for (index, result) in results.enumerated() {
            guard var m = result else {
                perCandidate.append(0)
                continue
            }
            // A strong signal's skirts are not signals of their own: over
            // their channel they measure as the same signal again.
            m.reports.removeAll { report in
                guard report.family == .continuous, let f = report.centerFrequency.value?.value else { return false }
                let bin = Int(((f - context.center) / spectrogram.binWidth).rounded()) + spectrogram.fftSize / 2
                return steady.contains { $0.contains(bin) }
            }
            if reference != nil {
                // Too faint to measure anything about: say how many there
                // are, rather than list them as signals.
                let measured = m.reports.filter { $0.family != .unknown || $0.snr.value != nil }
                faint += m.reports.count - measured.count
                m.reports = measured
            }
            reports += m.reports
            copies += m.pulses.map { PulseCopy(pulse: $0, channelCentre: m.channelCentre, channelWidth: m.channelWidth, candidate: index) }
            perCandidate.append(m.pulses.count)
        }
        reports += steadyReports.joined()
        reports += transmissionReports
        if faint > 0 {
            notes.append(faint == 1 ? "1 faint patch that never rose far enough above the noise to measure is not listed"
                         : "\(faint) faint patches that never rose far enough above the noise to measure are not listed")
        }
        // Short pulses spread their energy over many bins of a detection frame
        // and can stay under the per-cell threshold, so look for them in the
        // time domain across the whole band as well. The background is
        // estimated from the signal itself (so carriers count as background),
        // and only pulses shorter than two frames count.
        var shortPulses: [PulseDescriptor] = []
        if let wide = Channel(from: work, sampleRate: workRate, offset: 0, bandwidth: workRate, decimation: 1) {
            var wideExtractor = extractor
            wideExtractor.minimumSamples = shortPulseMinimumSamples
            // Where the background is known, it is the noise and the steady
            // signals. A quarter of a swinging signal can lie so far under
            // its mean that a floor taken from the samples is too low.
            let known = reference == nil ? nil : (0 ..< spectrogram.fftSize).reduce(0.0) { sum, k in
                abs(spectrogram.frequency(ofBin: Double(k))) <= context.halfWidth ? sum + detection.noise[k] / Spectrogram.hannENBW : sum
            }
            let found = wideExtractor.extract(from: wide, noisePower: known, frequencyOffset: context.center, timeOffset: context.startTime)
            shortPulses = found.pulses.filter { $0.pulseWidth < 2 * spectrogram.frameDuration }
            if found.overflow > 0 { notes.append("\(found.overflow) short pulses beyond the PDW buffer were not measured") }
        }
        var kept = dedupe(copies, sampleRate: workRate)
        // A radar found only at the edge of a neighbor's channel gets a
        // channel of its own.
        let missed = missedCandidates(kept: kept.map { copies[$0] }, spectrogram: spectrogram, context: context)
        if !missed.isEmpty {
            var extra = budget
            extra.filteredSamples /= 4
            extra.minimumCandidates = 2
            let more = extra.run(strengths: missed.map(\.energy), samples: work.count / 2) { index in
                var passes = 0
                let result = measureNarrow([missed[index]], detection: detection, spectrogram: spectrogram, work: work,
                                           context: context, sweepLines: sweepLines, accuracy: accuracy, passes: &passes)
                return (result, passes)
            }
            if Task.isCancelled { return stopped() }
            let before = (kept.map { copies[$0].pulse } + shortPulses).sorted { $0.timeOfArrival < $1.timeOfArrival }
            var channels = results.compactMap { $0 }.filter { !$0.pulses.isEmpty }
            for m in more.compactMap({ $0 }) {
                // Only its own pulses, near its center: the others it caught
                // have been measured, and better.
                let own = m.pulses.filter { abs(Self.wrapped($0.frequency - m.channelCentre, workRate)) <= 0.25 * m.channelWidth }
                let again = channels.contains { abs($0.channelCentre - m.channelCentre) <= 0.25 * $0.channelWidth }
                if again || Self.shortens(own, than: before) { continue }
                channels.append(m)
                copies += own.map {
                    PulseCopy(pulse: $0, channelCentre: m.channelCentre, channelWidth: m.channelWidth, candidate: perCandidate.count, middleOnly: true)
                }
                perCandidate.append(own.count)
            }
            kept = dedupe(copies, sampleRate: workRate)
        }
        // A candidate that kept under a fifth of its pulses (at least ten
        // found) is part of a stronger emission (a pulse's spectral
        // sidelobe, split from the main lobe by a null), and the few left
        // are pulses the stronger channel lost (for example under a sweep
        // crossing it), measured off-center: drop them as well.
        // Counted over all of the candidate's pulses and over its own (in
        // the middle half of its channel): a wide channel also catches its
        // neighbors' pulses, which go to them, and that alone is no sign.
        var survived = [Int](repeating: 0, count: perCandidate.count)
        var own = [Int](repeating: 0, count: perCandidate.count), ownSurvived = own
        let keptSet = Set(kept)
        for (i, c) in copies.enumerated() where c.quality(workRate) <= 0.5 {
            own[c.candidate] += 1
            if keptSet.contains(i) { ownSurvived[c.candidate] += 1 }
        }
        for i in kept { survived[copies[i].candidate] += 1 }
        for i in kept {
            let c = copies[i].candidate
            let fewLeft = perCandidate[c] >= 10 && 5 * survived[c] < perCandidate[c]
            let fewOwnLeft = own[c] < 10 || 5 * ownSurvived[c] < own[c]
            if fewLeft, fewOwnLeft { continue }
            allPulses.append(copies[i].pulse)
        }
        // Short pulses that no candidate measured.
        let known = allPulses.map(\.timeOfArrival).sorted()
        let short = shortPulses.filter { p in
            !Self.hasTime(near: p.timeOfArrival, within: max(0.25 * p.pulseWidth, 2 / workRate), in: known)
        }
        if short.count >= 3 { allPulses += short }
        allPulses = Self.mended(allPulses, with: shortPulses)

        // The pulses of signals beside the band have served their purpose.
        allPulses.removeAll { !context.band.contains($0.frequency) }
        // So have the pieces of a steady signal, as above.
        if reference != nil {
            allPulses.removeAll { p in
                let bin = Int(((p.frequency - context.center) / spectrogram.binWidth).rounded()) + spectrogram.fftSize / 2
                guard let run = steady.first(where: { $0.contains(bin) }) else { return false }
                return pow(10, p.amplitudeDBFS / 10) < steadyPower(run) * pow(10, extractor.thresholdDB / 10)
            }
        }
        if !transmissions.isEmpty {
            allPulses.removeAll { p in
                isPart(time: p.timeOfArrival ... (p.timeOfArrival + p.pulseWidth), frequency: (p.frequency - context.center) ... (p.frequency - context.center),
                       power: pow(10, p.amplitudeDBFS / 10), margin: 2 * spectrogram.binWidth)
            }
        }
        // A signal further out still leaks in.
        var outside = 0
        if noise == nil, high - low < 0.98 * sampleRate {
            let source = OutsideSource(band: low ... high, sampleRate: sampleRate)
            let sides = source.sides(of: allPulses, samples: samples, offset: center)
            outside = sides.filter { $0 != nil }.count
            if outside > 0 {
                notes.append((outside == 1 ? "1 pulse was left out: it is" : "\(outside) pulses were left out: they are") + " the edge of a signal outside the band. "
                    + "Widen the band, or tune closer to it, to measure it.")
            }
            allPulses = zip(allPulses, sides).filter { $0.1 == nil }.map(\.0)
        }

        // Sort every pulse from every candidate into emitters together, so
        // the weak pulses at the edge of a scanning beam (often caught by a
        // narrower candidate) join their emitter.
        if let level = clipLevel {
            for i in allPulses.indices {
                allPulses[i].clipped = Self.isClipped(allPulses[i], samples: samples, sampleRate: sampleRate, level: level,
                                                      minimumCount: clippedSamples)
            }
        }
        if Task.isCancelled { return stopped() }
        let whole = allPulses.filter { !$0.truncated }
        let grouped = foldStragglers(grouper.group(whole, accuracy: accuracyAtWork), pulses: whole)
        let (emitters, imageNotes) = foldImages(grouped, pulses: whole)
        // Reports are renumbered after sorting; a provisional id keeps each
        // pulsed report tied to its pulses until then.
        let provisionalBase = 1_000_000
        var membersByProvisional: [Int: [PulseDescriptor]] = [:]
        func measure(_ members: [PulseDescriptor], basis: String, notes: [String]) -> SignalReport {
            let rate = Statistics.median(members.compactMap(\.sampleRate))
            let acc = accuracy.withSampleRate(rate > 0 ? rate : workRate)
            return measurePulseGroup(members, basis: basis,
                                     spectrum: pulseSpectrum(members, spectrogram: spectrogram, noise: detection.noise, context: context),
                                     context: context, accuracy: acc, frameDuration: spectrogram.frameDuration,
                                     bandBins: bandBins, frequencyResolution: spectrogram.binWidth, notes: notes)
        }
        func keep(_ report: SignalReport, _ members: [PulseDescriptor]) {
            var report = report
            report.id = provisionalBase + membersByProvisional.count
            membersByProvisional[report.id] = members
            reports.append(report)
        }
        var clicks: [PulseDescriptor] = []
        for (gi, g) in emitters.enumerated() {
            let members = g.pulses.map { whole[$0] }.sorted { $0.timeOfArrival < $1.timeOfArrival }
            let report = measure(members, basis: g.basis, notes: imageNotes[gi])
            // In a band cut from a wider capture, a pulse no longer than the
            // band's own response is a click that crossed the whole band.
            // Its frequency is chance, so one source of clicks scatters over
            // many groups.
            if reference != nil, !Self.isRegular(report),
               report.family == .impulsive || Self.isUnresolved(members, bandwidth: high - low) {
                clicks += members
            } else {
                keep(report, members)
            }
        }
        var clicksReported = false
        if !clicks.isEmpty {
            clicks.sort { $0.timeOfArrival < $1.timeOfArrival }
            let report = measure(clicks, basis: "pulses as short as the band allows", notes: [])
            if Self.isRegular(report) {
                keep(report, clicks)
            } else {
                // At a high sensitivity the noise itself crosses the
                // threshold: only a pattern would tell its peaks from clicks.
                let chance = Self.noisePeakDB(bandwidth: high - low, duration: duration)
                let strong = clicks.filter { $0.snrDB > chance }
                if strong.count < clicks.count {
                    notes.append("\(clicks.count - strong.count) short peaks no stronger than the noise's own are not listed")
                }
                if !strong.isEmpty { keep(impulseNoise(measure(strong, basis: "pulses as short as the band allows", notes: []), count: strong.count), strong) }
                clicksReported = true
            }
        }
        for group in sweepGroups {
            reports.append(measureSweep(group, detection: detection, spectrogram: spectrogram, context: context,
                                        accuracy: accuracyAtWork))
        }
        // (The same clicks, seen in the spectrogram, are not reported twice.)
        if !impulsive.isEmpty, !clicksReported {
            reports.append(measureImpulsive(impulsive, detection: detection, spectrogram: spectrogram, context: context,
                                            bandBins: bandBins))
        }

        // Clicks have no carrier to go by, and the band is full of them.
        reports.removeAll { r in r.centerFrequency.value.map { !context.band.contains($0.value) } ?? false }
        reports.sort { ($0.centerFrequency.value?.value ?? 0, $0.firstSeen) < ($1.centerFrequency.value?.value ?? 0, $1.firstSeen) }
        var emitterPulses: [Int: [PulseDescriptor]] = [:]
        for i in reports.indices {
            if let members = membersByProvisional[reports[i].id] { emitterPulses[i + 1] = members }
            reports[i].id = i + 1
        }
        allPulses.sort { $0.timeOfArrival < $1.timeOfArrival }
        return .success(Output(reports: reports, pulses: allPulses, emitterPulses: emitterPulses, band: resolved,
                               spectrogram: spectrogram, emissions: detection.emissions, notes: notes,
                               unmeasuredCandidates: unmeasured, outsidePulses: outside))
    }

    /// `pulses`, with the broken ones replaced by the same pulse measured at
    /// full bandwidth. A phase-coded pulse is much wider than the channel a
    /// candidate gets, and there it falls apart at its phase changes or
    /// loses an end. Pieces that overlap in time may be two signals, which
    /// at full bandwidth look like one longer pulse; those are replaced only
    /// when many pulses have the longer width (two signals overlap by a
    /// different amount every time).
    static func mended(_ pulses: [PulseDescriptor], with whole: [PulseDescriptor]) -> [PulseDescriptor] {
        let sorted = pulses.sorted { $0.timeOfArrival < $1.timeOfArrival }
        let widths = whole.map(\.pulseWidth).sorted()
        func isCommon(_ width: Double) -> Bool {
            let near = firstIndex(in: widths, atLeast: 1.03 * width) - firstIndex(in: widths, atLeast: 0.97 * width)
            return near >= max(6, widths.count / 20)
        }
        var replaced = Set<Int>()
        var out: [PulseDescriptor] = []
        var from = 0
        for w in whole.sorted(by: { $0.timeOfArrival < $1.timeOfArrival }) {
            let slack = 0.1 * w.pulseWidth
            let start = w.timeOfArrival - slack, end = w.timeOfArrival + w.pulseWidth + slack
            while from < sorted.count, sorted[from].timeOfArrival < start { from += 1 }
            var last = from
            while last < sorted.count, sorted[last].timeOfArrival < end { last += 1 }
            let pieces = from ..< last
            guard !pieces.isEmpty, !replaced.contains(from) else { continue }
            let common = isCommon(w.pulseWidth)
            let broken = pieces.allSatisfy { i in
                let p = sorted[i]
                let stop = p.timeOfArrival + p.pulseWidth
                let apart = common || i + 1 >= last || stop <= sorted[i + 1].timeOfArrival
                return p.pulseWidth < 0.85 * w.pulseWidth && stop <= end && apart
            }
            guard broken else { continue }
            replaced.formUnion(pieces)
            out.append(w)
        }
        guard !out.isEmpty else { return pulses }
        return sorted.indices.filter { !replaced.contains($0) }.map { sorted[$0] } + out
    }

    /// True when `level` of full scale is reached, in I or Q, at
    /// `minimumCount` or more samples between the pulse's 50% points (plus
    /// one sample either side). `samples` are the raw interleaved IQ the
    /// TOAs count from.
    static func isClipped(_ pulse: PulseDescriptor, samples: [Float], sampleRate: Double, level: Float, minimumCount: Int) -> Bool {
        let count = samples.count / 2
        let first = max(0, Int((pulse.timeOfArrival * sampleRate).rounded(.down)) - 1)
        let end = min(count, Int(((pulse.timeOfArrival + pulse.pulseWidth) * sampleRate).rounded(.up)) + 1)
        guard end > first else { return false }
        var hits = 0
        for i in first ..< end where abs(samples[2 * i]) >= level || abs(samples[2 * i + 1]) >= level {
            hits += 1
            if hits >= minimumCount { return true }
        }
        return false
    }

    /// About 1 kHz bins, a power of two from 256 to 8192.
    public static func autoFFTSize(sampleRate: Double) -> Int {
        var n = 256
        while n < 8192, sampleRate / Double(n) > 1000 { n *= 2 }
        return n
    }

    struct Context {
        /// Absolute frequency of the working signal's 0 Hz.
        var center: Double
        var startTime: Double
        var duration: Double
        var band: ClosedRange<Double>
        /// Sample rate of the working signal (before any per-candidate channel).
        var sampleRate: Double
        /// Standard uncertainty of the noise floor, dB.
        var noiseUncertaintyDB: Double
        /// Half the width of the working signal that holds real signals: the
        /// rest of its spectrum is the stopband of the filter that cut it.
        var halfWidth: Double
        var observation: ClosedRange<Double> { startTime ... startTime + duration }
    }

    // MARK: Shape sorting

    func ridgeFit(_ e: Emission) -> LineFit? {
        guard e.ridge.count >= 6 else { return nil }
        return LineFit(x: e.ridge.map(\.time), y: e.ridge.map(\.frequency), weights: e.ridge.map(\.weight))
    }

    /// The straight pieces of an emission's ridge that qualify as sweeps
    /// (span of at least `minimumSweepBins` and R² of at least
    /// `minimumSweepR2`), with their fits. A triangle sweep is one
    /// component that zig-zags; its legs are the pieces.
    func sweepPieces(_ e: Emission, spectrogram: Spectrogram) -> [(ridge: [RidgePoint], fit: LineFit)] {
        guard e.ridge.count >= 6 else { return [] }
        return SweepAnalyzer.segments(of: e.ridge, jump: sweepAnalyzer.jumpBins * spectrogram.binWidth, minimumPoints: 6)
            .compactMap { piece -> (ridge: [RidgePoint], fit: LineFit)? in
                guard piece.count >= 6, let fit = SweepAnalyzer.robustFit(piece, trim: 0) else { return nil }
                let span = abs(fit.slope) * (piece.last!.time - piece.first!.time)
                guard span >= classifier.minimumSweepBins * spectrogram.binWidth, fit.rSquared >= classifier.minimumSweepR2 else { return nil }
                return (piece, fit)
            }
    }

    func isSweep(_ e: Emission, spectrogram: Spectrogram) -> Bool {
        let pieces = sweepPieces(e, spectrogram: spectrogram)
        // Most of the emission must be sweep, not a carrier with a blip.
        return !pieces.isEmpty && 2 * pieces.reduce(0) { $0 + $1.ridge.count } >= e.ridge.count
    }

    /// Groups narrow emissions into candidates by where their cells fall in
    /// frequency, without letting a chain of weak fragments join emitters
    /// across the band (a coded pulse's spectrum is wide and sparse).
    ///
    /// 1. Occupancy profile: each emission spreads its cell count evenly
    ///    over its bins; the profile is smoothed over five bins.
    /// 2. Runs of bins with occupancy of at least `minimumOccupancy` cells.
    /// 3. Each run is split at a valley lower than `valleyFraction` of the
    ///    smaller of the peaks either side.
    /// 4. Each emission joins the run holding its middle bin; an emission in
    ///    no run (an isolated few cells, a false alarm) is dropped.
    func groupByFrequency(_ indices: [Int], emissions: [Emission], bins: Int) -> [[Int]] {
        guard !indices.isEmpty, bins > 0 else { return [] }
        var profile = [Double](repeating: 0, count: bins)
        for i in indices {
            let e = emissions[i]
            let share = Double(e.cells) / Double(e.binSpan)
            for k in e.bins where k >= 0 && k < bins { profile[k] += share }
        }
        var smooth = [Double](repeating: 0, count: bins)
        for k in 0 ..< bins {
            let lo = max(0, k - 2), hi = min(bins - 1, k + 2)
            smooth[k] = profile[lo ... hi].reduce(0, +) / Double(hi - lo + 1)
        }
        // Runs above the floor.
        var runs: [ClosedRange<Int>] = []
        var start: Int?
        for k in 0 ... bins {
            let on = k < bins && smooth[k] >= minimumOccupancy
            if on, start == nil { start = k }
            if !on, let s0 = start {
                runs.append(s0 ... k - 1)
                start = nil
            }
        }
        // Split each run at deep valleys.
        var pieces: [ClosedRange<Int>] = []
        for run in runs { pieces += Statistics.splitAtValleys(run, profile: smooth, fraction: valleyFraction) }
        var groups = [[Int]](repeating: [], count: pieces.count)
        for i in indices {
            let mid = (emissions[i].bins.lowerBound + emissions[i].bins.upperBound) / 2
            if let g = pieces.firstIndex(where: { $0.contains(mid) }) { groups[g].append(i) }
        }
        return groups.filter { !$0.isEmpty }
    }

    /// Sweeps with a rate within 25% (either direction: a triangle
    /// alternates) belong to one emitter when their frequency ranges
    /// overlap, or when one continues the other's line after a short gap
    /// (a sweep cut in two by a carrier it crosses).
    func groupSweeps(_ indices: [Int], emissions: [Emission], spectrogram: Spectrogram) -> [[Int]] {
        struct Group {
            var rate: Double
            var range: ClosedRange<Double>
            var lines: [(fit: LineFit, time: ClosedRange<Double>)]
            var members: [Int]
        }
        let hop = Double(spectrogram.hop) / spectrogram.sampleRate
        var groups: [Group] = []
        for i in indices.sorted(by: { emissions[$0].time.lowerBound < emissions[$1].time.lowerBound }) {
            let pieces = sweepPieces(emissions[i], spectrogram: spectrogram)
            guard let best = pieces.max(by: { $0.ridge.count < $1.ridge.count }) else { continue }
            let range = emissions[i].frequency
            let first = best.ridge.first!
            let lines = pieces.map { ($0.fit, $0.ridge.first!.time ... $0.ridge.last!.time) }
            if let g = groups.firstIndex(where: { g in
                guard abs(abs(best.fit.slope) - abs(g.rate)) <= 0.25 * abs(g.rate) else { return false }
                if g.range.overlaps(range) { return true }
                return g.lines.contains { line in
                    let gap = first.time - line.time.upperBound
                    let predicted = line.fit.intercept + line.fit.slope * first.time
                    return gap > 0 && gap <= max(8 * hop, 0.25 * (line.time.upperBound - line.time.lowerBound))
                        && abs(predicted - first.frequency) <= 3 * spectrogram.binWidth + abs(line.fit.slope) * hop
                }
            }) {
                groups[g].members.append(i)
                groups[g].lines += lines
                groups[g].range = min(groups[g].range.lowerBound, range.lowerBound) ... max(groups[g].range.upperBound, range.upperBound)
            } else {
                groups.append(Group(rate: best.fit.slope, range: range, lines: lines, members: [i]))
            }
        }
        return groups.map(\.members)
    }

    // MARK: Narrow candidates: continuous, pulsed, burst

    func measureNarrow<A: AccuracyModeling>(_ emissions: [Emission], detection: EmissionDetector.Result, spectrogram s: Spectrogram,
                                            work: [Float], context: Context,
                                            sweepLines: [SweepLine], accuracy: A, passes: inout Int) -> NarrowResult {
        let binLo = emissions.map(\.bins.lowerBound).min()!
        let binHi = emissions.map(\.bins.upperBound).max()!
        let fLo = s.frequency(ofBin: Double(binLo) - 0.5), fHi = s.frequency(ofBin: Double(binHi) + 0.5)
        var channelOffset = 0.5 * (fLo + fHi)
        let noiseBins = max(0, binLo - 3) ... min(s.fftSize - 1, binHi + 3)
        let density = Statistics.mean(noiseBins.map { s.noiseDensity(fromBinPower: detection.noise[$0]) })

        // Channel width. Start from the detected box plus a margin for edges
        // and sidelobes below the threshold. A pulse needs more: a channel of
        // width B smears its edges over about 1/B, so the box (which only
        // shows the part of the spectrum above threshold) is too narrow for
        // short pulses. Widen to `pulseBandwidthFactor` / PW and measure
        // again until the width settles (the measured PW shrinks towards the
        // true one as the channel opens up).
        var channelWidth = min(s.sampleRate, (fHi - fLo) + 6 * s.binWidth)
        var channel: Channel?
        var found = PulseExtractor.Result(pulses: [], overflow: 0, noisePower: 0)
        // Then center the channel on the signal: noise in a channel is
        // centered on the channel, and pulls frequency estimates of an
        // off-center signal towards it. A chirped pulse also needs its
        // sweep (chirp rate times width) on top of 8 / PW.
        for _ in 0 ..< 6 {
            if Task.isCancelled { return NarrowResult() }
            passes += 1
            // Keep the channel inside the working band: past its edge the
            // channelizer would fold in signals from the other side.
            channelWidth = min(channelWidth, max(2 * s.binWidth, 2 * (0.5 * s.sampleRate - abs(channelOffset))))
            let decimation = max(1, Int(s.sampleRate / (2.5 * channelWidth)))
            guard let ch = Channel(from: work, sampleRate: s.sampleRate, offset: channelOffset, bandwidth: channelWidth,
                                   decimation: decimation) else { return NarrowResult() }
            channel = ch
            found = extractor.extract(from: ch, noisePower: density * ch.noiseBandwidth,
                                      frequencyOffset: context.center + channelOffset, timeOffset: context.startTime)
            // This candidate's own pulses (near the channel center), not
            // others' pulses leaking in at the channel's edges.
            let own = found.pulses.filter { !$0.truncated && abs(Self.wrapped($0.frequency - context.center - channelOffset, context.sampleRate)) <= 0.25 * channelWidth }
            let mine = own.isEmpty ? found.pulses.filter { !$0.truncated } : own
            guard !mine.isEmpty else { break }
            let medianWidth = Statistics.median(mine.map(\.pulseWidth))
            let shift = Self.wrapped(Statistics.median(mine.map(\.frequency)) - context.center - channelOffset, context.sampleRate)
            let recentre = abs(shift) > 0.02 * channelWidth
            if recentre { channelOffset += shift }
            // Continuous signals keep the box width.
            if medianWidth >= 0.5 * context.duration {
                if recentre { continue }
                break
            }
            // Only a consistent chirp counts (pulse to pulse within 30%);
            // the chirp estimate of a short or weak pulse is noise.
            let chirps = mine.map(\.chirpRate)
            let chirp = Statistics.median(chirps)
            let consistent = mine.count >= 3 && Statistics.standardDeviation(chirps) <= 0.3 * abs(chirp)
            let sweep = consistent && abs(chirp) * medianWidth * medianWidth > 1 ? abs(chirp) * medianWidth : 0
            let wanted = min(s.sampleRate, pulseBandwidthFactor / medianWidth + 2 * sweep)
            if wanted > 1.2 * channelWidth {
                channelWidth = wanted
            } else if !recentre {
                break
            }
        }
        guard let channel else { return NarrowResult() }
        // Drop "pulses" that are a sweep passing through the channel: the
        // sweep is in the channel at the time, and either the "pulse" lasts
        // at least a quarter of the time the sweep takes to cross the
        // channel (a real pulse caught during the crossing is far shorter),
        // or its frequency is where the sweep is at that moment (a piece of
        // the crossing, at the channel's edge).
        found.pulses.removeAll { p in
            let mid = p.timeOfArrival + p.pulseWidth / 2
            return sweepLines.contains { line in
                let rate = abs(line.fit.slope)
                guard rate > 0 else { return false }
                let margin = 2 * s.binWidth + 2 * s.frameDuration * rate
                // A sweep's line holds a little past the ends of its ridge
                // (a channel can hide the crossing from the spectrogram).
                let reach = max(s.frameDuration, channelWidth / rate)
                guard line.time.lowerBound - reach <= mid, mid <= line.time.upperBound + reach else { return false }
                let inChannel = abs(line.frequency(at: mid) - channelOffset) <= channelWidth / 2 + margin
                let long = inChannel && p.pulseWidth >= 0.25 * channelWidth / rate
                // (a piece of a crossing is no longer than the crossing)
                let onLine = p.pulseWidth <= 2 * channelWidth / rate
                    && abs(line.frequency(at: mid) - (p.frequency - context.center)) <= margin + rate * p.pulseWidth
                return long || onLine
            }
        }

        let acc = accuracy.withSampleRate(channel.sampleRate)
        let channelNoise = density * channel.noiseBandwidth
        let occupancy = min(1, found.pulses.reduce(0) { $0 + $1.pulseWidth } / context.duration)
        let frames = Set(emissions.flatMap { Array($0.frames) }).sorted()
        let spectrum = averagedSpectrum(s, noise: detection.noise, frames: frames, bins: binLo ... binHi, margin: max(3, binHi - binLo + 1), context: context)
        var notes: [String] = []
        if found.overflow > 0 { notes.append("\(found.overflow) pulses beyond the PDW buffer were not measured") }

        // Continuous: one long transmission.
        if occupancy >= classifier.continuousOccupancy || found.pulses.isEmpty && frames.count >= s.frames * 9 / 10 {
            let fine = channelSpectrum(channel, noiseDensity: density, center: context.center + channelOffset) ?? spectrum
            let report = measureContinuous(channel: channel, channelNoise: channelNoise, offset: context.center + channelOffset,
                                           spectrum: fine, context: context, occupancy: occupancy, accuracy: acc,
                                           frameDuration: s.frameDuration, notes: notes)
            return NarrowResult(reports: [report])
        }
        // How far each pulse sits from the channel center, as a fraction of
        // the half-width (0 at the center, 1 at the edge, more beyond it).
        let centerHz = context.center + channelOffset

        // Pulses and bursts: measured together with every other candidate's
        // pulses once all candidates are done.
        guard found.pulses.contains(where: { !$0.truncated }) else {
            let report = SignalReport(id: 0, family: .unknown, familyReason: String(format: "seen in the spectrogram but no pulse rose %.0f dB above the channel noise", extractor.thresholdDB),
                                      firstSeen: emissions.map(\.time.lowerBound).min()!, lastSeen: emissions.map(\.time.upperBound).max()!,
                                      centerFrequency: centroidParameter(spectrum, accuracy: acc),
                                      bandwidth: bandwidthEstimator.measure(spectrum, accuracy: acc),
                                      power: .notMeasured(reason: "no pulse measured"), snr: .notMeasured(reason: "no pulse measured"),
                                      notes: notes)
            return NarrowResult(reports: [report], pulses: found.pulses, channelCentre: centerHz, channelWidth: channelWidth)
        }
        return NarrowResult(pulses: found.pulses, channelCentre: centerHz, channelWidth: channelWidth)
    }

    /// Fewest pulses at one frequency that make a missed candidate, and the
    /// most of them looked into.
    static let missedPulses = 20
    static let maximumMissedCandidates = 4

    /// True when `pulses` are mostly shorter than the ones already measured
    /// at the same times (sorted). A channel held narrow by the band's edge
    /// loses part of a coded pulse's spectrum, and with it part of the pulse.
    static func shortens(_ pulses: [PulseDescriptor], than measured: [PulseDescriptor]) -> Bool {
        let longest = measured.map(\.pulseWidth).max() ?? 0
        var ratios: [Double] = []
        for p in pulses {
            var lo = 0, hi = measured.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if measured[mid].timeOfArrival < p.timeOfArrival - longest { lo = mid + 1 } else { hi = mid }
            }
            var width = 0.0
            while lo < measured.count, measured[lo].timeOfArrival < p.timeOfArrival + p.pulseWidth {
                let q = measured[lo]
                if min(q.timeOfArrival + q.pulseWidth, p.timeOfArrival + p.pulseWidth) - max(q.timeOfArrival, p.timeOfArrival)
                    >= 0.5 * min(p.pulseWidth, q.pulseWidth) { width = max(width, q.pulseWidth) }
                lo += 1
            }
            if width > 0 { ratios.append(p.pulseWidth / width) }
        }
        return ratios.count >= 10 && Statistics.median(ratios) < 0.85
    }

    /// Frequencies where many pulses gather that were only seen at the edge
    /// of a neighbor's channel, which cuts them: the width and frequency
    /// come out wrong. It happens to a radar whose pulses are much shorter
    /// than a detection frame, which stays under the detector's threshold.
    /// Strongest gathering first.
    func missedCandidates(kept: [PulseCopy], spectrogram s: Spectrogram, context: Context) -> [Emission] {
        var pool = kept.filter { $0.quality(context.sampleRate) > 0.5 }.map(\.pulse)
        pool.removeAll { $0.truncated || abs($0.frequency - context.center) > 0.5 * context.sampleRate }
        var found: [Emission] = []
        while found.count < Self.maximumMissedCandidates, pool.count >= Self.missedPulses {
            // Pulses gather within about a quarter of their main lobe.
            let reach = max(0.25 / max(Statistics.median(pool.map(\.pulseWidth)), 1e-9), 2 * s.binWidth)
            let sorted = pool.sorted { $0.frequency < $1.frequency }
            var best = 0 ..< 0, lo = 0
            for hi in sorted.indices {
                while sorted[hi].frequency - sorted[lo].frequency > reach { lo += 1 }
                if hi + 1 - lo > best.count { best = lo ..< hi + 1 }
            }
            guard best.count >= Self.missedPulses else { break }
            let members = Array(sorted[best])
            let center = Statistics.median(members.map(\.frequency)), half = 0.5 / max(Statistics.median(members.map(\.pulseWidth)), 1e-9)
            pool.removeAll { abs($0.frequency - center) <= max(half, reach) }
            func bin(_ f: Double) -> Int { min(s.fftSize - 1, max(0, Int(((f - context.center) / s.binWidth).rounded()) + s.fftSize / 2)) }
            func frame(_ t: Double) -> Int { min(s.frames - 1, max(0, Int((t - s.startTime) * s.sampleRate / Double(s.hop)))) }
            let times = members.map(\.timeOfArrival)
            let bins = bin(center - half) ... bin(center + half), frames = frame(times.min()!) ... frame(times.max()!)
            found.append(Emission(
                frames: frames, bins: bins, time: times.min()! ... times.max()!, frequency: (center - half) ... (center + half),
                cells: members.count, peakSNRDB: Statistics.median(members.map(\.snrDB)), energy: Double(members.count), ridge: []))
        }
        return found
    }

    struct NarrowResult {
        var reports: [SignalReport] = []
        var pulses: [PulseDescriptor] = []
        /// The channel the pulses were measured in (absolute frequency).
        var channelCentre = 0.0
        var channelWidth = 0.0
    }

    /// One pulse as found in one candidate's channel.
    struct PulseCopy {
        var pulse: PulseDescriptor
        var channelCentre: Double
        var channelWidth: Double
        var candidate: Int
        /// True when only the pulses in the middle half of the channel were
        /// taken from it.
        var middleOnly = false
        /// How far from the channel's center its pulses can be.
        var halfWidth: Double { (middleOnly ? 0.25 : 0.5) * channelWidth }
        /// Distance from the channel center in half-widths (0 best).
        func quality(_ rate: Double) -> Double {
            abs(SignalAnalyzer.wrapped(pulse.frequency - channelCentre, rate)) / max(0.5 * channelWidth, 1e-9)
        }
    }

    /// `x` wrapped into [-rate/2, rate/2): a frequency difference in a
    /// sampled band, where the edges meet.
    static func wrapped(_ x: Double, _ rate: Double) -> Double {
        guard rate > 0 else { return x }
        let y = (x + rate / 2).truncatingRemainder(dividingBy: rate)
        return (y < 0 ? y + rate : y) - rate / 2
    }

    /// Indices of the copies to keep. Copies nearest their channel center
    /// go first. A copy is dropped when it overlaps a kept pulse in time
    /// by at least half of the shorter of the two (a coded pulse seen far
    /// from its carrier breaks into pieces, each inside the whole pulse),
    /// or starts within 2 µs of it, and the kept pulse's frequency is
    /// within this copy's channel widened by the main lobe half-width
    /// (2 / PW), measured around the band (its edges meet).
    func dedupe(_ copies: [PulseCopy], sampleRate: Double) -> [Int] {
        let quality = copies.map { $0.quality(sampleRate) }
        let order = copies.indices.sorted { quality[$0] < quality[$1] }
        var keptTimes: [(time: Double, index: Int)] = []
        var longest = 0.0
        var kept: [Int] = []
        for i in order {
            let p = copies[i].pulse
            let start = p.timeOfArrival, end = p.timeOfArrival + p.pulseWidth
            // Kept pulses that could overlap: from the longest kept width
            // before this one starts to when it ends.
            var lo = 0, hi = keptTimes.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if keptTimes[mid].time < start - longest - 2e-6 { lo = mid + 1 } else { hi = mid }
            }
            var duplicate = false
            var j = lo
            while j < keptTimes.count, keptTimes[j].time <= end + 2e-6 {
                let q = copies[keptTimes[j].index].pulse
                let overlap = min(end, q.timeOfArrival + q.pulseWidth) - max(start, q.timeOfArrival)
                let together = overlap >= 0.5 * min(p.pulseWidth, q.pulseWidth) || abs(q.timeOfArrival - start) <= 2e-6
                if together {
                    let reach = copies[i].halfWidth + 2 / max(min(p.pulseWidth, q.pulseWidth), 1e-9)
                    if abs(Self.wrapped(q.frequency - copies[i].channelCentre, sampleRate)) <= reach {
                        duplicate = true
                        break
                    }
                }
                j += 1
            }
            if duplicate { continue }
            var at = lo
            while at < keptTimes.count, keptTimes[at].time < start { at += 1 }
            keptTimes.insert((start, i), at: at)
            longest = max(longest, p.pulseWidth)
            kept.append(i)
        }
        return kept.sorted()
    }

    func measureContinuous<A: AccuracyModeling>(channel: Channel, channelNoise: Double, offset: Double, spectrum: PowerSpectrum,
                                                context: Context, occupancy: Double, accuracy: A, frameDuration: Double,
                                                notes: [String]) -> SignalReport {
        var sum = 0.0
        for k in 0 ..< channel.count {
            let i = Double(channel.samples[2 * k]), q = Double(channel.samples[2 * k + 1])
            sum += i * i + q * q
        }
        let total = sum / Double(max(channel.count, 1))
        let signal = max(total - channelNoise, 1e-30)
        let snrDB = 10 * log10(signal / max(channelNoise, 1e-30))
        let (f, spread) = channel.meanFrequency(segments: 16)
        let frequency = offset + f
        let typeA = spread / 4  // 16 segments: standard error = s / sqrt(16)
        let ref = accuracy.referenceUncertainty(atHz: frequency)
        let model = accuracy.frequency(atHz: frequency, snrDB: snrDB, samples: channel.count).standard ?? 0
        let fu = max(model, quadratureSum(typeA, ref))
        let power = accuracy.amplitude(snrDB: snrDB, samples: channel.count).standard ?? 0

        // Amplitude over time in blocks, for scan analysis.
        let block = max(1, Int(amplitudeBlockDuration * channel.sampleRate))
        var times: [Double] = [], amps: [Double] = [], blockPowers: [Double] = []
        var i = 0
        while i + block <= channel.count {
            var acc = 0.0
            for k in i ..< i + block {
                let re = Double(channel.samples[2 * k]), im = Double(channel.samples[2 * k + 1])
                acc += re * re + im * im
            }
            times.append(context.startTime + (Double(i) + Double(block) / 2) / channel.sampleRate)
            amps.append(10 * log10(max(acc / Double(block) - channelNoise, 1e-30)))
            blockPowers.append(acc / Double(block))
            i += block
        }
        // Blocks with extra power far beyond the rest (another signal
        // crossing the channel: interference only ever adds power) are left
        // out: above the median by more than 5 robust standard deviations
        // (1.4826 times the median absolute deviation). Only if 90% remain.
        var notes = notes
        var used = blockPowers
        var meanPower = signal
        if blockPowers.count >= 10 {
            let med = Statistics.median(blockPowers)
            let mad = 1.4826 * Statistics.median(blockPowers.map { abs($0 - med) })
            let kept = blockPowers.filter { $0 <= med + 5 * mad }
            if mad > 0, kept.count < blockPowers.count, 10 * kept.count >= 9 * blockPowers.count {
                used = kept
                meanPower = max(Statistics.mean(kept) - channelNoise, 1e-30)
                notes.append("\(blockPowers.count - kept.count) of \(blockPowers.count) blocks with extra power (another signal crossing the channel) are left out of the power")
            }
        }
        // Type A: scatter of the block powers (fading, modulation), as a
        // standard error in dB.
        let typeAPower = used.count >= 2 ? 10 / log(10) * Statistics.standardError(used) / meanPower : 0
        let powerU = max(power, typeAPower)
        let blockNoise = accuracy.amplitude(snrDB: snrDB, samples: block).standard ?? 0.1
        let scan = scanAnalyzer.analyze(times: times, amplitudesDB: amps, observation: context.observation,
                                        amplitudeNoiseDB: blockNoise, accuracy: accuracy)
        let features = ShapeFeatures(occupancy: occupancy, pulseCount: 1, medianPulseWidth: context.duration, priPattern: nil,
                                     sweepSpan: 0, sweepFitR2: 0, bandFraction: 0, frequencyResolution: spectrum.binWidth,
                                     frameDuration: frameDuration)
        let (family, reason) = classifier.classify(features)
        return SignalReport(
            id: 0, family: family, familyReason: reason, firstSeen: context.startTime, lastSeen: context.startTime + context.duration,
            centerFrequency: .measured(MeasuredValue(frequency, uncertainty: fu, unit: .hertz)),
            bandwidth: bandwidthEstimator.measure(spectrum, accuracy: accuracy),
            power: .measured(MeasuredValue(10 * log10(meanPower), uncertainty: powerU, unit: .dBFS)),
            snr: .measured(MeasuredValue(snrDB, uncertainty: quadratureSum(powerU, context.noiseUncertaintyDB), unit: .decibels)),
            scan: scan, possibleSpur: accuracy.isPossibleSpur(atHz: frequency), notes: notes
        )
    }

    func measurePulseGroup<A: AccuracyModeling>(_ pulses: [PulseDescriptor], basis: String, spectrum: PowerSpectrum, context: Context,
                                                accuracy: A, frameDuration: Double, bandBins: Double, frequencyResolution: Double,
                                                notes: [String]) -> SignalReport {
        let n = Double(pulses.count)
        let snr = Statistics.median(pulses.map(\.snrDB))
        let rises = pulses.compactMap(\.riseTime)
        let rise: Double? = rises.isEmpty ? nil : Statistics.median(rises)

        // Pulse width: mean, uncertainty from the larger of theory and scatter.
        // Widths outside Tukey's fences (1.5 interquartile ranges, at least
        // two samples, beyond the quartiles) are pulses broken or joined by
        // a collision, not the emitter's width; left out if 80% remain.
        var notes = notes
        let allWidths = pulses.map(\.pulseWidth)
        var widths = allWidths
        if allWidths.count >= 8 {
            let sorted = allWidths.sorted()
            let q1 = sorted[sorted.count / 4], q3 = sorted[(3 * sorted.count) / 4]
            let fence = max(1.5 * (q3 - q1), 2 / accuracy.sampleRate)
            let inside = allWidths.filter { $0 >= q1 - fence && $0 <= q3 + fence }
            if inside.count < allWidths.count, 5 * inside.count >= 4 * allWidths.count {
                widths = inside
                notes.append("\(allWidths.count - inside.count) pulses with outlying widths (broken or joined by collisions) are left out of the pulse width")
            }
        }
        let meanWidth = Statistics.mean(widths)
        let pw: Parameter
        let samplesPerPulse = meanWidth * accuracy.sampleRate
        switch accuracy.pulseWidth(meanWidth, snrDB: snr, riseTime: rise) {
        case let .notMeasurable(reason) where samplesPerPulse > 0 && samplesPerPulse < Self.boundedWidthSamples:
            // Too few samples to measure, but enough to bound: the receive
            // filter only ever widens a pulse, so the true width is at most
            // what was seen plus one sample for where the edges fell.
            let sample = 1 / accuracy.sampleRate
            pw = .measured(MeasuredValue(meanWidth + sample, uncertainty: 0.5 * sample, unit: .seconds, bound: .atMost))
            notes.append(reason + String(format: " (pulses span %.1f samples): the pulse width is an upper bound, not a measurement", samplesPerPulse))
        case let .notMeasurable(reason): pw = .notMeasured(reason: reason)
        case let .measurable(u, _):
            // The edge noise averages down over the pulses; the bias of
            // interpolating a 50% crossing between samples of a filtered
            // edge does not. 0.15 sample is the largest such bias seen
            // against the synthetic truth (GeneratorScoringTests), in samples
            // of the working signal (a narrower channel's smoother edges
            // interpolate no worse).
            let interpolation = edgeInterpolationBias / context.sampleRate
            pw = .measured(MeasuredValue(meanWidth, uncertainty: quadratureSum(max(u / n.squareRoot(), Statistics.standardError(widths)), interpolation),
                                         unit: .seconds))
        }
        let riseParameter: Parameter
        if let rise {
            switch accuracy.riseTime(rise, snrDB: snr) {
            case let .notMeasurable(reason): riseParameter = .notMeasured(reason: reason)
            case let .measurable(u, _):
                riseParameter = .measured(MeasuredValue(rise, uncertainty: max(u / Double(rises.count).squareRoot(), Statistics.standardError(rises)), unit: .seconds))
            }
        } else {
            riseParameter = .notMeasured(reason: snr < 23 ? String(format: "rise time needs 23 dB SNR, have %.1f dB", snr) : "edges faster than a sample")
        }

        // Carrier frequency and pulse-to-pulse spread. Clipped pulses are
        // left out while at least three others remain: clipping adds
        // harmonics that pull the frequency estimate.
        let clippedForFrequency = pulses.filter { $0.clipped == true }.count
        let frequencyPulses = clippedForFrequency > 0 && pulses.count - clippedForFrequency >= 3 ? pulses.filter { $0.clipped != true } : pulses
        // A pulse that overlaps another signal's reads a frequency (and a
        // level) between the two: those that disagree with the rest are left
        // out, since a few of them pull the mean by more than its uncertainty.
        let allFreqs = frequencyPulses.map(\.frequency)
        let typical = Statistics.median(allFreqs)
        let expected = accuracy.frequency(atHz: typical, snrDB: snr, samples: max(2, Int(meanWidth * accuracy.sampleRate))).standard ?? 0
        let agreeing = Statistics.agreeing(allFreqs, floor: 5 * expected)
        let freqs = agreeing.map { allFreqs[$0] }
        if freqs.count < allFreqs.count {
            notes.append("\(allFreqs.count - freqs.count) of \(allFreqs.count) pulses were left out of the frequency: they are off from the rest, probably by overlapping another signal")
        }
        let meanFreq = Statistics.mean(freqs)
        let perPulse = accuracy.frequency(atHz: meanFreq, snrDB: snr, samples: max(2, Int(meanWidth * accuracy.sampleRate))).standard ?? 0
        let ref = accuracy.referenceUncertainty(atHz: meanFreq)
        // Type A within each pulse: the scatter of its segment frequencies
        // about their line (up to 16 segments of at least 8 samples), as a
        // standard error. It catches what the model misses, such as a long
        // pulse whose noise is not white.
        let segments = min(16, Int(meanWidth * accuracy.sampleRate) / 8)
        let withinPulse = segments >= 3 ? Statistics.median(pulses.map(\.frequencyResidual)) / Double(segments).squareRoot() : 0
        let noisePart = max(max(perPulse, withinPulse) / Double(freqs.count).squareRoot(), Statistics.standardError(freqs))
        // Intrapulse FM. The middle of a chirped pulse, whose frequency is
        // the carrier, is only known to within a sample, the same way for
        // every pulse, so averaging does not remove it.
        let chirps = pulses.map(\.chirpRate)
        let chirp = Statistics.median(chirps)
        let chirpU = max(Statistics.standardError(chirps), 1e-9)
        let middle = abs(chirp) >= 2 * chirpU ? abs(chirp) / accuracy.sampleRate / 12.0.squareRoot() : 0
        let fu = quadratureSum(noisePart, ref, middle)
        let spread = Statistics.standardDeviation(freqs)

        // Amplitude. Clipped pulses read low by an unknown amount, so they
        // are left out of the amplitude while at least three others remain.
        // The scan still uses them: a clipped beam top is still the
        // strongest part, so the beam hits and the scan period hold, but the
        // beam's shape (its 3 dB illumination time) does not.
        let clippedCount = pulses.filter { $0.clipped == true }.count
        let unclipped = pulses.filter { $0.clipped != true }
        let levelPulses = clippedCount > 0 && unclipped.count >= 3 ? unclipped : pulses
        if clippedCount > 0 {
            let amplitudeNote = levelPulses.count < pulses.count
                ? "they are left out of the amplitude" : "too many to leave out of the amplitude, which reads low"
            notes.append("\(clippedCount) of \(pulses.count) pulses reached full scale (clipped): \(amplitudeNote); the scan period still holds but the beam shape does not; lower the gain to measure it")
        }
        let amps = levelPulses.map(\.amplitudeDBFS)
        let ampU = accuracy.amplitude(snrDB: snr, samples: max(1, Int(meanWidth * accuracy.sampleRate))).standard ?? 0
        let amplitude = MeasuredValue(Statistics.median(amps), uncertainty: max(ampU / n.squareRoot(), Statistics.standardError(amps)), unit: .dBFS)

        // PRI and duty cycle.
        let toaSigmas = pulses.map { p in
            accuracy.timeOfArrival(snrDB: p.snrDB, riseTime: p.riseTime).standard ?? 1 / accuracy.sampleRate
        }
        var pri = priAnalyzer.analyze(toas: pulses.map(\.timeOfArrival), toaUncertainties: toaSigmas, snrDB: snr,
                                      riseTime: rise, accuracy: accuracy)
        if let p = pri.meanPRI.value, case let .measured(w) = pw {
            let d = w.value / p.value
            pri.dutyCycle = .measured(MeasuredValue(100 * d, uncertainty: 100 * d * quadratureSum(w.standardUncertainty / w.value, p.standardUncertainty / p.value), unit: .percent))
        }

        // Scan from pulse amplitudes.
        let scanPulses = clippedCount > 0 ? pulses : agreeing.map { frequencyPulses[$0] }
        var scan = scanAnalyzer.analyze(times: scanPulses.map(\.timeOfArrival), amplitudesDB: scanPulses.map(\.amplitudeDBFS), observation: context.observation,
                                        amplitudeNoiseDB: ampU, accuracy: accuracy)
        if clippedCount > 0, scan.illuminationTime.value != nil {
            scan.illuminationTime = .notMeasured(reason: "the main beam is clipped (\(clippedCount) pulses at full scale), so its 3 dB width is unknown; lower the gain")
        }

        let first = pulses.map(\.timeOfArrival).min()!
        let last = pulses.map { $0.timeOfArrival + $0.pulseWidth }.max()!
        let active = max(last - first, meanWidth)
        // Duty cycle while active: PW / PRI for a pulse train, otherwise the
        // time on over the whole analysis.
        _ = active
        let occupancy = pri.meanPRI.value.map { meanWidth / $0.value } ?? min(1, widths.reduce(0, +) / context.duration)
        var bandwidth = bandwidthEstimator.measure(spectrum, accuracy: accuracy)
        // A signal as wide as the band goes on past it.
        if case var .measured(occupied) = bandwidth.occupied99, occupied.value >= 0.9 * (context.band.upperBound - context.band.lowerBound) {
            occupied.bound = .atLeast
            bandwidth.occupied99 = .measured(occupied)
            notes.append("the signal fills the analysis band, so its occupied bandwidth is at least the figure given; widen the band to measure it")
        }
        // Spectral width for the impulsive test: the -3 dB bandwidth, or
        // 1 / PW (about a pulse's -4 dB width) when that was not measured.
        let spectralWidth = bandwidth.minus3dB.value?.value ?? 1 / max(meanWidth, 1e-12)
        let features = ShapeFeatures(occupancy: occupancy, pulseCount: pulses.count, medianPulseWidth: Statistics.median(widths),
                                     priPattern: pulses.count >= 3 ? pri.pattern : nil, sweepSpan: 0, sweepFitR2: 0,
                                     bandFraction: spectralWidth / (bandBins * frequencyResolution),
                                     frequencyResolution: frequencyResolution, frameDuration: frameDuration)
        let (family, reason) = classifier.classify(features)
        var report = SignalReport(
            id: 0, family: family, familyReason: reason, firstSeen: first, lastSeen: last,
            centerFrequency: samplesPerPulse < 2
                ? .notMeasured(reason: String(format: "pulses span %.1f samples, too few to estimate a carrier", samplesPerPulse))
                : .measured(MeasuredValue(meanFreq, uncertainty: fu, unit: .hertz)),
            bandwidth: bandwidth,
            power: .measured(amplitude),
            snr: .measured(MeasuredValue(snr, uncertainty: ampU, unit: .decibels)),
            pulses: PulseTrainReport(
                pulseCount: pulses.count, pulseWidth: pw, riseTime: riseParameter, amplitude: .measured(amplitude),
                intrapulseChirpRate: .measured(MeasuredValue(chirp, uncertainty: chirpU, unit: .hertzPerSecond)),
                pulseToPulseFrequencySpread: .measured(MeasuredValue(spread, uncertainty: spread / (2 * max(n - 1, 1)).squareRoot(), unit: .hertz)),
                pri: pri, groupingBasis: basis,
                clippedPulses: pulses.contains { $0.clipped != nil } ? clippedCount : nil
            ),
            scan: scan, possibleSpur: accuracy.isPossibleSpur(atHz: meanFreq), notes: notes
        )
        if family == .burst { report.notes.append("burst lengths are the measured pulse widths") }
        return report
    }

    // MARK: Sweeps and impulses

    func measureSweep<A: AccuracyModeling>(_ group: [Int], detection: EmissionDetector.Result, spectrogram s: Spectrogram,
                                           context: Context, accuracy: A) -> SignalReport {
        let emissions = group.map { detection.emissions[$0] }
        let ridges = emissions.flatMap { sweepPieces($0, spectrogram: s) }.map { piece in
            piece.ridge.map { RidgePoint(time: $0.time, frequency: context.center + $0.frequency, weight: $0.weight) }
        }
        let sweep = sweepAnalyzer.analyze(ridges: ridges, band: context.band, observation: context.observation,
                                          frequencyResolution: s.binWidth, timeResolution: Double(s.hop) / s.sampleRate,
                                          accuracy: accuracy)
        var center: Parameter = .notMeasured(reason: "no sweep extent")
        var notes: [String] = []
        if let lo = sweep.start.value, let hi = sweep.stop.value {
            center = .measured(MeasuredValue(0.5 * (lo.value + hi.value), uncertainty: 0.5 * quadratureSum(lo.standardUncertainty, hi.standardUncertainty),
                                             unit: .hertz))
            if lo.bound != .estimate || hi.bound != .estimate {
                notes.append("the sweep runs past the analysis band, so its center is the center of the part seen")
            }
        }
        let weights = ridges.flatMap { $0.map(\.weight) }
        let noise = Statistics.median(emissions.flatMap { e in e.bins.map { detection.noise[$0] } })
        let peak = Statistics.median(weights)
        let snrDB = 10 * log10(max(peak, 1e-30) / max(noise, 1e-30))
        let fit = emissions.flatMap { sweepPieces($0, spectrogram: s) }.map(\.fit.rSquared)
        let features = ShapeFeatures(occupancy: 0, pulseCount: emissions.count, medianPulseWidth: 0, priPattern: nil,
                                     sweepSpan: sweep.span.value?.value ?? 0, sweepFitR2: Statistics.median(fit),
                                     bandFraction: 0, frequencyResolution: s.binWidth, frameDuration: s.frameDuration)
        let (family, reason) = classifier.classify(features)
        notes.append("power and SNR are per resolution bin along the ridge; a fast sweep spreads over several bins and reads low")
        return SignalReport(
            id: 0, family: family, familyReason: reason,
            firstSeen: emissions.map(\.time.lowerBound).min()!, lastSeen: emissions.map(\.time.upperBound).max()!,
            centerFrequency: center, bandwidth: nil,
            power: .measured(MeasuredValue(10 * log10(max(peak, 1e-30)), uncertainty: 1, unit: .dBFS)),
            snr: .measured(MeasuredValue(snrDB, uncertainty: 1, unit: .decibels)),
            sweep: sweep, possibleSpur: false, notes: notes
        )
    }

    func measureImpulsive(_ group: [Int], detection: EmissionDetector.Result, spectrogram s: Spectrogram, context: Context,
                          bandBins: Double) -> SignalReport {
        let emissions = group.map { detection.emissions[$0] }
        let lengths = emissions.map { Double($0.frameSpan * s.hop) / s.sampleRate }
        let features = ShapeFeatures(occupancy: lengths.reduce(0, +) / context.duration, pulseCount: emissions.count,
                                     medianPulseWidth: Statistics.median(lengths), priPattern: nil, sweepSpan: 0, sweepFitR2: 0,
                                     bandFraction: Statistics.median(emissions.map { Double($0.binSpan) }) / bandBins,
                                     frequencyResolution: s.binWidth, frameDuration: s.frameDuration)
        let (family, reason) = classifier.classify(features)
        return SignalReport(
            id: 0, family: family, familyReason: reason,
            firstSeen: emissions.map(\.time.lowerBound).min()!, lastSeen: emissions.map(\.time.upperBound).max()!,
            centerFrequency: .notMeasured(reason: "impulsive events have no carrier"),
            bandwidth: nil, power: .notMeasured(reason: "impulsive events are shorter than a detection frame"),
            snr: .measured(MeasuredValue(Statistics.median(emissions.map(\.peakSNRDB)), uncertainty: 1, unit: .decibels)),
            notes: ["\(emissions.count) events; timing to within a frame (\(String(format: "%.3g", s.frameDuration)) s)"]
        )
    }

    /// The background of a box, as a multiple of the noise in each bin, and
    /// the signals in it that are on at least four fifths of the time.
    struct SteadyBackground {
        /// At least 1. For a steady signal its mean level, elsewhere the
        /// level of the local noise.
        var ratio: [Double]
        /// The bins of each steady signal.
        var signals: [ClosedRange<Int>]
    }

    /// A steady signal is found where the power stays 6 dB over the noise
    /// four fifths of the time, however many short events cross it, and then
    /// followed outward to where its mean level reaches the local noise.
    func steadyBackground(_ s: Spectrogram, noise: Double, halfWidth: Double) -> SteadyBackground {
        var result = SteadyBackground(ratio: [Double](repeating: 1, count: s.fftSize), signals: [])
        let inside = (0 ..< s.fftSize).filter { abs(s.frequency(ofBin: Double($0))) <= halfWidth }
        guard s.frames >= Self.steadyFrames, noise > 0, let low = inside.first, let high = inside.last else { return result }
        // Per bin, each scaled to read 1 for noise: the lower fifth, the
        // mean without the top tenth (so rare clicks don't count), the mean.
        var lower = result.ratio, trimmed = result.ratio, mean = result.ratio
        let keep = s.frames - s.frames / 10
        for k in low ... high {
            let values = (0 ..< s.frames).map { s[$0, k] }.sorted()
            lower[k] = Double(values[s.frames / 5]) / -log(0.8) / noise
            trimmed[k] = Double(values[..<keep].reduce(0, +)) / Double(keep) / Self.trimmedNoiseMean / noise
            mean[k] = Double(values.reduce(0, +)) / Double(s.frames) / noise
        }
        func smooth(_ x: [Double], _ reach: Int) -> [Double] {
            var y = x
            for k in low ... high {
                let part = x[max(low, k - reach) ... min(high, k + reach)]
                y[k] = part.reduce(0, +) / Double(part.count)
            }
            return y
        }
        let level = smooth(trimmed, 1)
        let sorted = level[low ... high].sorted()
        let edge = 2 * min(max(sorted[sorted.count / 10], 1), 2)

        var runs: [ClosedRange<Int>] = []
        for k in low ... high where lower[k] >= Self.steadyRatio {
            if let last = runs.last, last.upperBound == k - 1 { runs[runs.count - 1] = last.lowerBound ... k } else { runs.append(k ... k) }
        }
        // Outward until the level is down to the noise, or rises again to
        // four times its lowest: the next signal.
        func follow(from start: Int, step: Int) -> Int {
            var lowest = start, k = start
            while (low ... high).contains(k + step), level[k + step] > edge {
                k += step
                if level[k] < level[lowest] { lowest = k }
                if level[k] > 4 * level[lowest] { return lowest }
            }
            return k
        }
        for run in runs {
            let grown = follow(from: run.lowerBound, step: -1) ... follow(from: run.upperBound, step: 1)
            if let last = result.signals.last, last.upperBound >= grown.lowerBound {
                result.signals[result.signals.count - 1] = min(last.lowerBound, grown.lowerBound) ... max(last.upperBound, grown.upperBound)
            } else {
                result.signals.append(grown)
            }
        }
        result.signals = joinShoulders(result.signals, level: level)
        let local = smooth(lower, 3)
        for k in low ... high { result.ratio[k] = max(local[k], 1) }
        for run in result.signals {
            for k in run { result.ratio[k] = max(mean[k], 1) }
        }
        return result
    }

    /// Joins a signal to a much stronger one right beside it when it is only
    /// a shoulder of it, cut off by a notch that an echo leaves in the
    /// spectrum: under a tenth of the power, under half the width, and with
    /// no peak within 6 dB of the other's (a carrier would have one).
    private func joinShoulders(_ signals: [ClosedRange<Int>], level: [Double]) -> [ClosedRange<Int>] {
        func power(_ r: ClosedRange<Int>) -> Double { level[r].reduce(0, +) }
        func isShoulder(_ a: ClosedRange<Int>, of b: ClosedRange<Int>) -> Bool {
            10 * power(a) < power(b) && 2 * a.count < b.count && 4 * (level[a].max() ?? 0) < (level[b].max() ?? 0)
        }
        var joined: [ClosedRange<Int>] = []
        for next in signals {
            if let last = joined.last, next.lowerBound - last.upperBound <= 2, isShoulder(next, of: last) || isShoulder(last, of: next) {
                joined[joined.count - 1] = last.lowerBound ... next.upperBound
            } else {
                joined.append(next)
            }
        }
        return joined
    }

    /// 6 dB over the noise.
    static let steadyRatio = 4.0
    /// Frames needed to tell a steady signal from a passing one.
    static let steadyFrames = 40
    /// Mean of the lower nine tenths of exponential values of mean 1.
    static let trimmedNoiseMean = (1 - 0.1 * (1 + log(10))) / 0.9

    /// True when one or two short sweeps are most likely a swing of the
    /// steady signal beside them: within half its width of it, on for under
    /// a twentieth of the time, and no stronger than all of its power, which
    /// is as much as it can put anywhere. A line has no swing.
    func isSwing(_ sweeps: [Emission], of run: ClosedRange<Int>, power: Double, detection: EmissionDetector.Result, frames: Int) -> Bool {
        guard sweeps.count <= 2, run.count >= Self.swingingBins, 20 * sweeps.reduce(0, { $0 + $1.frameSpan }) <= frames else { return false }
        let reach = run.count / 2
        return sweeps.allSatisfy { e in
            run.lowerBound - reach <= e.bins.lowerBound && e.bins.upperBound <= run.upperBound + reach
                && pow(10, e.peakSNRDB / 10) * (detection.noise[e.bins].max() ?? 0) <= power
        }
    }

    /// Fewest bins of a signal wide enough to swing.
    static let swingingBins = 16

    /// Measures a steady run of bins as one continuous signal.
    func measureSteady<A: AccuracyModeling>(_ run: ClosedRange<Int>, noiseDensity density: Double, spectrogram s: Spectrogram,
                                            work: [Float], context: Context, accuracy: A) -> SignalReport? {
        let low = s.frequency(ofBin: Double(run.lowerBound) - 0.5), high = s.frequency(ofBin: Double(run.upperBound) + 0.5)
        let offset = 0.5 * (low + high)
        let width = min((high - low) + 6 * s.binWidth, max(2 * s.binWidth, 2 * (0.5 * s.sampleRate - abs(offset))))
        guard let channel = Channel(from: work, sampleRate: s.sampleRate, offset: offset, bandwidth: width,
                                    decimation: max(1, Int(s.sampleRate / (2.5 * width)))) else { return nil }
        guard let spectrum = channelSpectrum(channel, noiseDensity: density, center: context.center + offset) else { return nil }
        let acc = accuracy.withSampleRate(channel.sampleRate)
        var report = measureContinuous(channel: channel, channelNoise: density * channel.noiseBandwidth, offset: context.center + offset,
                                       spectrum: spectrum, context: context, occupancy: 1, accuracy: acc,
                                       frameDuration: s.frameDuration, notes: [])
        if let line = lineReport(report, spectrum: spectrum, accuracy: acc, noiseUncertaintyDB: context.noiseUncertaintyDB) { return line }
        report.bandwidth = weakBandwidth(spectrum, accuracy: acc)
        return report
    }

    /// The width of a signal whose edges sink into the noise. Its 99% width
    /// comes out too narrow, by a factor that grows as it gets weaker: with
    /// edges that fall off evenly in dB, 99% of the power needs about 20 dB
    /// from peak to edge, and simulated FM stations need 26. The missing
    /// part goes into the uncertainty, less of it for a block with steep
    /// edges, whose width at -3 dB is already most of the whole. With that
    /// said openly, a weaker signal can be given a width too.
    func weakBandwidth(_ spectrum: PowerSpectrum, accuracy: some AccuracyModeling) -> BandwidthMeasurement {
        var estimator = bandwidthEstimator
        estimator.occupiedMinimumSNRDB = Self.weakWidthMinimumSNRDB
        var result = estimator.measure(spectrum, accuracy: accuracy)
        guard var width = result.occupied99.value, width.bound == .estimate, result.peakSNRDB < Self.wholeWidthSNRDB else { return result }
        let missing = width.value * (Self.wholeWidthSNRDB / result.peakSNRDB - 1)
        let steepness = min(max((result.minus3dB.value?.value ?? 0) / width.value, 0), 1)
        width.standardUncertainty = quadratureSum(width.standardUncertainty, 0.7 * (1 - steepness) * missing)
        result.occupied99 = .measured(width)
        return result
    }

    /// Peak over the noise, in one bin, that a width needs, and from which
    /// the noise hides nothing of it, dB.
    static let weakWidthMinimumSNRDB = 6.0, wholeWidthSNRDB = 26.0

    /// The report for a signal that fills only a small part of its channel,
    /// such as a carrier: its own few bins are measured against the noise
    /// beside them. Over the whole channel the SNR would say more about the
    /// channel's width than about the line. Nil for a wider signal.
    func lineReport(_ report: SignalReport, spectrum: PowerSpectrum, accuracy: some AccuracyModeling, noiseUncertaintyDB: Double) -> SignalReport? {
        let floor = Statistics.median(spectrum.power)
        guard floor > 0, spectrum.power.count >= 32, let peak = spectrum.power.indices.max(by: { spectrum.power[$0] < spectrum.power[$1] }),
              spectrum.power[peak] > 4 * floor else { return nil }
        let edge = floor * (1 + 4 / Double(max(spectrum.averages, 1)).squareRoot())
        var first = peak, last = peak
        while first > 0, spectrum.power[first - 1] > edge { first -= 1 }
        while last < spectrum.power.count - 1, spectrum.power[last + 1] > edge { last += 1 }
        guard 4 * (last - first + 1) < spectrum.power.count else { return nil }
        // Strong sidebands beside a carrier belong to it: not a lone line.
        let all = spectrum.power.reduce(0) { $0 + max($1 - floor, 0) }
        let own = spectrum.power[first ... last].reduce(0) { $0 + $1 - floor }
        let ripple = 0.5 * floor * Double(spectrum.power.count) / Double(max(spectrum.averages, 1)).squareRoot()
        guard own > 0, all - own < 0.1 * own + 2 * ripple else { return nil }

        let lo = max(0, first - 2), hi = min(spectrum.power.count - 1, last + 2)
        let part = PowerSpectrum(power: Array(spectrum.power[lo ... hi]), noise: [Double](repeating: floor, count: hi - lo + 1),
                                 firstFrequency: spectrum.frequency(ofBin: Double(lo)), binWidth: spectrum.binWidth,
                                 resolutionBandwidth: spectrum.resolutionBandwidth, averages: spectrum.averages)
        var line = report
        line.shapeName = "carrier"
        let bandwidth = bandwidthEstimator.measure(part, accuracy: accuracy)
        line.bandwidth = bandwidth
        if let centroid = bandwidth.centroid.value { line.centerFrequency = .measured(centroid) }
        // A tone adds up to its power times the window's noise bandwidth in
        // bins; noise reads `floor` in each resolution bandwidth.
        let power = own / Spectrogram.hannENBW
        let width = max(bandwidth.occupied99.value?.value ?? spectrum.resolutionBandwidth, spectrum.resolutionBandwidth)
        let noise = floor * width / spectrum.resolutionBandwidth
        let u = report.power.value?.standardUncertainty ?? noiseUncertaintyDB
        line.power = .measured(MeasuredValue(10 * log10(power), uncertainty: u, unit: .dBFS))
        line.snr = .measured(MeasuredValue(10 * log10(power / noise), uncertainty: quadratureSum(u, noiseUncertaintyDB), unit: .decibels))
        return line
    }

    /// True when the pulses are as short as a band this wide can show them
    /// (up to 4 of its response times), so their own width is unknown.
    static func isUnresolved(_ pulses: [PulseDescriptor], bandwidth: Double) -> Bool {
        bandwidth > 0 && Statistics.median(pulses.map(\.pulseWidth)) <= 4 / bandwidth
    }

    /// True for a pulse train with a pattern that chance would not give:
    /// a few intervals can look alike, and random ones look jittered.
    public static func isRegular(_ report: SignalReport) -> Bool {
        guard let pulses = report.pulses else { return false }
        switch pulses.pri.pattern {
        case .constant: return pulses.pulseCount >= 5
        case .stagger, .dwellSwitch, .sliding: return pulses.pulseCount >= 12
        case .jitter: return pulses.pulseCount >= 20
        case .irregular: return false
        }
    }

    /// The highest peak that noise alone is likely to reach, dB over its
    /// mean: its power is exponentially distributed, and about
    /// `bandwidth * duration` independent values are looked at. 1 dB is
    /// added for a noise level that was measured a little low.
    static func noisePeakDB(bandwidth: Double, duration: Double) -> Double {
        10 * log10(log(max(bandwidth * duration, 100))) + 1
    }

    /// Clicks reported as one source without a carrier or a width.
    func impulseNoise(_ measured: SignalReport, count: Int) -> SignalReport {
        var report = measured
        report.family = .impulsive
        report.familyReason = "\(count) short \(count == 1 ? "click" : "clicks") across the whole band, at irregular times"
        report.centerFrequency = .notMeasured(reason: "impulsive events have no carrier")
        report.bandwidth = nil
        return report
    }

    // MARK: Helpers

    /// True when sorted `times` holds a value within `tolerance` of `t`.
    static func hasTime(near t: Double, within tolerance: Double, in times: [Double]) -> Bool {
        let first = firstIndex(in: times, atLeast: t - tolerance)
        return first < times.count && times[first] <= t + tolerance
    }

    /// Index of the first of `sorted` that is `value` or more (its count
    /// when none is).
    private static func firstIndex(in sorted: [Double], atLeast value: Double) -> Int {
        var lo = 0, hi = sorted.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if sorted[mid] < value { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Folds away groups that are spectral images of another emitter's
    /// pulses: at least half of the group's pulses (three or more) lie
    /// inside pulses of groups with more total on-time, within a margin of
    /// half the pulse width, at least 0.25 µs and at most 2 µs. The margin
    /// scales with the width so that a second carrier sent a few µs after a
    /// short pulse (frequency diversity, as airport radars use) is not
    /// taken for an image of the first.
    /// By chance, a pulse lands inside another emitter's pulses at about
    /// that emitter's duty cycle (a few per cent for a radar).
    /// A phase-coded pulse seen away from its carrier breaks into pieces at
    /// other frequencies (alternating Barker chips put a line at half the
    /// chip rate either side), each piece inside the whole pulse in time.
    /// Separate emitters do not keep landing inside each other's pulses.
    /// Returns the groups kept and, for each, a note on what was folded.
    func foldImages(_ groups: [PulseGrouper.Group], pulses: [PulseDescriptor]) -> ([PulseGrouper.Group], [[String]]) {
        // Largest total on-time first (pulse count times median width).
        let onTime = groups.map { g in Double(g.pulses.count) * Statistics.median(g.pulses.map { pulses[$0].pulseWidth }) }
        let order = groups.indices.sorted { onTime[$0] > onTime[$1] }
        var keptOrder: [Int] = []
        // Pulse windows of every kept group, sorted by start, with the group.
        var windows: [(start: Double, end: Double, group: Int)] = []
        var folded: [Int: [String]] = [:]
        for gi in order {
            let g = groups[gi]
            var hits: [Int: Int] = [:]
            if g.pulses.count >= 3 {
                for i in g.pulses {
                    let t = pulses[i].timeOfArrival
                    var lo = 0, hi = windows.count
                    while lo < hi {
                        let mid = (lo + hi) / 2
                        if windows[mid].start <= t { lo = mid + 1 } else { hi = mid }
                    }
                    // The latest windows starting at or before t; widths are
                    // short, so a few steps back are enough.
                    var j = lo - 1
                    while j >= 0, j >= lo - 8 {
                        if windows[j].end >= t {
                            hits[windows[j].group, default: 0] += 1
                            break
                        }
                        j -= 1
                    }
                }
            }
            let total = hits.values.reduce(0, +)
            // Or: the group fills the missed-pulse slots of a larger emitter
            // (pulses its own channel lost, found off-center in another).
            var slotParent: Int?
            if 2 * total < g.pulses.count, g.pulses.count >= 3 {
                let f = Statistics.median(g.pulses.map { pulses[$0].frequency })
                let w = Statistics.median(g.pulses.map { pulses[$0].pulseWidth })
                for k in keptOrder where groups[k].pulses.count >= 10 * g.pulses.count {
                    let pf = Statistics.median(groups[k].pulses.map { pulses[$0].frequency })
                    let pw = Statistics.median(groups[k].pulses.map { pulses[$0].pulseWidth })
                    guard abs(f - pf) <= 2 / pw, abs(w - pw) <= 0.5 * pw else { continue }
                    let times = groups[k].pulses.map { pulses[$0].timeOfArrival }.sorted()
                    let filled = g.pulses.filter { Self.fillsSlot(pulses[$0].timeOfArrival, of: times) }.count
                    if 5 * filled >= 4 * g.pulses.count {
                        slotParent = k
                        break
                    }
                }
            }
            if let parent = slotParent {
                let f = Statistics.median(g.pulses.map { pulses[$0].frequency })
                folded[parent, default: []].append(String(format: "%d pulses at %.6f MHz fill this emitter's missed-pulse slots: its own pulses, measured off-center in a neighboring channel",
                                                          g.pulses.count, f / 1e6))
                continue
            }
            if let best = hits.max(by: { $0.value < $1.value }), 2 * total >= g.pulses.count {
                let parent = best.key
                let f = Statistics.median(g.pulses.map { pulses[$0].frequency })
                folded[parent, default: []].append(String(format: "%d pulses at %.6f MHz fall inside this emitter's pulses: a spectral image (for example of a phase code), not a separate emitter",
                                                          g.pulses.count, f / 1e6))
                continue
            }
            keptOrder.append(gi)
            windows += g.pulses.map { i -> (start: Double, end: Double, group: Int) in
                let margin = Self.imageMargin(width: pulses[i].pulseWidth)
                return (pulses[i].timeOfArrival - margin, pulses[i].timeOfArrival + pulses[i].pulseWidth + margin, gi)
            }
            windows.sort { $0.start < $1.start }
        }
        let kept = keptOrder.sorted()
        return (kept.map { groups[$0] }, kept.map { folded[$0] ?? [] })
    }

    /// How far outside a pulse an image of it may start: half its width,
    /// from 0.25 µs to 2 µs.
    static func imageMargin(width: Double) -> Double {
        min(2e-6, max(0.5 * width, 0.25e-6))
    }

    /// True when `t` falls on a missed pulse of the train with sorted
    /// `times`: between two of its pulses, a whole number (one or more) of
    /// the local PRI (median of up to three intervals before) after the
    /// earlier one, to within 2% of the PRI or 5 µs.
    static func fillsSlot(_ t: Double, of times: [Double]) -> Bool {
        var lo = 0, hi = times.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if times[mid] <= t { lo = mid + 1 } else { hi = mid }
        }
        let i = lo - 1
        guard i >= 1, i + 1 < times.count else { return false }
        let previous = (max(1, i - 2) ... i).map { times[$0] - times[$0 - 1] }
        let local = Statistics.median(previous)
        guard local > 0 else { return false }
        let ratio = (t - times[i]) / local
        let n = ratio.rounded()
        return n >= 1 && times[i + 1] - t >= 0.5 * local && abs(ratio - n) * local <= max(5e-6, 0.02 * local)
    }

    /// Folds groups of one or two pulses into a group of at least ten whose
    /// pulse width is within 25% and whose frequency is within half the
    /// pulse's main lobe (2 / PW). Such stragglers are weak pulses whose
    /// frequency estimate is too noisy for the grouper's tolerance, for
    /// example at the edge of a scanning beam.
    /// Groups of any size made mostly of clipped pulses are folded the same
    /// way: clipping adds harmonics that pull a pulse's frequency estimate
    /// by tens of kHz, so the top of a clipped main beam splits off from
    /// the rest of its emitter.
    func foldStragglers(_ groups: [PulseGrouper.Group], pulses: [PulseDescriptor]) -> [PulseGrouper.Group] {
        func mostlyClipped(_ g: PulseGrouper.Group) -> Bool {
            2 * g.pulses.filter { pulses[$0].clipped == true }.count >= g.pulses.count
        }
        func straggler(_ g: PulseGrouper.Group) -> Bool { g.pulses.count < 3 || mostlyClipped(g) }
        var result = groups.filter { !straggler($0) }
        let big = result.indices.filter { result[$0].pulses.count >= 10 }
        let stats = big.map { i -> (f: Double, w: Double) in
            (Statistics.median(result[i].pulses.map { pulses[$0].frequency }), Statistics.median(result[i].pulses.map { pulses[$0].pulseWidth }))
        }
        for g in groups where straggler(g) {
            let f = Statistics.median(g.pulses.map { pulses[$0].frequency })
            let w = Statistics.median(g.pulses.map { pulses[$0].pulseWidth })
            let match = zip(big, stats).filter { _, s in abs(s.w - w) <= 0.25 * s.w && abs(s.f - f) <= 2 / max(s.w, 1e-9) }
                .min { abs($0.1.f - f) < abs($1.1.f - f) }
            if let (i, _) = match {
                result[i].pulses = (result[i].pulses + g.pulses).sorted { pulses[$0].timeOfArrival < pulses[$1].timeOfArrival }
            } else {
                result.append(g)
            }
        }
        return result
    }

    /// Mean spectrum over `frames`, for `bins` plus a margin each side, in
    /// absolute frequency.
    /// A fine-resolution spectrum of a continuous signal from its own
    /// channel: about 256 bins across the channel (at least 8 frames
    /// averaged), over the channel's passband, with the channel's noise
    /// density as the floor. The detection spectrogram's ~1 kHz bins are
    /// too coarse for a narrow signal's occupied bandwidth.
    func channelSpectrum(_ channel: Channel, noiseDensity: Double, center: Double) -> PowerSpectrum? {
        var n = 256
        while n < 16384, channel.sampleRate / Double(n) > channel.bandwidth / 256 { n *= 2 }
        while n > 256, channel.count < 4 * n + n / 2 { n /= 2 }
        guard let spec = Spectrogram(samples: channel.samples, sampleRate: channel.sampleRate, fftSize: n, hop: n / 2) else { return nil }
        let half = Int((0.5 * channel.bandwidth / spec.binWidth).rounded(.down))
        let lo = max(0, n / 2 - half), hi = min(n - 1, n / 2 + half)
        var power = [Double](repeating: 0, count: hi - lo + 1)
        for f in 0 ..< spec.frames {
            for k in lo ... hi { power[k - lo] += Double(spec[f, k]) }
        }
        let binNoise = noiseDensity * Spectrogram.hannENBW * spec.binWidth
        return PowerSpectrum(power: power.map { $0 / Double(spec.frames) }, noise: [Double](repeating: binNoise, count: power.count),
                             firstFrequency: center + spec.frequency(ofBin: Double(lo)), binWidth: spec.binWidth,
                             resolutionBandwidth: spec.resolutionBandwidth, averages: spec.frames)
    }

    func averagedSpectrum(_ s: Spectrogram, noise: [Double], frames: [Int], bins: ClosedRange<Int>, margin: Int, context: Context) -> PowerSpectrum {
        let lo = max(0, bins.lowerBound - margin), hi = min(s.fftSize - 1, bins.upperBound + margin)
        var power = [Double](repeating: 0, count: hi - lo + 1)
        for f in frames {
            for k in lo ... hi { power[k - lo] += Double(s[f, k]) }
        }
        let m = Double(max(frames.count, 1))
        return PowerSpectrum(power: power.map { $0 / m }, noise: Array(noise[lo ... hi]),
                             firstFrequency: context.center + s.frequency(ofBin: Double(lo)), binWidth: s.binWidth,
                             resolutionBandwidth: s.resolutionBandwidth, averages: frames.count)
    }

    /// Mean spectrum over the frames that hold `pulses`, over the pulses'
    /// frequency range plus their main lobe (4 / PW) each side, as far as
    /// the band goes: past its edges there is only the filter's skirt.
    func pulseSpectrum(_ pulses: [PulseDescriptor], spectrogram s: Spectrogram, noise: [Double], context: Context) -> PowerSpectrum {
        var frames = Set<Int>()
        for p in pulses {
            let first = Int(((p.timeOfArrival - s.startTime) * s.sampleRate - Double(s.fftSize)) / Double(s.hop)) + 1
            let last = Int(((p.timeOfArrival + p.pulseWidth - s.startTime) * s.sampleRate) / Double(s.hop))
            let lo = max(0, first), hi = min(s.frames - 1, last)
            if lo <= hi { for f in lo ... hi { frames.insert(f) } }
        }
        let width = Statistics.median(pulses.map(\.pulseWidth))
        let lobe = 4 / max(width, 1e-9)
        let bottom = context.band.lowerBound - context.center, top = context.band.upperBound - context.center
        let from = min(max(pulses.map(\.frequency).min()! - context.center - lobe, bottom), top)
        let to = max(min(pulses.map(\.frequency).max()! - context.center + lobe, top), bottom)
        let lo = from / s.binWidth + Double(s.fftSize / 2), hi = to / s.binWidth + Double(s.fftSize / 2)
        let first = min(s.fftSize - 1, max(0, Int(lo.rounded(.down))))
        let bins = first ... max(first, min(s.fftSize - 1, Int(hi.rounded(.up))))
        return averagedSpectrum(s, noise: noise, frames: frames.sorted(), bins: bins, margin: from > bottom && to < top ? 3 : 0, context: context)
    }

    func centroidParameter<A: AccuracyModeling>(_ spectrum: PowerSpectrum, accuracy: A) -> Parameter {
        bandwidthEstimator.measure(spectrum, accuracy: accuracy).centroid
    }
}
