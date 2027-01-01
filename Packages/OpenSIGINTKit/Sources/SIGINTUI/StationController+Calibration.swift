// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Signal chains, the component library, the frequency reference and level
// calibrations, as the Calibration window edits them. Everything is saved in
// the profile folder (Application Support), never in the repository.
#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTProfiles

extension StationController {
    // MARK: Loading

    /// Reloads the library, chains and calibrations, and works out which
    /// apply to the displayed channel.
    public func refreshCalibration() {
        components = (try? profileStore.components()) ?? []
        chains = (try? profileStore.chains()) ?? []
        levelCalibrations = (try? profileStore.levelCalibrations()) ?? []
        passbandResponses = (try? profileStore.passbandResponses()) ?? []
        guard let profile = receiver?.profile else {
            activeChain = nil
            activeLevelCalibration = nil
            activePassband = nil
            savedFrequencyReference = nil
            return
        }
        let input = displayedSettings?.inputName
        activeChain = try? profileStore.activeChain(receiverID: profile.id, inputName: input)
        if let saved = try? profileStore.receiver(id: profile.id), saved.frequencyReference != nil {
            savedFrequencyReference = profileStore.resolvedReference(for: saved)
        } else {
            savedFrequencyReference = nil
        }
        if let conditions = calibrationConditions {
            activeLevelCalibration = try? profileStore.bestLevelCalibration(for: conditions)
        } else {
            activeLevelCalibration = nil
        }
        if let settings = displayedSettings {
            let bandwidth = Self.ifBandwidthKHz(settings)
            activePassband = passbandResponses.filter {
                $0.matches(receiverID: profile.id, inputName: settings.inputName, sampleRate: settings.sampleRate, bandwidthKHz: bandwidth)
            }.max { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
        } else {
            activePassband = nil
        }
        if let named = levelCalibrations.filter({ $0.conditions.receiverID == profile.id && $0.unitName != nil })
            .max(by: { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) })?.unitName, guidedRun == nil {
            calibrationUnitName = named
        }
    }

    /// The IF filter width chosen in the driver options, in kHz, or nil
    /// for the automatic choice (which follows the sample rate).
    nonisolated static func ifBandwidthKHz(_ settings: ReceiverSettings) -> Double? {
        settings.driverOptions?["sdrplay.bandwidthKHz"]
    }

    /// The receiver profile with what the user set in the Calibration window
    /// applied: the saved frequency reference and, for a receiver whose
    /// built-in profile has switchable filters, those filters.
    func calibratedProfile(_ profile: ReceiverProfile) -> ReceiverProfile {
        var profile = profile
        if let savedFrequencyReference { profile.frequencyReference = savedFrequencyReference }
        if profile.switchableFilters == nil, profile.id == ReceiverProfile.rspduo.id {
            profile.switchableFilters = ReceiverProfile.rspduo.switchableFilters
        }
        if profile.frequencyReference == nil, profile.id == ReceiverProfile.rspduo.id {
            profile.frequencyReference = ReceiverProfile.rspduo.frequencyReference
        }
        return profile
    }

    /// The conditions a level calibration must match for the displayed
    /// channel; nil without a receiver or with AGC on.
    public var calibrationConditions: CalibrationConditions? {
        guard let profile = receiver?.profile, let settings = displayedSettings else { return nil }
        return CalibrationConditions(receiverID: profile.id, chainID: activeChain?.id, settings: settings)
    }

    /// The whole path for the displayed channel.
    public var chainAnalysis: ChainAnalysis? {
        guard let profile = activeProfile, let settings = displayedSettings else { return nil }
        return ChainAnalysis(chain: activeChain, receiver: profile, settings: settings, antenna: activeAntenna)
    }

    /// Accuracy model with the chain and level calibration, for the displayed channel.
    public var calibratedAccuracy: AccuracyModel? {
        guard let profile = activeProfile, let settings = displayedSettings else { return nil }
        return AccuracyModel(receiver: profile, settings: settings, antenna: activeAntenna, chain: activeChain,
                             levelCalibration: activeLevelCalibration)
    }

    /// dBFS to dBm at the antenna terminals at a frequency, from the active
    /// level calibration and chain; nil without a calibration.
    public func antennaLevelOffset(atHz frequency: Double) -> Double? {
        calibratedAccuracy?.antennaDBm(fromDBFS: 0, atHz: frequency)
    }

