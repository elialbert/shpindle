// Purpose: Feature #60 WI-6c — the `ReaderMoreMenuActionObservers`
// modifier that bundles every More-menu notification observer for the
// host. Split out of `ReaderMorePopover.swift` to keep both files under
// the ~300-line guideline.
//
// @coordinates-with: ReaderMorePopover.swift, ReaderMoreMenuRow.swift,
//   ReaderThemeV2.swift, ReaderContainerView+Sheets.swift,
//   ReaderNotifications.swift

#if canImport(UIKit)
import SwiftUI

// MARK: - More-menu action observers

/// Feature #60 WI-6c / Feature #56 WI-8: bundles every More-menu
/// notification observer into a single modifier, mirroring
/// `ReaderToolbarActionObservers` (WI-6b). `ReaderContainerView`
/// applies it as one `.modifier(...)` rather than chained
/// `.onReceive`s — its `body` is already near the Swift type-checker's
/// expression-complexity ceiling.
///
/// Each observer maps its notification back to the `ReaderMoreMenuRow`
/// that posted it via `ReaderMoreMenuRow(notification:)` (the inverse
/// of `.notification`) and hands the row to a single
/// `(ReaderMoreMenuRow) -> Void` callback, so the host has one action
/// funnel for the entire row set.
struct ReaderMoreMenuActionObservers: ViewModifier {
    let onAction: (ReaderMoreMenuRow) -> Void

    func body(content: Content) -> some View {
        // SwiftUI `.onReceive` needs one publisher per concrete name —
        // a dynamic set can't be observed — but each routes through the
        // inverse initializer so the row resolution is single-sourced
        // and round-trip-tested.
        content
            .onReceive(NotificationCenter.default.publisher(for: .readerMoreReadAloud), perform: dispatch)
            .onReceive(NotificationCenter.default.publisher(for: .readerMoreBookDetails), perform: dispatch)
            .onReceive(NotificationCenter.default.publisher(for: .readerMoreShareBook), perform: dispatch)
            .onReceive(NotificationCenter.default.publisher(for: .readerMoreExportAnnotations), perform: dispatch)
            .onReceive(NotificationCenter.default.publisher(for: .readerMoreReportProblem), perform: dispatch)
    }

    /// Resolves the posting row from the notification name and fires
    /// the action funnel. An unrecognised name (no matching row) is
    /// ignored.
    private func dispatch(_ notification: Notification) {
        guard let row = ReaderMoreMenuRow(notification: notification.name) else { return }
        onAction(row)
    }
}

extension View {
    /// Attaches the More-menu action observers (Feature #60 WI-6c). See `ReaderMoreMenuActionObservers`.
    func readerMoreMenuActionObservers(
        onAction: @escaping (ReaderMoreMenuRow) -> Void
    ) -> some View {
        modifier(ReaderMoreMenuActionObservers(onAction: onAction))
    }
}
#endif
