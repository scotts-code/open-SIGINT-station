// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI) && os(macOS)
import AppKit
import SwiftUI

/// The Decoders window's HD Radio tab: the station at the Listen
/// frequency, its programs and signal quality, and how to install nrsc5.
struct HDRadioTab: View {
    let controller: StationController
    @Bindable var hd: HDRadio
    @State private var asksToInstall = false

    var body: some View {
        Form {
            if hd.decoder == nil {
                Section {
                    Label(HDRadio.needsAddIn + " See Decoder below.", systemImage: "puzzlepiece.extension")
                }
            }
            Section {
                Toggle("Live HD Radio", isOn: Binding(get: { hd.isOn }, set: { hd.setOn($0) }))
                Text(status).font(.callout).foregroundStyle(.secondary)
                Picker("Program", selection: $hd.program) {
                    ForEach(hd.programs) { program in Text(Self.label(program)).tag(program.number) }
                }
                .help("The station's digital programs. HD1 is the same as its FM sound. A change takes about 5 seconds.")
                Toggle("Play it in Listen", isOn: $hd.playsInListen)
                    .help("Plays the program's sound in place of the FM sound while Listen is on. FM plays until there is digital sound, and again when it drops out.")
                if hd.isOn, hd.playsInListen { Text(soundStatus).font(.callout).foregroundStyle(.secondary) }
            } footer: {
                Text("Put the Listen frequency on an FM station, with the mode on WFM. The receiver must hear 200 kHz each side of it, with the MW and FM broadcast notch off.")
            }
            if case .decoding = hd.state { stationSection }
            decoderSection
        }
        .formStyle(.grouped)
        .onAppear { hd.findDecoder() }
    }

    // MARK: Station

    private var stationSection: some View {
        Section("Station") {
            LabeledContent("Name", value: hd.info.stationName ?? "…")
            if let slogan = hd.info.slogan { LabeledContent("Slogan", value: slogan) }
            if let message = hd.info.message { LabeledContent("Message", value: message) }
            if let alert = hd.info.alert { LabeledContent("Alert", value: alert).foregroundStyle(.orange) }
            LabeledContent("Title", value: hd.info.title ?? "…")
            LabeledContent("Artist", value: hd.info.artist ?? "…")
            if let album = hd.info.album { LabeledContent("Album", value: album) }
            LabeledContent("Signal quality", value: quality)
                .help("Modulation error ratio (MER) of the digital signal below and above the station's frequency: how far it stands above its errors. Higher is better.")
            LabeledContent("Bits received wrong", value: hd.info.bitErrorRate.map { String(format: "%.1f%%", 100 * $0) } ?? "…")
                .help("Bit error rate before the decoder corrects them. The recording this was tested on had 2% and played cleanly.")
            LabeledContent("Sound data rate", value: hd.info.audioKbps.map { String(format: "%.0f kbit/s", $0) } ?? "…")
                .help("How much data the station gives this program (bit rate). At a low rate speech can sound rough however good the signal is.")
        }
        .textSelection(.enabled)
    }

    private var quality: String {
        guard let lower = hd.info.lowerMERDB, let upper = hd.info.upperMERDB else { return "…" }
        return String(format: "%.1f dB below, %.1f dB above the station", lower, upper)
    }

    static func label(_ program: HDRadioInfo.Program) -> String {
        program.name + (program.type.isEmpty ? "" : ", \(program.type)") + (program.restricted ? " (restricted)" : "")
    }

    private var status: String {
        switch hd.state {
        case .off: return "Off"
        case let .waiting(reason), let .paused(reason): return reason
        case let .decoding(hz):
            let what = hd.info.synchronized ? "receiving the digital signal"
                : hd.info.notFound ? "no HD signal found. The station may not send one, or it is too weak here" : "looking for HD"
            return "\(FrequencyLabel.mhz(hz)): \(what)"
        }
    }

    private var soundStatus: String {
        if !controller.audio.enabled { return "Turn on Listen to hear it." }
        if hd.isPaused { return "Listen is playing its own sound." }
        return hd.isPlaying ? "Listen is playing HD\(hd.program + 1)." : "Listen is playing the FM sound."
    }

