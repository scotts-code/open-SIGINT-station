// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if os(macOS) && canImport(SwiftUI)
import AppKit
import SIGINTStation
import SwiftUI
import UniformTypeIdentifiers

/// Settings > Receivers: each receiver's file, what is in it, and what can
/// be done with it.
struct ReceiverSettingsPane: View {
    let controller: StationController

    var body: some View {
        let files: [ReceiverFile] = controller.receivers.files.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if files.isEmpty {
            Section {
                Text("Open a receiver, and it appears here with what the app keeps for it.")
                    .foregroundStyle(.secondary)
            }
        }
        ForEach(files) { file in
            ReceiverFileSection(controller: controller, file: file, isOpen: files.count == 1 || controller.isInUse(file))
        }
        Section {
            Text("A saved copy leaves out your notes, the last frequency and settings, and the code that recognizes the receiver, so you can share it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct ReceiverFileSection: View {
    let controller: StationController
    let file: ReceiverFile
    @State var isOpen: Bool
    @State private var isRenaming = false
    @State private var forgetting: ReceiverFilePart?
    @State private var copy: ReceiverFile?
    @State private var problem: String?

    private var saved: [ReceiverFilePart] { ReceiverFilePart.allCases.filter(file.has) }

    var body: some View {
        Section {
            DisclosureGroup(isExpanded: $isOpen) {
                if !file.notes.isEmpty { LabeledContent("Notes", value: file.notes) }
                if saved.isEmpty { Text("Nothing saved yet").foregroundStyle(.secondary) }
                ForEach(saved) { part in row(part) }
                buttons
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name).fontWeight(.semibold)
                    Text(controller.receiverFileNote(file)).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        }
        .alert("Forget this?", isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }), presenting: forgetting) { part in
            Button("Forget", role: .destructive) { problem = controller.forget(part, of: file.id) }
            Button("Cancel", role: .cancel) {}
        } message: { part in
            Text("\(part.title) of \(file.name). \(part.ifForgotten) This can’t be undone. To keep it, save a copy first.")
        }
        .sheet(isPresented: $isRenaming) {
            ReceiverNameSheet(controller: controller, file: file) { problem = $0 }
        }
        .sheet(item: $copy) { copy in
            LoadReceiverCopySheet(controller: controller, file: file, copy: copy) { problem = $0 }
        }
    }

    private func row(_ part: ReceiverFilePart) -> some View {
        LabeledContent {
            Button("Forget…") { forgetting = part }
                .accessibilityLabel("Forget \(part.title) of \(file.name)")
        } label: {
            Text(part.title)
            Text(ReceiverFileSummary.detail(part, of: file))
        }
    }

    private var buttons: some View {
        HStack {
            Button("Name and Notes…") { isRenaming = true }
            Button("Save a Copy…", action: saveCopy)
            Button("Load a Copy…", action: chooseCopy)
        }
    }

    private func saveCopy() {
        problem = nil
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.name.replacingOccurrences(of: "/", with: "-") + ReceiverFile.copySuffix
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try file.copyData().write(to: url, options: .atomic)
        } catch {
            problem = "The copy could not be saved: \(error.localizedDescription)"
        }
    }

    private func chooseCopy() {
        problem = nil
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = "Choose a copy of a receiver’s file. You then pick what to load from it."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            copy = try controller.receiverCopy(from: Data(contentsOf: url), for: file)
        } catch {
            problem = error.localizedDescription
        }
    }
}

private struct ReceiverNameSheet: View {
    let controller: StationController
    let file: ReceiverFile
    let done: (String?) -> Void
    @State private var name: String
    @State private var notes: String
    @Environment(\.dismiss) private var dismiss

    init(controller: StationController, file: ReceiverFile, done: @escaping (String?) -> Void) {
        self.controller = controller
        self.file = file
        self.done = done
        _name = State(initialValue: file.name)
        _notes = State(initialValue: file.notes)
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isTaken: Bool { controller.receivers.isTaken(trimmedName, except: file.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Name and Notes").font(.title2).fontWeight(.semibold)
            if controller.receivers.canRename(file) {
                TextField("Name", text: $name).textFieldStyle(.roundedBorder)
                if isTaken { Text("Another receiver has this name.").foregroundStyle(.secondary) }
            } else {
                Text(file.isConfirmed ? "The simulated receiver keeps its name." : "You name this receiver when the app asks which one it is.")
                    .foregroundStyle(.secondary)
            }
            TextField("Notes", text: $notes).textFieldStyle(.roundedBorder)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save") {
                    done(controller.renameReceiver(file.id, name: trimmedName, notes: notes))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedName.isEmpty || isTaken)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

/// Picks what to load from a copy. What is loaded replaces the receiver's own.
private struct LoadReceiverCopySheet: View {
    let controller: StationController
    let file: ReceiverFile
    let copy: ReceiverFile
    let done: (String?) -> Void
    @State private var parts: Set<ReceiverFilePart>
    @Environment(\.dismiss) private var dismiss

    init(controller: StationController, file: ReceiverFile, copy: ReceiverFile, done: @escaping (String?) -> Void) {
        self.controller = controller
        self.file = file
        self.copy = copy
        self.done = done
        _parts = State(initialValue: StationController.partsToLoad(copy, into: file))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Load a Copy into \(file.name)").font(.title2).fontWeight(.semibold)
            Text(copy.id == file.id ? "This is a copy of the same receiver."
                : "This is a copy of another receiver, \(copy.name). Its clock patterns probably fit any receiver of this model. The rest was measured on that one receiver.")
                .fixedSize(horizontal: false, vertical: true)
            ForEach(ReceiverFilePart.allCases.filter(copy.has)) { part in
                Toggle(isOn: Binding(get: { parts.contains(part) }, set: { if $0 { parts.insert(part) } else { parts.remove(part) } })) {
                    Text(part.title)
                    Text(ReceiverFileSummary.detail(part, of: copy)
                        + (file.has(part) ? ". Replaces yours: " + ReceiverFileSummary.detail(part, of: file) + "." : "."))
                }
            }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Load") {
                    done(controller.load(parts, from: copy, into: file.id))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(parts.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
#endif
