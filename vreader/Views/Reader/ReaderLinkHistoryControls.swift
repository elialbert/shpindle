import SwiftUI

struct ReaderLinkHistoryControls: View {
    let theme: ReaderThemeV2
    let history: ReadiumLinkHistoryRouter
    let onMove: (ReadiumHistoryDirection) -> Void

    var body: some View {
        if history.canGoBack || history.canGoForward {
            HStack(spacing: 8) {
                if history.canGoBack {
                    pill("Back", icon: "chevron.left", id: "readerLinkHistoryBack", direction: .back)
                }
                if history.canGoForward {
                    pill("Forward", icon: "chevron.right", id: "readerLinkHistoryForward", direction: .forward)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .disabled(history.isNavigating)
        }
    }

    private func pill(
        _ title: String, icon: String, id: String, direction: ReadiumHistoryDirection
    ) -> some View {
        Button {
            onMove(direction)
        } label: {
            Label(title, systemImage: icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(theme.inkColor))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    theme.usesBackgroundImage ? Color.black.opacity(0.55) : Color(theme.chromeColor),
                    in: Capsule()
                )
                .overlay(Capsule().strokeBorder(Color(theme.ruleColor), lineWidth: 0.5))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
