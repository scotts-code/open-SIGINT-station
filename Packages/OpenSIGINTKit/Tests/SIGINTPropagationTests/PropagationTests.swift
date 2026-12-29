// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTPropagation
import XCTest

// Feed samples in the shapes NOAA SWPC and the KC2G station list used in
// December 2026. Values are made up; station names are public observatories.
enum Samples {
    static let kp3Hour = """
    [{"time_tag":"2026-12-05T00:00:00","Kp":3.00,"a_running":15,"station_count":8},
     {"time_tag":"2026-12-05T03:00:00","Kp":5.67,"a_running":48,"station_count":8},
     {"time_tag":"2026-12-05T06:00:00","Kp":null,"a_running":7,"station_count":8}]
    """
    static let kp3HourRows = """
    [["time_tag","Kp","a_running","station_count"],
     ["2026-12-05 00:00:00.000","3.00","15","8"],
     ["2026-12-05 03:00:00.000","2.33","9","8"]]
    """
    static let kpMinute = """
    [{"time_tag":"2026-12-12T03:56:00","kp_index":1,"estimated_kp":1.33,"kp":"1P"},
     {"time_tag":"2026-12-12T03:57:00","kp_index":2,"estimated_kp":1.67,"kp":"2M"}]
    """
    static let flux = """
    [{"time_tag":"2026-12-11T22:00:00","frequency":2800,"flux":112.0,"reporting_schedule":"Afternoon","avg_begin_date":null,"ninety_day_mean":null,"rec_count":null},
     {"time_tag":"2026-12-11T20:00:00","frequency":2800,"flux":111.0,"reporting_schedule":"Noon","avg_begin_date":"2026-09-13T20:00:00","ninety_day_mean":110.0,"rec_count":90}]
    """
    static let xrays = """
    [{"time_tag":"2026-12-11T11:11:00Z","satellite":18,"flux":7.4e-09,"observed_flux":1.9e-08,"electron_correction":1.1e-08,"electron_contaminaton":true,"energy":"0.05-0.4nm"},
     {"time_tag":"2026-12-11T11:11:00Z","satellite":18,"flux":2.4e-06,"observed_flux":2.4e-06,"electron_correction":0,"electron_contaminaton":false,"energy":"0.1-0.8nm"},
     {"time_tag":"2026-12-11T11:12:00Z","satellite":18,"flux":2.6e-05,"observed_flux":2.6e-05,"electron_correction":0,"electron_contaminaton":false,"energy":"0.1-0.8nm"}]
    """
    static let flares = """
    [{"time_tag":"2026-12-05T09:10:00Z","begin_time":"2026-12-05T08:53:00Z","begin_class":"B6.1","max_time":"2026-12-05T09:01:00Z","max_class":"M2.5","max_xrlong":0.0003,"max_ratio":null,"max_ratio_time":null,"current_int_xrlong":0.01,"end_time":"2026-12-05T09:20:00Z","end_class":"C1.0","satellite":18},
     {"time_tag":"2026-12-05T12:10:00Z","begin_time":"2026-12-05T11:53:00Z","begin_class":"B9.5","max_time":"2026-12-05T12:01:00Z","max_class":"C1.5","max_xrlong":0.00001,"max_ratio":null,"max_ratio_time":null,"current_int_xrlong":0.01,"end_time":"2026-12-05T12:20:00Z","end_class":"B9.0","satellite":18}]
    """
    static let stations = """
    [{"yf1":null,"scalef2":38.1,"id":1,"md":"3.352","tec":15.8,"foes":3.6,"fof2":8.6,"fbes":null,"foe":3.32,"cs":100.0,
      "station":{"name":"Austin, TX, USA","code":"AU930","id":1},"hmf1":null,"time":"2026-12-12T22:10:05","mufd":28.8,
      "fof1":null,"hf2":null,"hmf2":241.8,"hme":106.1,"he":90.0,"source":"giro","yf2":63.0},
     {"yf1":null,"scalef2":41.7,"id":2,"md":"3.467","tec":null,"foes":null,"fof2":"8.85","fbes":null,"foe":3.15,"cs":70.0,
      "station":{"name":"El Arenosillo, Spain","code":"EA036","id":2},"hmf1":null,"time":"2026-12-12T22:05:01","mufd":30.6,
      "fof1":null,"hf2":185.0,"hmf2":241.6,"hme":102.0,"he":97.7,"source":"giro","yf2":69.7},
     {"station":{"name":"No values","code":"XX000"},"time":"2026-12-12T22:05:01","fof2":null,"mufd":null}]
    """
}

