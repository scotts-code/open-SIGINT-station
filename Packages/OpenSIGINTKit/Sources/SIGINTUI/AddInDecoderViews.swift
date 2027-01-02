// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if os(macOS) && canImport(MetalKit) && canImport(SwiftUI)
import AppKit
import SwiftUI

/// Settings > Decoders: the decoders that need a program of their own.
struct AddInDecoderSection: View {
    let controller: StationController

    var body: some View {
        Section {
            ForEach(AddInDecoder.allCases) { addIn in AddInDecoderRow(controller: controller, addIn: addIn) }
        } header: {
            Text("Add-in decoders")
        } footer: {
            Text("These decoders are not part of this app. Each needs a separate free program that you add. Without it, that kind of signal is not decoded.")
        }
        .onAppear { controller.decoders.hdRadio.findDecoder() }
    }
}

private struct AddInDecoderRow: View {
    let controller: StationController
    let addIn: AddInDecoder
    @State private var showsSteps = false

    var body: some View {
        let status: AddInDecoder.Status = controller.decoders.status(of: addIn)
        LabeledContent {
            Button(addIn.buttonTitle(isReady: status.isReady)) { showsSteps = true }
        } label: {
            Text(addIn.name)
            Text(addIn.summary)
            AddInStatusLabel(text: status.text, isReady: status.isReady)
        }
        .sheet(isPresented: $showsSteps) { AddInSetupSheet(controller: controller, addIn: addIn) }
    }
}

private struct AddInStatusLabel: View {
    let text: String
    let isReady: Bool

    var body: some View {
        Label(text, systemImage: isReady ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(isReady ? Color.green : Color.orange)
    }
}

/// What the separate program is, and the steps to add it.
struct AddInSetupSheet: View {
    let controller: StationController
    let addIn: AddInDecoder

    var body: some View {
        switch addIn {
        case .hdRadio: HDRadioSetupSheet(hd: controller.decoders.hdRadio, controller: controller)
        case .digitalVoice: DigitalVoiceSetupSheet(link: controller.decoders.link, controller: controller)
        }
    }
}

// MARK: Parts of both dialogs

private struct SetupSheetFrame<Content: View, About: View>: View {
    let title: String
    let intro: String
    @ViewBuilder let content: Content
    @ViewBuilder let about: About
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.title2).fontWeight(.semibold)
            Text(intro).fixedSize(horizontal: false, vertical: true)
            content
            Divider()
            HStack {
                about
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}

private struct SetupStep<Controls: View>: View {
    let number: Int
    let title: String
    let text: String
    var isDone = false
    @ViewBuilder let controls: Controls

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: isDone ? "checkmark.circle.fill" : "\(number).circle.fill")
                .font(.title2)
                .foregroundStyle(isDone ? Color.green : Color.secondary)
                .accessibilityLabel(isDone ? "Step \(number), done" : "Step \(number)")
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.semibold)
                Text(text).fixedSize(horizontal: false, vertical: true)
                controls
            }
        }
    }
}

private func copyToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

// MARK: HD Radio

private struct HDRadioSetupSheet: View {
    let hd: HDRadio
    let controller: StationController

    var body: some View {
        SetupSheetFrame(title: "Set Up HD Radio",
                        intro: "HD Radio needs nrsc5, a separate free program that is not part of this app. macOS keeps it from using the network, writing files or reading yours.") {
            HStack {
                AddInStatusLabel(text: hd.decoder.map { "Ready: " + $0.path } ?? "nrsc5 is not on this Mac yet", isReady: hd.decoder != nil)
                    .textSelection(.enabled)
                Spacer()
                Button("Look Again") { hd.findDecoder() }
            }
            homebrew
            HDRadioInstallStep(hd: hd)
            find
            SetupStep(number: 4, title: "Try it",
                      text: "Put Listen on a strong FM station in WFM, then turn on HD Radio in the Listen section.") { EmptyView() }
        } about: {
            Link("About nrsc5", destination: URL(string: "https://github.com/theori-io/nrsc5")!)
        }
        .onAppear { hd.findDecoder() }
    }

    private var homebrew: some View {
        let isThere = HDRadioInstaller.brewFolder() != nil
        let text = "Homebrew is a free tool that installs programs like nrsc5. "
            + (isThere ? "It is on this Mac already." : "It is not on this Mac. Its page shows how to install it. Then press Look Again.")
        return SetupStep(number: 1, title: "Install Homebrew", text: text, isDone: isThere) {
            if !isThere { Link("Homebrew's page", destination: URL(string: "https://brew.sh")!) }
        }
    }