    /// dBFS to dBm at the plane chosen in `levelPlane`, at a frequency: from
    /// a Calibration-menu level calibration through the chain, or else the
    /// receiver profile's older amplitude calibration (made at the receiver
    /// input) with the chain's correction (and the antenna's mismatch loss,
    /// with `.s1p` data) added for the antenna plane. A measured passband
    /// response adds back the roll-off near the edges of the sampled band.
    /// nil without a calibration, or with the gain not fixed.
    public func calibratedLevelOffset(atHz frequency: Double) -> Double? {
        guard let offset = uncorrectedLevelOffset(atHz: frequency) else { return nil }
        return offset + passbandCorrectionDB(atHz: frequency)
    }

    private func uncorrectedLevelOffset(atHz frequency: Double) -> Double? {
        if let offset = calibratedAccuracy?.dBm(fromDBFS: 0, atHz: frequency, at: levelPlane) { return offset }
        guard let profile = receiver?.profile,
              let legacy = BackgroundSurvey.calibrationOffset(receiver: profile, settings: displayedSettings, at: frequency)
        else { return nil }
        guard levelPlane == .antennaTerminals else { return legacy }
        return legacy + (chainAnalysis?.antennaCorrectionDB(atHz: frequency) ?? 0)
    }

    /// dB to add at a frequency for the receiver's band-edge roll-off, from
    /// the measured passband response for the current sample rate; 0
    /// without one or outside the sampled band.
    public func passbandCorrectionDB(atHz frequency: Double) -> Double {
        guard let response = activePassband, let center = displayedSettings?.centerFrequencyHz else { return 0 }
        return response.correctionDB(offsetHz: frequency - center) ?? 0
    }

    /// The unit of calibrated levels, naming the plane: "dBm at antenna"
    /// or "dBm at RX input".
    public var calibratedLevelUnit: String {
        levelPlane == .antennaTerminals ? "dBm at antenna" : "dBm at RX input"
    }

    /// Field strength in dBµV/m for a reading, when levels are at the
    /// antenna and its profile has an antenna factor at that frequency.
    public func fieldStrength(dBFS: Double, atHz frequency: Double) -> Double? {
        guard levelPlane == .antennaTerminals, let antenna = activeAntenna,
              let offset = calibratedLevelOffset(atHz: frequency) else { return nil }
        return antenna.fieldStrengthDBuVPerMeter(fromDBm: dBFS + offset, atHz: frequency)
    }

    /// A spectrum or marker level as text: dBm at the chosen plane when a
    /// calibration applies at that frequency ("-87.3 dBm @ant"), with the
    /// field strength when the antenna has an antenna factor, else dBFS.
    public func levelText(dBFS: Double, atHz frequency: Double) -> String {
        guard let offset = calibratedLevelOffset(atHz: frequency) else { return String(format: "%.1f dBFS", dBFS) }
        var text = String(format: "%.1f %@", dBFS + offset, levelPlane == .antennaTerminals ? "dBm @ant" : "dBm @RX")
        if let field = fieldStrength(dBFS: dBFS, atHz: frequency) { text += String(format: ", %.1f dBµV/m", field) }
        return text
    }

    /// A short tag for the spectrum's corner saying where readouts are
    /// referred, or nil when levels are plain dBFS.
    public var levelPlaneTag: String? {
        guard let center = displayedSettings?.centerFrequencyHz, calibratedLevelOffset(atHz: center) != nil else { return nil }
        return levelPlane == .antennaTerminals ? "Readouts at antenna" : "Readouts at RX input"
    }

    /// Stopbands to shade across a span, nil-safe.
    public func stopbands(in span: ClosedRange<Double>) -> [ShadedStopband] {
        guard shadeStopbands, let path = chainAnalysis, span.upperBound > span.lowerBound else { return [] }
        return path.stopbands(in: FrequencyRange(lowerHz: span.lowerBound, upperHz: span.upperBound))
    }

    // MARK: Receiver filters

    /// The receiver's switchable filters (such as the RSPduo's broadcast
    /// notches) that work on a channel's selected input. Filters for other
    /// inputs are left out: the receiver cannot switch them in there.
    public func switchableFilters(forChannel channel: Int) -> [ReceiverFilter] {
        guard receiver != nil, let profile = activeProfile, let settings = settings(forChannel: channel) else { return [] }
        return (profile.switchableFilters ?? []).filter { $0.applies(toInput: settings.inputName) }
    }

