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
// - Task 0224: images dim by the text's own factor (offset included, see
//   `ReaderThemeV2.epubLowLightStyle`). In the Dark theme (`--vr-ll-orn`, at any
//   brightness) a small image (height within 3 lines, or both sides within a third
//   of the column) that looks like an ornament in a sample of up to 96x96 (mostly opaque,
//   light, near-grey, at least half of it one flat ground tone, and the rest sparse ink
//   that fills at most half of its own bounding box: a light bar with ink on it, never
//   a photograph, framed or not) is marked `data-vr-orn` and inverted (hue kept) onto the dark
//   page, then dimmed. Anything ambiguous, large pictures, covers, dark-on-transparent
//   glyphs and publisher-filtered images only dim. Text-free elements that draw a CSS
//   background image (on themselves or their ::before/::after), found once per loaded
//   document from its stylesheets, are marked `data-vr-bg` and dim (and blend, when small
//   and ornament-like) the same way; elements holding text, or whose positioned
//   descendants a filter would re-anchor (a filter makes a containing block, review r1),
//   are left alone. An image is classified once it has loaded with real dimensions and
//   is laid out: until then its own `load` listener, or a ResizeObserver while it has no
//   size (hidden), classifies it later (a new src classifies it again). Once a loaded
//   document has been scanned it is marked done: a page turn's re-assert does no
//   per-image work.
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
        let ornaments = #":root[style*="--vr-ll-orn"]"#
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
            // Task 0224: a text-free element drawing a CSS background image (marked
            // `data-vr-bg` once per document) dims like an image.
            + "\(images) [data-vr-bg]{\(brightness)}"
            // Task 0224: small light images (ornaments, dividers; marked `data-vr-orn` once
            // per element) are inverted onto the dark page, hue kept, then dimmed with the
            // text. Last, so it wins over the image rules of equal specificity.
            + "\(ornaments) [data-vr-orn]{filter:invert(1) hue-rotate(180deg) brightness(var(--vr-ll-img,1)) !important;}"
    }

    nonisolated static let dimFilterID = "vr-ll-dim"
    nonisolated static let dimHostID = "vr-ll-dim-host"

    /// Applies `style` to the document and, recursively, its same-origin frames.
    static func applyJS(_ style: EPUBLowLightStyle) -> String {
        func literal(_ value: String?) -> String {
            value.map { "'\(ReadiumReaderCoordinator.sanitizedCSSColor($0))'" } ?? "null"
        }
        let values = "{link:\(literal(style.linkCSS)),visited:\(literal(style.visitedLinkCSS)),"
            + "img:\(style.imageBrightnessCSS.map { "'\($0)'" } ?? "null"),orn:\(style.blendsOrnaments)}"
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
        function sample(d,r){if(d.__vrLLS)return;var done=d.readyState==='complete';\
        var w=d.defaultView;\
        if(!done&&!d.__vrLLLoad){d.__vrLLLoad=1;w.addEventListener('load',function(){apply(d,w.__vrLLv);},{once:true});}\
        var had=r.style.getPropertyValue('--vr-ll-img'),ho=r.style.getPropertyValue('--vr-ll-orn');\
        if(had)r.style.removeProperty('--vr-ll-img');if(ho)r.style.removeProperty('--vr-ll-orn');\
        var els=d.querySelectorAll('img,video,svg');\
        for(var i=0;i<els.length;i++){var e=els[i];if(e.__vrLLPub)continue;if(done)e.__vrLLPub=1;\
        var f=d.defaultView.getComputedStyle(e).filter;\
        if(f&&f!=='none')e.style.setProperty('--vr-ll-pub',f);\
        else{var pe=e.parentElement,pv=pe?d.defaultView.getComputedStyle(pe).getPropertyValue('--vr-ll-pub').trim():'';\
        if(pv)e.style.setProperty('--vr-ll-pub',' ');else e.style.removeProperty('--vr-ll-pub');}}\
        if(had)r.style.setProperty('--vr-ll-img',had);if(ho)r.style.setProperty('--vr-ll-orn',ho);\
        if(done)d.__vrLLS=1;}\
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
        function lb(d,im){try{var W=Math.max(1,Math.min(96,im.naturalWidth||24)),H=Math.max(1,Math.min(96,im.naturalHeight||24));\
        var c=d.createElement('canvas');c.width=W;c.height=H;var cx=c.getContext('2d');cx.drawImage(im,0,0,W,H);\
        var p=cx.getImageData(0,0,W,H).data,A=W*H,Ls=new Float32Array(A),o=0,l=0,ch=0,h=[],k,t=0,tb=0,i,L;for(k=0;k<16;k++)h[k]=0;\
        for(i=0;i<A;i++){var j=i*4;if(p[j+3]<128){Ls[i]=-1;continue;}o++;var R=p[j]/255,G=p[j+1]/255,B=p[j+2]/255;\
        L=0.2126*R+0.7152*G+0.0722*B;Ls[i]=L;l+=L;ch+=Math.max(R,G,B)-Math.min(R,G,B);h[Math.min(15,Math.floor(L*16))]++;}\
        if(o<A/2)return false;for(k=0;k<16;k++)if(h[k]>t){t=h[k];tb=k;}\
        if(!(l/o>=0.5&&ch/o<0.12&&t>=o*0.5))return false;\
        var g=0,gn=0;for(i=0;i<A;i++){if(Ls[i]>=0&&Math.min(15,Math.floor(Ls[i]*16))===tb){g+=Ls[i];gn++;}}g/=gn;\
        var n=0,x0=W,x1=-1,y0=H,y1=-1;for(i=0;i<A;i++){if(Ls[i]>=0&&Math.abs(Ls[i]-g)>0.15){n++;\
        var px=i%W,py=(i/W)|0;if(px<x0)x0=px;if(px>x1)x1=px;if(py<y0)y0=py;if(py>y1)y1=py;}}\
        return !n||n/((x1-x0+1)*(y1-y0+1))<=0.5;}catch(e){return false;}}\
        function sm(d,e){var w=d.defaultView,R=e.getBoundingClientRect(),b=w.getComputedStyle(d.body||d.documentElement);\
        if(!(R.width>0&&R.height>0))return null;\
        var lh=parseFloat(b.lineHeight);if(!(lh>0))lh=(parseFloat(b.fontSize)||16)*1.2;\
        var cc=parseInt(w.getComputedStyle(d.documentElement).columnCount,10),cw=w.innerWidth/(cc>0?cc:1);\
        return R.height<=3*lh||(R.width<=cw/3&&R.height<=cw/3);}\
        function cov(e){return /cover/i.test((e.id||'')+' '+(e.getAttribute('class')||'')+' '+(e.getAttribute('src')||''));}\
        function pos(w,e){var st=w.getComputedStyle(e).position==='static';\
        function bad(x){return x==='fixed'||(st&&x==='absolute');}\
        function any(n){return bad(w.getComputedStyle(n).position)||bad(w.getComputedStyle(n,'::before').position)\
        ||bad(w.getComputedStyle(n,'::after').position);}\
        if(bad(w.getComputedStyle(e,'::before').position)||bad(w.getComputedStyle(e,'::after').position))return true;\
        var ds=e.getElementsByTagName('*');for(var i=0;i<ds.length;i++){if(any(ds[i]))return true;}return false;}\
        function bgs(d){if(d.__vrLLBg||d.readyState!=='complete')return;d.__vrLLBg=1;var w=d.defaultView,sel=[],c=[];\
        function walk(rs){for(var i=0;i<rs.length;i++){var q=rs[i];\
        if(!q.selectorText){if(q.cssRules){try{walk(q.cssRules);}catch(e){}}continue;}\
        var st=q.style;if(/url\\(/i.test(st.backgroundImage||'')||/url\\(/i.test(st.content||''))\
        sel.push(q.selectorText.replace(/::?(before|after|marker|first-line|first-letter)\\b/gi,''));}}\
        for(var k=0;k<d.styleSheets.length;k++){try{walk(d.styleSheets[k].cssRules);}catch(e){}}\
        sel.push('[style*="url(" i]');\
        for(var j=0;j<sel.length;j++){if(!sel[j].trim())continue;try{var m=d.querySelectorAll(sel[j]);\
        for(var n=0;n<m.length;n++)if(!m[n].__vrBgC){m[n].__vrBgC=1;c.push(m[n]);}}catch(e){}}\
        for(var i=0;i<c.length;i++){var e=c[i];if(e===d.documentElement||e===d.body||e.namespaceURI!==d.documentElement.namespaceURI)continue;\
        if(e.textContent.trim()||e.querySelector('img,svg,video,iframe,object,embed,[data-vr-bg]'))continue;\
        if(e.parentElement&&e.parentElement.closest('[data-vr-bg]'))continue;\
        var cs=w.getComputedStyle(e);if(cs.filter&&cs.filter!=='none')continue;\
        var U=/url\\(["']?([^"')]+)/,b4=w.getComputedStyle(e,'::before'),af=w.getComputedStyle(e,'::after');\
        var u=U.exec(cs.backgroundImage)||U.exec(b4.backgroundImage)||U.exec(af.backgroundImage)||U.exec(b4.content)||U.exec(af.content);\
        if(!u||pos(w,e))continue;\
        e.setAttribute('data-vr-bg','');if(cov(e)||!sm(d,e))continue;\
        (function(e,im){im.addEventListener('load',function(){if(lb(d,im))e.setAttribute('data-vr-orn','');},{once:true});im.src=u[1];})(e,d.createElement('img'));}}\
        function cls(d,e){if(e.__vrOrn)return 1;\
        if(!e.complete||!e.naturalWidth||!e.naturalHeight){\
        if(e.complete&&(e.getAttribute('src')||e.getAttribute('srcset'))){e.__vrOrn=1;return 1;}return 2;}\
        if((e.getAttribute('style')||'').indexOf('--vr-ll-pub')>=0||cov(e)){e.__vrOrn=1;return 1;}\
        var s=sm(d,e);if(s===null){wt(d,e);return 0;}\
        e.__vrOrn=1;if(s&&lb(d,e))e.setAttribute('data-vr-orn','');return 1;}\
        function wt(d,e){var w=d.defaultView;if(e.__vrOrnW||!w.ResizeObserver)return;e.__vrOrnW=1;\
        var ro=new w.ResizeObserver(function(es){var b=es[es.length-1].contentRect;\
        if(b.width>0&&b.height>0){ro.disconnect();e.__vrOrnW=0;cls(d,e);}});ro.observe(e);}\
        function orn(d){if(d.__vrOrnDone)return;var ims=d.querySelectorAll('img');\
        for(var i=0;i<ims.length;i++){var e=ims[i];if(e.__vrOrn)continue;\
        if(!e.__vrOrnL){e.__vrOrnL=1;e.addEventListener('load',function(){this.__vrOrn=0;this.removeAttribute('data-vr-orn');cls(d,this);});}\
        cls(d,e);}\
        bgs(d);if(d.readyState==='complete')d.__vrOrnDone=1;}\
        function apply(d,v){try{var r=d&&d.documentElement;if(!r)return;\
        if(d.defaultView)d.defaultView.__vrLLv=v;\
        if((v.img||v.orn)&&d.body)sample(d,r);\
        if(v.orn&&d.body)orn(d);\
        if(!d.getElementById('\(styleID)')){var el=d.createElement('style');el.id='\(styleID)';\
        el.textContent='\(css)';r.appendChild(el);}var s=r.style;\
        if(v.img&&d.body)marks(d);\
        if(v.link){s.setProperty('--vr-ll-link',v.link);s.setProperty('--vr-ll-visited',v.visited);}\
        else{s.removeProperty('--vr-ll-link');s.removeProperty('--vr-ll-visited');}\
        if(v.img){s.setProperty('--vr-ll-img',v.img);}else{s.removeProperty('--vr-ll-img');}\
        if(v.orn){s.setProperty('--vr-ll-orn','1');}else{s.removeProperty('--vr-ll-orn');}\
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
