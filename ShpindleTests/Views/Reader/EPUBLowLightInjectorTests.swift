// Purpose: Task 0152 review r1 — the EPUB low-light script run in a real web
// view: live updates reach same-origin iframes (fixed layout, #1); a document
// whose baked values went stale before it loaded ends at the newer level (#2);
// a publisher's image opacity is kept and no image rule applies at full
// brightness (#3); inline `!important` link colours follow the link colour and
// come back when the rule turns off (#4).
//
// @coordinates-with: EPUBLowLightInjector.swift, LowLight.swift

#if canImport(UIKit)
import Testing
import Foundation
import UIKit
import WebKit
@testable import Shpindle

@MainActor
@Suite("EPUB low-light page script (task 0152 r1)", .serialized)
struct EPUBLowLightInjectorTests {

    private let minimum = ReaderThemeV2.dark.epubLowLightStyle(screenBrightness: 0, offset: 0)
    private let full = ReaderThemeV2.dark.epubLowLightStyle(screenBrightness: 1, offset: 0)

    /// Readium marks night mode in `<html style>`; the link rules key on it.
    private func page(_ body: String) -> String {
        """
        <!DOCTYPE html><html style="--USER__appearance: readium-night-on"><head>
        <meta name="viewport" content="width=device-width, initial-scale=1"></head>
        <body>\(body)</body></html>
        """
    }

    private func makeWebView(_ injector: EPUBLowLightInjector) -> (WKWebView, UIView) {
        let configuration = WKWebViewConfiguration()
        injector.install(in: configuration.userContentController)
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let webView = WKWebView(frame: container.bounds, configuration: configuration)
        container.addSubview(webView)
        return (webView, container)
    }