    // MARK: Decoder

    private var decoderSection: some View {
        Section {
            if let decoder = hd.decoder {
                LabeledContent("nrsc5", value: decoder.path).textSelection(.enabled)
            } else {
                Text("This app has no HD Radio decoder in it. It uses nrsc5, a separate free program that you add:")
                installRow
                Text("Or do it by hand. 1. Install Homebrew, if you do not have it, from its page.")
                Link("Homebrew", destination: URL(string: "https://brew.sh")!)
                Text("2. Open Terminal and paste these lines. They download the version of nrsc5 this app was tested with and build it, which takes a few minutes:")
                HStack {
                    ScrollView { Text(HDRadioInstaller.commands).font(.caption.monospaced()).textSelection(.enabled) }
                        .frame(maxHeight: 140)
                    Spacer()
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(HDRadioInstaller.commands, forType: .string)
                    }
                }
                Text("3. Homebrew asks whether to trust local/nrsc5/nrsc5. That is the recipe you just pasted: type y and press Return to go on, or n to stop.")
                Text("4. Come back here and press Look Again.")
            }
            HStack {
                Button("Look Again") { hd.findDecoder() }
                Button("Choose…") { hd.pickDecoder() }
                    .help("Pick the nrsc5 program yourself, if it is not in Homebrew's folder.")
                if controller.decoders.settings.nrsc5Path != nil {
                    Button("Use the Usual Folders") { hd.chooseDecoder(nil) }
                        .help("Forget the program you picked and look in Homebrew's folders.")
                }
                Spacer()
                Link("nrsc5 on GitHub", destination: URL(string: "https://github.com/theori-io/nrsc5")!)
            }
        } header: {
            Text("Decoder")
        } footer: {
            Text("The app gives nrsc5 the station's signal and reads back its text and sound, all on this Mac. macOS keeps nrsc5 from using the network, writing files or reading yours.")
        }
    }

    /// The Install button, and how the install is going.
    @ViewBuilder private var installRow: some View {
        let brew = HDRadioInstaller.brewFolder()
        HStack {
            Button("Install nrsc5…") { asksToInstall = true }
                .disabled(brew == nil || hd.installer.state == .running)
                .help("Shows what will run, then installs nrsc5 with Homebrew in a Terminal window.")
                .sheet(isPresented: $asksToInstall) { installSheet }
            if hd.installer.state == .running {
                ProgressView().controlSize(.small)
                Spacer()
                Button("Stop Waiting") { hd.installer.forget() }
                    .help("If you closed the Terminal window. This does not stop an install that is still running there.")
            }
        }
        switch hd.installer.state {
        case .running:
            Text("Installing in the Terminal window, which takes a few minutes. Homebrew asks there whether to trust the recipe: type y and press Return to go on, or n to stop.")
        case let .failed(reason):
            Label(reason, systemImage: "exclamationmark.triangle")
        case .idle:
            if brew == nil { Text("The button needs Homebrew, which is not on this Mac. Install it from its page first, then come back here.") }
        }
    }

    private var installSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Install nrsc5?").font(.headline)
            Text("A Terminal window opens and runs these lines. They download nrsc5 from GitHub, and what it needs from Homebrew, and build it on this Mac. Homebrew asks you there whether to trust the recipe.")
                .fixedSize(horizontal: false, vertical: true)
            ScrollView { Text(HDRadioInstaller.commands).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                .frame(height: 260)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { asksToInstall = false }
                    .keyboardShortcut(.cancelAction)
                Button("Install") {
                    asksToInstall = false
                    guard let brew = HDRadioInstaller.brewFolder() else { return }
                    hd.installer.start(brewFolder: brew, open: { NSWorkspace.shared.open($0) }, installed: { hd.findDecoder() })
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
    }

}

extension HDRadio {
    /// Asks for the nrsc5 program in a file panel.
    func pickDecoder() {
        let panel = NSOpenPanel()
        panel.title = "Choose nrsc5"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        chooseDecoder(url)
    }
}
#endif
