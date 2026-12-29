// open-SIGINT-station: satellite passes and Doppler from the command line.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
//   Tools/sigint-orbit station --set 12.34,-56.78,30     (saved on this Mac only)
//   Tools/sigint-orbit elements --elements amateur.json
//   Tools/sigint-orbit passes --elements amateur.json --satellite ISS --hours 24
//   Tools/sigint-orbit doppler --elements amateur.json --satellite 25544 --frequency 145.8M
//   Tools/sigint-orbit look --elements amateur.json --satellite ISS
//
// Elements are OMM JSON or CSV (CelesTrak FORMAT=json or csv) or TLE text;
// "-" reads standard input. This tool never fetches anything.

import Foundation
import SIGINTOrbit

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

let usage = """
Usage: sigint-orbit <command> [options]

Commands:
  station   --set LAT,LON[,HEIGHT_M] | --show | --clear
            Saves the station location in Application Support (never in the
            repository or in any recording). Other commands use it.
  elements  --elements FILE           List the satellites read and their age.
  passes    --elements FILE [--satellite NAME|NUMBER] [--hours 24]
            [--min-elevation 0] [--start ISO-8601]
  doppler   --elements FILE --satellite NAME|NUMBER --frequency HZ
            [--step 10] [--pass 1] [--hours 24] [--min-elevation 0]
            The Doppler table through a pass: time, azimuth, elevation, range,
            range rate, shift and its rate.
  look      --elements FILE [--satellite NAME|NUMBER] [--at ISO-8601]

Options for every command:
  --station LAT,LON[,HEIGHT_M]   Use this location for this run only.
  --local                        Show times in this Mac's time zone (default UTC).

FILE is OMM JSON, OMM CSV or TLE text; "-" reads standard input.
Frequencies take k, M or G: 145.8M, 437.5e6, 2245M.
"""

struct Options {
    var command = ""
    var values: [String: String] = [:]
    var flags: Set<String> = []

    init(_ args: [String]) throws {
        var rest = args[...]
        guard let first = rest.popFirst() else { throw Failure(usage) }
        command = first
        let flagNames: Set<String> = ["--show", "--clear", "--local", "--help"]
        while let arg = rest.popFirst() {
            if flagNames.contains(arg) {
                flags.insert(arg)
            } else if arg.hasPrefix("--") {
                guard let value = rest.popFirst() else { throw Failure("\(arg) needs a value") }
                values[arg] = value
            } else {
                throw Failure("unexpected argument \(arg)")
            }
        }
    }

    func double(_ name: String, default fallback: Double) throws -> Double {
        guard let text = values[name] else { return fallback }
        guard let value = Double(text) else { throw Failure("\(name) must be a number") }
        return value
    }
}

func parseStation(_ text: String) throws -> StationLocation {
    let parts = text.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
    guard parts.count == 2 || parts.count == 3, parts.allSatisfy({ $0 != nil }) else {
        throw Failure("station must be LAT,LON or LAT,LON,HEIGHT_M in decimal degrees (west and south negative)")
    }
    let location = StationLocation(latitudeDegrees: parts[0]!, longitudeDegrees: parts[1]!, heightMeters: parts.count == 3 ? parts[2]! : 0)
    guard location.isValid else { throw Failure("station location is out of range") }
    return location
}

func parseFrequency(_ text: String) throws -> Double {
    var s = text.trimmingCharacters(in: .whitespaces).lowercased()
    if s.hasSuffix("hz") { s.removeLast(2) }
    var scale = 1.0
    if let last = s.last, let factor = ["k": 1e3, "m": 1e6, "g": 1e9][String(last)] {
        scale = factor
        s.removeLast()
    }
    guard let value = Double(s), value > 0 else { throw Failure("cannot read the frequency \(text)") }
    return value * scale
}

func parseDate(_ text: String) throws -> Date {
    let formatter = ISO8601DateFormatter()
    for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds],
                                                   [.withFullDate, .withTime, .withColonSeparatorInTime]] {
        formatter.formatOptions = options
        if let d = formatter.date(from: text) { return d }
    }
    throw Failure("cannot read the date \(text); use ISO 8601 such as 2026-12-23T18:00:00Z")
}

func readElements(_ options: Options) throws -> [OrbitalElements] {
    guard let path = options.values["--elements"] else { throw Failure("--elements FILE is needed") }
    let data: Data
    if path == "-" {
        data = FileHandle.standardInput.readDataToEndOfFile()
    } else {
        data = try Data(contentsOf: URL(fileURLWithPath: path))
    }
    let elements = try OMM.parseAny(data)
    guard !elements.isEmpty else { throw Failure("no elements found in \(path)") }
    return elements
}