    private var find: some View {
        SetupStep(number: 3, title: "Come back here",
                  text: "The app finds nrsc5 by itself. If you installed it somewhere else, show the app where it is.") {
            HStack {
                Button("Choose…") { hd.pickDecoder() }
                if controller.decoders.settings.nrsc5Path != nil {
                    Button("Use the Usual Folders") { hd.chooseDecoder(nil) }
                        .help("Forget the program you picked and look in Homebrew's folders.")
                }
            }
        }
    }
}

/// The install button, the lines it runs, and how the install is going.
private struct HDRadioInstallStep: View {
    let hd: HDRadio
    @State private var showsCommands = false

    var body: some View {
        SetupStep(number: 2, title: "Install nrsc5",
                  text: "The button opens a Terminal window where you can follow each step. It takes a few minutes. When Homebrew asks whether to trust the recipe, type y and press Return to go on, or n to stop.",
                  isDone: hd.decoder != nil) {
            HStack {
                Button("Install nrsc5") { install() }
                    .disabled(HDRadioInstaller.brewFolder() == nil || hd.installer.state == .running || hd.decoder != nil)
                    .help("Runs the lines below in a Terminal window. They download nrsc5 from GitHub, and what it needs from Homebrew, and build it on this Mac.")
                Button("Copy the Commands") { copyToPasteboard(HDRadioInstaller.commands) }
                    .help("To paste them into Terminal yourself.")
            }
            progress
            DisclosureGroup("Show what it runs", isExpanded: $showsCommands) {
                ScrollView {
                    Text(HDRadioInstaller.commands).font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 140)
            }
        }
    }

    @ViewBuilder private var progress: some View {
        switch hd.installer.state {
        case .running:
            HStack {
                ProgressView().controlSize(.small)
                Text("Installing in the Terminal window.")
                Button("Stop Waiting") { hd.installer.forget() }
                    .help("If you closed the Terminal window. This does not stop an install that is still running there.")
            }
        case let .failed(reason):
            Label(reason, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
        case .idle:
            EmptyView()
        }
    }

    private func install() {
        guard let brew = HDRadioInstaller.brewFolder() else { return }
        hd.installer.start(brewFolder: brew, open: { NSWorkspace.shared.open($0) }, installed: { hd.findDecoder() })
    }
}

// MARK: Digital voice

private struct DigitalVoiceSetupSheet: View {
    @Bindable var link: ChannelLink
    let controller: StationController
    @State private var problem: String?

    var body: some View {
        let status: AddInDecoder.Status = controller.decoders.status(of: .digitalVoice)
        SetupSheetFrame(title: "Connect DSD-neo for Digital Voice",
                        intro: "Digital voice needs DSD-neo, a separate free program that is not part of this app. It runs beside the app and plays the voice. You start it yourself, so this app cannot limit what it does on your Mac.") {
            VStack(alignment: .leading, spacing: 4) {
                AddInStatusLabel(text: status.isReady ? status.text : "No program is connected", isReady: status.isReady)
                if link.isOn { Text(link.statusText).font(.callout).foregroundStyle(.secondary) }
            }
            SetupStep(number: 1, title: "Get DSD-neo",
                      text: "Download the Mac version from its page and copy its folder out of the disk image.") {
                Link("DSD-neo on GitHub", destination: URL(string: "https://github.com/arancormonk/dsd-neo")!)
            }
            SetupStep(number: 2, title: "Say what the signal is", text: "This goes into the command in step 4.") {
                Picker("Signal type", selection: $link.mode) {
                    ForEach(OutsideMode.allCases) { mode in Text(mode.name).tag(mode) }
                }
                .labelsHidden()
                .fixedSize()
            }
            send
            start
        } about: {
            EmptyView()
        }
    }

    private var send: some View {
        SetupStep(number: 3, title: "Send it the Listen channel",
                  text: "Only programs on this Mac can connect. Private bands are never sent.", isDone: link.isOn) {
            Button(link.isOn ? "Stop Sending" : "Start Sending") { problem = link.setOn(!link.isOn) }
            if let problem { Text(problem).foregroundStyle(.orange) }
        }
    }

    private var start: some View {
        SetupStep(number: 4, title: "Start DSD-neo",
                  text: "Open Terminal in the DSD-neo folder, paste the command and press Return. The line at the top then says a program is connected.") {
            Button("Copy the Command") { copyToPasteboard(link.command ?? "") }
                .disabled(link.command == nil)
            if link.command == nil {
                Text("The command is ready once a receiver is running and sending is on.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
#endif
