// Purpose: Bug #300 — section header for the app Settings sheet, painted with the
// sheet's designed `sub` token (`theme.subColor`) instead of the system
// `secondaryLabel`.
//
// Uses the sheet theme's secondary ink on both light and dark surfaces.
// The enclosing Form provides the typography and casing.
//
// @coordinates-with: SettingsView.swift, AISettingsSection.swift, ReaderThemeV2.swift

import SwiftUI
import UIKit

/// A Settings `Form` section header painted with the designed `sub` token.
struct SettingsSectionHeader: View {
    let theme: ReaderThemeV2
    let title: String

    /// Bug #300: the header color is the designed `sub` token, NOT the system
    /// `secondaryLabel` (which resolves faint in Dark Mode over the pinned cream
    /// sheet). Exposed as a static so the contrast/regression test can assert the
    /// header resolves a theme token, not a system default.
    static func color(for theme: ReaderThemeV2) -> UIColor { theme.subColor }

    var body: some View {
        Text(title)
            .foregroundStyle(Color(Self.color(for: theme)))
    }
}