func select(_ elements: [OrbitalElements], _ options: Options, single: Bool) throws -> [OrbitalElements] {
    guard let wanted = options.values["--satellite"] else {
        if single && elements.count > 1 { throw Failure("the file has \(elements.count) satellites; pick one with --satellite") }
        return elements
    }
    if let number = Int(wanted) {
        let found = elements.filter { $0.catalogNumber == number }
        guard !found.isEmpty else { throw Failure("no satellite with catalog number \(number)") }
        return found
    }
    let found = elements.filter { ($0.name ?? "").localizedCaseInsensitiveContains(wanted) }
    guard !found.isEmpty else { throw Failure("no satellite named like \(wanted)") }
    if single && found.count > 1 {
        let names = found.prefix(8).map { "\($0.name ?? "?") (\($0.catalogNumber))" }.joined(separator: ", ")
        throw Failure("\(wanted) matches \(found.count) satellites: \(names); use the catalog number")
    }
    return found
}

func station(_ options: Options) throws -> StationLocation {
    if let text = options.values["--station"] { return try parseStation(text) }
    if let saved = StationLocationStore(directory: StationLocationStore.defaultDirectory).load() { return saved }
    throw Failure("no station location: save one with `sigint-orbit station --set LAT,LON[,HEIGHT_M]` or pass --station")
}

struct Clock {
    let formatter: DateFormatter
    init(local: Bool) {
        formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = local ? TimeZone.current : TimeZone(identifier: "UTC")
        formatter.dateFormat = local ? "yyyy-MM-dd HH:mm:ss" : "yyyy-MM-dd HH:mm:ss'Z'"
    }
    func string(_ d: Date) -> String { formatter.string(from: d) }
}

func pad(_ s: String, _ width: Int) -> String {
    s.count >= width ? s : String(repeating: " ", count: width - s.count) + s
}

func fmt(_ value: Double, _ decimals: Int) -> String { String(format: "%.\(decimals)f", value) }

