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

    /// Writes a Homebrew recipe on the Mac and installs from it (Homebrew
    /// installs only from a "tap", a folder of recipes). It names the exact
    /// versions of nrsc5 and of the sound library it uses that were tested,
    /// not whatever is newest.
    static let installCommand = #"""
    F="$(brew --repository)/Library/Taps/local/homebrew-nrsc5/Formula"
    mkdir -p "$F" && cat > "$F/nrsc5.rb" <<'END'
    class Nrsc5 < Formula
      desc "HD Radio decoder"
      homepage "https://github.com/theori-io/nrsc5"
      url "https://github.com/theori-io/nrsc5.git", revision: "5c0de4d593defb94d03896fa4798b8ab20bf448b"
      version "5c0de4d"
      depends_on "autoconf" => :build
      depends_on "automake" => :build
      depends_on "cmake" => :build
      depends_on "libtool" => :build
      depends_on "pkgconf" => :build
      depends_on "fftw"
      depends_on "libao"
      depends_on "librtlsdr"
      def install
        inreplace "CMakeLists.txt", "GIT_TAG 2.11.2", "GIT_TAG 673a22a3c7c33e96e2ff7aae7c4d2bc190dfbf92"
        system "cmake", "-S", ".", "-B", "build", *std_cmake_args
        system "cmake", "--build", "build"
        system "cmake", "--install", "build"
      end
    end
    END
    brew install local/nrsc5/nrsc5
    """#

    var body: some View {
        Form {
            Section {
                Toggle("Live HD Radio", isOn: Binding(get: { hd.isOn }, set: { hd.setOn($0) }))
                Text(status).font(.callout).foregroundStyle(.secondary)
                Picker("Program", selection: $hd.program) {
                    ForEach(programs) { program in Text(label(program)).tag(program.number) }
                }
                .help("The station's digital programs. HD1 is the same as its FM sound. A change takes about 5 seconds.")
                Toggle("Play it in Listen", isOn: $hd.playsInListen)
                    .help("Plays the program's sound in place of the FM sound while Listen is on. FM plays until there is digital sound, and again when it drops out.")
                if hd.isOn, hd.playsInListen { Text(soundStatus).font(.callout).foregroundStyle(.secondary) }
            } footer: {
                Text("Put the Listen frequency on an FM station. The receiver must hear 200 kHz each side of it, with the MW and FM broadcast notch off.")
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

    private var programs: [HDRadioInfo.Program] {
        var list = hd.info.programs
        for number in Set([0, hd.program]) where !list.contains(where: { $0.number == number }) {
            list.append(HDRadioInfo.Program(number: number, type: ""))
        }
        return list.sorted { $0.number < $1.number }
    }

    private func label(_ program: HDRadioInfo.Program) -> String {
        program.name + (program.type.isEmpty ? "" : ", \(program.type)") + (program.restricted ? " (restricted)" : "")
    }

    private var status: String {
        switch hd.state {
        case .off: return "Off"
        case let .waiting(reason): return reason
        case let .decoding(hz):
            let what = hd.info.synchronized ? "receiving the digital signal" : "looking for a digital signal"
            return "\(FrequencyLabel.mhz(hz)): \(what)"
        }
    }

    private var soundStatus: String {
        if !controller.audio.enabled { return "Turn on Listen to hear it." }
        return hd.isPlaying ? "Listen is playing HD\(hd.program + 1)." : "Listen is playing the FM sound."
    }

    // MARK: Decoder

    private var decoderSection: some View {
        Section {
            if let decoder = hd.decoder {
                LabeledContent("nrsc5", value: decoder.path).textSelection(.enabled)
            } else {
                Text("This app has no HD Radio decoder in it. It uses nrsc5, a free program you install yourself:")
                Text("1. Install Homebrew, if you do not have it, from its page.")
                Link("Homebrew", destination: URL(string: "https://brew.sh")!)
                Text("2. Open Terminal and paste these lines. They download the version of nrsc5 this app was tested with and build it, which takes a few minutes:")
                HStack {
                    ScrollView { Text(Self.installCommand).font(.caption.monospaced()).textSelection(.enabled) }
                        .frame(maxHeight: 140)
                    Spacer()
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Self.installCommand, forType: .string)
                    }
                }
                Text("3. Homebrew asks whether to trust local/nrsc5/nrsc5. That is the recipe you just pasted: type y and press Return to go on, or n to stop.")
                Text("4. Come back here and press Look Again.")
            }
            HStack {
                Button("Look Again") { hd.findDecoder() }
                Button("Choose…") { choose() }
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

    private func choose() {
        let panel = NSOpenPanel()
        panel.title = "Choose nrsc5"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        hd.chooseDecoder(url)
    }
}
#endif
