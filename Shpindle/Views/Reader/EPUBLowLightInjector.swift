// Purpose: Task 0152 — links and images on the Readium EPUB page follow the
// low-light rule (Dark theme). Body text already dims through Readium's
// `textColor` preference; this adds what ReadiumCSS's night mode leaves bright:
// `#63caff` links and full-intensity pictures.
//
// Key decisions:
// - Fixed CSS in one `<style>` reads custom properties set on `<html>`
//   (`--vr-ll-link`, `--vr-ll-visited`, `--vr-ll-img`). A brightness change only
//   rewrites those properties: a repaint, never a reload or a re-layout.
// - Links out-rank ReadiumCSS's night-mode link rules by specificity. Inline
//   `color: … !important` on a link or inside one (which no stylesheet can beat)
//   is rewritten to the link variable once per document, and put back when the
//   rule turns off (review r1 #4). The match ignores case (`!IMPORTANT`), and a
//   scan that reaches a document still parsing does not count as its one scan:
//   it runs again until the document has loaded. A saved original colour is
//   never overwritten (review r2).
// - Images: `filter: brightness()`, not `opacity`, so a publisher's own
//   opacity is kept and multiplied (review r1 #3). A publisher's own `filter` is
//   sampled once per element (with our rule off) into `--vr-ll-pub` and put in
//   front of ours, so both apply (task 0168). Readium's gaiji / title-page
//   invert keeps its invert. At full brightness the property is removed, so no
//   image rule applies at all.
// - Fixed-layout resources live in same-origin iframes: the script recurses
//   into them, so live changes reach them (review r1 #1).
// - No stale values (review r1 #2): every document applies the values baked
//   into its user script, then reports their generation; when Swift has moved
//   on, it answers with the current values into that exact frame. Live changes
//   go to every loaded web view, preloaded spreads included.
// - Values cross into JS: colours are sanitized, numbers are formatted.
//
// @coordinates-with: LowLight.swift (EPUBLowLightStyle),
//   ReadiumReaderCoordinator+LowLight.swift, ReadiumNavigatorRepresentable.swift

#if canImport(UIKit)
import UIKit
import WebKit

@MainActor
final class EPUBLowLightInjector: NSObject, WKScriptMessageHandler {

    static let messageName = "shpindleLowLight"
    static let styleID = "shpindle-low-light"

    private(set) var style: EPUBLowLightStyle
    /// Bumped on every change; a document whose baked values are older asks again.
    private(set) var generation = 0

    init(style: EPUBLowLightStyle = .off) {
        self.style = style
    }

    // MARK: - CSS / JS

    /// The fixed rules. Double quotes only: embedded in a single-quoted JS string.
    nonisolated static var css: String {
        let links = #":root[style*="readium-night-on"][style*="--vr-ll-link"]"#
        let images = #":root[style*="--vr-ll-img"]"#
        let inverted = #":root[style*="readium-night-on"][style*="--vr-ll-img"]"#
        // Task 0168: a publisher's own `filter` (sampled per element into `--vr-ll-pub`
        // by the script, before our rule applies) comes first, then ours: the two compose
        // instead of ours replacing theirs. Unset, the empty fallback leaves just ours.
        let brightness = "filter:var(--vr-ll-pub,) brightness(var(--vr-ll-img)) !important;"
        // Task 0157: highlight / teammate / read-aloud decorations live in
        // `[data-group]` containers. The filter goes on the painted wash only: the
        // leaf boxes, plus a teammate wash (`.vr-tm-hl`) that parks a hidden child.
        // Never on Readium's positioning containers (a filter makes them a
        // containing block and shifts the page count). Live, and the stored tint is
        // untouched.
        let decorations = "\(images) [data-group] :not(:has(*)),\(images) [data-group] .vr-tm-hl"
            + "{\(brightness)}"
        // SVG that holds text must not be filtered as a whole: its text takes the
        // (already dimmed) body text colour, so filtering the root would dim it twice,
        // and no compensation can undo that without clipping at high text offsets.
        // Such an svg dims its shapes and images instead; text and foreignObject
        // content are left to the body text colour. An svg without text dims whole.
        // An svg "root" is an independent illustration: a top-level svg, or one nested in
        // HTML inside a foreignObject. The factor is applied once per painted subtree.
        // The script marks each independent root `data-vr-root` and, for roots with text or a
        // foreignObject, the shapes the root itself draws `data-vr-own` (never defs templates,
        // never what a nested root draws), so any nesting depth dims each shape exactly once (0211).
        // Text-free roots dim whole.
        let svgPlain = "\(images) svg[data-vr-root]:not(:has(text,foreignObject)){\(brightness)}"
        // WebKit ignores CSS filter functions on SVG child elements (only url() filters
        // render there), so shapes use an SVG filter whose slope the script keeps equal to
        // `--vr-ll-img`.
        let svgShapes = "\(images) [data-vr-own]{filter:url(#\(dimFilterID)) !important;}"
        // A CSS background image inside a foreignObject: dim the background alone with an
        // inset shadow (painted over the background, under the text), so text is untouched.
        let backgrounds = "\(images) foreignObject [style*=\"background-image\"]"
            + "{box-shadow:inset 0 0 0 100vmax rgba(0,0,0,calc(1 - var(--vr-ll-img))) !important;}"
        return "\(links) a:link,\(links) a:link *{color:var(--vr-ll-link) !important;}"
            + "\(links) a:visited,\(links) a:visited *{color:var(--vr-ll-visited) !important;}"
            + "\(links) a:link,\(links) a:visited{text-decoration-line:underline;text-decoration-color:currentColor;}"
            + decorations + svgPlain + svgShapes + backgrounds
            + "\(images) img,\(images) video{\(brightness)}"
            // ReadiumCSS night mode inverts gaiji and lone title-page images; keep that.
            + #"\#(inverted) img[class*="gaiji"],\#(inverted) *[epub\\:type~="titlepage"] img:only-child"#
            + "{filter:var(--vr-ll-pub,invert(100%)) brightness(var(--vr-ll-img)) !important;}"
    }

