// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: Transport

/// One HTTP response, as much as the service needs.
public struct FeedResponse: Sendable {
    public var status: Int
    public var data: Data
    public var lastModified: String?

    public init(status: Int, data: Data, lastModified: String? = nil) {
        self.status = status
        self.data = data
        self.lastModified = lastModified
    }
}

/// Downloads a feed. Tests use a stand-in; the app uses `URLSessionTransport`.
public protocol FeedTransport: Sendable {
    func get(_ url: URL, ifModifiedSince: String?) async throws -> FeedResponse
}

/// Plain HTTPS GET with no cookies, no cache outside the archive and a
/// generic User-Agent that names only the app.
public struct URLSessionTransport: FeedTransport {
    let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpAdditionalHeaders = ["User-Agent": "open-SIGINT-station (propagation context)"]
        session = URLSession(configuration: configuration)
    }

    public func get(_ url: URL, ifModifiedSince: String?) async throws -> FeedResponse {
        var request = URLRequest(url: url)
        if let ifModifiedSince { request.setValue(ifModifiedSince, forHTTPHeaderField: "If-Modified-Since") }
        let session = session
        return try await withCheckedThrowingContinuation { continuation in
            session.dataTask(with: request) { data, response, error in
                if let error { return continuation.resume(throwing: error) }
                let http = response as? HTTPURLResponse
                continuation.resume(returning: FeedResponse(status: http?.statusCode ?? 0, data: data ?? Data(),
                                                            lastModified: http?.value(forHTTPHeaderField: "Last-Modified")))
            }.resume()
        }
    }
}

// MARK: Status

/// How the last attempt at a feed went.
public struct FeedStatus: Sendable, Equatable {
    public var lastAttempt: Date?
    public var lastSuccess: Date?
    /// Records in the last download.
    public var records = 0
    /// Why the last attempt failed, if it did.
    public var error: String?

    public init() {}
}

/// A flare or storm worth a line in the event log, found in new data.
public struct PropagationAlert: Sendable, Equatable {
    public var time: Date
    public var text: String
}

/// What one refresh produced.
public struct PropagationSnapshot: Sendable {
    public var archive: PropagationArchive
    public var status: [PropagationFeed: FeedStatus]
    public var alerts: [PropagationAlert]
}

// MARK: Service

