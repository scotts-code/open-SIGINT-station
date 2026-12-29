// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Needs only Observation, so it builds and is tested on Linux; the views
// are Apple-only.
#if canImport(Observation)
import Foundation
import Observation
import SIGINTPropagation

/// Propagation context for the station: the settings, the fetched space
/// weather and ionosonde values, and the refresh loop. Nothing is
/// downloaded until the user turns it on.
@MainActor
@Observable
public final class PropagationController {
    public var settings: PropagationSettings {
        didSet { if settings != oldValue { settingsChanged(from: oldValue) } }
    }
    public private(set) var archive = PropagationArchive()
    public private(set) var status: [PropagationFeed: FeedStatus] = [:]
    public private(set) var isRefreshing = false
    public private(set) var lastRefresh: Date?

    /// Called with each new flare or storm worth logging.
    @ObservationIgnored public var onAlert: ((PropagationAlert) -> Void)?
    @ObservationIgnored let service: PropagationService
    @ObservationIgnored let settingsURL: URL?
    @ObservationIgnored private var loop: Task<Void, Never>?
    /// How often the loop asks the service what is due. The service decides
    /// what is actually downloaded.
    @ObservationIgnored var tick: Duration = .seconds(60)

    /// - Parameters:
    ///   - directory: the session folder in Application Support; nil keeps
    ///     everything in memory (tests).
    ///   - transport: the downloader, a stand-in in tests.
    public init(directory: URL?, transport: any FeedTransport = URLSessionTransport()) {
        settingsURL = directory?.appendingPathComponent("propagation.json")
        service = PropagationService(cacheURL: directory?.appendingPathComponent("propagation-cache.json"), transport: transport)
        settings = settingsURL.flatMap { url in
            (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(PropagationSettings.self, from: $0) }
        } ?? PropagationSettings()
        let service = service
        Task { [weak self] in
            let snapshot = await service.snapshot()
            self?.apply(snapshot)
            self?.startIfEnabled()
        }
    }

    // MARK: Control

    /// Fetches what is due now. With `force` (Refresh Now) every feed is
    /// fetched unless it was fetched in the last minute.
    public func refresh(force: Bool = false) async {
        guard settings.enabled, !isRefreshing else { return }
        isRefreshing = true
        let snapshot = await service.refresh(settings: settings, now: Date(), force: force)
        isRefreshing = false
        lastRefresh = Date()
        apply(snapshot)
        if settings.logAlerts { snapshot.alerts.forEach { onAlert?($0) } }
    }

    public func refreshNow() { Task { await refresh(force: true) } }

    /// Forgets all fetched data, on disk too. Settings stay.
    public func clearData() {
        let service = service
        Task { [weak self] in
            await service.clear()
            self?.apply(await service.snapshot())
        }
    }

    public func toggleEnabled() { settings.enabled.toggle() }

    private func apply(_ snapshot: PropagationSnapshot) {
        archive = snapshot.archive
        status = snapshot.status
    }

    private func startIfEnabled() {
        loop?.cancel()
        loop = nil
        guard settings.enabled else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let tick = await self?.refreshForLoop() else { return }
                try? await Task.sleep(for: tick)
            }
        }
    }

    private func refreshForLoop() async -> Duration {
        await refresh()
        return tick
    }

    private func settingsChanged(from old: PropagationSettings) {
        save()
        if old.enabled != settings.enabled { startIfEnabled() }
        // A new station, feed address or source: fetch soon instead of at
        // the next interval.
        var due: [PropagationFeed] = []
        if old.station != settings.station || old.ionosondeFeedURL != settings.ionosondeFeedURL || old.ionosondes != settings.ionosondes {
            due.append(.ionosondes)
        }
        if old.spaceWeather != settings.spaceWeather { due += PropagationFeed.allCases.filter(\.isSpaceWeather) }
        if settings.enabled, old.enabled, !due.isEmpty {
            let service = service
            Task { [weak self] in
                await service.markDue(due)
                await self?.refresh()
            }
        }
    }

    private func save() {
        guard let settingsURL else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(settings).write(to: settingsURL, options: .atomic)
        } catch {}
    }

    // MARK: Reading

    /// Conditions at a moment (wall-clock time).
    public func conditions(at time: Date) -> PropagationConditions {
        PropagationConditions(archive: archive, at: time, station: settings.station)
    }

    /// Notes for a moment, compared with the tuned frequency when given.
    public func notes(at time: Date, frequency: Double? = nil) -> [PropagationNote] {
        PropagationAssessment.notes(conditions(at: time), frequency: frequency)
    }

    public var stationName: String? {
        guard let code = settings.station else { return nil }
        return archive.stations.first { $0.code == code }?.name ?? code
    }

    /// The followed station's last report, when it has gone silent.
    public var stationSilentSince: Date? { settings.station.flatMap { archive.silentSince($0) } }

    /// A reporting station near the followed one, when that one is silent.
    public var suggestedStation: (station: IonosondeStation, kilometers: Double)? {
        guard stationSilentSince != nil, let code = settings.station else { return nil }
        return archive.nearestReporting(to: code)
    }

    /// One line on a silent followed station and what to use instead.
    public var silentStationNote: String? {
        guard let since = stationSilentSince else { return nil }
        let name = stationName ?? settings.station ?? "This ionosonde"
        var text = "\(name) has not reported since \(Self.dayFormatter.string(from: since))."
        if let suggestion = suggestedStation {
            text += " The nearest station reporting now is \(suggestion.station.name) (\(suggestion.station.code)), "
                + "\(Int((suggestion.kilometers / 10).rounded()) * 10) km away."
        }
        return text
    }

    /// Switches to the suggested station.
    public func useSuggestedStation() {
        if let code = suggestedStation?.station.code { settings.station = code }
    }

    static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "MMM d, yyyy"
        return f
    }()

    /// The newest problem across the feeds, for the sidebar.
    public var lastError: String? {
        let failing = PropagationFeed.allCases.filter { status[$0]?.error != nil && settings.wants($0) }
        guard let feed = failing.first, let error = status[feed]?.error else { return nil }
        return "\(feed.name): \(error)"
    }

    /// Attribution for what is shown.
    public var attribution: String {
        var lines: [String] = []
        if settings.spaceWeather { lines.append("Space weather: NOAA Space Weather Prediction Center (public domain).") }
        if settings.ionosondes {
            lines.append("Ionosondes: Global Ionospheric Radio Observatory (GIRO), Lowell GIRO Data Center, and other networks, via prop.kc2g.com. GIRO data are CC BY-NC-SA 4.0, non-commercial use only; cite Reinisch and Galkin (2011).")
        }
        return lines.joined(separator: " ")
    }
}

#endif
