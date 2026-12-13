// Purpose: Task 0180 — the reader's side of reading sessions and status: feeds
// the session recorder (open, page turns, taps, read-aloud, leave) and offers a
// non-modal "Mark as finished?" once the reader passes ~98% of a book that is
// not finished yet.
//
// Key decisions:
// - Every hook only hands a timestamp or a progression to the recorder; nothing
//   here waits on storage, so page turns and opens are untouched.
// - The prompt checks the status once per open, off the main thread, and only
//   after the threshold is crossed. A check that finishes after the user already
//   closed the prompt (or left) never brings it back.
//
// @coordinates-with: ReaderContainerView.swift, ReadingSessionRecorder.swift,
//   ReadingStatsStore.swift, ShpindexPositionOfferBanner.swift (look)

import SwiftUI

@MainActor
@Observable
final class ReadingFinishPrompt {
    static let threshold = 0.98

    private(set) var isVisible = false
    @ObservationIgnored private var checked = false
    @ObservationIgnored private var answered = false

    /// Call with each new place in the book. Cheap below the threshold.
    func progressionChanged(_ progression: Double?, check: @escaping @MainActor () async -> ReadingStatus?) {
        guard !checked, !answered, let progression, progression.isFinite, progression >= Self.threshold else { return }
        checked = true
        Task { [weak self] in
            let status = await check()
            guard let self, !self.answered, status != .finished else { return }
            withAnimation { self.isVisible = true }
        }
    }

    /// The user answered (either way): the prompt does not come back this open.
    func answer() {
        answered = true
        withAnimation { isVisible = false }
    }
}

struct ReadingFinishBanner: View {
    let theme: ReaderThemeV2
    let onFinish: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle")
                .foregroundStyle(Color(theme.subColor))
                .accessibilityHidden(true)
            Text("Mark as finished?")
                .font(.subheadline)
                .foregroundStyle(Color(theme.inkColor))
                .accessibilityIdentifier("finishPrompt.message")
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Text("Not now")
                    .font(.subheadline)
                    .foregroundStyle(Color(theme.subColor))
                    .frame(minHeight: 36)
            }
            .accessibilityIdentifier("finishPrompt.dismiss")
            Button(action: onFinish) {
                Text("Finished")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(theme.paperColor))
                    .padding(.horizontal, 14)
                    .frame(minHeight: 36)
                    .background(Capsule().fill(Color(theme.inkColor)))
            }
            .accessibilityIdentifier("finishPrompt.finish")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(theme == .photo ? theme.backgroundColor : theme.paperColor))
                .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(theme.ruleColor))
        )
        .environment(\.colorScheme, theme.preferredColorScheme)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("finishPrompt.banner")
    }
}

/// Feeds the recorder from the reader. A modifier so `ReaderContainerView.body`
/// stays inside the type-checker budget.
struct ReadingSessionTracking: ViewModifier {
    let fingerprintKey: String
    let format: String
    let isSpeaking: Bool
    let prompt: ReadingFinishPrompt
    @Environment(\.readingSessions) private var recorder
    /// This reader instance, so a replaced reader cannot close its successor's session.
    @State private var token = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear {
                recorder?.readerOpened(
                    fingerprintKey: fingerprintKey,
                    hasRealPages: BookFormat(rawValue: format.lowercased()) == .pdf,
                    token: token
                )
                recorder?.readAloudChanged(active: isSpeaking)
            }
            .onDisappear { recorder?.readerClosed(token: token) }
            .onReceive(NotificationCenter.default.publisher(for: .readerPositionDidChange)) { notification in
                guard let locator = notification.object as? Locator else { return }
                recorder?.readerPosition(totalProgression: locator.totalProgression, page: locator.page)
                guard let recorder else { return }
                let key = fingerprintKey
                prompt.progressionChanged(locator.totalProgression) { @MainActor in
                    await recorder.statusInfo(fingerprintKey: key).status
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .readerContentTapped)) { _ in
                recorder?.readerActivity()
            }
            .onChange(of: isSpeaking) { _, speaking in
                recorder?.readAloudChanged(active: speaking)
            }
    }
}

extension ReaderContainerView {
    @ViewBuilder
    func finishPromptOverlay(bottomSafeArea: CGFloat, hidden: Bool) -> some View {
        if finishPrompt.isVisible, !hidden {
            ReadingFinishBanner(
                theme: settingsStore.theme,
                onFinish: { markFinished() },
                onDismiss: { finishPrompt.answer() }
            )
            .frame(maxWidth: 520)
            .padding(.horizontal, 16)
            .padding(.bottom, bottomSafeArea + 72)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func markFinished() {
        finishPrompt.answer()
        guard let recorder = readingSessions else { return }
        let key = book.fingerprintKey
        Task { _ = await recorder.setStatus(.finished, fingerprintKey: key) }
    }
}
