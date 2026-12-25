// Purpose: Feature #42 WI-7 photo/custom-background compositing — the transparent
// navigator machinery for the Readium EPUB coordinator. Extracted from
// `ReadiumReaderCoordinator.swift` for the 300-line budget. ReadiumCSS paints
// `:root { background-color: var(--RS__backgroundColor) !important }` (white in
// light / black in night) which occludes the composited `ThemeBackgroundView`
// even when `body` + the spine WebView are already clear. This file injects a
// SELF-GATING `<style>` that forces `:root`/html/body transparent.
//
// State model (Gate-4 audit rounds 2+3): the WebView's per-origin `localStorage`
// is the single source of truth. Swift writes it AUTHORITATIVELY — on every
// `locationDidChange` (a spread just rendered) via `syncTransparentState`, and on
// a live toggle via `setTransparentBackground`. The persistent documentEnd
// applier only READS it (defaulting to opaque when unset). No persistent script
// WRITES state, so a stale `WKUserScript` cannot resurrect transparency after a
// disable (round-2), and a fresh navigator open is not stuck on a prior session's
// stale storage because Swift re-asserts the live flag as each spread loads
// (round-3).
//
// @coordinates-with ReadiumReaderCoordinator.swift, ReadiumNavigatorRepresentable.swift

#if canImport(UIKit)
import UIKit
import WebKit
import ReadiumNavigator

extension ReadiumReaderCoordinator {

    /// Element id for the injected transparent-background `<style>`. Fixed.
    static var transparentStyleID: String { "shpindle-transparent-bg" }
    /// localStorage key the applier reads + Swift writes authoritatively. Fixed.
    static var transparentStateKey: String { "shpindleTransparentBG" }
    /// CSS the applier installs when transparency is wanted. Fixed.
    ///
    /// `html:root` (specificity 0,1,1) beats ReadiumCSS's `:root` (0,1,0) rule
    /// REGARDLESS of source order — Readium re-appends its `:root{background-color:
    /// var(--RS__backgroundColor)!important}` after our style on a live theme
    /// switch (no spread reload), so equal-specificity + source order would let it
    /// win. Higher specificity makes ours authoritative without depending on DOM
    /// position. `body`/`html` carry the same override for completeness.
    static var transparentCSS: String {
        "html:root,html:root body,html,body"
            + "{background-color:transparent !important;background-image:none !important;}"
    }

    /// Self-gating applier: READS the desired state from `localStorage` (default
    /// opaque when unset) and installs (idempotent) or removes the id'd `<style>`.
    /// On install it re-appends the style LAST so it also wins on source order;
    /// re-runnable safely on every document load and never WRITES state. No
    /// app-controlled interpolation — only fixed compile-time constants.
    static var transparentStyleApplyJS: String {
        """
        (function(){var id='\(transparentStyleID)';var want='0';try{var v=localStorage.getItem('\(transparentStateKey)');if(v!==null)want=v;}catch(e){}\
        var el=document.getElementById(id);\
        if(want==='1'){if(!el){el=document.createElement('style');el.id=id;}\
        el.textContent='\(transparentCSS)';document.documentElement.appendChild(el);}else if(el){el.remove();}})();
        """
    }

    /// JS that writes the given state to `localStorage` then runs the applier.
    private static func writeAndApplyJS(_ value: String) -> String {
        "try{localStorage.setItem('\(transparentStateKey)','\(value)');}catch(e){}"
            + transparentStyleApplyJS
    }

    /// Element id for the Task 0020 justified-text readability `<style>`.
    nonisolated static var justifiedTypographyStyleID: String { "shpindle-justified-typography" }

    /// Limits hyphenation in justified prose and keeps headings and code unhyphenated.
    nonisolated static var justifiedTypographyCSS: String {
        let wordLen = ReadiumEPUBReaderViewModel.hyphenateLimitWordLength
        let before = ReadiumEPUBReaderViewModel.hyphenateLimitBefore
        let after = ReadiumEPUBReaderViewModel.hyphenateLimitAfter
        let lines = ReadiumEPUBReaderViewModel.hyphenateLimitLines
        // Apply the optional character spacing in CJK, whose stylesheets omit it.
        return ":root[style*=\"--USER__letterSpacing\"] :is(p,li,dd,blockquote){"
            + "letter-spacing:var(--USER__letterSpacing) !important;"
            + "}"
            + "body,p,li,dd,blockquote{"
            + "-webkit-hyphenate-limit-before:\(before);"
            + "-webkit-hyphenate-limit-after:\(after);"
            + "-webkit-hyphenate-limit-lines:\(lines);"
            + "hyphenate-limit-chars:\(wordLen) \(before) \(after);"
            + "hyphenate-limit-lines:\(lines);"
            + "}"
            + "h1,h2,h3,h4,h5,h6,pre,code,kbd,samp,pre *,code *,kbd *,samp *{"
            + "word-spacing:normal !important;"
            + "-webkit-hyphens:none !important;"
            + "hyphens:none !important;"
            + "}"
    }

