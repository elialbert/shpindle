import Testing
@testable import Shpindle

/// Task 0144: the Settings sheet chrome follows the stored reader theme.
@MainActor
struct SettingsChromeThemeTests {
    @Test func darkFamilyThemesGiveDarkChrome() {
        #expect(SettingsView.chromeTheme(forReaderTheme: .dark) == .dark)
    }

    @Test func lightFamilyThemesGivePaperChrome() {
        #expect(SettingsView.chromeTheme(forReaderTheme: .sepia) == .paper)
        #expect(SettingsView.chromeTheme(forReaderTheme: .paper) == .paper)
    }
}