    public func isFilterOn(_ filter: ReceiverFilter, channel: Int) -> Bool {
        settings(forChannel: channel).map(filter.isOn(in:)) ?? false
    }

    /// Switches a receiver filter in or out. The driver changes it while
    /// streaming, and the chain, the stopband shading, level corrections and
    /// recording metadata follow because they read the same driver option.
    public func setFilter(_ filter: ReceiverFilter, on: Bool, channel: Int) {
        guard isFilterOn(filter, channel: channel) != on else { return }
        updateSettings(forChannel: channel) { settings in
            var options = settings.driverOptions ?? [:]
            options[filter.driverOption] = on ? 1 : 0
            settings.driverOptions = options
        }
        let tuner = channelSettings.count > 1 ? " (tuner \(channel + 1))" : ""
        log("\(filter.name)\(tuner): \(on ? "on" : "off")")
        refreshCalibration()
    }

    // MARK: Components

    public func saveComponent(_ component: ChainComponent) {
        perform { try profileStore.save(component) }
    }

    public func deleteComponent(id: String) {
        perform { try profileStore.deleteComponent(id: id) }
    }

    /// Copies a starter template or a built-in part into the library under
    /// a fresh id.
    @discardableResult
    public func addComponent(from template: ChainComponent) -> ChainComponent {
        var copy = template
        var base = template.id.replacingOccurrences(of: "template-", with: "")
        if BuiltInComponentLibrary.isBuiltInID(base) { base = String(base.dropFirst("lib-".count)) }
        copy.id = Self.uniqueID(base: base,
                                taken: Set(components.map(\.id)))
        copy.name = template.name.replacingOccurrences(of: " (template)", with: "")
        saveComponent(copy)
        return copy
    }

    /// Reads a Touchstone file (`.s2p`, or two ports of an `.s3p`/`.s4p`)
    /// or a CSV into a component's measured response. A file with more than
    /// two ports needs `ports` (see `touchstonePortCount`). Signs that the
    /// data does not suit the part (gain in a passive part, S21 and S12
    /// apart) go to the event log; the component editor shows them too.
    public func importMeasuredResponse(from url: URL, into componentID: String, ports: (input: Int, output: Int)? = nil) {
        perform {
            let text = try Self.readText(url)
            var component = try profileStore.component(id: componentID)
            var measured = try NetworkDataImport.load(text, fileName: url.lastPathComponent, ports: ports)
            measured.date = Date()
            component.measured = measured
            try profileStore.save(component)
            log("Imported \(url.lastPathComponent) into \(component.name)")
            for warning in measured.warnings(for: component.kind) { log("\(component.name): \(warning)") }
        }
    }

    /// The number of ports in a Touchstone file, nil for a CSV or a file
    /// that cannot be read (the import then reports why).
    public func touchstonePortCount(of url: URL) -> Int? {
        guard url.pathExtension.lowercased() != "csv", let text = try? Self.readText(url) else { return nil }
        return try? NetworkDataImport.portCount(text, fileName: url.lastPathComponent)
    }

    // MARK: Antenna match and antenna factor

    /// Reads a one-port `.s1p` sweep as the active antenna's match. With
    /// `deembedding`, the sweep was made through that part of the active
    /// chain (usually the feedline, from its receiver end) and the part is
    /// removed, so the saved match is the antenna's at its feed point.
    public func importAntennaMatch(from url: URL, deembedding componentID: String? = nil) {
        guard var antenna = activeAntenna else {
            errorMessage = "Choose an antenna profile for this input first (sidebar, Radio tab, Receiver)."
            return
        }
        let part = componentID.flatMap { id in activeChain?.stages.first { $0.component.id == id }?.component }
        perform {
            var match = try NetworkDataImport.onePort(try Self.readText(url), fileName: url.lastPathComponent)
            if let part { match = try match.deembedded(through: part) }
            match.date = Date()
            antenna.match = match
            try profileStore.save(antenna)
            log("Imported \(url.lastPathComponent) as the match of \(antenna.name)" + (part.map { ", with \($0.name) removed" } ?? ""))
        }
        refreshAntennas()
    }

    /// The active chain's parts whose phase is known, which an antenna
    /// sweep made through them can be de-embedded from.
    public var deembeddableComponents: [ChainComponent] {
        activeChain?.stages.map(\.component).filter(\.canDeembed) ?? []
    }

