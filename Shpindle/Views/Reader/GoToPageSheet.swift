// Purpose: Task 0078 — the "Go to page…" entry sheet and the container-level
// observers that publish the page map and present it. Validates against the
// book's `ReaderPageMap`; an invalid entry shows an inline error and does not
// jump. A jump posts `.readerGoToFraction`, closes, and announces the page.
//
// @coordinates-with: ReaderPageMap.swift, TOCSheet.swift, ReaderContainerView.swift,
//   ReaderBottomChrome.swift

import SwiftUI
import UIKit

struct GoToPageSheet: View {
    let theme: ReaderThemeV2
    let pageMap: ReaderPageMap
    let onJump: (Double) -> Void
    let onClose: () -> Void

    @State private var text = ""
    @State private var errorMessage: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Go to page")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                Button("Cancel", action: onClose)
                    .accessibilityIdentifier("goToPageCancel")
            }
            TextField(pageMap.rangeHint, text: $text)
                .keyboardType(pageMap.usesPrintLabels ? .default : .numberPad)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focused)
                .submitLabel(.go)
                .onSubmit(submit)
                .onChange(of: text) { _, _ in errorMessage = nil }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.07)))
                .accessibilityLabel("Page number")
                .accessibilityHint("Enter a page from \(pageMap.rangeHint)")
                .accessibilityIdentifier("goToPageField")
            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 13))
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("goToPageError")
            }
            Button(action: submit) {
                Text("Go")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color(theme.accentColor))
            .accessibilityIdentifier("goToPageGo")
            Spacer(minLength: 0)
        }
        .padding(20)
        .foregroundStyle(Color(theme.inkColor))
        .background(Color(theme.backgroundColor).ignoresSafeArea())
        // Task 0152 r1 #6: dimmed in the sheet itself, so both presentations
        // (reader chrome and the Contents sheet) follow the screen in Dark theme.
        .lowLightDimmed(.overlay, isActive: theme.supportsLowLight)
        .onAppear { focused = true }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("goToPageSheet")
    }

    private func submit() {
        switch pageMap.resolve(input: text) {
        case .invalid(let message):
            errorMessage = message
            UIAccessibility.post(notification: .announcement, argument: message)
        case .jump(let fraction):
            let title = pageMap.title(forFraction: fraction)
            onJump(fraction)
            onClose()
            UIAccessibility.post(notification: .screenChanged, argument: title)
        }
    }
}

/// Container-level plumbing: stores the host's page map and presents the sheet
/// when the page label is tapped.
struct GoToPageObservers: ViewModifier {
    @Binding var pageMap: ReaderPageMap?
    let theme: ReaderThemeV2
    @State private var isPresented = false

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .readerPageMapDidChange)) {
                pageMap = $0.object as? ReaderPageMap
            }
            .onReceive(NotificationCenter.default.publisher(for: .readerOpenGoToPage)) { _ in
                if let pageMap, pageMap.count > 0 { isPresented = true }
            }
            .sheet(isPresented: $isPresented) {
                if let pageMap {
                    GoToPageSheet(
                        theme: theme, pageMap: pageMap,
                        onJump: { NotificationCenter.default.post(name: .readerGoToFraction, object: $0) },
                        onClose: { isPresented = false }
                    )
                    .presentationDetents([.height(280)])
                }
            }
    }
}
