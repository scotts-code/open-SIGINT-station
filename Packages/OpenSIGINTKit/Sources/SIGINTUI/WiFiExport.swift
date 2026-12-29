// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if os(macOS)
import AppKit
import Foundation
import SIGINTFlipper

/// File > Export Wi-Fi Capture for Wireshark: picks one or more Flipper
/// Zero Marauder (or other) Wi-Fi pcaps, keeps only the frames that
/// describe networks, and writes one pcap that Wireshark opens with its
/// own 802.11 dissector. Data frames are never read or written (N-12).
@MainActor
enum WiFiExport {
    static func run() {
        let open = NSOpenPanel()
        open.title = "Choose Wi-Fi Captures"
        open.message = "Choose one or more .pcap files from ESP32 Marauder or another Wi-Fi capture."
        open.allowsMultipleSelection = true
        open.canChooseDirectories = false
        let probes = NSButton(checkboxWithTitle: "Include probe requests (addresses of nearby phones and laptops)", target: nil, action: nil)
        probes.state = .off
        open.accessoryView = probes
        open.isAccessoryViewDisclosed = true
        guard open.runModal() == .OK, !open.urls.isEmpty else { return }

        do {
            let captures = try open.urls.map { [UInt8](try Data(contentsOf: $0)) }
            let files = try captures.map { try PcapFile(bytes: $0) }
            let offset = bootTimeOffset(files: files, urls: open.urls)
            let options = WiFiPcapExport.Options(includeProbeRequests: probes.state == .on, timeOffset: offset)
            let result = try WiFiPcapExport.export(files: files, options: options)

            let save = NSSavePanel()
            save.title = "Save for Wireshark"
            save.nameFieldStringValue = (open.urls[0].deletingPathExtension().lastPathComponent) + "-networks.pcap"
            guard save.runModal() == .OK, let url = save.url else { return }
            try result.pcap.write(to: url, options: .atomic)

            var lines = ["\(result.framesKept) frames written (beacons and probe responses\(options.includeProbeRequests ? ", probe requests" : "")).",
                         "\(result.framesDropped) data and other frames were left out without being read."]
            if result.probeRequestsLeftOut > 0 {
                lines.append("\(result.probeRequestsLeftOut) probe requests were left out.")
            }
            if offset != 0 {
                lines.append("Times were counted from the board's start, so they are set to end at the file's modification time.")
            }
            if result.truncated {
                lines.append("A capture ended partway through a frame; the complete frames were kept.")
            }
            show("Wi-Fi capture exported", lines.joined(separator: "\n"))
        } catch {
            show("Could not export the Wi-Fi capture", message(for: error))
        }
    }

    /// Marauder stamps packets with seconds since the board started, which
    /// Wireshark would show as January 1970. When every time is that
    /// small, shift them so the last packet falls at the newest file's
    /// modification time (when the board stopped writing).
    static func bootTimeOffset(files: [PcapFile], urls: [URL]) -> Double {
        let last = files.compactMap { $0.records.last?.timestamp }.max() ?? 0
        let first = files.compactMap { $0.records.first?.timestamp }.min() ?? 0
        guard first < 1_000_000_000, last < 1_000_000_000 else { return 0 }
        let modified = urls.compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max()
        guard let modified else { return 0 }
        return modified.timeIntervalSince1970 - last
    }

    static func message(for error: Error) -> String {
        switch error {
        case PcapFile.ReadError.notPcap: return "One of the files is not a classic pcap file."
        case WiFiPcapExport.ExportError.mixedLinkTypes: return "The captures mix raw 802.11 and radiotap frames. Export them separately."
        case WiFiPcapExport.ExportError.unsupportedLinkType(let type): return "Link type \(type) is not a Wi-Fi capture (raw 802.11 or radiotap)."
        default: return error.localizedDescription
        }
    }

    static func show(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}
#endif
