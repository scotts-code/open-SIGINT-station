// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI) && os(macOS)
import AppKit
import SIGINTOperations
import SwiftUI

/// The Decoders window's HD Radio tab: the station at the Listen
/// frequency, its programs and signal quality, and the add-in it needs.
struct HDRadioTab: View {
    let controller: StationController
    @Bindable var hd: HDRadio
    @State private var showsSetup = false

    var body: some View {
        Form {
            if hd.decoder == nil {
                Section {
                    Label(HDRadio.needsAddIn + " Press Set Up below.", systemImage: "puzzlepiece.extension")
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
            LabeledContent("nrsc5", value: hd.decoder?.path ?? "Not on this Mac").textSelection(.enabled)
            Button(AddInDecoder.hdRadio.buttonTitle(isReady: hd.decoder != nil)) { showsSetup = true }
                .sheet(isPresented: $showsSetup) { AddInSetupSheet(controller: controller, addIn: .hdRadio) }
        } header: {
            Text("Decoder")
        } footer: {
            Text("The app gives nrsc5 the station's signal and reads back its text and sound, all on this Mac. macOS keeps nrsc5 from using the network, writing files or reading yours.")
        }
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
