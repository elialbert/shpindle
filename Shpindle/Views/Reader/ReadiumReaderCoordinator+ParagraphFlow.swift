// Purpose: Task 0251 — two page scripts for reflowable chapters. The book's own
// CSS decides paragraph indents and gaps; these only step in where that fails.
//
// - Chapter end: WebKit gives a bottom margin (or padding, forced break, blank
//   spacer) that does not fit below the last line a column of its own, a blank
//   page. The space after the last content is dropped. The elements are marked
//   once, on load: later additions to `body` (highlight containers) would defeat
//   a `:last-child` rule.
// - Paragraph gap: a chapter whose paragraphs mostly have neither an indent nor
//   any vertical space gets a small gap, or they would run together.
//
// Fixed-layout books get neither script; both also check for the `--USER__view`
// property that Readium sets on the root of reflowable chapters only.
//
// @coordinates-with: ReadiumReaderCoordinator+Transparency.swift

#if canImport(UIKit)
import Foundation

extension ReadiumReaderCoordinator {

    /// The gap between paragraphs the book gives no cue for, in em (owner may flip).
    nonisolated static var paragraphFallbackGap: Double { 0.5 }

    /// Runs `body` once per reflowable chapter, on `load`: the book's style sheets
    /// are in, and Readium places and shows the chapter a frame later. Never throws.
    /// `body` can use `root`, `id` (for its style element) and `styles(css)`.
    private nonisolated static func onChapterLoad(id: String, _ body: String) -> String {
        """
        (function(){function run(){try{var id='\(id)',root=document.documentElement;
        if(!document.body||document.getElementById(id)||!root.style.getPropertyValue('--USER__view'))return;
        function styles(css){var el=document.createElement('style');el.id=id;el.textContent=css;root.appendChild(el);}
        \(body)
        }catch(x){}}
        if(document.readyState==='complete')run();else window.addEventListener('load',run,{once:true});})();
        """
    }

    nonisolated static var chapterEndCSS: String {
        let root = ":root[style*=\"--USER__view\"] "
        return root + "[data-shpindle-end]{margin-block-end:0 !important;break-after:auto !important;}"
            + root + "[data-shpindle-end=\"last\"]:not(td,th){padding-block-end:0 !important;}"
            + root + "[data-shpindle-end=\"space\"]{break-before:auto !important;}"
            + root + "[data-shpindle-blank]{block-size:0 !important;min-block-size:0 !important;"
            + "margin-block:0 !important;padding-block:0 !important;border-block-width:0 !important;"
            + "overflow:hidden !important;break-before:auto !important;break-after:auto !important;}"
            + root + "br[data-shpindle-blank]{display:none !important;}"
    }

