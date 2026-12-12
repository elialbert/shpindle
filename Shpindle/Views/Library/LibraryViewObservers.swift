// Purpose: Feature #60 WI-9 — the notification-observer chain for the
// re-skinned `LibraryView`. Extracted into a dedicated `ViewModifier`
// because applying every `.onReceive` inline pushes the `LibraryView`
// body past the Swift type-checker's complexity ceiling.
//
// Behavior is preserved verbatim from the pre-#60 `LibraryView`:
// - `.readerDidClose` → in-memory last-read update (bug #45 v4).
// - `.bookDidImport` → force-refresh (bug #197).
// - DEBUG: `.debugBridgeOpenBook` / `.debugBridgeLibraryChanged`
//   (feature #44 DebugBridge).
//
// @coordinates-with: LibraryView.swift, LibraryViewModel.swift,
//   ReaderNotifications.swift, DebugBridgeNotifications.swift

import SwiftUI

/// The notification-observer chain for the re-skinned `LibraryView`.
struct LibraryViewObservers: ViewModifier {
    let viewModel: LibraryViewModel
    @Binding var isPushingReader: Bool
    @Binding var navigationPath: NavigationPath

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .readerDidClose)) { notification in
                // Bug #45 v4: update in-memory lastReadAt and re-sort
                // immediately. Do NOT call loadBooks() — it re-fetches
                // from DB before recomputeStats() commits, overwriting
                // the in-memory fix.
                if let key = notification.object as? String {
                    viewModel.markBookAsJustRead(fingerprintKey: key)
                } else {
                    Task { await viewModel.refresh(force: true) }
                }
            }
            // Bug #197: BookImporter posts `.bookDidImport` after every
            // import. The Share-Sheet / system-Open-in path does not
            // call `loadBooks()` directly, so this keeps the library in
            // sync without a cold launch.
            // Task 0111: library sort and view mode pulled from another device.
            .onReceive(NotificationCenter.default.publisher(for: ShpindexPrefsSync.didApplyNotification)) { _ in
                viewModel.reloadPersistedPreferences()
            }
            .onReceive(NotificationCenter.default.publisher(for: .bookDidImport)) { _ in
                Task { await viewModel.refresh(force: true) }
            }
            // Bug #254: the DebugBridge observers attach ONLY in DEBUG. Both
            // this call site AND the `LibraryDebugBridgeObservers` struct are
            // `#if DEBUG`-gated so the symbol is entirely absent from Release
            // (rule 50 §11; `verify-release-no-debugbridge.sh`). Previously
            // only `body()` was gated, leaving the (inert) struct symbol in
            // the Release binary.
            #if DEBUG
            .modifier(LibraryDebugBridgeObservers(
                viewModel: viewModel,
                isPushingReader: $isPushingReader,
                navigationPath: $navigationPath
            ))
            #endif
    }
}

#if DEBUG
/// DEBUG-only DebugBridge observers — the ENTIRE struct (not just `body()`)
/// is `#if DEBUG`-gated so the symbol is absent from Release (Bug #254 /
/// rule 50 §11). The call site in `LibraryViewObservers.body` is gated to
/// match.
private struct LibraryDebugBridgeObservers: ViewModifier {
    let viewModel: LibraryViewModel
    @Binding var isPushingReader: Bool
    @Binding var navigationPath: NavigationPath

    func body(content: Content) -> some View {
        content
            // Feature #44 DebugBridge — shpindle-debug://open posts this
            // so automated tests can navigate without tapping. Refresh
            // viewModel.books FIRST so a rapid seed → open finds the
            // freshly-imported book.
            .onReceive(NotificationCenter.default.publisher(for: .debugBridgeOpenBook)) { notification in
                guard let key = notification.userInfo?["fingerprintKey"] as? String else { return }
                Task {
                    await viewModel.loadBooks()
                    guard let book = viewModel.books.first(where: { $0.fingerprintKey == key })
                    else { return }
                    isPushingReader = true
                    navigationPath.append(book)
                }
            }
            // The bridge's reset/seed mutate SwiftData directly; refresh
            // the in-memory books array so the UI reflects the new state.
            .onReceive(NotificationCenter.default.publisher(for: .debugBridgeLibraryChanged)) { _ in
                Task { await viewModel.refresh(force: true) }
            }
    }
}
#endif