    private func load(_ html: String, into webView: WKWebView) async {
        let waiter = LowLightLoadWaiter()
        webView.navigationDelegate = waiter
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            waiter.onFinish = { done.resume() }
            webView.loadHTMLString(html, baseURL: URL(string: "https://book.shpindle.test/"))
        }
    }

    private func string(_ webView: WKWebView, _ js: String) async throws -> String {
        try await withCheckedThrowingContinuation { done in
            webView.evaluateJavaScript(js) { value, error in
                if let error { done.resume(throwing: error) } else { done.resume(returning: "\(value ?? "")") }
            }
        }
    }

    /// Polls (no sleep) until `js` evaluates to `expected`, or gives up.
    private func eventually(_ webView: WKWebView, _ js: String, equals expected: String) async throws -> String {
        var last = ""
        for _ in 0..<100 {
            last = try await string(webView, js)
            if last == expected { return last }
            try await Task.sleep(for: .milliseconds(20))
        }
        return last
    }

    private func compact(_ css: String?) -> String { (css ?? "").replacingOccurrences(of: " ", with: "") }

    // MARK: - #1 fixed-layout iframes

    @Test func liveChangeReachesSameOriginIframes() async throws {
        let injector = EPUBLowLightInjector(style: full)
        let (webView, container) = makeWebView(injector)
        await load(page(#"<iframe srcdoc="<img id='i' width='40' height='40'>"></iframe>"#), into: webView)
        let probe = "getComputedStyle(document.querySelector('iframe').contentDocument.getElementById('i')).filter"
        #expect(try await string(webView, probe) == "none")

        injector.update(minimum, in: container)
        #expect(try await eventually(webView, probe, equals: "brightness(0.488)") == "brightness(0.488)")

        injector.update(.off, in: container)
        #expect(try await eventually(webView, probe, equals: "none") == "none")
    }

    // MARK: - #2 stale baked values

    @Test func newerLevelWinsOverTheValuesBakedAtSetup() async throws {
        // The script is registered at minimum brightness; the level goes back
        // up before the document loads (no web view reachable for the live write).
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, _) = makeWebView(injector)
        injector.update(full, in: nil)
        await load(page(##"<a id="a" href="#x">link</a><img id="i" width="40" height="40">"##), into: webView)

        let image = "getComputedStyle(document.getElementById('i')).filter"
        #expect(try await eventually(webView, image, equals: "none") == "none")
        let link = "getComputedStyle(document.getElementById('a')).color.replace(/ /g,'')"
        let expected = compact(full.linkCSS)
        #expect(try await eventually(webView, link, equals: expected) == expected)
    }

    // MARK: - #3 publisher opacity

    @Test func publisherOpacityIsKeptAndNoImageRuleAtFullBrightness() async throws {
        let injector = EPUBLowLightInjector(style: full)
        let (webView, container) = makeWebView(injector)
        await load(page(#"<img id="i" style="opacity:0.3" width="40" height="40">"#), into: webView)
        let opacity = "getComputedStyle(document.getElementById('i')).opacity"
        let filter = "getComputedStyle(document.getElementById('i')).filter"
        #expect(try await string(webView, opacity) == "0.3")
        #expect(try await string(webView, filter) == "none")

        injector.update(minimum, in: container)
        #expect(try await eventually(webView, filter, equals: "brightness(0.488)") == "brightness(0.488)")
        #expect(try await string(webView, opacity) == "0.3")
    }

    @Test func publisherFilterComposesWithTheLowLightFilter() async throws {
        let injector = EPUBLowLightInjector(style: full)
        let (webView, container) = makeWebView(injector)
        await load(page("""
            <style>.dim{filter:brightness(0.2)}</style>
            <img id="inline" style="filter:grayscale(1)" width="40" height="40">
            <img id="sheet" class="dim" width="40" height="40">
            """), into: webView)
        func filter(_ id: String) -> String { "getComputedStyle(document.getElementById('\(id)')).filter" }
        #expect(try await string(webView, filter("sheet")) == "brightness(0.2)")

        injector.update(minimum, in: container)
        #expect(try await eventually(webView, filter("sheet"), equals: "brightness(0.2) brightness(0.488)")
                == "brightness(0.2) brightness(0.488)")
        #expect(try await string(webView, filter("inline")) == "grayscale(1) brightness(0.488)")

        // Back and forth never stacks the dim on itself or loses the publisher's filter.
        injector.update(full, in: container)
        #expect(try await eventually(webView, filter("sheet"), equals: "brightness(0.2)") == "brightness(0.2)")
        injector.update(minimum, in: container)
        #expect(try await eventually(webView, filter("sheet"), equals: "brightness(0.2) brightness(0.488)")
                == "brightness(0.2) brightness(0.488)")
    }

    @Test func unfilteredImageInsideAFilteredParentDoesNotInheritItsFilter() async throws {
        let injector = EPUBLowLightInjector(style: full)
        let (webView, container) = makeWebView(injector)
        await load(page(#"<div style="--vr-ll-pub: grayscale(1)"><img id="i" width="40" height="40"></div>"#), into: webView)
        injector.update(minimum, in: container)
        let filter = "getComputedStyle(document.getElementById('i')).filter"
        #expect(try await eventually(webView, filter, equals: "brightness(0.488)") == "brightness(0.488)")
    }

    @Test func readiumInvertedImagesStayInverted() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, _) = makeWebView(injector)
        await load(page(#"<img id="g" class="gaiji" width="20" height="20">"#), into: webView)
        let filter = "getComputedStyle(document.getElementById('g')).filter"
        #expect(try await eventually(webView, filter, equals: "invert(1) brightness(0.488)")
                == "invert(1) brightness(0.488)")
    }

    // MARK: - 0157 highlight washes and SVG text

    @Test func highlightWashesDimLiveAndStoredTintIsUntouched() async throws {
        let injector = EPUBLowLightInjector(style: full)
        let (webView, container) = makeWebView(injector)
        await load(page(#"<div data-group="highlights"><div id="d" style="background-color:rgba(240,210,90,0.4)"></div></div>"#), into: webView)
        let filter = "getComputedStyle(document.getElementById('d')).filter"
        let tint = "getComputedStyle(document.getElementById('d')).backgroundColor"
        let stored = try await string(webView, tint)
        #expect(try await string(webView, filter) == "none")

        injector.update(minimum, in: container)
        #expect(try await eventually(webView, filter, equals: "brightness(0.488)") == "brightness(0.488)")
        #expect(try await string(webView, tint) == stored)

        injector.update(full, in: container)
        #expect(try await eventually(webView, filter, equals: "none") == "none")
    }

    /// Text in an svg is never filtered (no double dimming, no clipping compensation),
    /// so it renders as the body text colour at every offset; its shapes still dim.
    @Test func svgTextIsNeverFilteredButItsShapesDim() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, _) = makeWebView(injector)
        await load(page(#"<svg id="s" width="100" height="40"><rect id="r" width="10" height="10"/><text id="t" y="20">Hi</text></svg><svg id="p" width="10" height="10"><rect width="5" height="5"/></svg>"#), into: webView)
        let rect = "getComputedStyle(document.getElementById('r')).filter"
        #expect(try await eventually(webView, rect, equals: "url(\"#vr-ll-dim\")") == "url(\"#vr-ll-dim\")")
        #expect(try await string(webView, "getComputedStyle(document.getElementById('t')).filter") == "none")
        #expect(try await string(webView, "getComputedStyle(document.getElementById('s')).filter") == "none")
        #expect(try await string(webView, "getComputedStyle(document.getElementById('p')).filter") == "brightness(0.488)")
    }

    /// Renders the page and returns the RGB of the pixel at `(x, y)` (points).
    private func pixel(_ webView: WKWebView, x: Int, y: Int) async throws -> (Int, Int, Int) {
        let config = WKSnapshotConfiguration()
        config.rect = CGRect(x: 0, y: 0, width: 390, height: 844)
        config.snapshotWidth = 390
        let image: UIImage = try await withCheckedThrowingContinuation { done in
            webView.takeSnapshot(with: config) { image, error in
                if let image { done.resume(returning: image) } else { done.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
            }
        }
        let cg = try #require(image.cgImage)
        var data = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let scale = CGFloat(cg.width) / 390
        context.draw(cg, in: CGRect(x: -CGFloat(x) * scale, y: -(CGFloat(cg.height) - CGFloat(y) * scale - 1), width: CGFloat(cg.width), height: CGFloat(cg.height)))
        return (Int(data[0]), Int(data[1]), Int(data[2]))
    }

    private func settle(_ webView: WKWebView) async throws {
        _ = try await eventually(webView, "getComputedStyle(document.documentElement).getPropertyValue('--vr-ll-img').trim()", equals: "0.488")
        try await Task.sleep(for: .milliseconds(300))
    }

    /// Absolute rendering: a channel-80 box renders 39 once dimmed (80 x 0.488), whether
    /// plain, nested in a foreignObject, beside text, or drawn through `<use>`.
    @Test func illustrationsDimExactlyOnceWhereverTheyLive() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, _) = makeWebView(injector)
        let fill = #"fill="rgb(80,80,80)""#
        await load(page("""
            <svg width="40" height="40" style="position:absolute;left:0;top:0"><rect width="40" height="40" \(fill)/></svg>
            <svg width="100" height="40" style="position:absolute;left:100px;top:0"><foreignObject width="100" height="40"><div xmlns="http://www.w3.org/1999/xhtml"><svg width="40" height="40"><rect width="40" height="40" \(fill)/></svg></div></foreignObject></svg>
            <svg width="100" height="40" style="position:absolute;left:0;top:100px"><rect width="40" height="40" \(fill)/><text x="60" y="20">Hi</text></svg>
            <svg width="100" height="40" style="position:absolute;left:0;top:200px"><defs><rect id="u" width="40" height="40" \(fill)/></defs><use href="#u"/><text x="60" y="20">Hi</text></svg>
            """), into: webView)
        try await settle(webView)
        for (x, y) in [(20, 20), (120, 20), (20, 120), (20, 220)] {
            let (r, g, b) = try await pixel(webView, x: x, y: y)
            #expect(abs(r - 39) <= 2 && abs(g - 39) <= 2 && abs(b - 39) <= 2, "pixel (\(x),\(y)) = \(r),\(g),\(b)")
        }
    }

    /// 0211: a text-free svg in a foreignObject that holds another foreignObject (with its own
    /// svg) dims once, not twice; a nested root with text dims its shapes once as well.
    @Test func nestedForeignObjectSvgDimsExactlyOnce() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, _) = makeWebView(injector)
        let fill = #"fill="rgb(80,80,80)""#
        let xhtml = #"xmlns="http://www.w3.org/1999/xhtml""#
        await load(page("""
            <svg width="200" height="60" style="position:absolute;left:0;top:0"><foreignObject width="200" height="60"><div \(xhtml)>
              <svg width="200" height="60"><rect width="40" height="40" \(fill)/>
                <foreignObject x="100" width="100" height="60"><div \(xhtml)><svg width="40" height="40"><rect width="40" height="40" \(fill)/></svg></div></foreignObject>
              </svg></div></foreignObject></svg>
            <svg width="200" height="60" style="position:absolute;left:0;top:100px"><foreignObject width="200" height="60"><div \(xhtml)>
              <svg width="200" height="60"><rect width="40" height="40" \(fill)/><text x="60" y="20">Hi</text>
                <foreignObject x="100" width="100" height="60"><div \(xhtml)><svg width="40" height="40"><rect width="40" height="40" \(fill)/></svg></div></foreignObject>
              </svg></div></foreignObject></svg>
            """), into: webView)
        try await settle(webView)
        for (x, y) in [(20, 20), (120, 20), (20, 120), (120, 120)] {
            let (r, g, b) = try await pixel(webView, x: x, y: y)
            #expect(abs(r - 39) <= 2 && abs(g - 39) <= 2 && abs(b - 39) <= 2, "pixel (\(x),\(y)) = \(r),\(g),\(b)")
        }
    }

    /// 0211: a cover-style svg far larger than the 8000-unit filter region (viewBox 12000 x
    /// 16000, scaled to the screen) still dims its shapes everywhere, with text present.
    @Test func bigSvgDimsWithoutClipping() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, _) = makeWebView(injector)
        await load(page("""
            <svg width="390" height="520" viewBox="0 0 12000 16000" style="position:absolute;left:0;top:0">
            <rect width="12000" height="16000" fill="rgb(80,80,80)"/><text x="100" y="500" font-size="400">Hi</text></svg>
            """), into: webView)
        try await settle(webView)
        for (x, y) in [(10, 300), (380, 510), (200, 400)] {
            let (r, _, _) = try await pixel(webView, x: x, y: y)
            #expect(abs(r - 39) <= 2, "pixel (\(x),\(y)) = \(r)")
        }
    }

    /// Review P1: a large svg beside a normal one whose viewBox has a negative origin.
    @Test func largeSvgDoesNotClipANegativeOriginSvg() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, _) = makeWebView(injector)
        await load(page("""
            <svg width="390" height="520" viewBox="0 0 12000 16000" style="position:absolute;left:0;top:0">
            <rect width="12000" height="16000" fill="rgb(80,80,80)"/><text x="100" y="500" font-size="400">Hi</text></svg>
            <svg width="400" height="10" viewBox="-3000 0 4000 100" style="position:absolute;left:0;top:600px">
            <rect x="-2500" y="0" width="1000" height="100" fill="rgb(80,80,80)"/><text x="0" y="50">Hi</text></svg>
            """), into: webView)
        try await settle(webView)
        let (r, _, _) = try await pixel(webView, x: 100, y: 605)
        #expect(abs(r - 39) <= 2, "negative-origin rect = \(r)")
        let (br, _, _) = try await pixel(webView, x: 200, y: 400)
        #expect(abs(br - 39) <= 2, "big = \(br)")
    }

    /// Review P2: a shape inserted later dims after the next apply; a root that loses its
    /// text is dimmed whole and its shapes lose their own filter (no double dimming).
    @Test func ownershipFollowsDomChanges() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, container) = makeWebView(injector)
        await load(page(#"<svg id="s" width="100" height="40"><rect id="r" width="10" height="10"/><text id="t" y="20">Hi</text></svg>"#), into: webView)
        let rect = "getComputedStyle(document.getElementById('r')).filter"
        #expect(try await eventually(webView, rect, equals: "url(\"#vr-ll-dim\")") == "url(\"#vr-ll-dim\")")
        _ = try await string(webView, "var n=document.createElementNS('http://www.w3.org/2000/svg','rect');n.id='n';n.setAttribute('width','5');n.setAttribute('height','5');document.getElementById('s').appendChild(n);document.getElementById('t').remove();'ok'")
        let other = ReaderThemeV2.dark.epubLowLightStyle(screenBrightness: 0.5, offset: 0)
        injector.update(other, in: container)
        let svg = "getComputedStyle(document.getElementById('s')).filter.indexOf('brightness')>=0?'yes':'no'"
        #expect(try await eventually(webView, svg, equals: "yes") == "yes")
        #expect(try await string(webView, rect) == "none")
        #expect(try await string(webView, "getComputedStyle(document.getElementById('n')).filter") == "none")
    }

    /// The SVG filter region must not clip: a zero-height line and thick strokes survive.
    @Test func svgShapeFilterKeepsLinesAndThickStrokes() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, _) = makeWebView(injector)
        await load(page("""
            <svg width="200" height="100" style="position:absolute;left:0;top:0">
            <line x1="10" y1="20" x2="150" y2="20" stroke="rgb(80,80,80)" stroke-width="6"/>
            <rect x="30" y="50" width="40" height="30" fill="none" stroke="rgb(80,80,80)" stroke-width="20"/>
            <text x="120" y="90">Hi</text></svg>
            """), into: webView)
        try await settle(webView)
        let (lr, _, _) = try await pixel(webView, x: 80, y: 20)
        #expect(abs(lr - 39) <= 2, "line = \(lr)")
        // Left edge of the thick stroke lies 10 outside the rect's own box.
        let (sr, _, _) = try await pixel(webView, x: 24, y: 65)
        #expect(abs(sr - 39) <= 2, "stroke = \(sr)")
    }

    /// A background image dims, its text keeps the full body-text level.
    @Test func foreignObjectBackgroundDimsWithoutDimmingItsText() async throws {
        let style = ReaderThemeV2.dark.epubLowLightStyle(screenBrightness: 0, offset: 1)
        let injector = EPUBLowLightInjector(style: style)
        let (webView, _) = makeWebView(injector)
        await load(page("""
            <svg width="300" height="200" style="position:absolute;left:0;top:0"><foreignObject width="300" height="200">
            <div xmlns="http://www.w3.org/1999/xhtml" style="width:300px;height:200px;background-image:linear-gradient(rgb(80,80,80),rgb(80,80,80));color:rgb(132,132,132);font:bold 160px/200px monospace">\u{2588}</div>
            </foreignObject></svg>
            """), into: webView)
        // Task 0224: images take the text's factor, offset included (0.681 here).
        let factor = try #require(style.imageBrightnessCSS)
        _ = try await eventually(webView, "getComputedStyle(document.documentElement).getPropertyValue('--vr-ll-img').trim()", equals: factor)
        try await Task.sleep(for: .milliseconds(300))
        let (br, _, _) = try await pixel(webView, x: 295, y: 5)
        let expected = Int((80 * style.imageBrightness).rounded())
        #expect(abs(br - expected) <= 2, "background = \(br), expected \(expected)")
        let (tr, _, _) = try await pixel(webView, x: 40, y: 100)
        #expect(abs(tr - 132) <= 3, "text = \(tr)")
    }

    @Test func passiveTeammateWashWithHiddenChildDims() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, _) = makeWebView(injector)
        await load(page(#"<div data-group="teammates"><div id="w" class="vr-tm-hl" style="background-color:#FFD60A4D"><i style="display:none"></i></div></div>"#), into: webView)
        let wash = "getComputedStyle(document.getElementById('w')).filter"
        #expect(try await eventually(webView, wash, equals: "brightness(0.488)") == "brightness(0.488)")
        #expect(try await string(webView, "getComputedStyle(document.querySelector('[data-group]')).filter") == "none")
    }

    // MARK: - #4 inline !important link colours

    @Test func inlineImportantLinkColoursFollowTheLinkColour() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, container) = makeWebView(injector)
        await load(page("""
            <a id="a" href="#x" style="color:white !important">Link \
            <span id="s" style="color:rgb(255,255,255) !important">inner</span></a>
            """), into: webView)
        let anchor = "getComputedStyle(document.getElementById('a')).color.replace(/ /g,'')"
        let span = "getComputedStyle(document.getElementById('s')).color.replace(/ /g,'')"
        let expected = compact(minimum.linkCSS)
        #expect(try await eventually(webView, anchor, equals: expected) == expected)
        #expect(try await string(webView, span) == expected)

        // Off (another theme): the publisher's own colour comes back.
        injector.update(.off, in: container)
        #expect(try await eventually(webView, anchor, equals: "rgb(255,255,255)") == "rgb(255,255,255)")
        #expect(try await string(webView, span) == "rgb(255,255,255)")
    }

    // MARK: - r2

    /// Review r2 #1: `!IMPORTANT` (any case) is still important.
    @Test func upperCaseImportantLinkColoursFollowTheLinkColour() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, container) = makeWebView(injector)
        await load(page(##"<a id="a" href="#x" style="color:white !IMPORTANT">Link</a>"##), into: webView)
        let anchor = "getComputedStyle(document.getElementById('a')).color.replace(/ /g,'')"
        let expected = compact(minimum.linkCSS)
        #expect(try await eventually(webView, anchor, equals: expected) == expected)

        injector.update(.off, in: container)
        #expect(try await eventually(webView, anchor, equals: "rgb(255,255,255)") == "rgb(255,255,255)")
    }

    /// Review r2 #2: a scan that reaches a document while it is still parsing
    /// (a parent's script or a live update into a loading iframe) must not stop
    /// links parsed later from being dimmed, nor overwrite a saved colour.
    @Test func linksParsedAfterAnEarlyScanAreStillDimmed() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, container) = makeWebView(injector)
        let early = EPUBLowLightInjector.applyJS(minimum)
        await load(page("""
            <a id="a1" href="#x" style="color:white !important">first</a>
            <script>\(early)</script>
            <a id="a2" href="#y" style="color:white !important">second</a>
            """), into: webView)
        let expected = compact(minimum.linkCSS)
        for id in ["a1", "a2"] {
            let probe = "getComputedStyle(document.getElementById('\(id)')).color.replace(/ /g,'')"
            #expect(try await eventually(webView, probe, equals: expected) == expected, "\(id)")
        }
        #expect(try await string(webView, "document.getElementById('a1').getAttribute('data-vr-ll-color')") == "white")

        injector.update(.off, in: container)
        for id in ["a1", "a2"] {
            let probe = "getComputedStyle(document.getElementById('\(id)')).color.replace(/ /g,'')"
            #expect(try await eventually(webView, probe, equals: "rgb(255,255,255)") == "rgb(255,255,255)", "\(id)")
        }
    }
}

private final class LowLightLoadWaiter: NSObject, WKNavigationDelegate {
    var onFinish: (() -> Void)?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { resolve() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { resolve() }
    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
    ) { resolve() }
    private func resolve() {
        onFinish?()
        onFinish = nil
    }
}
#endif