    nonisolated static let dimFilterID = "vr-ll-dim"
    nonisolated static let dimHostID = "vr-ll-dim-host"

    /// Applies `style` to the document and, recursively, its same-origin frames.
    static func applyJS(_ style: EPUBLowLightStyle) -> String {
        func literal(_ value: String?) -> String {
            value.map { "'\(ReadiumReaderCoordinator.sanitizedCSSColor($0))'" } ?? "null"
        }
        let values = "{link:\(literal(style.linkCSS)),visited:\(literal(style.visitedLinkCSS)),"
            + "img:\(style.imageBrightnessCSS.map { "'\($0)'" } ?? "null")}"
        return """
        (function(v){\
        function inline(d,on){if(d.__vrLLInline===on)return;\
        if(d.readyState!=='loading'){d.__vrLLInline=on;}\
        var els=d.querySelectorAll('a[style*="important" i],a [style*="important" i]');\
        for(var i=0;i<els.length;i++){var e=els[i];\
        if(on){if(e.style.getPropertyPriority('color')==='important'&&!e.hasAttribute('data-vr-ll-color')){\
        e.setAttribute('data-vr-ll-color',e.style.getPropertyValue('color'));\
        e.style.setProperty('color','var(--vr-ll-link)','important');}}\
        else if(e.hasAttribute('data-vr-ll-color')){\
        e.style.setProperty('color',e.getAttribute('data-vr-ll-color'),'important');\
        e.removeAttribute('data-vr-ll-color');}}}\
        function sample(d,r){var done=d.readyState==='complete';\
        var w=d.defaultView;\
        if(!done&&!d.__vrLLLoad){d.__vrLLLoad=1;w.addEventListener('load',function(){apply(d,w.__vrLLv);},{once:true});}\
        var had=r.style.getPropertyValue('--vr-ll-img');\
        if(had)r.style.removeProperty('--vr-ll-img');\
        var els=d.querySelectorAll('img,video,svg');\
        for(var i=0;i<els.length;i++){var e=els[i];if(e.__vrLLPub)continue;if(done)e.__vrLLPub=1;\
        var f=d.defaultView.getComputedStyle(e).filter;\
        if(f&&f!=='none')e.style.setProperty('--vr-ll-pub',f);\
        else{var pe=e.parentElement,pv=pe?d.defaultView.getComputedStyle(pe).getPropertyValue('--vr-ll-pub').trim():'';\
        if(pv)e.style.setProperty('--vr-ll-pub',' ');else e.style.removeProperty('--vr-ll-pub');}}\
        if(had)r.style.setProperty('--vr-ll-img',had);}\
        function marks(d){var old=d.querySelectorAll('[data-vr-root],[data-vr-own]');\
        for(var o=0;o<old.length;o++){old[o].removeAttribute('data-vr-root');old[o].removeAttribute('data-vr-own');}\
        var sv=d.querySelectorAll('svg'),roots=[];\
        for(var i=0;i<sv.length;i++){var R=sv[i];if(R.id==='\(dimHostID)')continue;\
        var p=R.parentElement,root=true;\
        while(p){if(p.localName==='foreignObject')break;if(p.localName==='svg'){root=false;break;}p=p.parentElement;}\
        if(root){R.setAttribute('data-vr-root','');roots.push(R);}}\
        for(var j=0;j<roots.length;j++){R=roots[j];if(!R.querySelector('text,foreignObject'))continue;\
        var sh=R.querySelectorAll('path,rect,circle,ellipse,line,polyline,polygon,image,use,video');\
        for(var k=0;k<sh.length;k++){var e=sh[k];\
        if(e.closest('defs,symbol,clipPath,mask,pattern,marker'))continue;\
        var q=e.parentElement;while(q&&!q.hasAttribute('data-vr-root'))q=q.parentElement;\
        if(q!==R)continue;\
        var fo=e.closest('foreignObject');if(fo&&R.contains(fo))continue;\
        e.setAttribute('data-vr-own','');}}}\
        function apply(d,v){try{var r=d&&d.documentElement;if(!r)return;\
        if(d.defaultView)d.defaultView.__vrLLv=v;\
        if(v.img&&d.body)sample(d,r);\
        if(!d.getElementById('\(styleID)')){var el=d.createElement('style');el.id='\(styleID)';\
        el.textContent='\(css)';r.appendChild(el);}var s=r.style;\
        if(v.img&&d.body)marks(d);\
        if(v.link){s.setProperty('--vr-ll-link',v.link);s.setProperty('--vr-ll-visited',v.visited);}\
        else{s.removeProperty('--vr-ll-link');s.removeProperty('--vr-ll-visited');}\
        if(v.img){s.setProperty('--vr-ll-img',v.img);}else{s.removeProperty('--vr-ll-img');}\
        var h=d.getElementById('\(dimHostID)');\
        if(v.img&&d.body){var N='http://www.w3.org/2000/svg';\
        if(!h){h=d.createElementNS(N,'svg');h.id='\(dimHostID)';h.setAttribute('width','0');h.setAttribute('height','0');\
        h.setAttribute('aria-hidden','true');h.style.cssText='position:absolute;width:0;height:0;overflow:hidden;pointer-events:none';\
        var fl=d.createElementNS(N,'filter');fl.id='\(dimFilterID)';fl.setAttribute('color-interpolation-filters','sRGB');\
        fl.setAttribute('filterUnits','userSpaceOnUse');fl.setAttribute('x','-4000');fl.setAttribute('y','-4000');\
        fl.setAttribute('width','8000');fl.setAttribute('height','8000');\
        var ct=d.createElementNS(N,'feComponentTransfer');\
        ['feFuncR','feFuncG','feFuncB'].forEach(function(n){var fn=d.createElementNS(N,n);fn.setAttribute('type','linear');ct.appendChild(fn);});\
        fl.appendChild(ct);h.appendChild(fl);d.body.appendChild(h);}\
        var x0=-4000,x1=4000,rs=d.querySelectorAll('svg[data-vr-root]');\
        for(var m=0;m<rs.length;m++){var vb=rs[m].viewBox&&rs[m].viewBox.baseVal;\
        if(vb&&vb.width>0){x0=Math.min(x0,vb.x-1000,vb.y-1000);x1=Math.max(x1,vb.x+vb.width+1000,vb.y+vb.height+1000);}}\
        var F=h.firstChild;F.setAttribute('x',String(x0));F.setAttribute('y',String(x0));\
        F.setAttribute('width',String(x1-x0));F.setAttribute('height',String(x1-x0));\
        var fs=h.querySelectorAll('feComponentTransfer > *');\
        for(var k=0;k<fs.length;k++){fs[k].setAttribute('slope',v.img);}}\
        else if(h){h.remove();}\
        inline(d,!!v.link);\
        var f=d.querySelectorAll('iframe,frame');\
        for(var j=0;j<f.length;j++){try{apply(f[j].contentDocument,v);}catch(e){}}}catch(e){}}\
        apply(document,v);})(\(values));
        """
    }

