// Purpose: Task 0001 — EPUB is paged-only. Verifies the behavioral layout-picker
// gate and paged-layout resolution on ReaderSettingsPanel.

import Testing
import Foundation
@testable import Shpindle

@Suite("ReaderSettingsPanel — no EPUB scroll mode (task 0001)")
struct ReaderSettingsPanelEPUBLayoutGateTests {

    @Test func layoutPicker_hiddenForEPUB() {
        #expect(ReaderSettingsPanel.showsLayoutPicker(for: .epub) == false)
    }

    @Test(arguments: [BookFormat.txt, .md, .pdf, .azw3])
    func layoutPicker_shownForOtherFormats(format: BookFormat) {
        #expect(ReaderSettingsPanel.showsLayoutPicker(for: format) == true)
    }

    @Test func layoutPicker_hiddenWhenEmbeddedInSettings() {
        #expect(ReaderSettingsPanel.showsLayoutPicker(for: nil, embedded: true) == false)
        #expect(ReaderSettingsPanel.showsLayoutPicker(for: .pdf, embedded: true) == false)
    }

    @Test func layoutPicker_shownForPDFWithPDFLabel() {
        #expect(ReaderSettingsPanel.showsLayoutPicker(for: .pdf, embedded: false) == true)
        #expect(ReaderSettingsPanel.layoutPickerLabel(for: .pdf) == "PDF layout")
        #expect(ReaderSettingsPanel.layoutPickerLabel(for: .pdf) != "EPUB layout")
    }

    @Test func epub_withStoredScroll_isTreatedAsPaged() {
        #expect(ReaderSettingsPanel.isPagedLayout(.scroll, for: .epub) == true)
        #expect(ReaderSettingsPanel.isPagedLayout(.paged, for: .epub) == true)
    }

    @Test func otherFormats_followStoredLayout() {
        #expect(ReaderSettingsPanel.isPagedLayout(.scroll, for: .txt) == false)
        #expect(ReaderSettingsPanel.isPagedLayout(.paged, for: .txt) == true)
        #expect(ReaderSettingsPanel.isPagedLayout(.scroll, for: nil) == false)
    }
}