    /// Reads a one-port `.s1p` sweep of the receiver input itself as the
    /// active chain's receiver match.
    public func importReceiverMatch(from url: URL) {
        guard var chain = activeChain else {
            errorMessage = "Set up a signal chain for this input first (Signal Chain tab)."
            return
        }
        perform {
            var match = try NetworkDataImport.onePort(try Self.readText(url), fileName: url.lastPathComponent)
            match.date = Date()
            chain.receiverMatch = match
            try profileStore.save(chain)
            log("Imported \(url.lastPathComponent) as the receiver input match of \(chain.name)")
        }
    }

    public func clearReceiverMatch() {
        guard var chain = activeChain else { return }
        chain.receiverMatch = nil
        perform { try profileStore.save(chain) }
    }

    public func clearAntennaMatch() {
        guard var antenna = activeAntenna else { return }
        antenna.match = nil
        perform { try profileStore.save(antenna) }
        refreshAntennas()
    }

    /// Reads a one-port `.s1p` sweep as the active chain's input match
    /// (looking from the antenna end towards the receiver).
    public func importChainInputMatch(from url: URL) {
        guard var chain = activeChain else {
            errorMessage = "Set up a signal chain for this input first (Signal Chain tab)."
            return
        }
        perform {
            var match = try NetworkDataImport.onePort(try Self.readText(url), fileName: url.lastPathComponent)
            match.date = Date()
            chain.inputMatch = match
            try profileStore.save(chain)
            log("Imported \(url.lastPathComponent) as the input match of \(chain.name)")
        }
    }

    public func clearChainInputMatch() {
        guard var chain = activeChain else { return }
        chain.inputMatch = nil
        perform { try profileStore.save(chain) }
    }

    /// Reads a CSV antenna factor table (frequency, dB/m) into the active
    /// antenna's profile.
    public func importAntennaFactor(from url: URL, uncertaintyDB: Double? = nil) {
        guard var antenna = activeAntenna else {
            errorMessage = "Choose an antenna profile for this input first (sidebar, Radio tab, Receiver)."
            return
        }
        perform {
            antenna.antennaFactorDBPerMeter = try AntennaFactorImport.csv(try Self.readText(url))
            antenna.antennaFactorSource = url.lastPathComponent
            antenna.antennaFactorUncertaintyDB = uncertaintyDB
            try profileStore.save(antenna)
            log("Imported antenna factor \(url.lastPathComponent) into \(antenna.name)")
        }
        refreshAntennas()
    }

    public func clearAntennaFactor() {
        guard var antenna = activeAntenna else { return }
        antenna.antennaFactorDBPerMeter = []
        antenna.antennaFactorSource = nil
        perform { try profileStore.save(antenna) }
        refreshAntennas()
    }

