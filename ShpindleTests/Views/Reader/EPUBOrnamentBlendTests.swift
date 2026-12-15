// Purpose: Task 0224 — book images on the EPUB page in the Dark theme, run in a real
// web view: a small light ornament (a section-break bar) is inverted onto the dark
// page and dimmed with the text; a large picture is only dimmed; dark-on-transparent
// glyphs, publisher-filtered images and covers are never inverted; a text-free
// element drawing a CSS background image dims (and blends) too, while one holding
// text is left alone. Light themes are unchanged.
//
// @coordinates-with: EPUBLowLightInjector.swift, LowLight.swift

#if canImport(UIKit)
import Testing
import Foundation
import UIKit
import WebKit
@testable import Shpindle

@MainActor
@Suite("EPUB ornament blending (task 0224)", .serialized)
struct EPUBOrnamentBlendTests {

    private let minimum = ReaderThemeV2.dark.epubLowLightStyle(screenBrightness: 0, offset: 0)
    private let full = ReaderThemeV2.dark.epubLowLightStyle(screenBrightness: 1, offset: 0)

    private static let blended = "invert(1) hue-rotate(180deg) brightness(0.488)"
    private static let blendedFull = "invert(1) hue-rotate(180deg) brightness(1)"

    // MARK: - Images

    /// A PNG data URL: `background` filled, then `marks` dark squares across the middle.
    private static func png(
        width: Int, height: Int, background: UIColor, marks: Int = 0, mark: UIColor = .darkGray,
        side: CGFloat? = nil
    ) -> String {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            background.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            mark.setFill()
            let side = side ?? CGFloat(height) * 0.5
            for i in 0..<marks {
                let x = CGFloat(width) * CGFloat(i + 1) / CGFloat(marks + 1) - side / 2
                ctx.fill(CGRect(x: x, y: (CGFloat(height) - side) / 2, width: side, height: side))
            }
        }
        return "data:image/png;base64," + (image.pngData()?.base64EncodedString() ?? "")
    }

    /// The Broken Earth section break: a light-grey bar with three dark asterisks.
    private static let ornament = png(width: 290, height: 24, background: UIColor(white: 0.85, alpha: 1), marks: 3)
    /// A large, light picture (a photo or illustration).
    private static let picture = png(width: 300, height: 200, background: UIColor(red: 0.9, green: 0.8, blue: 0.6, alpha: 1))
    /// A dark flourish on a transparent ground: already reads on a dark page.
    private static let darkGlyph = png(width: 120, height: 24, background: .clear, marks: 3, mark: UIColor(white: 0.2, alpha: 1))

    // MARK: - Harness

    private func page(_ body: String, head: String = "") -> String {
        """
        <!DOCTYPE html><html style="--USER__appearance: readium-night-on"><head>
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>body{margin:0;background:#000;color:#cfcfcf;line-height:1.5;font-size:18px}\(head)</style></head>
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
        let waiter = OrnamentLoadWaiter()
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

    /// Polls (no sleep between distinct states; a short poll interval) until `js` is `expected`.
    private func eventually(_ webView: WKWebView, _ js: String, equals expected: String) async throws -> String {
        var last = ""
        for _ in 0..<150 {
            last = try await string(webView, js)
            if last == expected { return last }
            try await Task.sleep(for: .milliseconds(20))
        }
        return last
    }

    private func filter(_ id: String) -> String { "getComputedStyle(document.getElementById('\(id)')).filter" }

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
        context.draw(cg, in: CGRect(x: -CGFloat(x) * scale, y: -(CGFloat(cg.height) - CGFloat(y) * scale - 1),
                                    width: CGFloat(cg.width), height: CGFloat(cg.height)))
        return (Int(data[0]), Int(data[1]), Int(data[2]))
    }

    // MARK: - Tests

    @Test func smallLightOrnamentBlendsAndLargePictureOnlyDims() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, _) = makeWebView(injector)
        await load(page("""
            <p>Text above.</p><img id="o" src="\(Self.ornament)" style="display:block;margin:0 auto">
            <img id="p" src="\(Self.picture)" style="display:block;width:80%;margin:0 auto">
            """), into: webView)
        #expect(try await eventually(webView, filter("o"), equals: Self.blended) == Self.blended)
        #expect(try await eventually(webView, filter("p"), equals: "brightness(0.488)") == "brightness(0.488)")
    }

    /// What Eli sees: the bar's light ground ends darker than the dimmed text, its marks lighter.
    @Test func ornamentGroundRendersDarkerThanTheText() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, _) = makeWebView(injector)
        await load(page(#"<img id="o" src="\#(Self.ornament)" style="position:absolute;left:0;top:0">"#), into: webView)
        #expect(try await eventually(webView, filter("o"), equals: Self.blended) == Self.blended)
        try await Task.sleep(for: .milliseconds(300))
        // Ground at x=4 (left of the first mark): 0.85 white inverted (~38) then x0.488 (~19).
        let (r, g, b) = try await pixel(webView, x: 4, y: 12)
        #expect(max(r, g, b) < 40, "ornament ground = \(r),\(g),\(b)")
        // Text at minimum brightness is shade 101: the ground must sit well under it.
        #expect(max(r, g, b) < 101 / 2)
    }

    @Test func ornamentsBlendAtFullBrightnessTooAndPicturesStayUntouched() async throws {
        let injector = EPUBLowLightInjector(style: full)
        let (webView, container) = makeWebView(injector)
        await load(page("""
            <img id="o" src="\(Self.ornament)"><img id="p" src="\(Self.picture)" style="width:80%">
            """), into: webView)
        #expect(try await eventually(webView, filter("o"), equals: Self.blendedFull) == Self.blendedFull)
        #expect(try await string(webView, filter("p")) == "none")

        // A live brightness change keeps the blend and dims both.
        injector.update(minimum, in: container)
        #expect(try await eventually(webView, filter("o"), equals: Self.blended) == Self.blended)
        #expect(try await eventually(webView, filter("p"), equals: "brightness(0.488)") == "brightness(0.488)")

        // Light theme: nothing applies.
        injector.update(.off, in: container)
        #expect(try await eventually(webView, filter("o"), equals: "none") == "none")
        #expect(try await string(webView, filter("p")) == "none")
    }

    @Test func lightThemeLeavesOrnamentsAlone() async throws {
        let injector = EPUBLowLightInjector(style: .off)
        let (webView, _) = makeWebView(injector)
        await load(page(#"<img id="o" src="\#(Self.ornament)">"#), into: webView)
        // Give the script every chance (load event included) to classify it.
        _ = try await eventually(webView, "document.readyState", equals: "complete")
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await string(webView, filter("o")) == "none")
    }

    @Test func darkGlyphsPublisherFiltersAndCoversAreNeverInverted() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, _) = makeWebView(injector)
        await load(page("""
            <img id="g" src="\(Self.darkGlyph)">
            <img id="f" src="\(Self.ornament)" style="filter:grayscale(1)">
            <img id="c" class="cover" src="\(Self.ornament)">
            <img id="o" src="\(Self.ornament)">
            """), into: webView)
        // The ornament proves classification ran; the others only dim.
        #expect(try await eventually(webView, filter("o"), equals: Self.blended) == Self.blended)
        #expect(try await string(webView, filter("g")) == "brightness(0.488)")
        #expect(try await string(webView, filter("f")) == "grayscale(1) brightness(0.488)")
        #expect(try await string(webView, filter("c")) == "brightness(0.488)")
    }

    /// A small image that is tall (a drop-cap picture, an icon) but narrow still counts;
    /// a narrow but tall image (over a third of the column and over three lines) does not.
    @Test func sizeDecidesWhatCountsAsAnOrnament() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, _) = makeWebView(injector)
        let square = Self.png(width: 60, height: 60, background: UIColor(white: 0.9, alpha: 1), marks: 3, side: 6)
        let tall = Self.png(width: 60, height: 300, background: UIColor(white: 0.9, alpha: 1), marks: 3, side: 6)
        await load(page(#"<img id="s" src="\#(square)"><img id="t" src="\#(tall)">"#), into: webView)
        #expect(try await eventually(webView, filter("s"), equals: Self.blended) == Self.blended)
        #expect(try await string(webView, filter("t")) == "brightness(0.488)")
    }

    @Test func textFreeBackgroundImagesDimAndBlendButTextBoxesDoNot() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, _) = makeWebView(injector)
        let head = """
            hr.sb{border:0;height:24px;width:290px;margin:1em 0;background:url(\(Self.ornament)) no-repeat}
            div.band{height:200px;width:300px;background-image:url(\(Self.picture))}
            p.icon{padding-left:30px;background:url(\(Self.ornament)) no-repeat}
            """
        await load(page(#"<hr id="h" class="sb"/><div id="d" class="band"></div><p id="t" class="icon">Words</p>"#, head: head),
                   into: webView)
        #expect(try await eventually(webView, filter("h"), equals: Self.blended) == Self.blended)
        #expect(try await eventually(webView, filter("d"), equals: "brightness(0.488)") == "brightness(0.488)")
        #expect(try await string(webView, filter("t")) == "none")
    }

    // MARK: - Review r1 (PR #230)

    /// r1 #1: a filter makes its element the containing block of positioned descendants;
    /// an element whose positioned child (or pseudo-element) would move is left unfiltered.
    @Test func backgroundElementWithPositionedDescendantsKeepsTheirPlace() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, _) = makeWebView(injector)
        let head = """
            div.band{width:290px;height:24px;margin-top:100px;background:url(\(Self.ornament)) no-repeat}
            span.pin{position:absolute;left:10px;top:400px;width:5px;height:5px}
            hr.pseudo{border:0;width:290px;height:24px;margin:1em 0;background:url(\(Self.ornament)) no-repeat}
            hr.pseudo::after{content:"";position:absolute;left:0;top:500px;width:5px;height:5px;background:red}
            hr.plain{border:0;width:290px;height:24px;margin:1em 0;background:url(\(Self.ornament)) no-repeat}
            """
        await load(page(#"<div id="b" class="band"><span id="s" class="pin"></span></div><hr id="q" class="pseudo"/><hr id="h" class="plain"/>"#,
                        head: head), into: webView)
        // The plain break proves the scan ran.
        #expect(try await eventually(webView, filter("h"), equals: Self.blended) == Self.blended)
        #expect(try await string(webView, "String(document.getElementById('s').getBoundingClientRect().top)") == "400")
        #expect(try await string(webView, filter("b")) == "none")
        #expect(try await string(webView, filter("q")) == "none")
    }

    /// r1 #2: a small, light photograph (colour, gradients, no flat ground) is not an
    /// ornament: it only dims.
    @Test func smallLightPhotographIsNotInverted() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, _) = makeWebView(injector)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 90, height: 60), format: format).image { ctx in
            for x in 0..<90 {
                for y in stride(from: 0, to: 60, by: 3) {
                    UIColor(red: 0.75 + CGFloat(x) / 400, green: 0.7 + CGFloat(y) / 300,
                            blue: 0.55 + CGFloat((x + y) % 30) / 100, alpha: 1).setFill()
                    ctx.fill(CGRect(x: x, y: y, width: 1, height: 3))
                }
            }
        }
        let url = "data:image/png;base64," + (photo.pngData()?.base64EncodedString() ?? "")
        await load(page(#"<img id="p" src="\#(url)"><img id="o" src="\#(Self.ornament)">"#), into: webView)
        #expect(try await eventually(webView, filter("o"), equals: Self.blended) == Self.blended)
        #expect(try await string(webView, filter("p")) == "brightness(0.488)")
    }

    /// r1 #3: once a loaded document's images are classified, a page turn's re-assert
    /// (and a live change) neither rescans its images nor measures any.
    @Test func reassertAfterClassificationMeasuresNothing() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, container) = makeWebView(injector)
        await load(page(#"<img id="o" src="\#(Self.ornament)"><img id="p" src="\#(Self.picture)">"#), into: webView)
        #expect(try await eventually(webView, filter("o"), equals: Self.blended) == Self.blended)
        _ = try await string(webView, """
            window.__rects=0;window.__scans=0;var g=Element.prototype.getBoundingClientRect;\
            Element.prototype.getBoundingClientRect=function(){window.__rects++;return g.call(this);};\
            var q=Document.prototype.querySelectorAll;\
            Document.prototype.querySelectorAll=function(s){if(/img/.test(s))window.__scans++;return q.call(this,s);};1
            """)
        _ = try await string(webView, EPUBLowLightInjector.applyJS(minimum) + ";1")
        injector.update(full, in: container)
        #expect(try await eventually(webView, filter("o"), equals: Self.blendedFull) == Self.blendedFull)
        #expect(try await string(webView, "String(window.__rects)") == "0")
        #expect(try await string(webView, "String(window.__scans)") == "0", "no per-image rescan once done")
    }

    /// r1 #4: an image whose source arrives after the script first ran is classified once
    /// it has loaded, not skipped for good.
    @Test func imageWhoseSourceArrivesLateIsStillClassified() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, _) = makeWebView(injector)
        await load(page(#"<img id="o">"#), into: webView)
        _ = try await eventually(webView, "document.readyState", equals: "complete")
        _ = try await string(webView, "document.getElementById('o').src='\(Self.ornament)';1")
        #expect(try await eventually(webView, filter("o"), equals: Self.blended) == Self.blended)
    }

    /// r1 #5: a break whose bar is a pseudo-element's background image dims and blends.
    @Test func pseudoElementBackgroundImageCounts() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, _) = makeWebView(injector)
        let head = """
            hr.sb{border:0;height:24px;width:290px;margin:1em 0}
            hr.sb::before{content:"";display:block;width:290px;height:24px;background-image:url(\(Self.ornament))}
            """
        await load(page(#"<hr id="h" class="sb"/>"#, head: head), into: webView)
        #expect(try await eventually(webView, filter("h"), equals: Self.blended) == Self.blended)
    }

    // MARK: - Review r2 (PR #230)

    /// r2 #1: a greyscale photograph framed by a light margin is near-grey, light and mostly
    /// one flat tone, but its picture is a solid block, not sparse ink: it only dims.
    @Test func greyscalePhotographWithLightMarginsIsNotInverted() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, _) = makeWebView(injector)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 40), format: format).image { ctx in
            UIColor(white: 0.92, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 40))
            for x in 30..<90 {
                for y in 5..<35 {
                    UIColor(white: 0.15 + CGFloat((x * 7 + y * 13) % 60) / 100, alpha: 1).setFill()
                    ctx.fill(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
        }
        let url = "data:image/png;base64," + (photo.pngData()?.base64EncodedString() ?? "")
        await load(page(#"<img id="p" src="\#(url)"><img id="o" src="\#(Self.ornament)">"#), into: webView)
        #expect(try await eventually(webView, filter("o"), equals: Self.blended) == Self.blended)
        #expect(try await string(webView, filter("p")) == "brightness(0.488)")
    }

    /// r2 #2: an image with no source when the document finished, whose source then loads
    /// while it is hidden, is classified once it is shown.
    @Test func lateSourceLoadedWhileHiddenIsClassifiedWhenShown() async throws {
        let injector = EPUBLowLightInjector(style: minimum)
        let (webView, _) = makeWebView(injector)
        await load(page(#"<p>Text.</p><img id="o" style="display:none">"#), into: webView)
        _ = try await eventually(webView, "document.readyState", equals: "complete")
        _ = try await string(webView, "document.getElementById('o').src='\(Self.ornament)';1")
        _ = try await eventually(webView, "String(document.getElementById('o').naturalWidth)", equals: "290")
        try await Task.sleep(for: .milliseconds(100))
        _ = try await string(webView, "document.getElementById('o').style.display='block';1")
        #expect(try await eventually(webView, filter("o"), equals: Self.blended) == Self.blended)
    }
}

private final class OrnamentLoadWaiter: NSObject, WKNavigationDelegate {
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
