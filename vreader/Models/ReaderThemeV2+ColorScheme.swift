// Purpose: Connect reader themes to the app and reader color schemes.
// The app follows the persisted reader theme. The system status-bar
// text colour follows `preferredColorScheme`: a `.dark` scheme yields
// light status-bar text (legible over a dark reader background); a
// `.light` scheme yields dark text (legible over a light background).
//
// Kept in its own file so `ReaderThemeV2.swift` stays SwiftUI-free —
// the core token enum imports only Foundation + UIKit; only this
// projection needs `ColorScheme`.
//
// @coordinates-with: ReaderThemeV2.swift, VReaderApp.swift, ReaderContainerView.swift,
//   StatusBarTintingTests.swift

import SwiftUI

extension ReaderThemeV2 {
    /// Resolve the app appearance from the same stored value the reader uses.
    static func appColorScheme(persistedTheme: String?) -> ColorScheme {
        ReaderThemeV2(legacyOrNew: persistedTheme).preferredColorScheme
    }

    /// Non-reader sheets use the standard palette for their system appearance.
    static func chromeTheme(for colorScheme: ColorScheme) -> Self {
        colorScheme == .dark ? .dark : .paper
    }

    /// The SwiftUI color scheme this theme should drive via
    /// `preferredColorScheme(_:)`. Resolves to `.dark` for the
    /// dark-family themes (Dark / OLED / Photo) and `.light` for the
    /// light-family themes (Paper / Sepia) — strictly tracking the
    /// existing `isDark` predicate so the status bar stays legible.
    var preferredColorScheme: ColorScheme {
        isDark ? .dark : .light
    }
}
