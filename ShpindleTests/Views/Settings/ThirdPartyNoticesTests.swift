// Purpose: Task 0004/0037 — tests for third-party notices: the bundled
// THIRD_PARTY_NOTICES.md parses and covers what ships (Settings -> Support).
//
// @coordinates-with: Shpindle/Views/Settings/ThirdPartyNoticesView.swift,
//   Shpindle/Models/SettingsRowPalette.swift, Shpindle/Views/Settings/SettingsView.swift

import Testing
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
@testable import Shpindle

@Suite("ThirdPartyNotices (Task 0004/0037)")
struct ThirdPartyNoticesTests {

    @Test func notices_includeLiterataWithSILOFLAndBundledLicense() throws {
        let literata = try #require(
            ThirdPartyNotice.all.first(where: { $0.id == "literata" }),
            "Third-party notices must include Literata"
        )
        #expect(literata.name == "Literata")
        #expect(literata.licenseName == "SIL Open Font License 1.1")
        #expect(literata.upstreamURL.contains("github.com/googlefonts/literata"))
        #expect(literata.licenseText.contains("SIL OPEN FONT LICENSE"))
        #expect(literata.licenseText.contains("Literata"))
    }

    @Test func notices_allHaveUniqueIDsAndNonEmptyMetadata() {
        let notices = ThirdPartyNotice.all
        let ids = Set(notices.map(\.id))
        #expect(ids.count == notices.count)
        for notice in notices {
            #expect(!notice.name.isEmpty)
            #expect(!notice.version.isEmpty, "\(notice.name)")
            #expect(!notice.copyright.isEmpty, "\(notice.name)")
            #expect(!notice.licenseName.isEmpty, "\(notice.name)")
            #expect(!notice.upstreamURL.isEmpty, "\(notice.name)")
            #expect(notice.licenseText.count > 200, "\(notice.name) is missing its licence text")
        }
    }

    @Test(arguments: [
        "VReader", "Readium Swift Toolkit", "ReadiumCSS", "CryptoSwift", "BigInt",
        "SwiftSoup", "LRUCache", "Fuzi", "ZIPFoundation", "Zip", "MiniZip",
        "Info-ZIP encryption code", "DifferenceKit",
        "AccessibleDfA", "iA Writer Duospace",
        "Hypothesis client", "@juggle/resize-observer", "approx-string-match",
        "css-selector-generator", "string.prototype.matchall",
        "JavaScript helper packages",
    ])
    func notices_listShippedComponent(name: String) {
        #expect(ThirdPartyNotice.all.contains { $0.name == name })
    }

    /// Components dropped with the dead Readium code (0201) no longer ship, so
    /// they must not be listed.
    @Test(arguments: ["OpenDyslexic", "DataCompression", "Thorium Locales"])
    func notices_omitRemovedComponent(name: String) {
        #expect(!ThirdPartyNotice.all.contains { $0.name == name })
    }

    /// Every font family registered in `UIAppFonts` needs a notice carrying the
    /// full text of the licence file shipped next to it.
    @Test func notices_coverEveryRegisteredAppFont() throws {
        let files = try #require(
            Bundle.main.object(forInfoDictionaryKey: "UIAppFonts") as? [String]
        )
        let families = Set(files.compactMap { $0.split(separator: "-").first.map(String.init) })
        #expect(!families.isEmpty)
        for family in families {
            let notice = try #require(
                ThirdPartyNotice.all.first { $0.name.replacingOccurrences(of: " ", with: "") == family },
                "No notice for bundled font \(family)"
            )
            let url = try #require(
                Bundle.main.url(forResource: "\(family)-LICENSE", withExtension: "txt")
                    ?? Bundle.main.url(forResource: "\(family)-LICENSE", withExtension: "md")
            )
            let bundled = try String(contentsOf: url, encoding: .utf8)
                .replacingOccurrences(of: "\r\n", with: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(notice.licenseText.contains(bundled), "\(family) licence text differs")
        }
    }

    @Test func notices_carryCryptoSwiftAcknowledgment() throws {
        let notice = try #require(ThirdPartyNotice.all.first { $0.name == "CryptoSwift" })
        #expect(notice.licenseText.contains(
            "This product includes software developed by the \"Marcin Krzyzanowski\""
        ))
    }

    @Test func notices_attributeTheStackOverflowCodeInSwiftSoup() throws {
        let notice = try #require(ThirdPartyNotice.all.first { $0.name == "SwiftSoup" })
        #expect(notice.licenseText.contains("Vadim Yelagin"))
        #expect(notice.licenseText.contains("https://stackoverflow.com/a/33674192"))
        #expect(notice.licenseText.contains("https://creativecommons.org/licenses/by-sa/3.0/"))
    }

    @Test func parse_readsFieldsAndKeepsFencedMarkdownAsLicenceText() throws {
        let notices = ThirdPartyNotice.parse("""
        # Title

        Intro is ignored.

        ## Some Library

        - **Version:** 1.0
        - **Copyright:** Copyright Someone
        - **License:** MIT License
        - **Source:** https://example.com

        A note.

        ```text
        ## Not a new section
        - **Version:** not a field
        ```

        ## Other

        ```text
        Text
        ```
        """)
        #expect(notices.map(\.name) == ["Some Library", "Other"])
        let first = try #require(notices.first)
        #expect(first.id == "some-library")
        #expect(first.version == "1.0")
        #expect(first.copyright == "Copyright Someone")
        #expect(first.licenseName == "MIT License")
        #expect(first.upstreamURL == "https://example.com")
        #expect(first.licenseText == "A note.\n\n## Not a new section\n- **Version:** not a field")
    }

    @Test func settingsRowPalette_thirdPartyNotices_isValid() {
        let spec = SettingsRowPalette.thirdPartyNotices
        #expect(spec.paletteKey == "thirdPartyNotices")
        #expect(!spec.symbolName.isEmpty)
        #if canImport(UIKit)
        #expect(UIImage(systemName: spec.symbolName) != nil)
        #endif
    }

    @Test @MainActor func thirdPartyNoticesView_buildsForEveryTheme() {
        for theme in ReaderThemeV2.allCases {
            let view = ThirdPartyNoticesView(theme: theme)
            _ = view.body
        }
    }
}