func date(_ string: String) -> Date { FeedParsers.date(string)! }

final class FeedParserTests: XCTestCase {
    func testKpObjectsAndRows() throws {
        let objects = try FeedParsers.kp(Data(Samples.kp3Hour.utf8), estimated: false)
        XCTAssertEqual(objects.map(\.kp), [3.0, 5.67])
        XCTAssertEqual(objects[1].time, date("2026-12-05T03:00:00Z"))
        let rows = try FeedParsers.kp(Data(Samples.kp3HourRows.utf8), estimated: false)
        XCTAssertEqual(rows.map(\.kp), [3.0, 2.33])
        XCTAssertEqual(rows[0].time, objects[0].time)
        let minute = try FeedParsers.kp(Data(Samples.kpMinute.utf8), estimated: true)
        XCTAssertEqual(minute.map(\.kp), [1.33, 1.67])
        XCTAssertTrue(minute.allSatisfy(\.estimated))
    }

    func testFluxXraysAndFlares() throws {
        XCTAssertEqual(try FeedParsers.solarFlux(Data(Samples.flux.utf8)).map(\.flux), [112, 111])
        let xrays = try FeedParsers.xrays(Data(Samples.xrays.utf8))
        XCTAssertEqual(xrays.count, 2)
        XCTAssertEqual(xrays[0].long, 2.4e-6)
        XCTAssertEqual(xrays[0].short, 7.4e-9)
        XCTAssertEqual(xrays[0].flareClass, "C2.4")
        XCTAssertEqual(xrays[1].flareClass, "M2.6")
        let flares = try FeedParsers.flares(Data(Samples.flares.utf8))
        XCTAssertEqual(flares.map(\.peakClass), ["M2.5", "C1.5"])
        XCTAssertEqual(flares[0].blackoutLevel, 1)
        XCTAssertNil(flares[1].blackoutLevel)
        XCTAssertEqual(flares[0].peak, date("2026-12-05T09:01:00Z"))
    }

    func testIonosondesKeepNoPosition() throws {
        let list = try FeedParsers.ionosondes(Data(Samples.stations.utf8))
        XCTAssertEqual(list.map(\.0.code), ["AU930", "EA036"])
        XCTAssertEqual(list[1].1.foF2, 8.85, "numbers sent as strings are read")
        XCTAssertEqual(list[0].1.mufD, 28.8)
        XCTAssertEqual(list[0].1.foEs, 3.6)
        let encoded = String(decoding: try JSONEncoder().encode(list.map(\.0)), as: UTF8.self)
        XCTAssertFalse(encoded.contains("lat"), "stations are stored without a position")
    }

    func testBadFeedsThrowOrSkip() {
        XCTAssertThrowsError(try FeedParsers.kp(Data("<html>".utf8), estimated: false))
        XCTAssertThrowsError(try FeedParsers.kp(Data("{}".utf8), estimated: false))
        XCTAssertEqual(try FeedParsers.kp(Data("[{\"time_tag\":\"x\",\"Kp\":3}]".utf8), estimated: false).count, 0)
    }

    func testDates() {
        XCTAssertEqual(FeedParsers.date("2026-12-05 03:00:00.000"), FeedParsers.date("2026-12-05T03:00:00Z"))
        XCTAssertEqual(FeedParsers.date("2026-12-05T03:00Z")?.timeIntervalSince1970, 1_796_439_600)
        XCTAssertNil(FeedParsers.date("yesterday"))
    }
}

final class ScaleTests: XCTestCase {
    func testXRayClasses() {
        XCTAssertEqual(XRayClass.name(flux: 2.4e-6), "C2.4")
        XCTAssertEqual(XRayClass.name(flux: 1.2e-3), "X12.0")
        XCTAssertEqual(XRayClass.name(flux: 3e-9), "A0.3")
        XCTAssertEqual(XRayClass.flux(name: "m5")!, 5e-5, accuracy: 1e-12)
        XCTAssertNil(XRayClass.flux(name: "Q1"))
        XCTAssertEqual(XRayClass.blackoutLevel(flux: 9.9e-6), nil)
        XCTAssertEqual(XRayClass.blackoutLevel(flux: 1e-5), 1)
        XCTAssertEqual(XRayClass.blackoutLevel(flux: 5e-5), 2)
        XCTAssertEqual(XRayClass.blackoutLevel(flux: 1e-4), 3)
        XCTAssertEqual(XRayClass.blackoutLevel(flux: 2e-3), 5)
    }

