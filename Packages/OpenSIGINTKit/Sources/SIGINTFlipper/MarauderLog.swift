// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Parses the text ESP32 Marauder prints on its serial port, which the
/// Flipper's Marauder app can save as a log on the SD card.
///
/// Recognized lines (formats from Marauder's WiFiScan.cpp and
/// CommandLine.cpp, checked December 2026):
///
///     -67 Ch: 6 02:00:00:00:00:01 ESSID: Example     (scanap: a new access point)
///     -71 Ch: 1 Client: 02:00:00:00:00:02 Requesting: Example   (sniffprobe)
///     [3][CH:11] Example -60                         (list -a)
///        ESSID: Example / BSSID: ... / Channel: 6 / RSSI: -60   (info, one per line)
///
/// Everything else (menus, prompts, attack output) is counted and skipped.
public enum MarauderLogParser {
    public struct Result: Sendable {
        public var observations: [WiFiObservation]
        public var linesSkipped: Int
    }

    public static func parse(_ text: String) -> Result {
        var observations: [WiFiObservation] = []
        var skipped = 0
        var info: [String: String] = [:]

        func flushInfo() {
            guard let essid = info["ESSID"], let bssid = info["BSSID"].flatMap(MACAddress.init) else {
                info = [:]
                return
            }
            observations.append(WiFiObservation(
                kind: .accessPointSummary, address: bssid, ssid: essid.isEmpty ? nil : essid,
                channel: info["Channel"].flatMap { Int($0) }, rssiDBm: info["RSSI"].flatMap { Int($0) }
            ))
            info = [:]
        }

        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let line = stripControl(String(rawLine))
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            // Info block: "Key: value" lines.
            if let colon = trimmed.firstIndex(of: ":") {
                let key = String(trimmed[..<colon])
                if ["ESSID", "BSSID", "Channel", "RSSI", "Frames", "Stations", "Brand", "Complete EAPOL"].contains(key) {
                    let value = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    if key == "ESSID", !info.isEmpty { flushInfo() }
                    info[key] = value
                    if key == "RSSI" { flushInfo() }
                    continue
                }
            }

            if let obs = parseScanLine(trimmed) ?? parseListLine(trimmed) {
                observations.append(obs)
            } else {
                skipped += 1
            }
        }
        flushInfo()
        return Result(observations: observations, linesSkipped: skipped)
    }

    /// "-67 Ch: 6 <bssid> ESSID: name" or "-71 Ch: 1 Client: <mac> Requesting: name".
    static func parseScanLine(_ line: String) -> WiFiObservation? {
        let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
        guard parts.count >= 4, let rssi = Int(parts[0]), parts[1] == "Ch:", let channel = Int(parts[2]) else { return nil }
        let rest = String(parts[3])
        if rest.hasPrefix("Client: ") {
            let tail = rest.dropFirst("Client: ".count)
            guard let space = tail.firstIndex(of: " "), let client = MACAddress(String(tail[..<space])) else { return nil }
            var ssid = String(tail[tail.index(after: space)...])
            guard ssid.hasPrefix("Requesting:") else { return nil }
            ssid = String(ssid.dropFirst("Requesting:".count)).trimmingCharacters(in: .whitespaces)
            return WiFiObservation(kind: .probeRequest, address: client, ssid: ssid.isEmpty ? nil : ssid, channel: channel, rssiDBm: rssi)
        }
        guard let space = rest.firstIndex(of: " "), let bssid = MACAddress(String(rest[..<space])) else { return nil }
        var ssid = String(rest[rest.index(after: space)...])
        guard ssid.hasPrefix("ESSID:") else { return nil }
        ssid = String(ssid.dropFirst("ESSID:".count)).trimmingCharacters(in: .whitespaces)
        return WiFiObservation(kind: .beacon, address: bssid, ssid: ssid.isEmpty ? nil : ssid, channel: channel, rssiDBm: rssi)
    }

    /// "[3][CH:11] name -60", optionally followed by " (selected)".
    static func parseListLine(_ line: String) -> WiFiObservation? {
        guard line.hasPrefix("["), let close = line.firstIndex(of: "]"), Int(line[line.index(after: line.startIndex)..<close]) != nil else { return nil }
        var rest = line[line.index(after: close)...]
        guard rest.hasPrefix("[CH:"), let close2 = rest.firstIndex(of: "]"),
              let channel = Int(rest[rest.index(rest.startIndex, offsetBy: 4)..<close2]) else { return nil }
        rest = rest[rest.index(after: close2)...]
        var body = rest.trimmingCharacters(in: .whitespaces)
        if body.hasSuffix("(selected)") { body = String(body.dropLast("(selected)".count)).trimmingCharacters(in: .whitespaces) }
        // The RSSI is the last word; a hidden network leaves no name before it.
        let space = body.lastIndex(of: " ")
        guard let rssi = Int(space.map { body[body.index(after: $0)...] } ?? body[...]) else { return nil }
        let ssid = space.map { String(body[..<$0]) } ?? ""
        return WiFiObservation(kind: .accessPointSummary, address: nil, ssid: ssid.isEmpty ? nil : ssid, channel: channel, rssiDBm: rssi)
    }

    /// Removes ANSI color codes and other control characters.
    static func stripControl(_ line: String) -> String {
        var out = ""
        var inEscape = false
        for scalar in line.unicodeScalars {
            if inEscape {
                if (0x40...0x7E).contains(scalar.value), scalar != "[" { inEscape = false }
                continue
            }
            if scalar == "\u{1B}" { inEscape = true; continue }
            if scalar.value < 0x20 && scalar != "\t" { continue }
            out.unicodeScalars.append(scalar)
        }
        return out
    }
}