    /// A file's text: UTF-8, or Latin-1 for older analyzer software.
    nonisolated static func readText(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        if let text = String(data: data, encoding: .utf8) { return text }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Chains

    public func saveChain(_ chain: SignalChain) {
        perform { try profileStore.save(chain) }
    }

    public func deleteChain(id: String) {
        perform { try profileStore.deleteChain(id: id) }
    }

    /// A new, empty chain for the displayed channel's input, put in use.
    @discardableResult
    public func newChain(name: String) -> SignalChain? {
        let profile = receiver?.profile
        let chain = SignalChain(id: Self.uniqueID(base: "chain", taken: Set(chains.map(\.id))), name: name,
                                receiverID: profile?.id, inputName: displayedSettings?.inputName, antennaID: activeAntenna?.id)
        saveChain(chain)
        useChain(id: chain.id)
        return chain
    }

    /// Puts a chain (or none) in front of the displayed channel's input.
    public func useChain(id: String?) {
        guard let profile = receiver?.profile else {
            errorMessage = "Open a receiver to choose the chain on its input."
            return
        }
        let input = displayedSettings?.inputName
        perform {
            var assignments = try profileStore.chainAssignments()
            assignments.assign(chainID: id, receiverID: profile.id, inputName: input)
            try profileStore.save(assignments)
            let name = id.flatMap { id in chains.first { $0.id == id }?.name } ?? "none"
            log("Signal chain on \(input ?? "the input"): \(name)")
        }
    }

    /// Adds a library component to the end of a chain (just before the receiver).
    public func append(componentID: String, toChain chainID: String) {
        guard var chain = chains.first(where: { $0.id == chainID }),
              let component = components.first(where: { $0.id == componentID }) else { return }
        chain.stages.append(ChainStage(component: component))
        saveChain(chain)
    }

    // MARK: Frequency reference

    /// Saves a frequency reference for the open receiver. It applies to
    /// measurements at once and to the receiver profile from then on.
    public func setFrequencyReference(_ reference: FrequencyReference) {
        guard let current = receiver?.profile else {
            errorMessage = "Open a receiver to set its frequency reference."
            return
        }
        perform {
            var profile = (try? profileStore.receiver(id: current.id)) ?? current
            profile.frequencyReference = reference
            try profileStore.save(profile)
            log("Frequency reference: \(reference.label)")
        }
    }

    /// The frequency reference in force for the open receiver.
    public var currentFrequencyReference: FrequencyReference? {
        activeProfile.map { profileStore.resolvedReference(for: $0) }
    }

    /// Records a ppm correction from a known signal, measured with no
    /// correction applied.
    public func applyPPMCorrection(signal: KnownReferenceSignal, measuredFrequencyHz: Double, estimatorUncertaintyHz: Double) {
        guard var reference = currentFrequencyReference else {
            errorMessage = "Open a receiver to correct its frequency."
            return
        }
        let correction = PPMCorrection.measure(against: signal, measuredFrequencyHz: measuredFrequencyHz,
                                               estimatorUncertaintyHz: estimatorUncertaintyHz)
        reference.correction = correction
        setFrequencyReference(reference)
        log(String(format: "Frequency correction %+.3f ppm against %@", correction.offsetPPM, signal.name))
    }

    public func clearPPMCorrection() {
        guard var reference = currentFrequencyReference else { return }
        reference.correction = nil
        setFrequencyReference(reference)
    }

    // MARK: Level calibration

    public func saveLevelCalibration(_ calibration: LevelCalibration) {
        perform {
            try profileStore.save(calibration)
            log("Level calibration saved: \(calibration.tier.label)")
        }
    }

    public func deleteLevelCalibration(id: UUID) {
        perform { try profileStore.deleteLevelCalibration(id: id) }
    }

    /// Checks a calibrated floor (dBFS per hertz at a frequency) against
    /// ITU-R P.372; nil without a level calibration.
    public func radioNoiseCheck(floorDBFSPerHz: Double, atHz frequency: Double) -> RadioNoiseCheck? {
        guard let offset = antennaLevelOffset(atHz: frequency) else { return nil }
        let nf = chainAnalysis?.systemNoiseFigureDB(atHz: frequency)
        return RadioNoiseCheck.check(frequencyHz: frequency, measuredDBmPerHz: floorDBFSPerHz + offset, systemNoiseFigureDB: nf)
    }

    // MARK: Helpers

    private func perform(_ work: () throws -> Void) {
        do {
            try work()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        refreshCalibration()
    }

    nonisolated static func uniqueID(base: String, taken: Set<String>) -> String {
        let clean = String(base.lowercased().map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "-" })
        let stem = clean.isEmpty ? "item" : clean
        if !taken.contains(stem) { return stem }
        var n = 2
        while taken.contains("\(stem)-\(n)") { n += 1 }
        return "\(stem)-\(n)"
    }
}

extension ReceiverFilter {
    /// Tooltip for the filter's switch: what it rejects (the deepest
    /// datasheet figure per region) and what turning it on costs.
    public var switchHelp: String {
        var deepest: [String: Stopband] = [:]
        var order: [String] = []
        for band in stopbands {
            let label = band.label ?? name
            if deepest[label] == nil { order.append(label) }
            if band.rejectionDB > (deepest[label]?.rejectionDB ?? -1) { deepest[label] = band }
        }
        let parts: [String] = order.compactMap { label in
            // Skirts of a few dB (the FM notch on 2 m) are not what it is for.
            guard let band = deepest[label], band.rejectionDB >= 10 else { return nil }
            let low = FrequencyFormatting.string(hertz: band.range.lowerHz)
            let high = FrequencyFormatting.string(hertz: band.range.upperHz)
            return "\(label) more than \(Int(band.rejectionDB.rounded())) dB from \(low) to \(high)"
        }
        var text = "Built-in notch filter. Rejects " + parts.joined(separator: "; ") + " (datasheet minimums)."
        text += " Turn it on when strong broadcast stations overload the receiver; signals in the stopband are lost."
        text += " When on, the stopband is shaded on the spectrum and counted in the signal chain."
        return text
    }
}
#endif
