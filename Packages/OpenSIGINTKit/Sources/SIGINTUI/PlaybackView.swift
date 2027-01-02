// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// SwiftUI exists only on Apple platforms; elsewhere this module is empty so
// the rest of the package still builds and tests (for example on Linux CI).
#if canImport(SwiftUI)
import SIGINTAnalysis
import SIGINTCore
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// SigMF metadata file. Declared here by extension only; the app does not
    /// claim ownership of the type. Plain data, as the Finder has it: as JSON,
    /// an open panel grayed these files out.
    static let sigmfMeta = UTType(filenameExtension: "sigmf-meta", conformingTo: .data) ?? .data
    static let sigmfData = UTType(filenameExtension: "sigmf-data", conformingTo: .data) ?? .data

    /// Everything Open Recording accepts: SigMF, and the raw IQ files
    /// `RawIQImport` can describe.
    static var recordingTypes: [UTType] {
        var types: [UTType] = [.sigmfMeta, .sigmfData, .wav]
        for ext in RawIQImport.fileExtensions.sorted() {
            if let type = UTType(filenameExtension: ext, conformingTo: .data) { types.append(type) }
        }
        types.append(.data)
        return types
    }
}

/// The Phase 0 main screen: open a SigMF recording and watch it play as a
/// live spectrum.
public struct PlaybackView: View {
    @State private var controller = PlaybackController()
    @State private var showingImporter = false
    @State private var rangeLow: Float = -120
    @State private var rangeHigh: Float = 0

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            if let recording = controller.recording {
                RecordingInfoBar(recording: recording, centerFrequency: controller.displayedCenterFrequency)
                Divider()
                SpectrumView(
                    powerDB: controller.spectrum,
                    centerFrequency: controller.displayedCenterFrequency,
                    sampleRate: recording.sampleRate,
                    range: rangeLow ... max(rangeHigh, rangeLow + 10)
                )
                Divider()
                transportBar(recording: recording)
            } else {
                emptyState
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingImporter = true
                } label: {
                    Label("Open Recording", systemImage: "folder")
                }
                .keyboardShortcut("o", modifiers: .command)
            }
        }
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.sigmfMeta, .sigmfData, .data]) { result in
            if case .success(let url) = result { controller.open(url: url) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            controller.open(url: url)
            return true
        }
        .alert("Could not open the recording", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(controller.errorMessage ?? "")
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { controller.errorMessage != nil && controller.recording == nil },
            set: { _ in }
        )
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "waveform")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("Open a SigMF recording")
                .font(.title2)
            Text("Choose a .sigmf-meta or .sigmf-data file, or drop one here.")
                .foregroundStyle(.secondary)
            Button("Open Recording…") { showingImporter = true }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private func transportBar(recording: SigMFRecording) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button {
                    controller.togglePlayback()
                } label: {
                    Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 20)
                }
                .keyboardShortcut(.space, modifiers: [])
                .help(controller.isPlaying ? "Pause" : "Play")

                Slider(
                    value: Binding(get: { controller.progress }, set: { controller.seek(toFraction: $0) }),
                    in: 0 ... 1
                )
                Text(timeString(controller.progress * recording.duration) + " / " + timeString(recording.duration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                Toggle("Loop", isOn: $controller.loops)
                    .toggleStyle(.button)
            }

            HStack(spacing: 16) {
                Picker("FFT", selection: $controller.settings.fftSize) {
                    ForEach(SpectrumAnalyzer.supportedSizes, id: \.self) { Text("\($0)").tag($0) }
                }
                .fixedSize()

                Picker("Window", selection: $controller.settings.window) {
                    ForEach(SpectrumWindow.allCases) { Text($0.name).tag($0) }
                }
                .fixedSize()

                Picker("Speed", selection: $controller.speed) {
                    ForEach([0.25, 0.5, 1.0, 2.0, 4.0], id: \.self) { Text("\($0, specifier: "%g")×").tag($0) }
                }
                .fixedSize()

                HStack(spacing: 4) {
                    Text("Average")
                    Slider(value: averagingBinding, in: 0 ... 0.98)
                        .frame(width: 100)
                }

                HStack(spacing: 4) {
                    Text("dB")
                    Stepper("\(Int(rangeLow))", value: $rangeLow, in: -200 ... -20, step: 10)
                        .fixedSize()
                    Stepper("\(Int(rangeHigh))", value: $rangeHigh, in: -100 ... 20, step: 10)
                        .fixedSize()
                }

                Spacer()

                Text(resolutionText(recording: recording))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
    }

    /// Slider position 0 is no averaging; higher is smoother.
    private var averagingBinding: Binding<Float> {
        Binding(
            get: { 1 - controller.settings.averaging },
            set: { controller.settings.averaging = max(1 - $0, 0.02) }
        )
    }

    private func resolutionText(recording: SigMFRecording) -> String {
        let size = controller.settings.fftSize
        let binWidth = recording.sampleRate / Double(size)
        let rbw = binWidth * controller.settings.window.enbwBins(size: size)
        return "Bin " + FrequencyFormatting.string(hertz: binWidth, decimals: 1)
            + " · RBW " + FrequencyFormatting.string(hertz: rbw, decimals: 1)
    }

    private func timeString(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "--:--" }
        let total = Int(seconds.rounded(.down))
        let tenths = Int((seconds - Double(total)) * 10)
        return String(format: "%d:%02d.%d", total / 60, total % 60, tenths)
    }
}

/// Facts about the open recording, shown above the spectrum.
struct RecordingInfoBar: View {
    let recording: SigMFRecording
    let centerFrequency: Double?

    var body: some View {
        HStack(spacing: 20) {
            Text(recording.name).font(.headline).lineLimit(1)
            field("Center", centerFrequency.map { FrequencyFormatting.string(hertz: $0) } ?? "unknown")
            field("Sample rate", FrequencyFormatting.sampleRate(recording.sampleRate))
            field("Type", recording.datatype.description)
            if let hardware = recording.metadata.hardware {
                field("Hardware", hardware)
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func field(_ title: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(title).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
        .font(.callout)
        .lineLimit(1)
    }
}

#endif
