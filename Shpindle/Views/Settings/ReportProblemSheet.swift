// Purpose: Task 0190 — the "Report a problem" sheet: a note, Send, then "Sent" or a clear
// message. Opened from the reader More menu and from Settings → About.
//
// Key decisions:
// - The send runs in `DiagnosticsReportSender` (its own actor); the sheet only awaits it, so
//   it stays responsive. The model ignores a second tap while one send is running, and the
//   sheet cannot be dismissed mid-send, so a finished send always lands on a live model.
// - A failure keeps the note and offers "Try again"; "Sent" and "Saved" end the sheet.
//
// @coordinates-with: DiagnosticsReportSender.swift, SettingsView.swift, ReaderContainerView+Sheets.swift

import SwiftUI

@MainActor
@Observable
final class ReportProblemModel: Identifiable {
    let id = UUID()
    enum Phase: Equatable {
        case editing
        case sending
        case finished(ReportOutcome)
    }

    static let maxNoteCharacters = 2000

    var note = "" {
        didSet { if note.count > Self.maxNoteCharacters { note = String(note.prefix(Self.maxNoteCharacters)) } }
    }
    private(set) var phase = Phase.editing
    let context: ReportContext
    @ObservationIgnored private let submit: @MainActor (String, ReportContext) async -> ReportOutcome

    init(context: ReportContext, submit: @escaping @MainActor (String, ReportContext) async -> ReportOutcome) {
        self.context = context
        self.submit = submit
    }

    var trimmedNote: String { note.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canSend: Bool { phase == .editing && !trimmedNote.isEmpty }
    var isSending: Bool { phase == .sending }

    /// True once the report left the device or is saved to leave: nothing left to retry.
    var isDone: Bool {
        if case .finished(let outcome) = phase { return outcome == .sent || outcome == .queued }
        return false
    }

    func send() async {
        guard canSend else { return }
        phase = .sending
        phase = .finished(await submit(trimmedNote, context))
    }

    /// A failed send can be retried; "not enabled" and "signed out" will not change by retrying.
    var canTryAgain: Bool {
        guard case .finished(let outcome) = phase else { return false }
        if case .failed = outcome { return true }
        return false
    }

    func tryAgain() {
        if case .finished = phase, !isDone { phase = .editing }
    }
}

struct ReportProblemSheet: View {
    @State var model: ReportProblemModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $model.note)
                        .frame(minHeight: 140)
                        .disabled(model.phase != .editing)
                        .accessibilityIdentifier("reportProblemNote")
                } header: {
                    Text("What went wrong?")
                } footer: {
                    Text(footer)
                }
                if case .finished(let outcome) = model.phase {
                    Section {
                        Text(outcome.message)
                            .foregroundStyle(model.isDone ? Color.primary : Color.red)
                            .accessibilityIdentifier("reportProblemResult")
                        if model.canTryAgain {
                            Button("Try again") { model.tryAgain() }
                                .accessibilityIdentifier("reportProblemTryAgain")
                        }
                    }
                }
            }
            .navigationTitle("Report a problem")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !model.isDone {
                        Button("Cancel") { dismiss() }
                            .disabled(model.isSending)
                            .accessibilityIdentifier("reportProblemCancel")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if model.isDone {
                        Button("Done") { dismiss() }
                            .accessibilityIdentifier("reportProblemDone")
                    } else if model.isSending {
                        ProgressView().accessibilityIdentifier("reportProblemSending")
                    } else {
                        Button("Send") { Task { await model.send() } }
                            .disabled(!model.canSend)
                            .accessibilityIdentifier("reportProblemSend")
                    }
                }
            }
        }
        .interactiveDismissDisabled(model.isSending)
        .accessibilityIdentifier("reportProblemSheet")
    }

    private var footer: String {
        var what = "Sends your note, the build and device, and the recent app log"
        if let title = model.context.bookTitle { what += ", with the book \u{201C}\(title)\u{201D} and your place in it" }
        return what + ". No book text is sent."
    }
}
