// Purpose: Task 0152 — links and images on the Readium EPUB page follow the
// low-light rule (Dark theme). Body text already dims through Readium's
// `textColor` preference; this adds what ReadiumCSS's night mode leaves bright:
// `#63caff` links and full-intensity pictures.
//
// Key decisions:
// - Fixed CSS in one `<style>` reads three custom properties set on `<html>`
//   (`--vr-ll-link`, `--vr-ll-visited`, `--vr-ll-img`). A brightness change only
//   rewrites those properties: a repaint, never a reload or a re-layout, so the
//   page cannot move.
// - The rules out-rank ReadiumCSS's night-mode link rules by specificity (two
//   attribute selectors on `:root`) and only match while the properties are
//   set, so removing them restores Readium's own styling (non-Dark themes).
// - Opacity, not per-image filters: cheap to composite, dims figures on white
//   backgrounds and `<svg><image>` cover pages alike.
// - New spine web views get the CURRENT values baked into their user script;
//   live changes go to every loaded web view (preloaded spreads included);
//   each rendered spread re-asserts them, like the selection style does.
// - Values cross into JS, so colours are sanitized and the opacity is a
//   formatted number.
//
// @coordinates-with: LowLight.swift (EPUBLowLightStyle), ReaderThemeV2.swift,
//   ReadiumNavigatorRepresentable.swift, ReadiumReaderCoordinator+SelectionStyle.swift

#if canImport(UIKit)
import UIKit
import WebKit
import ReadiumNavigator

extension ReadiumReaderCoordinator {

    nonisolated static var lowLightStyleID: String { "vreader-low-light" }

    /// The fixed rules. Double quotes only: it is embedded in a single-quoted
    /// JS string.
    nonisolated static var lowLightCSS: String {
        let links = #":root[style*="readium-night-on"][style*="--vr-ll-link"]"#
        let images = #":root[style*="--vr-ll-img"]"#
        return "\(links) a:link,\(links) a:link *{color:var(--vr-ll-link) !important;}"
            + "\(links) a:visited,\(links) a:visited *{color:var(--vr-ll-visited) !important;}"
            + "\(links) a:link,\(links) a:visited{text-decoration-line:underline;text-decoration-color:currentColor;}"
            + "\(images) img,\(images) svg:not(svg svg),\(images) video{opacity:var(--vr-ll-img) !important;}"
    }

    /// Installs the style (once) and sets or clears the properties for `style`.
    static func lowLightJS(_ style: EPUBLowLightStyle) -> String {
        let install = """
        var r=document.documentElement;if(!r)return;var id='\(lowLightStyleID)';\
        if(!document.getElementById(id)){var el=document.createElement('style');el.id=id;\
        el.textContent='\(lowLightCSS)';r.appendChild(el);}var s=r.style;
        """
        let values: String
        if let link = style.linkCSS, let visited = style.visitedLinkCSS {
            values = "s.setProperty('--vr-ll-link','\(sanitizedCSSColor(link))');"
                + "s.setProperty('--vr-ll-visited','\(sanitizedCSSColor(visited))');"
                + "s.setProperty('--vr-ll-img','\(style.imageOpacityCSS)');"
        } else {
            values = "s.removeProperty('--vr-ll-link');s.removeProperty('--vr-ll-visited');"
                + "s.removeProperty('--vr-ll-img');"
        }
        return "(function(){\(install)\(values)})();"
    }

    /// Persistent per-web-view script: the values in force when the spread is created.
    func lowLightUserScript() -> WKUserScript {
        WKUserScript(source: Self.lowLightJS(lowLightStyle), injectionTime: .atDocumentEnd, forMainFrameOnly: false)
    }

    /// Live change: every loaded spine web view gets the new values at once.
    func setLowLightStyle(_ style: EPUBLowLightStyle) {
        guard lowLightStyle != style else { return }
        lowLightStyle = style
        guard let root = boundNavigator?.view else { return }
        let js = Self.lowLightJS(style)
        for webView in Self.webViews(in: root) {
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
        #if DEBUG
        recordLowLightForTests()
        #endif
    }

    /// A spread just rendered: assert the current values into it.
    func syncLowLightStyle() {
        guard let navigator = boundNavigator else { return }
        let js = Self.lowLightJS(lowLightStyle)
        Task { @MainActor [weak self] in
            _ = await navigator.evaluateJavaScript(js)
            #if DEBUG
            self?.recordLowLightForTests()
            #endif
        }
    }

    static func webViews(in root: UIView) -> [WKWebView] {
        var found: [WKWebView] = []
        func walk(_ view: UIView) {
            if let webView = view as? WKWebView { found.append(webView); return }
            view.subviews.forEach(walk)
        }
        walk(root)
        return found
    }

    #if DEBUG
    /// Task 0152 render test: what the visible page computes for its first link
    /// and first image, plus a per-document id that a reload would change.
    static let lowLightProbeScript = """
    (function(){if(!window.__vrDocId){window.__vrDocId=String(Math.random()).slice(2);}\
    var a=document.querySelector('a[href]');var i=document.querySelector('img');\
    return JSON.stringify({link:a?getComputedStyle(a).color:'',\
    image:i?parseFloat(getComputedStyle(i).opacity):-1,doc:window.__vrDocId});})()
    """

    func recordLowLightForTests() {
        guard ReaderRenderRecorder.isRecording, let navigator = boundNavigator else { return }
        Task { @MainActor in
            guard case let .success(value) = await navigator.evaluateJavaScript(Self.lowLightProbeScript),
                  let json = value as? String, let data = json.data(using: .utf8),
                  let probe = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            ReaderRenderRecorder.lowLight(
                link: probe["link"] as? String ?? "",
                image: (probe["image"] as? NSNumber)?.doubleValue ?? -1,
                doc: probe["doc"] as? String ?? "")
        }
    }
    #endif
}

#endif
