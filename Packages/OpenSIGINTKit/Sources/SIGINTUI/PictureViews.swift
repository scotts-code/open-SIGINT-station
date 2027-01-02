// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import CoreGraphics
import ImageIO
import SIGINTDecode
import SIGINTOperations
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

extension DecodedPicture {
    var cgImage: CGImage? {
        guard width > 0, height > 0, rgb.count == 3 * width * height, let provider = CGDataProvider(data: rgb as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: 3 * width, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)
    }

    var png: Data? {
        guard let image = cgImage else { return nil }
        let data = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(file, image, nil)
        return CGImageDestinationFinalize(file) ? data as Data : nil
    }
}

/// Slow-scan TV pictures: the newest large, and the others beside it.
struct PicturesTab: View {
    let controller: StationController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LiveStatusView(controller: controller, only: "SSTV")
            PicturesBar(decoders: controller.decoders)
            if controller.decoders.pictures.isEmpty {
                PicturesHint()
            } else {
                PicturesSplit(decoders: controller.decoders)
            }
        }
    }
}

private struct PicturesSplit: View {
    let decoders: DecoderController

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            PictureList(decoders: decoders)
                .frame(width: 170)
            PictureDetail(decoders: decoders)
        }
    }
}

private struct PicturesHint: View {
    var body: some View {
        Text("No pictures yet. Turn on Live SSTV and tune the receiver to 14.230 MHz, the busiest frequency. For a picture elsewhere, put the Listen frequency on it. The space station sends pictures on 145.800 MHz on some days.")
            .foregroundStyle(.secondary)
        Spacer()
    }
}

private struct PicturesBar: View {
    let decoders: DecoderController

    private var live: Binding<Bool> {
        Binding(get: { decoders.settings.sstvLive }, set: { decoders.settings.sstvLive = $0 })
    }

    private var count: String { decoders.pictures.count == 1 ? "1 picture" : "\(decoders.pictures.count) pictures" }

    var body: some View {
        HStack {
            Toggle("Live SSTV", isOn: live)
            Spacer()
            Text(count).foregroundStyle(.secondary)
                .help("Pictures are kept in memory only, the newest \(DecoderRunner.maximumPictures), until you save them.")
            Button("Clear") { decoders.clearPictures() }
                .disabled(decoders.pictures.isEmpty)
        }
    }
}

extension DecoderController {
    /// The chosen picture, or the newest.
    var pictureShown: ReceivedPicture? { pictures.first { $0.id == shownPicture } ?? pictures.last }
}

private struct PictureList: View {
    let decoders: DecoderController

    private var selection: Binding<ReceivedPicture.ID?> {
        Binding(get: { decoders.pictureShown?.id }, set: { id in
            // The newest one chosen means: go on with the newest.
            decoders.shownPicture = id == decoders.pictures.last?.id ? nil : id
        })
    }

    var body: some View {
        List(decoders.pictures.reversed(), selection: selection) { (item: ReceivedPicture) in
            VStack(alignment: .leading, spacing: 2) {
                PictureImage(picture: item.picture)
                    .frame(height: 90)
                Text(DecodeClock.shared.utcText(item.time) + " UTC").font(.caption).monospacedDigit()
                Text(DecodeClock.shared.localText(item.time) + " local").font(.caption).monospacedDigit()
                Text(item.mode).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct PictureImage: View {
    let picture: DecodedPicture

    var body: some View {
        if let image = picture.cgImage {
            Image(decorative: image, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fit)
        }
    }
}

private struct PictureDetail: View {
    let decoders: DecoderController

    var body: some View {
        if let item = decoders.pictureShown {
            VStack(alignment: .leading, spacing: 6) {
                PictureImage(picture: item.picture)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel(item.text)
                Text(item.text).textSelection(.enabled)
                Text(details(item)).font(.callout).foregroundStyle(.secondary)
                PictureButtons(decoders: decoders, item: item)
            }
        }
    }

    private func details(_ item: ReceivedPicture) -> String {
        var text = FrequencyLabel.mhz(item.frequencyHz) + ", " + DecodeClock.shared.both(item.time)
        if let snr = item.snrDB { text += String(format: ", %.0f dB above the noise in 2.5 kHz", snr) }
        return text
    }
}

private struct PictureButtons: View {
    let decoders: DecoderController
    let item: ReceivedPicture
    @State private var problem: String?

    var body: some View {
        HStack {
            #if os(macOS)
            Button("Save Picture…") { save() }
                .help("Saves the picture as a PNG file. While it is still arriving, this saves what has come so far.")
            Button("Copy") { copy() }
            #endif
            Button("Remove") { decoders.removePicture(item.id) }
                .disabled(!item.picture.isFinished)
            if let problem { Text(problem).font(.callout).foregroundStyle(.orange) }
        }
    }

    #if os(macOS)
    private func save() {
        problem = nil
        let panel = NSSavePanel()
        panel.nameFieldStringValue = item.fileName
        panel.allowedContentTypes = [.png]
        guard let data = item.picture.png, panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            problem = "Could not save the picture: \(error.localizedDescription)"
        }
    }

    private func copy() {
        guard let data = item.picture.png else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(data, forType: .png)
    }
    #endif
}
#endif
