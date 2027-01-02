// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import SwiftUI

/// The Listen section in D-STAR: what is being read, in place of the
/// controls for sound.
struct DStarListenRow: View {
    let decoders: DecoderController
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(decoders.dstarListenStatus)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(decoders.dstarListenEntries.reversed()) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(entry.time, style: .time).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    DecodedText(entry)
                        .font(.callout)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Silent: the app reads D-STAR's callsigns and text. Its voice needs a decoder you add (Decode > Send Channel to Another Program).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                #if os(macOS)
                Button("Show All") {
                    decoders.tab = "log"
                    openWindow(id: DecoderWindow.windowID)
                }
                .controlSize(.small)
                .help("Open the Decoders window with everything decoded so far.")
                #endif
            }
        }
    }
}

/// The Listen section in FreeDV: what is heard, who it is, and where else to
/// listen.
struct FreeDVListenRow: View {
    let controller: StationController
    @Bindable var freeDV: FreeDVListener

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(freeDV.statusText)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if let place = freeDV.placeText {
                Text(place).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(controller.decoders.freeDVListenEntries.reversed()) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(entry.time, style: .time).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    DecodedText(entry).font(.callout).textSelection(.enabled)
                }
            }
            Toggle("Play sideband between voices", isOn: $freeDV.playsOrdinarySound)
                .controlSize(.small)
                .help("Hear the band as ordinary upper sideband while no FreeDV voice is decoded. A FreeDV signal itself sounds like a rough hiss. "
                      + "Off: silence between voices.")
            HStack(spacing: 6) {
                frequencyMenu
                Spacer(minLength: 0)
                FreeDVShowAllButton(decoders: controller.decoders)
            }
        }
    }

    private var frequencyMenu: some View {
        Menu("FreeDV Frequencies") {
            ForEach(FreeDVListener.dials, id: \.self) { (dial: Double) in
                Button(String(format: "%.4f MHz", dial / 1e6)) { controller.listenToFreeDV(atDial: dial) }
                    .disabled(!controller.canListen(at: dial) && !controller.receiverCanReach(dial))
            }
        }
        .controlSize(.small)
        .fixedSize()
        .help("Where FreeDV is usually heard, from the list in FreeDV 3.0. 14.236 MHz is the busiest. Moves the receiver if it has to.")
    }
}

/// Opens the log of everything decoded.
private struct FreeDVShowAllButton: View {
    let decoders: DecoderController
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some View {
        #if os(macOS)
        Button("Show All") {
            decoders.tab = "log"
            openWindow(id: DecoderWindow.windowID)
        }
        .controlSize(.small)
        .help("Open the Decoders window with everything decoded so far.")
        #else
        EmptyView()
        #endif
    }
}

#if os(macOS)
/// HD Radio in the Listen section, on an FM station: on or off, whether
/// HD or FM is heard, and the station's programs.
struct HDRadioListenRow: View {
    let controller: StationController
    @Bindable var hd: HDRadio
    @State private var showsSetup = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if hd.decoder == nil, !hd.isOn {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("HD Radio")
                        Text("Needs an add-in").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Set Up…") { showsSetup = true }
                        .controlSize(.small)
                        .help("HD Radio needs nrsc5, a separate free program that is not in this app. This shows how to add it.")
                } else {
                    Toggle("HD Radio", isOn: Binding(get: { hd.isOn }, set: { on in
                        if on { hd.playsInListen = true }
                        hd.setOn(on)
                    }))
                    .help("Play the station's digital sound in place of its FM sound, where it sends one.")
                    // Dimmed, not disabled: it can still be turned off.
                    .opacity(hd.isPaused ? 0.5 : 1)
                    Spacer()
                    if hd.isOn, !hd.isPaused {
                        if hd.programs.count > 1 {
                            Picker("Program", selection: $hd.program) {
                                ForEach(hd.programs) { Text(HDRadioTab.label($0)).tag($0.number) }
                            }
                            .labelsHidden()
                            .fixedSize()
                            .help("The station's digital programs. HD1 is the same as its FM sound. A change takes about 5 seconds.")
                        }
                        badge
                    }
                }
            }
            if hd.isOn {
                Text(hd.listenStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(hd.info.notFound ? "The station may not send an HD signal, or it is too weak here. If one turns up, it is used by itself." : "")
                if hd.isPlaying, let title = hd.info.title {
                    Text(title + (hd.info.artist.map { " · \($0)" } ?? ""))
                        .font(.callout)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
            }
        }
        // On the whole row: it changes once nrsc5 is found, with the dialog still open.
        .sheet(isPresented: $showsSetup) { AddInSetupSheet(controller: controller, addIn: .hdRadio) }
        .onAppear { hd.findDecoder() }
    }

    /// What is heard now.
    private var badge: some View {
        Text(hd.isPlaying ? "HD\(hd.program + 1)" : "FM")
            .font(.caption.bold())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(hd.isPlaying ? Color.white : Color.primary)
            .background(hd.isPlaying ? Color.green : Color.secondary.opacity(0.25), in: Capsule())
            .help(hd.isPlaying ? "You hear the digital sound." : "You hear the ordinary FM sound.")
            .accessibilityLabel(hd.isPlaying ? "Playing HD\(hd.program + 1)" : "Playing FM")
    }
}
#endif
#endif