    func testStormLevels() {
        func g(_ kp: Double) -> Int? { KpReading(time: Date(), kp: kp, estimated: false).stormLevel }
        XCTAssertNil(g(4.33))
        XCTAssertEqual(g(4.67), 1, "5- counts as Kp 5")
        XCTAssertEqual(g(6.0), 2)
        XCTAssertEqual(g(8.67), 4, "9- is G4")
        XCTAssertEqual(g(9.0), 5)
    }
}

final class ArchiveTests: XCTestCase {
    func testMergeReplacesAndSorts() throws {
        var archive = PropagationArchive()
        archive.merge(kp: [KpReading(time: date("2026-12-05T03:00Z"), kp: 2, estimated: false)])
        archive.merge(kp: try FeedParsers.kp(Data(Samples.kp3Hour.utf8), estimated: false))
        XCTAssertEqual(archive.kp.map(\.kp), [3.0, 5.67])
        XCTAssertEqual(archive.kp(at: date("2026-12-05T04:30Z"))?.kp, 5.67)
        XCTAssertNil(archive.kp(at: date("2026-12-05T07:00Z")), "older than 3 hours")
        XCTAssertNil(archive.kp(at: date("2026-12-04T23:00Z")))
    }

    func testTrimAndThin() {
        var archive = PropagationArchive()
        let now = date("2026-12-10T00:00Z")
        archive.merge(kp: [KpReading(time: now.addingTimeInterval(-40 * 86_400), kp: 1, estimated: false),
                           KpReading(time: now.addingTimeInterval(-3_600), kp: 2, estimated: false)])
        // Two days of minute X-rays with one spike in the old part.
        var xrays: [XRayReading] = []
        for minute in 0 ..< 2_880 {
            let t = now.addingTimeInterval(Double(minute - 2_880) * 60)
            xrays.append(XRayReading(time: t, long: minute == 7 ? 1e-4 : 1e-7, short: nil))
        }
        archive.merge(xrays: xrays)
        archive.trim(now: now, days: 30)
        XCTAssertEqual(archive.kp.count, 1)
        // First day thinned to 5-minute buckets (288), last day kept (1440).
        XCTAssertEqual(archive.xrays.count, 288 + 1_440)
        XCTAssertEqual(archive.xrays.compactMap(\.long).max(), 1e-4, "the bucket keeps its highest value")
    }

    func testFollowedStationHistoryAndStorage() throws {
        var archive = PropagationArchive()
        archive.merge(ionosondes: try FeedParsers.ionosondes(Data(Samples.stations.utf8)), following: "EA036")
        XCTAssertEqual(archive.stations.map(\.code), ["AU930", "EA036"], "sorted by name")
        XCTAssertEqual(archive.ionosonde.map(\.station), ["EA036"])
        XCTAssertEqual(archive.latestByStation.count, 2)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("oss-prop-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try archive.save(to: url)
        let loaded = try XCTUnwrap(PropagationArchive.load(from: url))
        XCTAssertEqual(loaded.ionosonde, archive.ionosonde)
        XCTAssertEqual(loaded.stations, archive.stations)
        XCTAssertTrue(loaded.latestByStation.isEmpty, "the full list is not written to disk")
    }

    func testSettingsDecodeWithMissingKeys() throws {
        let settings = try JSONDecoder().decode(PropagationSettings.self, from: Data("{\"enabled\":true}".utf8))
        XCTAssertTrue(settings.enabled)
        XCTAssertEqual(settings.refreshMinutes, 15)
        XCTAssertFalse(PropagationSettings().enabled, "off until the user turns it on")
        XCTAssertNil(PropagationSettings().station)
    }
}

final class AssessmentTests: XCTestCase {
    func testNotesOrderAndBandComparison() throws {
        var archive = PropagationArchive()
        let t = date("2026-12-05T09:05Z")
        archive.merge(flares: try FeedParsers.flares(Data(Samples.flares.utf8)))
        archive.merge(kp: [KpReading(time: date("2026-12-05T09:00Z"), kp: 6, estimated: false)])
        archive.merge(solarFlux: [SolarFluxReading(time: date("2026-12-04T20:00Z"), flux: 150)])
        archive.merge(ionosondes: [(IonosondeStation(code: "AU930", name: "Austin"),
                                    IonosondeReading(time: date("2026-12-05T09:00Z"), station: "AU930", foF2: 6, mufD: 18))],
                      following: "AU930")
        let conditions = PropagationConditions(archive: archive, at: t, station: "AU930")
        XCTAssertEqual(conditions.flares.map(\.peakClass), ["M2.5"])
        let notes = PropagationAssessment.notes(conditions, frequency: 21.074e6)
        XCTAssertEqual(notes.first?.title, "R1 radio blackout (M2.5 flare)")
        XCTAssertTrue(notes.contains { $0.title.hasPrefix("G2 geomagnetic storm") })
        XCTAssertTrue(notes.contains { $0.title == "21.074 MHz is above the MUF(3000) near Austin" })
        let low = PropagationAssessment.notes(conditions, frequency: 3.6e6)
        XCTAssertTrue(low.contains { $0.title == "3.600 MHz is below foF2 near Austin" })
    }
}

/// Serves canned feeds and counts requests.
final class StubTransport: FeedTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [URL] = []
    var requests: [URL] { lock.lock(); defer { lock.unlock() }; return _requests }
    var failIonosondes = false