/// Fetches the feeds that are due, merges them into the archive and keeps
/// the archive on disk. One instance per station; all work happens on the
/// actor, off the main thread.
public actor PropagationService {
    public private(set) var archive: PropagationArchive
    private var status: [PropagationFeed: FeedStatus] = [:]
    private var lastModified: [PropagationFeed: String] = [:]
    private let transport: any FeedTransport
    private let cacheURL: URL?
    /// Newest flare begin and Kp interval already reported, so a refresh
    /// reports only what is new.
    private var reportedFlare: Date?
    private var reportedKp: Date?

    public init(cacheURL: URL?, transport: any FeedTransport = URLSessionTransport()) {
        self.cacheURL = cacheURL
        self.transport = transport
        let archive = cacheURL.flatMap(PropagationArchive.load(from:)) ?? PropagationArchive()
        self.archive = archive
        // What was on disk was seen in an earlier session.
        reportedFlare = archive.flares.last?.begin
        reportedKp = archive.kp.last?.time
    }

    /// Feeds that are due: wanted by the settings, and not fetched within
    /// both the refresh interval and the feed's own minimum.
    public func dueFeeds(settings: PropagationSettings, now: Date, force: Bool = false) -> [PropagationFeed] {
        PropagationFeed.allCases.filter { feed in
            guard settings.wants(feed) else { return false }
            guard let last = status[feed]?.lastAttempt else { return true }
            let wait = force ? 60 : max(settings.refreshInterval, feed.minimumInterval)
            return now.timeIntervalSince(last) >= wait
        }
    }

    /// Fetches what is due and returns the new state. `force` (Refresh Now)
    /// still waits a minute between downloads of the same feed.
    public func refresh(settings: PropagationSettings, now: Date = Date(), force: Bool = false) async -> PropagationSnapshot {
        let feeds = dueFeeds(settings: settings, now: now, force: force)
        for feed in feeds { await fetch(feed, settings: settings, now: now) }
        archive.trim(now: now, days: settings.keepDays)
        if !feeds.isEmpty, let cacheURL { try? archive.save(to: cacheURL) }
        return PropagationSnapshot(archive: archive, status: status, alerts: newAlerts(settings: settings))
    }

    /// Makes feeds due at the next refresh, after a setting that changes
    /// what they return (a new station, feed address or source).
    public func markDue(_ feeds: [PropagationFeed]) {
        for feed in feeds { status[feed]?.lastAttempt = nil }
    }

    /// The archive without fetching, for the first draw after launch.
    public func snapshot() -> PropagationSnapshot {
        PropagationSnapshot(archive: archive, status: status, alerts: [])
    }

    /// Forgets everything fetched, on disk too.
    public func clear() {
        archive = PropagationArchive()
        status = [:]
        lastModified = [:]
        reportedFlare = nil
        reportedKp = nil
        if let cacheURL { try? FileManager.default.removeItem(at: cacheURL) }
    }

    private func needsBackfill(_ feed: PropagationFeed, now: Date) -> Bool {
        switch feed {
        case .xrays: return (archive.xrays.last?.time).map { now.timeIntervalSince($0) > 5 * 3600 } ?? true
        case .flares: return (status[.flares]?.lastSuccess).map { now.timeIntervalSince($0) > 3600 } ?? true
        default: return false
        }
    }

    private func fetch(_ feed: PropagationFeed, settings: PropagationSettings, now: Date) async {
        var feedStatus = status[feed] ?? FeedStatus()
        feedStatus.lastAttempt = now
        defer { status[feed] = feedStatus }
        guard let url = feed.url(settings: settings, needsBackfill: needsBackfill(feed, now: now)) else {
            feedStatus.error = "The feed address must be an https:// URL."
            return
        }
        do {
            let response = try await transport.get(url, ifModifiedSince: lastModified[feed])
            if response.status == 304 {
                feedStatus.lastSuccess = now
                feedStatus.error = nil
                return
            }
            guard (200 ..< 300).contains(response.status) else {
                feedStatus.error = "The server answered HTTP \(response.status)."
                return
            }
            feedStatus.records = try merge(feed, response.data, station: settings.station)
            feedStatus.lastSuccess = now
            feedStatus.error = nil
            lastModified[feed] = response.lastModified
        } catch let error as FeedFormatError {
            feedStatus.error = "Unexpected format: \(error.description)."
        } catch {
            feedStatus.error = error.localizedDescription
        }
    }

    private func merge(_ feed: PropagationFeed, _ data: Data, station: String?) throws -> Int {
        switch feed {
        case .kp:
            let readings = try FeedParsers.kp(data, estimated: false)
            archive.merge(kp: readings)
            return readings.count
        case .kpEstimate:
            let readings = try FeedParsers.kp(data, estimated: true)
            archive.merge(kpEstimate: readings)
            return readings.count
        case .solarFlux:
            let readings = try FeedParsers.solarFlux(data)
            archive.merge(solarFlux: readings)
            return readings.count
        case .xrays:
            let readings = try FeedParsers.xrays(data)
            archive.merge(xrays: readings)
            return readings.count
        case .flares:
            let events = try FeedParsers.flares(data)
            archive.merge(flares: events)
            return events.count
        case .ionosondes:
            let readings = try FeedParsers.ionosondes(data)
            archive.merge(ionosondes: readings, following: station)
            archive.merge(stationReports: try FeedParsers.ionosondeReports(data))
            return readings.count
        }
    }

    /// Flares at or above the alert class and Kp intervals at or above the
    /// alert level that have not been reported yet.
    private func newAlerts(settings: PropagationSettings) -> [PropagationAlert] {
        var alerts: [PropagationAlert] = []
        let minimumFlux = XRayClass.flux(name: settings.flareAlertClass) ?? 1e-5
        for flare in archive.flares where flare.begin > (reportedFlare ?? .distantPast) {
            guard let flux = flare.peakFlux, flux >= minimumFlux else { continue }
            alerts.append(PropagationAlert(time: flare.peak ?? flare.begin, text: PropagationAssessment.flareLine(flare)))
        }
        reportedFlare = archive.flares.last?.begin ?? reportedFlare
        for reading in archive.kp where reading.time > (reportedKp ?? .distantPast) && reading.kp >= settings.kpAlertLevel {
            alerts.append(PropagationAlert(time: reading.time, text: PropagationAssessment.kpLine(reading)))
        }
        reportedKp = archive.kp.last?.time ?? reportedKp
        return alerts.sorted { $0.time < $1.time }
    }
}
