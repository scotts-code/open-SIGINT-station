// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The data the app can fetch. Every request is a plain download of a
/// public file that is the same for everyone: no location, station choice,
/// account or identifier is sent. The ionosonde feed is the whole station
/// list; the station is picked on the Mac.
public enum PropagationFeed: String, CaseIterable, Codable, Sendable, Identifiable {
    case kp
    case kpEstimate
    case solarFlux
    case xrays
    case flares
    case ionosondes

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .kp: return "Planetary K index (3-hour)"
        case .kpEstimate: return "Planetary K index (1-minute estimate)"
        case .solarFlux: return "10.7 cm solar flux"
        case .xrays: return "GOES X-ray flux"
        case .flares: return "GOES flare list"
        case .ionosondes: return "Ionosondes"
        }
    }

    /// The shortest time between two downloads, whatever the refresh
    /// setting: about how often the source itself updates.
    public var minimumInterval: TimeInterval {
        switch self {
        case .kp: return 30 * 60
        case .kpEstimate: return 5 * 60
        case .solarFlux: return 3 * 3600
        case .xrays: return 5 * 60
        case .flares: return 10 * 60
        case .ionosondes: return 10 * 60
        }
    }

    public var isSpaceWeather: Bool { self != .ionosondes }

    /// Where the data comes from, for the attribution line.
    public var provider: String {
        self == .ionosondes ? "Ionosonde values: GIRO (Lowell GIRO Data Center) and others, via the feed set in Propagation settings"
            : "NOAA Space Weather Prediction Center"
    }

    static let swpc = "https://services.swpc.noaa.gov/"

    /// The download for this feed. X-rays and flares take the longer file
    /// when the archive has a gap to fill.
    public func url(settings: PropagationSettings, needsBackfill: Bool) -> URL? {
        switch self {
        case .kp: return URL(string: Self.swpc + "products/noaa-planetary-k-index.json")
        case .kpEstimate: return URL(string: Self.swpc + "json/planetary_k_index_1m.json")
        case .solarFlux: return URL(string: Self.swpc + "json/f107_cm_flux.json")
        case .xrays: return URL(string: Self.swpc + "json/goes/primary/" + (needsBackfill ? "xrays-3-day.json" : "xrays-6-hour.json"))
        case .flares: return URL(string: Self.swpc + "json/goes/primary/" + (needsBackfill ? "xray-flares-7-day.json" : "xray-flares-latest.json"))
        case .ionosondes:
            guard let url = URL(string: settings.ionosondeFeedURL), url.scheme == "https" else { return nil }
            return url
        }
    }
}

/// Propagation settings, kept with the session in Application Support.
public struct PropagationSettings: Equatable, Sendable, Codable {
    /// Off by default: nothing is downloaded until the user turns it on.
    public var enabled = false
    /// Minutes between refreshes; each feed also waits its own minimum.
    public var refreshMinutes: Double = 15
    public var spaceWeather = true
    public var ionosondes = true
    /// URSI code of the ionosonde to follow, picked from the station list.
    public var station: String?
    /// The ionosonde feed: a station list in the prop.kc2g.com
    /// `stations.json` format. HTTPS only.
    public var ionosondeFeedURL = PropagationSettings.defaultIonosondeFeed
    /// Draws the propagation strip beside the history bar.
    public var showOnTimeline = true
    /// Writes flares and storms into the event log.
    public var logAlerts = true
    /// Smallest flare that is logged, as a class ("M1.0").
    public var flareAlertClass = "M1.0"
    /// Smallest Kp that is logged.
    public var kpAlertLevel: Double = 5
    /// Days of history kept on disk.
    public var keepDays: Double = 30

    public static let defaultIonosondeFeed = "https://prop.kc2g.com/api/stations.json"

    public init() {}

    public var refreshInterval: TimeInterval { max(refreshMinutes, 5) * 60 }

    public func wants(_ feed: PropagationFeed) -> Bool {
        guard enabled else { return false }
        return feed == .ionosondes ? ionosondes : spaceWeather
    }

    enum CodingKeys: String, CodingKey {
        case enabled, refreshMinutes, spaceWeather, ionosondes, station, ionosondeFeedURL, showOnTimeline, logAlerts,
             flareAlertClass, kpAlertLevel, keepDays
    }

    /// Missing keys keep their defaults, so settings saved by an older
    /// version still load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PropagationSettings()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        refreshMinutes = try c.decodeIfPresent(Double.self, forKey: .refreshMinutes) ?? d.refreshMinutes
        spaceWeather = try c.decodeIfPresent(Bool.self, forKey: .spaceWeather) ?? d.spaceWeather
        ionosondes = try c.decodeIfPresent(Bool.self, forKey: .ionosondes) ?? d.ionosondes
        station = try c.decodeIfPresent(String.self, forKey: .station)
        ionosondeFeedURL = try c.decodeIfPresent(String.self, forKey: .ionosondeFeedURL) ?? d.ionosondeFeedURL
        showOnTimeline = try c.decodeIfPresent(Bool.self, forKey: .showOnTimeline) ?? d.showOnTimeline
        logAlerts = try c.decodeIfPresent(Bool.self, forKey: .logAlerts) ?? d.logAlerts
        flareAlertClass = try c.decodeIfPresent(String.self, forKey: .flareAlertClass) ?? d.flareAlertClass
        kpAlertLevel = try c.decodeIfPresent(Double.self, forKey: .kpAlertLevel) ?? d.kpAlertLevel
        keepDays = try c.decodeIfPresent(Double.self, forKey: .keepDays) ?? d.keepDays
    }
}
