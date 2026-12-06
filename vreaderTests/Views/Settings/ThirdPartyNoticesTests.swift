// Purpose: Task 0004 — tests for third-party notices (Literata OFL 1.1 and
// bundled third-party components surfaced in Settings -> Support).
//
// @coordinates-with: vreader/Views/Settings/ThirdPartyNoticesView.swift,
//   vreader/Models/SettingsRowPalette.swift, vreader/Views/Settings/SettingsView.swift

import Testing
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
@testable import vreader

@Suite("ThirdPartyNotices (Task 0004)")
struct ThirdPartyNoticesTests {

    @Test func notices_includeLiterataWithSILOFLAndBundledLicense() throws {
        let literata = try #require(
            ThirdPartyNotice.all.first(where: { $0.id == "literata" }),
            "Third-party notices must include Literata"
        )
        #expect(literata.name == "Literata")
        #expect(literata.licenseName == "SIL Open Font License 1.1")
        #expect(literata.upstreamURL.contains("github.com/googlefonts/literata"))
        let licenseText = try #require(
            literata.loadLicenseText(),
            "Literata bundled OFL license text must load from Bundle.main"
        )
        #expect(licenseText.contains("SIL OPEN FONT LICENSE"))
        #expect(licenseText.contains("Literata"))
    }

    @Test func notices_allHaveUniqueIDsAndNonEmptyMetadata() {
        let notices = ThirdPartyNotice.all
        let ids = Set(notices.map(\.id))
        #expect(ids.count == notices.count)
        for notice in notices {
            #expect(!notice.name.isEmpty)
            #expect(!notice.licenseName.isEmpty)
            #expect(!notice.upstreamURL.isEmpty)
        }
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
