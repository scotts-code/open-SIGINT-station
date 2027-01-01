// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTCore
import SIGINTDisplay
import SwiftUI

// The main window's toolbar: what is used all the time while tuning. What
// it does is in StationController+Toolbar.swift. Every part keeps its width,
// so nothing moves while numbers change.

// MARK: The bar

#if os(macOS)
/// The Mac's toolbar, across the whole window in its title bar.
struct StationToolbar: ToolbarContent {
    let controller: StationController

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) { SidebarButton(layout: controller.layout) }
        ToolbarItem(placement: .navigation) { ReceiverToolbarGroup(controller: controller) }
        ToolbarItem(placement: .navigation) { ListenToolbarGroup(controller: controller) }
        ToolbarItem(placement: .navigation) { RecordToolbarButton(controller: controller) }
        ToolbarItem(placement: .primaryAction) { DetailsButton(layout: controller.layout) }
    }
}
#else
/// The same controls as a row above the window's content, until the iPad and
/// iPhone get a layout of their own.
struct StationToolbarRow: View {
    let controller: StationController

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 16) {
                SidebarButton(layout: controller.layout)
                ReceiverToolbarGroup(controller: controller)
                ListenToolbarGroup(controller: controller)
                RecordToolbarButton(controller: controller)
                DetailsButton(layout: controller.layout)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
    }
}
#endif

// MARK: Receiver

/// Start or Stop, and the receiver's center frequency.
private struct ReceiverToolbarGroup: View {
    let controller: StationController

    /// With two tuners, says which one the frequency is for.
    private var caption: String {
        controller.channelSettings.count > 1 ? "Tuner \(controller.displayedChannel + 1) center, MHz" : "Receiver center, MHz"
    }

    var body: some View {
        HStack(spacing: 10) {
            StartStopButton(controller: controller)
            ToolbarField(caption: caption) { frequency }
            .disabled(controller.receiver == nil)
        }
    }

    /// With two tuners: of the one shown, as in the sidebar.
    private var center: Double? {
        controller.receiver == nil ? controller.captureCenter : controller.displayedSettings?.centerFrequencyHz
    }

    @ViewBuilder
    private var frequency: some View {
        let step: String = FrequencyFormatting.string(hertz: controller.receiverStep)
        FrequencyEntry(title: "Receiver center", hertz: center,
                       help: "The receiver's center frequency in MHz. Type a value and press Return.") { controller.enterReceiverFrequency($0) }
        Stepper("Tune the receiver", onIncrement: { controller.stepReceiver(1) }, onDecrement: { controller.stepReceiver(-1) })
            .labelsHidden()
            .help("Tunes the receiver up or down by \(step), onto round frequencies. The step is about a tenth of the sample rate.")
        Menu {
            HistoryMenuItems(history: controller.receiverHistory, step: { controller.stepReceiverHistory($0) }, go: { controller.goToReceiverHistory($0) })
            MarkerMenuSection(controller: controller) { controller.tune(to: $0) }
        } label: {
            Image(systemName: "chevron.down")
        }
        .toolbarArrowMenu(label: "Receiver frequencies", help: "Back, Forward and the receiver frequencies visited this session, and your markers.")
    }
}

private struct StartStopButton: View {
    let controller: StationController

    var body: some View {
        let runs = controller.sourceName != nil
        Button {
            if runs { controller.stop() } else { controller.startLastReceiver() }
        } label: {
            Label(runs ? "Stop" : "Start", systemImage: runs ? "stop.fill" : "play.fill")
                .labelStyle(.titleAndIcon)
                // As wide for either word.
                .frame(width: 58)
        }
        .disabled(!runs && controller.startableReceiver == nil)
        .help(help(runs: runs))
    }

    private func help(runs: Bool) -> String {
        if runs {
            return controller.receiver == nil ? "Close the recording."
                : "Stop and release the receiver (⌘.). It will not reopen at the next launch until you start it again."
        }
        if let device = controller.startableReceiver { return "Start \(device.name) with the settings it had." }
        return "Starts the receiver used last, when it is plugged in. Choose another under Source in the sidebar's Radio tab, or in the Receiver menu."
    }
}

// MARK: Listen

/// Listen on or off, its frequency, mode and volume. One view of its own, so
/// another Listen line can take its place.
private struct ListenToolbarGroup: View {
    @Bindable var controller: StationController

