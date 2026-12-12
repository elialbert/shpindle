import Testing
import Foundation
import UIKit
import WebKit
@testable import Shpindle

@Suite("Overlap hit test, fixed-layout wrapper (0169)")
@MainActor
struct ReadiumOverlapFXLHitTestTests {
    private final class Loader: NSObject, WKNavigationDelegate {
        var done: CheckedContinuation<Void, Never>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?.resume(); done = nil }
    }

    /// Readium 3.9 FXL: the wrapper has the API with empty groups; the iframe holds the text.
    private let wrapperHTML = """
    <html><head><meta name='viewport' content='width=300, initial-scale=1'></head><body style='margin:0'>
    <script>window.readium = { getDecorations: function () { return { items: [] }; } };</script>
    <iframe id='f' style='position:absolute;left:0;top:0;width:300px;height:200px;border:0'></iframe>
    </body></html>
    """

    /// Gives the iframe its text and its own decoration groups, as Readium does per resource.
    private func fillFrame(id: String) -> String {
        """
        var w = document.getElementById('f').contentWindow, d = w.document;
        d.body.style.margin = '0';
        d.body.innerHTML = "<p id='t' style='margin:0;font-size:20px'>Hello overlap text</p>";
        w.readium = { getDecorations: function (name) {
            if (name !== 'highlights') { return { items: [] }; }
            var r = d.createRange(); r.selectNodeContents(d.getElementById('t'));
            return { items: [{ range: r, decoration: { id: '\(id)' } }] };
        } };
        true;
        """
    }

    private func hits(at point: CGPoint, untilHit: Bool) async -> [String]? {
        let id = "00000000-0000-0000-0000-000000000001"
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        let web = WKWebView(frame: host.bounds)
        host.addSubview(web)
        let loader = Loader()
        web.navigationDelegate = loader
        await withCheckedContinuation { c in
            loader.done = c
            web.loadHTMLString(wrapperHTML, baseURL: nil)
        }
        do { _ = try await web.evaluateJavaScript(fillFrame(id: id)) } catch { Issue.record("fill: \(error)") }
        // Layout of the fresh page can lag the script; wait on the answer, not a delay.
        // Bounded by the clock, not a yield count: under parallel Fast 60 yields can pass
        // before layout does (flaked in 0169).
        var answer: [String]?
        await pollUntil(timeout: .seconds(10), interval: .milliseconds(10)) {
            answer = await ReadiumDecorationHighlightAdapter.renderedHits(at: point, in: host, badgeId: nil)
            return answer != nil && (!untilHit || answer?.isEmpty == false)
        }
        return answer
    }

    @Test func textTapInTheResourceIframeIsHitDespiteTheWrapperAPI() async {
        let ids = await hits(at: CGPoint(x: 20, y: 10), untilHit: true)
        #expect(ids == ["00000000-0000-0000-0000-000000000001"])
    }

    @Test func tapOffTheTextHitsNothing() async {
        let ids = await hits(at: CGPoint(x: 250, y: 150), untilHit: false)
        #expect(ids == [])
    }
}
