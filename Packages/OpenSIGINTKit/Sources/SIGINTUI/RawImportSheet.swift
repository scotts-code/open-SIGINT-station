// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(SwiftUI)
import SIGINTCore
import SwiftUI

/// Asks for what a raw IQ file cannot say about itself: its sample format,
/// sample rate and center frequency. Guesses from the file name and WAV
/// header are filled in and their source is listed.
struct RawImportSheet: View {
    let controller: StationController
    @State private var draft: RawImportDraft
    @State private var rateText: String
    @State private var frequencyText: String

    init(controller: StationController, draft: RawImportDraft) {
        self.controller = controller
        _draft = State(initialValue: draft)
        _rateText = State(initialValue: draft.description.sampleRate.map { Self.trim($0) } ?? "")
        _frequencyText = State(initialValue: draft.description.centerFrequency.map { Self.trim($0 / 1e6) } ?? "")
    }

    private static func trim(_ value: Double) -> String {
        var text = String(format: "%.6f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    private var rate: Double? {
        Double(rateText.trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil }
    }

    private var frequency: Double? {
        Double(frequencyText.trimmingCharacters(in: .whitespaces)).map { $0 * 1e6 }
    }

    private var fileBytes: Int {
        let attributes = try? FileManager.default.attributesOfItem(atPath: draft.url.path)
        return (attributes?[.size] as? NSNumber)?.intValue ?? 0
    }

    private var durationText: String {
        guard let rate else { return "Enter the sample rate" }
        let usable = max(fileBytes - draft.description.headerBytes - draft.description.trailingBytes, 0)
        let samples = usable / draft.description.datatype.bytesPerSample
        let seconds = Double(samples) / rate
        return String(format: "%d samples, %.2f s", samples, seconds)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Describe \(draft.url.lastPathComponent)")
                .font(.headline)
            Text("A raw IQ file does not record its sample rate or frequency. Check the values below; the waterfall is only right if they are.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Form {
                Picker("Sample format", selection: $draft.description.datatype) {
                    ForEach(RawIQImport.choices, id: \.self) { type in
                        Text(Self.formatName(type)).tag(type)
                    }
                }
                .disabled(draft.description.isWAV)
                TextField("Sample rate (samples/s)", text: $rateText)
                HStack {
                    TextField("Center frequency (MHz)", text: $frequencyText, prompt: Text("unknown"))
                    MarkerFrequencyMenu { frequencyText = String(format: "%.6f", $0 / 1e6) }
                }
                LabeledContent("Length", value: durationText)
            }

            if !draft.description.notes.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(draft.description.notes, id: \.self) { note in
                        Label(note, systemImage: Self.icon(for: note))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Toggle("Save this description beside the file, so it opens without asking next time", isOn: $draft.saveDescription)
                .font(.callout)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { controller.cancelRawImport() }
                    .keyboardShortcut(.cancelAction)
                Button("Open") {
                    var finished = draft
                    finished.description.sampleRate = rate
                    finished.description.centerFrequency = frequency
                    controller.finishRawImport(finished)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(rate == nil)
            }
        }
        .padding(20)
        .frame(width: 480)
        .interactiveDismissDisabled()
    }

    private static func icon(for note: String) -> String {
        note.contains("Check") ? "exclamationmark.triangle" : "info.circle"
    }

    private static func formatName(_ type: SigMFDatatype) -> String {
        switch type.description {
        case "cu8": return "cu8: unsigned 8-bit (rtl_sdr)"
        case "ci8": return "ci8: signed 8-bit (HackRF)"
        case "ci16_le": return "ci16: signed 16-bit"
        case "cf32_le": return "cf32: 32-bit float (gqrx, GNU Radio)"
        case "cf64_le": return "cf64: 64-bit float"
        default: return type.description
        }
    }
}
#endif