    var body: some View {
        let isOn = controller.audio.enabled
        HStack(spacing: 10) {
            Toggle(isOn: Binding(get: { controller.audio.enabled }, set: { controller.setAudioEnabled($0) })) {
                // The words say it too, not only the color.
                Text(isOn ? "Listen: On" : "Listen: Off").frame(width: 74)
            }
            .toggleStyle(.button)
            .help("Listen to the signal at the listening frequency: demodulate it and play it on the speakers (⌘L). Its other controls are in the sidebar's Radio tab.")
            ToolbarField(caption: "Listen frequency, MHz, and mode") {
                FrequencyEntry(title: "Listen frequency", hertz: controller.audio.demod.vfoFrequency,
                               help: "The frequency being listened to (the VFO). It moves within the span the receiver is tuned to without retuning the receiver; "
                                   + "click the waterfall to set it. A frequency outside that span asks before moving the receiver.") { controller.enterListenFrequency($0) }
                Menu {
                    HistoryMenuItems(history: controller.listenHistory, step: { controller.stepListenHistory($0) }, go: { controller.goToListenHistory($0) })
                    MarkerMenuSection(controller: controller) { controller.requestListening(at: $0) }
                    MemoryMenuSection(controller: controller)
                } label: {
                    Image(systemName: "chevron.down")
                }
                .toolbarArrowMenu(label: "Listen frequencies", help: "Back, Forward and the listening frequencies visited this session, your markers, and the memories in the chosen bank.")
                Picker("Mode", selection: Binding(get: { controller.audio.mode }, set: { controller.pickListenMode($0) })) {
                    ForEach(ListenMode.allCases) { Text($0.name).tag($0) }
                }
                .labelsHidden()
                .frame(width: 92)
                .help("Mode\nAM: broadcast and aircraft. USB and LSB: voice on HF (LSB below 10 MHz by convention). CW: Morse, heard as a 700 Hz tone. "
                      + "NFM: VHF and UHF voice. WFM: FM broadcast. D-STAR shows call signs and messages, without sound. FreeDV plays digital voice on the ham bands.")
            }
            .disabled(!isOn)
            HStack(spacing: 6) {
                Button {
                    controller.audio.muted.toggle()
                } label: {
                    Image(systemName: controller.audio.muted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 20)
                }
                .accessibilityLabel(controller.audio.muted ? "Unmute" : "Mute")
                .help((controller.audio.muted ? "Unmute" : "Mute") + " the speakers (⌥⌘M).")
                Slider(value: volume, in: 0 ... 100) { Text("Volume") }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 84)
                    .help("Speaker volume. Does not change what goes into a WAV file.")
                Text("100%")
                    .hidden()
                    .overlay(alignment: .trailing) { Text(String(format: "%.0f%%", volume.wrappedValue)) }
                    .font(.callout.monospacedDigit())
                    .accessibilityHidden(true)
            }
            .disabled(!isOn)
        }
        .disabled(controller.sourceName == nil)
    }

    private var volume: Binding<Double> {
        let controller = controller
        return Binding(get: { Double(controller.audio.volume) * 100 }, set: { controller.audio.volume = Float($0 / 100) })
    }
}

// MARK: Record

/// Records I/Q with a click; the arrow beside it has the other recordings.
private struct RecordToolbarButton: View {
    let controller: StationController

    var body: some View {
        let records = controller.isRecording
        Group {
            if controller.receiver == nil {
                // A recording that is played back has nothing to record but
                // the sound.
                Menu { RecordMenuItems(controller: controller) } label: { title("Record", icon: "record.circle") }
            } else {
                Menu {
                    RecordMenuItems(controller: controller)
                } label: {
                    title(records ? "Stop I/Q" : "Record I/Q", icon: records ? "stop.circle.fill" : "record.circle")
                } primaryAction: {
                    if records { controller.stopRecording() } else { controller.startRecording() }
                }
            }
        }
        .frame(width: 128)
        .disabled(controller.sourceName == nil)
        .help(records ? "Stop the I/Q recording (⇧⌘R)."
              : "Record the raw I/Q of everything the receiver captures as SigMF (⇧⌘R). The arrow has the last seconds in memory, and audio.")
    }

    private func title(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon).labelStyle(.titleAndIcon)
    }
}

private struct RecordMenuItems: View {
    let controller: StationController

    var body: some View {
        if controller.isRecording {
            Button("Stop I/Q Recording") { controller.stopRecording() }
        } else {
            Button("Record I/Q") { controller.startRecording() }.disabled(controller.receiver == nil)
            Button("Save Last \(HistoryFormat.seconds(controller.rollingBufferSeconds)) of I/Q") {
                controller.recordFromBuffer(seconds: controller.rollingBufferSeconds)
            }
            .disabled(controller.receiver == nil)
        }
        Divider()
        if controller.isRecordingAudio {
            Button("Stop Audio Recording") { controller.stopAudioRecording() }
        } else {
            Button("Record Audio (WAV)") { controller.startAudioRecording() }.disabled(!controller.audio.enabled)
        }
    }
}

// MARK: Parts

/// A small caption over its controls.
private struct ToolbarField<Content: View>: View {
    let caption: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(caption).font(.caption2).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                .accessibilityHidden(true)
            HStack(spacing: 4) { content() }.controlSize(.small)
        }
    }
}

