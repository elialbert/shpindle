// Purpose: Regression-guard tests for `ReplacementRulesView.nativeModeBannerText`.
//
// Bug #231 / GH #957: the banner must not point at the removed Reading Mode
// picker, and must say which formats apply replacement rules.
//
// @coordinates-with: vreader/Views/Settings/ReplacementRulesView.swift
//   docs/bugs.md row 231 (GH #957), docs/features.md row 54.

import Testing
import Foundation
@testable import vreader

@Suite("ReplacementRulesView native-mode banner (bug #231 / GH #957)")
struct ReplacementRulesViewBannerTests {

    @Test func bannerText_isNonEmpty() {
        #expect(!ReplacementRulesView.nativeModeBannerText.isEmpty)
    }

    @Test func bannerText_namesEPUBAsSupported_andNoRetiredFormats() {
        let banner = ReplacementRulesView.nativeModeBannerText
        #expect(Self.containsCaseInsensitive(haystack: banner, needle: "EPUB"))
        #expect(!Self.containsCaseInsensitive(haystack: banner, needle: "Markdown"))
        #expect(!Self.containsCaseInsensitive(haystack: banner, needle: "TXT"))
    }

    @Test func bannerText_doesNotMentionUnifiedMode() {
        // Bug #231: "Unified mode" is no longer a user-visible concept after
        // feature #54 — the Native/Unified picker was removed. The banner
        // must not reintroduce the term.
        #expect(!ReplacementRulesViewBannerTests.containsCaseInsensitive(
            haystack: ReplacementRulesView.nativeModeBannerText,
            needle: "Unified mode"
        ))
    }

    @Test func bannerText_doesNotPointToReadingModePicker() {
        // Bug #231: feature #54 (WI-4) removed the Reading Mode picker from
        // the reader's Display panel. The banner must not instruct users to
        // use a control that no longer exists.
        #expect(!ReplacementRulesViewBannerTests.containsCaseInsensitive(
            haystack: ReplacementRulesView.nativeModeBannerText,
            needle: "Reading Mode"
        ))
    }

    @Test func bannerText_namesPDFAsUnsupported() {
        // PDF is structurally not a text-transform target (no source-text
        // seam — PDFKit renders rendered pages, not source text). The
        // banner must keep calling out PDF as not-supported so a PDF user
        // doesn't silently configure rules that can't apply at all. We
        // require both "PDF" and a "not supported" phrasing so a future
        // copy change that drops the unsupported framing trips here.
        let banner = ReplacementRulesView.nativeModeBannerText
        #expect(ReplacementRulesViewBannerTests.containsCaseInsensitive(
            haystack: banner, needle: "PDF"
        ))
        #expect(ReplacementRulesViewBannerTests.containsCaseInsensitive(
            haystack: banner, needle: "not supported"
        ))
    }

    // MARK: - Helpers

    private static func containsCaseInsensitive(haystack: String, needle: String) -> Bool {
        haystack.range(of: needle, options: .caseInsensitive) != nil
    }
}