    /// Persistent documentEnd script installing `justifiedTypographyCSS`.
    nonisolated static var justifiedTypographyStyleJS: String {
        """
        (function(){var id='\(justifiedTypographyStyleID)';if(document.getElementById(id))return;\
        var el=document.createElement('style');el.id=id;\
        el.textContent='\(justifiedTypographyCSS)';\
        document.documentElement.appendChild(el);})();
        """
    }

    /// Readium calls this per spine WebView content controller as it loads. Only
    /// the READ-ONLY self-gating applier is installed persistently — it honors
    /// whatever `localStorage` currently holds. State WRITES come exclusively from
    /// Swift (`syncTransparentState` / `setTransparentBackground`), so a persistent
    /// script can never resurrect a stale state.
    func navigator(
        _ navigator: EPUBNavigatorViewController,
        setupUserScripts userContentController: WKUserContentController
    ) {
        ReaderOpenTrace.performance?.mark("webScriptsSetup")
        if bridgeAvailable(in: navigator) {
            readerBridge.install(in: userContentController, readingOrder: navigator.publication.readingOrder.map(\.href))
        }
        userContentController.addUserScript(WKUserScript(
            source: Self.transparentStyleApplyJS,
            injectionTime: .atDocumentEnd, forMainFrameOnly: false
        ))
        // Bug #340: persistent READ-only applier for the themed ::selection
        // style — same self-gating localStorage model as the transparency
        // applier above (state writes come exclusively from Swift via
        // `syncSelectionStyle`).
        userContentController.addUserScript(WKUserScript(
            source: Self.selectionStyleApplyJS,
            injectionTime: .atDocumentEnd, forMainFrameOnly: false
        ))
        // Bug #336 reopen (facet 2): headings must never inherit the user
        // justify cascade ("Prologue:␣␣I␣␣quit…"). Fixed compile-time CSS, no
        // interpolation; harmless when justify is off (start is already the
        // publisherStyles:false default).
        userContentController.addUserScript(WKUserScript(
            source: """
            (function(){var id='shpindle-heading-align';if(document.getElementById(id))return;\
            var el=document.createElement('style');el.id=id;\
            el.textContent='h1,h2,h3,h4,h5,h6{text-align:initial !important;}';\
            document.documentElement.appendChild(el);})();
            """,
            injectionTime: .atDocumentEnd, forMainFrameOnly: false
        ))
        // Task 0251: a gap where the book gives paragraphs no cue (CJK books keep
        // their own treatment), then no blank page after the last line. In this
        // order: the second removes a margin the first reads.
        if navigator.publication.metadata.layout != .fixed {
            var sources = [Self.chapterEndJS]
            if !ReadiumEPUBReaderViewModel.isCJKLanguage(navigator.publication.metadata.languages.first) {
                sources.insert(Self.paragraphGapJS, at: 0)
            }
            for source in sources {
                userContentController.addUserScript(WKUserScript(
                    source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true
                ))
            }
        }
        // Task 0152: low-light links / images, with the values in force now.
        lowLight.install(in: userContentController)
        // Limit consecutive hyphenated lines in justified prose.
        userContentController.addUserScript(WKUserScript(
            source: Self.justifiedTypographyStyleJS,
            injectionTime: .atDocumentEnd, forMainFrameOnly: false
        ))
    }

    /// Authoritatively asserts the current `transparentBackground` flag into the
    /// visible spread's `localStorage` + style. Called on every `locationDidChange`
    /// (a spread just rendered) so a fresh navigator open reflects the live flag
    /// even if a prior same-origin session left stale storage. Idempotent.
    func syncTransparentState() {
        applyState(transparentBackground)
    }

    /// Live toggle: updates the flag + asserts it immediately to the visible
    /// spread. A spread that loads later runs the persistent applier, which by
    /// then reads the value this method wrote.
    func setTransparentBackground(_ transparent: Bool) {
        guard transparentBackground != transparent else { return }
        transparentBackground = transparent
        applyState(transparent)
    }

    private func applyState(_ transparent: Bool) {
        guard let navigator = boundNavigator else { return }
        let js = Self.writeAndApplyJS(transparent ? "1" : "0")
        // Best-effort: an error here (no document yet) is benign + not user-visible;
        // the persistent applier covers any spread that loads later, and the next
        // `locationDidChange` re-asserts the state.
        Task { @MainActor in _ = await navigator.evaluateJavaScript(js) }
    }
}

#endif
