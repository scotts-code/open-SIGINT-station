// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(SwiftUI)
import SIGINTStation
import SwiftUI

extension View {
    /// The question which receiver was just opened, over the main window.
    func receiverQuestion(_ controller: StationController) -> some View {
        modifier(ReceiverQuestionSheet(controller: controller, desk: controller.receivers))
    }
}

private struct ReceiverQuestionSheet: ViewModifier {
    let controller: StationController
    @Bindable var desk: ReceiverDesk

    func body(content: Content) -> some View {
        content.sheet(isPresented: $desk.isAsking) {
            if let question = desk.question { ReceiverQuestionView(controller: controller, question: question) }
        }
    }
}

/// "Which receiver is this?": a new one, or one the app has a file for.
struct ReceiverQuestionView: View {
    let controller: StationController
    let question: ReceiverDesk.Question
    /// Nil: a new receiver.
    @State private var choice: ReceiverFile.ID?
    @State private var name: String
    @State private var keepEarlierData = true

    init(controller: StationController, question: ReceiverDesk.Question) {
        self.controller = controller
        self.question = question
        _choice = State(initialValue: question.suggested)
        let known = question.suggested.flatMap { id in ([question.current] + question.others).first { $0.id == id } }
        _name = State(initialValue: known?.name ?? question.suggestedName)
    }

    private var known: [ReceiverFile] { (question.current.isConfirmed ? [question.current] : []) + question.others }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var offersEarlierData: Bool { choice == nil && !question.current.isConfirmed && question.current.tookEarlierData }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(question.current.isConfirmed ? "Receiver Name" : "Which receiver is this?")
                .font(.title2).fontWeight(.semibold)
            Text("The app keeps one file for each receiver, with its birdies, calibration, notches and last settings.")
                .fixedSize(horizontal: false, vertical: true)
            if !known.isEmpty {
                Picker("This is", selection: $choice) {
                    ForEach(known) { file in Text(file.name).tag(ReceiverFile.ID?.some(file.id)) }
                    Text("A new receiver").tag(ReceiverFile.ID?.none)
                }
                .onChange(of: choice) { name = known.first { $0.id == choice }?.name ?? question.suggestedName }
            }
            TextField("Name", text: $name, prompt: Text("Shack RSPduo"))
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            if offersEarlierData {
                Toggle(isOn: $keepEarlierData) {
                    Text("Use what was saved for this model")
                    Text(ReceiverFileSummary.text(question.current) + ". The old files stay as a backup.")
                }
            }
            HStack {
                Button(question.current.isConfirmed ? "Cancel" : "Ask Later") { later() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedName.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func later() {
        if question.current.isConfirmed { controller.receivers.isAsking = false } else { controller.receivers.putOffQuestion() }
    }

    private func save() {
        guard !trimmedName.isEmpty else { return }
        if let choice {
            controller.answerReceiverQuestion(.known(choice, name: trimmedName))
        } else {
            controller.answerReceiverQuestion(.new(name: trimmedName, keepEarlierData: keepEarlierData))
        }
    }
}
#endif