    /// Per-web-view script: the values in force now, then a check-in so a newer
    /// level always wins over these baked ones.
    func userScript() -> WKUserScript {
        let source = Self.applyJS(style)
            + "try{window.webkit.messageHandlers.\(Self.messageName).postMessage(\(generation));}catch(e){}"
        return WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
    }

    /// Registers the script and the check-in handler on a spine web view's controller.
    func install(in controller: WKUserContentController) {
        controller.removeScriptMessageHandler(forName: Self.messageName)
        controller.add(self, name: Self.messageName)
        controller.addUserScript(userScript())
    }

    // MARK: - Live

    /// Records `style` and pushes it to every web view under `root`. Returns
    /// false when nothing changed.
    @discardableResult
    func update(_ newStyle: EPUBLowLightStyle, in root: UIView?) -> Bool {
        guard style != newStyle else { return false }
        style = newStyle
        generation += 1
        guard let root else { return true }
        let js = Self.applyJS(newStyle)
        for webView in Self.webViews(in: root) {
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
        return true
    }

    /// A document checked in with the generation it applied. Older: answer it.
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.messageName,
              let applied = (message.body as? NSNumber)?.intValue, applied != generation,
              let webView = message.webView else { return }
        webView.evaluateJavaScript(Self.applyJS(style), in: message.frameInfo, in: .page, completionHandler: nil)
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
}
#endif