    /// Marks what ends the chapter and what follows it. All of it loses its bottom
    /// margin and forced break; beyond that:
    /// - `end="last"`: the last text or picture and its ancestors lose their bottom
    ///   padding, except (`"ratio"`) a box whose only height is that padding.
    /// - `blank`: what follows and draws nothing collapses.
    /// - `end="space"`: the same, but the book gave it a height, which stays.
    /// - `end="after"`: a note, a picture or an ornament drawn by CSS stays as it is.
    nonisolated static var chapterEndJS: String {
        onChapterLoad(id: "shpindle-chapter-end", """
        var b=document.body,skip='script,style,template,link,#readium-virtual-page',
          media='img,svg,picture,image,video,audio,object,embed,iframe,canvas,hr,math,input,button,select,textarea';
        function content(n){
          if(n.nodeType===3){if(!/\\S/.test(n.data))return false;}
          else if(n.nodeType!==1||!n.matches(media))return false;
          return !(n.nodeType===1?n:n.parentElement).closest('[hidden],'+skip);}
        function boxDraws(c){return c.backgroundImage!=='none'||c.boxShadow!=='none'
          ||!/^(transparent|rgba\\(.*, 0\\))$/.test(c.backgroundColor)
          ||['Top','Right','Bottom','Left'].some(function(k){return parseFloat(c['border'+k+'Width'])>0});}
        function draws(e){var c=getComputedStyle(e);
          if(c.display==='none')return false;
          return boxDraws(c)||(c.display==='list-item'&&(c.listStyleType!=='none'||c.listStyleImage!=='none'))
            ||['::before','::after'].some(function(k){var g=getComputedStyle(e,k);
              return g.content!=='none'&&g.content!=='normal'&&g.display!=='none'
                &&(!/^"\\s*"$/.test(g.content)||boxDraws(g));});}
        function sized(e){var m=e.computedStyleMap&&e.computedStyleMap(),h=m&&m.get('height');
          return !!h&&String(h)!=='auto'||parseFloat(getComputedStyle(e).minHeight)>0;}
        function kind(e){
          if(/\\S/.test(e.textContent)||e.matches('[hidden],'+media)||e.querySelector('[hidden],'+media))return 'after';
          var all=[e].concat(Array.from(e.querySelectorAll('*')));
          return all.some(draws)?'after':all.some(sized)?'space':'blank';}
        function ratio(e){var c=getComputedStyle(e),p=parseFloat(c.paddingBottom);
          return p>0&&c.display!=='inline'&&e.clientHeight-p-parseFloat(c.paddingTop)<1;}
        var n=b;while(n.lastChild)n=n.lastChild;
        var w=document.createTreeWalker(b,NodeFilter.SHOW_ELEMENT|NodeFilter.SHOW_TEXT);w.currentNode=n;
        while(n&&n!==b&&!content(n))n=w.previousNode();
        if(!n||n===b)return;
        for(;n&&n!==b;n=n.parentNode){
          if(n.nodeType===1)n.setAttribute('data-shpindle-end',ratio(n)?'ratio':'last');
          for(var s=n.nextElementSibling;s;s=s.nextElementSibling){
            if(/^(td|th|tr|tbody|tfoot)$/i.test(s.localName)||s.matches(skip))continue;
            var k=kind(s);
            if(k==='blank')s.setAttribute('data-shpindle-blank','');else s.setAttribute('data-shpindle-end',k);}}
        styles('\(chapterEndCSS)');
        """)
    }

    /// Install before `chapterEndJS`, which removes a margin this one reads.
    /// The space between two paragraphs is the bottom of the first and the top of
    /// the second. The first 60 pairs are measured and decide; past them, only the
    /// first pair with a given markup (classes, inline styles, ancestors) is.
    nonisolated static var paragraphGapJS: String {
        onChapterLoad(id: "shpindle-paragraph-gap", """
        var all=document.querySelectorAll('p + p'),pairs=0,plain=[],known=new Map(),chains=new Map(),last=null;
        function name(e){return e.localName+'|'+(e.getAttribute('class')||'')+'|'+(e.getAttribute('style')||'');}
        function chain(e){if(!e||e===root)return '';var k=chains.get(e);
          if(k===undefined){k=chain(e.parentElement)+'>'+name(e);chains.set(e,k);}return k;}
        function read(p){return {p:p,text:/\\S/.test(p.textContent),name:name(p),css:null};}
        function some(r,keys){r.css=r.css||getComputedStyle(r.p);
          return keys.some(function(k){return parseFloat(r.css[k])});}
        for(var i=0;i<all.length;i++){
          var p=all[i],before=p.previousElementSibling,own=read(p),prev=last&&last.p===before?last:read(before);last=own;
          if(!own.text||!prev.text)continue;
          var key=chain(p.parentElement)+'>'+prev.name+'+'+own.name,isPlain=known.get(key);pairs++;
          if(pairs<=60||isPlain===undefined){
            isPlain=!some(own,['textIndent','marginBlockStart','paddingBlockStart'])
              &&!some(prev,['marginBlockEnd','paddingBlockEnd']);
            known.set(key,isPlain);}
          if(isPlain)plain.push(p);
          if(pairs===60&&plain.length*2<=pairs)return;}
        if(pairs<60&&plain.length*2<=pairs)return;
        plain.forEach(function(p){p.setAttribute('data-shpindle-gap','')});
        styles('[data-shpindle-gap]{margin-block-start:\(paragraphFallbackGap)em !important;}');
        """)
    }
}
#endif