/// A frequency in MHz: shows the present one, and takes what is typed at Return.
private struct FrequencyEntry: View {
    let title: String
    let hertz: Double?
    let help: String
    let enter: (String) -> Void
    @State private var text = ""

    var body: some View {
        TextField(title, text: $text)
            .textFieldStyle(.roundedBorder)
            .font(.body.monospacedDigit())
            .frame(width: 104)
            .help(help)
            .onSubmit {
                enter(text)
                show()
            }
            .onAppear(perform: show)
            .onChange(of: hertz) { show() }
    }

    private func show() { text = hertz.map(StationController.megahertzText) ?? "" }
}

private extension View {
    /// A menu that is only an arrow, beside the field it belongs to.
    func toolbarArrowMenu(label: String, help: String) -> some View {
        menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 18)
            .accessibilityLabel(label)
            .help(help)
    }
}

/// Back, Forward and the frequencies visited this session.
private struct HistoryMenuItems: View {
    let history: FrequencyHistory
    let step: (Int) -> Void
    let go: (Int) -> Void

    var body: some View {
        Button("Back") { step(-1) }.disabled(!history.canGoBack)
        Button("Forward") { step(1) }.disabled(!history.canGoForward)
        if history.entries.count > 1 {
            Section("Recent") {
                ForEach(Array(history.entries.enumerated()).reversed(), id: \.offset) { position, frequency in
                    Toggle(TuningHistoryControls.text(frequency), isOn: Binding(get: { position == history.index }, set: { _ in go(position) }))
                }
            }
        }
    }
}

private struct MarkerMenuSection: View {
    let controller: StationController
    let apply: (Double) -> Void

    var body: some View {
        if !controller.markers.isEmpty {
            Section("Markers") {
                ForEach(controller.markers) { marker in Button(marker.title) { apply(marker.frequency) } }
            }
        }
    }
}

private struct MemoryMenuSection: View {
    let controller: StationController

    var body: some View {
        let book = controller.memories.book
        let memories = book.memories(in: book.choice)
        if !memories.isEmpty {
            Divider()
            // A bank can hold hundreds: a submenu scrolls.
            Menu("Memories") {
                ForEach(memories) { memory in
                    Button(memory.label + " " + memory.station.name) { controller.jump(toMemory: memory.id) }
                        .disabled(controller.memoryRefusal(memory.station) != nil)
                }
            }
        }
    }
}

// MARK: Under the toolbar

/// Above the spectrum: a listening frequency the receiver's span doesn't
/// hold, typed or left behind by a retune, and what to do about it. Here and
/// not in the sidebar, which can be at another tab.
struct ListenOutsideBar: View {
    let controller: StationController

    var body: some View {
        if let wanted = controller.waitingListenEntry {
            bar(wanted: wanted, typed: true)
        } else if controller.listeningOutsideReceiver {
            bar(wanted: controller.audio.demod.vfoFrequency, typed: false)
        }
    }

    private func bar(wanted: Double, typed: Bool) -> some View {
        let reachable = controller.receiverCanReach(wanted)
        let frequency: String = StationController.megahertzText(wanted) + " MHz"
        let text: String = message(frequency, typed: typed, reachable: reachable)
        return VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    note(text)
                    Spacer(minLength: 0)
                    buttons(wanted: wanted, frequency: frequency, typed: typed, reachable: reachable)
                }
                // In the narrow column of the Listen window.
                VStack(alignment: .leading, spacing: 4) {
                    note(text)
                    HStack(spacing: 6) { buttons(wanted: wanted, frequency: frequency, typed: typed, reachable: reachable) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .font(.callout)
            .controlSize(.small)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.orange.opacity(0.15))
            Divider()
        }
    }

    private func note(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func buttons(wanted: Double, frequency: String, typed: Bool, reachable: Bool) -> some View {
        if reachable {
            Button("Move Receiver There") {
                if typed { controller.moveReceiverToWaitingEntry() } else { controller.moveReceiver(toListenAt: wanted) }
            }
            .help("Retune the receiver so \(frequency) is inside its span, then listen there. On a receiver with a center spike the center goes a little below, off the signal.")
        }
        if typed {
            Button("Cancel") { controller.listenEntryOutside = nil }
                .help("Keep listening where you were.")
        } else {
            Button("Bring VFO Back") { controller.bringVFOIntoReceiverSpan() }
                .help("Move the listening frequency into the middle of the span the receiver is tuned to.")
        }
    }

    private func message(_ frequency: String, typed: Bool, reachable: Bool) -> String {
        guard typed else { return "The listening frequency is outside what the receiver is tuned to, so nothing is heard." }
        return frequency + (reachable ? " is outside what the receiver is tuned to." : " is outside what this receiver can tune to.")
            + " Listen stayed where it was."
    }
}
#endif