func run() throws {
    let options = try Options(Array(CommandLine.arguments.dropFirst()))
    if options.flags.contains("--help") || options.command == "help" { print(usage); return }
    let clock = Clock(local: options.flags.contains("--local"))
    let now = Date()

    switch options.command {
    case "station":
        let store = StationLocationStore(directory: StationLocationStore.defaultDirectory)
        if let text = options.values["--set"] {
            try store.save(try parseStation(text))
            print("Saved the station location to \(store.fileURL.path) (readable by you only).")
            print("It is never written into recordings, analyses or exports.")
        } else if options.flags.contains("--clear") {
            try store.delete()
            print("Removed the saved station location.")
        } else if options.flags.contains("--show") {
            guard let saved = store.load() else { print("No station location saved."); return }
            print("Latitude \(saved.latitudeDegrees), longitude \(saved.longitudeDegrees), height \(saved.heightMeters) m")
        } else {
            print(store.load() == nil ? "No station location saved." : "A station location is saved. Use --show to print it.")
        }

    case "elements":
        let elements = try select(readElements(options), options, single: false)
        print("\(pad("Number", 7))  \(pad("Age (days)", 10))  \(pad("Period (min)", 12))  Name")
        for e in elements {
            print("\(pad(String(e.catalogNumber), 7))  \(pad(fmt(e.ageDays(at: now), 1), 10))  \(pad(fmt(e.periodMinutes, 1), 12))  \(e.name ?? "")")
        }
        let old = elements.filter { $0.ageDays(at: now) > 3 }.count
        if old > 0 { print("\n\(old) element sets are more than 3 days old; low-orbit predictions drift by kilometres a day.") }

    case "passes":
        let location = try station(options)
        let elements = try select(readElements(options), options, single: false)
        let start = try options.values["--start"].map(parseDate) ?? now
        let end = start.addingTimeInterval(try options.double("--hours", default: 24) * 3600)
        let minEl = try options.double("--min-elevation", default: 0)
        var all: [SatellitePass] = []
        for e in elements {
            guard var predictor = try? PassPredictor(elements: e, station: location, minimumElevationDegrees: minEl) else { continue }
            all += predictor.passes(from: start, to: end)
        }
        all.sort { $0.aos < $1.aos }
        print("\(pad("AOS", 20))  \(pad("Az", 5))  \(pad("Max el", 6))  \(pad("TCA", 20))  \(pad("LOS", 20))  \(pad("Az", 5))  \(pad("Min", 5))  Satellite")
        for p in all {
            let line = [pad(clock.string(p.aos), 20), pad(fmt(p.aosAzimuthDegrees, 0), 5), pad(fmt(p.maxElevationDegrees, 1), 6),
                        pad(clock.string(p.tca), 20), pad(clock.string(p.los), 20), pad(fmt(p.losAzimuthDegrees, 0), 5),
                        pad(fmt(p.duration / 60, 1), 5), "\(p.name ?? "?") (\(p.catalogNumber))"
                        + (p.startedBeforeWindow ? " [already up]" : "") + (p.endsAfterWindow ? " [still up]" : "")]
            print(line.joined(separator: "  "))
        }
        if all.isEmpty { print("No passes above \(fmt(minEl, 0))° in that time.") }

    case "doppler":
        let location = try station(options)
        guard let freqText = options.values["--frequency"] else { throw Failure("--frequency HZ is needed") }
        let frequency = try parseFrequency(freqText)
        let e = try select(readElements(options), options, single: true)[0]
        let step = try options.double("--step", default: 10)
        let passNumber = Int(try options.double("--pass", default: 1))
        let start = try options.values["--start"].map(parseDate) ?? now
        let end = start.addingTimeInterval(try options.double("--hours", default: 24) * 3600)
        var predictor = try PassPredictor(elements: e, station: location,
                                          minimumElevationDegrees: try options.double("--min-elevation", default: 0))
        let passes = predictor.passes(from: start, to: end)
        guard passNumber >= 1, passNumber <= passes.count else {
            throw Failure("pass \(passNumber) not found: \(passes.count) passes in that time")
        }
        let pass = passes[passNumber - 1]
        var track = try DopplerTrack(elements: e, station: location, frequencyHz: frequency)
        print("\(e.name ?? "?") (\(e.catalogNumber)) on \(fmt(frequency / 1e6, 6)) MHz, pass from \(clock.string(pass.aos)), maximum elevation \(fmt(pass.maxElevationDegrees, 1))°")
        print("Elements are \(fmt(e.ageDays(at: pass.tca), 1)) days old at the pass.")
        print("\(pad("Time", 20))  \(pad("Az", 6))  \(pad("El", 5))  \(pad("Range km", 8))  \(pad("km/s", 7))  \(pad("Shift Hz", 9))  \(pad("Hz/s", 7))  \(pad("Receive MHz", 14))")
        for row in track.table(for: pass, step: step) {
            let line = [pad(clock.string(row.date), 20), pad(fmt(row.look.azimuthDegrees, 1), 6), pad(fmt(row.look.elevationDegrees, 1), 5),
                        pad(fmt(row.look.rangeKm, 0), 8), pad(fmt(row.look.rangeRateKmPerSecond, 3), 7),
                        pad(fmt(row.shiftHz, 0), 9), pad(fmt(row.rateHzPerSecond, 1), 7),
                        pad(fmt((frequency + row.shiftHz) / 1e6, 6), 14)]
            print(line.joined(separator: "  "))
        }

    case "look":
        let location = try station(options)
        let at = try options.values["--at"].map(parseDate) ?? now
        let elements = try select(readElements(options), options, single: false)
        print("At \(clock.string(at)):")
        print("\(pad("Az", 6))  \(pad("El", 6))  \(pad("Range km", 9))  \(pad("km/s", 7))  \(pad("Height km", 9))  Satellite")
        for e in elements {
            guard var tracker = try? SatelliteTracker(elements: e, station: location),
                  let look = try? tracker.look(at: at) else { continue }
            if elements.count > 1 && look.elevationDegrees < 0 { continue }
            print("\(pad(fmt(look.azimuthDegrees, 1), 6))  \(pad(fmt(look.elevationDegrees, 1), 6))  \(pad(fmt(look.rangeKm, 0), 9))  \(pad(fmt(look.rangeRateKmPerSecond, 3), 7))  \(pad(fmt(look.heightKm, 0), 9))  \(e.name ?? "?") (\(e.catalogNumber))")
        }

    default:
        throw Failure(usage)
    }
}

do {
    try run()
} catch {
    FileHandle.standardError.write(Data("sigint-orbit: \(error)\n".utf8))
    exit(1)
}