    private func record(_ url: URL) { lock.withLock { _requests.append(url) } }

    func get(_ url: URL, ifModifiedSince: String?) async throws -> FeedResponse {
        record(url)
        let path = url.absoluteString
        let body: String
        if path.contains("noaa-planetary-k-index") { body = Samples.kp3Hour }
        else if path.contains("planetary_k_index_1m") { body = Samples.kpMinute }
        else if path.contains("f107") { body = Samples.flux }
        else if path.contains("xray-flares") { body = Samples.flares }
        else if path.contains("xrays") { body = Samples.xrays }
        else if path.contains("stations") {
            if failIonosondes { return FeedResponse(status: 503, data: Data()) }
            body = Samples.stations
        } else { return FeedResponse(status: 404, data: Data()) }
        return FeedResponse(status: 200, data: Data(body.utf8), lastModified: "Sat, 12 Dec 2026 00:00:00 GMT")
    }
}

final class ServiceTests: XCTestCase {
    func testNothingIsFetchedWhileOff() async {
        let transport = StubTransport()
        let service = PropagationService(cacheURL: nil, transport: transport)
        _ = await service.refresh(settings: PropagationSettings())
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testRefreshFetchesDueFeedsAndAlertsOnce() async throws {
        let transport = StubTransport()
        transport.failIonosondes = true
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("oss-prop-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let service = PropagationService(cacheURL: url, transport: transport)
        var settings = PropagationSettings()
        settings.enabled = true
        settings.station = "AU930"
        settings.keepDays = 3_650
        let now = date("2026-12-12T23:00Z")
        let first = await service.refresh(settings: settings, now: now)
        XCTAssertEqual(transport.requests.count, PropagationFeed.allCases.count)
        XCTAssertTrue(transport.requests.allSatisfy { $0.scheme == "https" && $0.query == nil },
                      "plain downloads with nothing added to the address")
        XCTAssertEqual(first.archive.kp.count, 2)
        XCTAssertEqual(first.status[.ionosondes]?.error, "The server answered HTTP 503.")
        XCTAssertNil(first.status[.kp]?.error)
        XCTAssertEqual(first.alerts.map(\.text), ["Planetary Kp 5.67 from 03:00 UTC (G2 storm)",
                                                  "Solar flare M2.5 peaking 09:01 UTC (R1 radio blackout)"])
        // Nothing is due a minute later, and nothing is reported twice.
        let second = await service.refresh(settings: settings, now: now.addingTimeInterval(60))
        XCTAssertEqual(transport.requests.count, PropagationFeed.allCases.count)
        XCTAssertTrue(second.alerts.isEmpty)
        // After 15 minutes the fast feeds are due again, not the 3-hour ones.
        transport.failIonosondes = false
        let later = await service.refresh(settings: settings, now: now.addingTimeInterval(16 * 60))
        XCTAssertEqual(later.archive.ionosonde.map(\.station), ["AU930"])
        XCTAssertFalse(transport.requests.suffix(4).contains { $0.absoluteString.contains("f107") })
        // The cache comes back in a new service, and old alerts stay quiet.
        let reopened = PropagationService(cacheURL: url, transport: transport)
        let snapshot = await reopened.snapshot()
        XCTAssertEqual(snapshot.archive.kp.count, 2)
        XCTAssertEqual(snapshot.archive.stations.count, 2)
    }

    func testFeedAddressMustBeHTTPS() async {
        let transport = StubTransport()
        let service = PropagationService(cacheURL: nil, transport: transport)
        var settings = PropagationSettings()
        settings.enabled = true
        settings.spaceWeather = false
        settings.ionosondeFeedURL = "http://example.com/stations.json"
        let snapshot = await service.refresh(settings: settings)
        XCTAssertTrue(transport.requests.isEmpty)
        XCTAssertEqual(snapshot.status[.ionosondes]?.error, "The feed address must be an https:// URL.")
    }
}

final class TimelinePolishTests: XCTestCase {
    // Three readings a day, as the F10.7 feed sends them.
    func testSolarFluxIsOnePointPerDayAtTheOfficialReading() {
        var archive = PropagationArchive()
        archive.merge(solarFlux: [
            SolarFluxReading(time: date("2026-12-12T18:00Z"), flux: 110),
            SolarFluxReading(time: date("2026-12-12T20:00Z"), flux: 111),
            SolarFluxReading(time: date("2026-12-12T22:00Z"), flux: 112),
            SolarFluxReading(time: date("2026-12-13T18:00Z"), flux: 104),
            SolarFluxReading(time: date("2026-12-13T20:00Z"), flux: 105),
        ])
        let days = archive.solarFluxDays(in: date("2026-12-12T00:00Z") ... date("2026-12-14T00:00Z"))
        XCTAssertEqual(days.map(\.daily.flux), [111, 105])
        XCTAssertEqual(days.map(\.readings.count), [3, 2])
        let hovered = archive.solarFluxDay(containing: date("2026-12-12T03:00Z"))
        XCTAssertEqual(hovered?.readings.map(\.flux), [110, 111, 112])
        XCTAssertNil(archive.solarFluxDay(containing: date("2026-12-10T12:00Z")))
        // A day with only a morning reading still gets its point.
        let lone = SolarFluxDay.days([SolarFluxReading(time: date("2026-12-14T17:00Z"), flux: 99)])
        XCTAssertEqual(lone.first?.daily.flux, 99)
    }

    static let stationList = """
    [{"station":{"name":"Wallops Island, VA, USA","code":"WP937","latitude":"37.9","longitude":"284.5"},"time":"2024-06-24T18:45:08","fof2":10.9,"mufd":25.8},
     {"station":{"name":"Millstone Hill, MA, USA","code":"MHJ45","latitude":"42.6","longitude":"288.5"},"time":"2026-12-14T00:37:30","fof2":3.45,"mufd":11.3},
     {"station":{"name":"Austin, TX, USA","code":"AU930","latitude":"30.4","longitude":"262.3"},"time":"2026-12-13T23:10:05","fof2":8.6,"mufd":28.8},
     {"station":{"name":"Idaho Natl Lab, ID, USA","code":"IF843","latitude":"43.8","longitude":"247.3"},"time":"2026-12-11T01:15:00","fof2":4.7,"mufd":16.2},
     {"station":{"name":"Tromso, Norway","code":"TR169","latitude":"69.6","longitude":"19.2"},"time":"2026-12-14T00:42:00","fof2":null,"mufd":null}]
    """

    func testSilentStationsAndNearestReporting() throws {
        let data = Data(Self.stationList.utf8)
        var archive = PropagationArchive()
        archive.merge(ionosondes: try FeedParsers.ionosondes(data), following: "WP937")
        archive.merge(stationReports: try FeedParsers.ionosondeReports(data))
        XCTAssertEqual(archive.stationReports.count, 5, "stations without values still count as reporting")
        XCTAssertEqual(archive.silentSince("WP937"), date("2024-06-24T18:45:08Z"))
        XCTAssertNotNil(archive.silentSince("IF843"), "three days without a report")
        XCTAssertNil(archive.silentSince("AU930"), "an hour and a half behind the newest is fine")
        XCTAssertNil(archive.silentSince("MHJ45"))
        let nearest = try XCTUnwrap(archive.nearestReporting(to: "WP937"))
        XCTAssertEqual(nearest.station.code, "MHJ45")
        XCTAssertEqual(nearest.kilometers, 620, accuracy: 30)
        XCTAssertEqual(archive.nearestReporting(to: "IF843")?.station.code, "AU930", "silent stations are never suggested")
    }

    func testStationReportsStayOffDisk() throws {
        var archive = PropagationArchive()
        let data = Data(Self.stationList.utf8)
        archive.merge(ionosondes: try FeedParsers.ionosondes(data), following: nil)
        archive.merge(stationReports: try FeedParsers.ionosondeReports(data))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("oss-prop-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try archive.save(to: url)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(text.contains("latitude"), "observatory positions are used in memory only")
        XCTAssertNil(PropagationArchive.load(from: url)?.silentSince("WP937"), "unknown until the next download")
    }
}
