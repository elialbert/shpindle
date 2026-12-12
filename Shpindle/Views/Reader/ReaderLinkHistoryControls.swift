import SwiftUI

struct ReaderLinkHistoryControls: View {
    static let targetHeight: CGFloat = 44

    let theme: ReaderThemeV2
    /// Task 0159: the EPUB router or the PDF history.
    let history: any ReaderHistoryNavigating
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
            // Not disabled during a jump (it flickered): a move waits its turn.
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func pill(
        _ title: String, icon: String, id: String, direction: ReadiumHistoryDirection
    ) -> some View {
        Button {
            onMove(direction)
        } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(theme.inkColor))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    theme.readerChromeBackground,
                    in: Capsule()
                )
                .overlay(Capsule().strokeBorder(Color(theme.ruleColor), lineWidth: 0.5))
                .frame(minHeight: Self.targetHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
