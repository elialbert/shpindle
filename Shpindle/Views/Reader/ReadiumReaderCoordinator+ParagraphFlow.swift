// Purpose: Task 0251 — two page scripts for reflowable chapters. The book's own
// CSS decides paragraph indents and gaps; these only step in where that fails.
//
// - Chapter end: WebKit gives a bottom margin (or padding, forced break, blank
//   spacer) that does not fit below the last line a column of its own, a blank
//   page. The space after the last content is dropped. The elements are marked
//   once, at document end: later additions to `body` (highlight containers)
//   would defeat a `:last-child` rule.
// - Paragraph gap: a chapter whose paragraphs mostly have neither an indent nor
//   any vertical space gets a small gap, or they would run together.
//
// Fixed layouts have no `--USER__view` property on the root and are left alone.
//
// @coordinates-with: ReadiumReaderCoordinator+Transparency.swift

#if canImport(UIKit)
import Foundation

extension ReadiumReaderCoordinator {

    /// The gap between paragraphs the book gives no cue for, in em (owner may flip).
    nonisolated static var paragraphFallbackGap: Double { 0.5 }

    nonisolated static var chapterEndCSS: String {
        let root = ":root[style*=\"--USER__view\"] "
        return root + "[data-shpindle-end]{margin-block-end:0 !important;break-after:auto !important;}"
            + root + "[data-shpindle-end=\"last\"]:not(td,th){padding-block-end:0 !important;}"
            + root + "[data-shpindle-blank]{block-size:0 !important;min-block-size:0 !important;"
            + "margin-block:0 !important;padding-block:0 !important;border-block-width:0 !important;"
            + "overflow:hidden !important;break-before:auto !important;break-after:auto !important;}"
            + root + "br[data-shpindle-blank]{display:none !important;}"
    }

    /// Marks what ends the chapter: the last text or picture and its ancestors
    /// (`end="last"`), and what follows: blank lines (`blank`) collapse; anything
    /// else (`end="after"`: hidden notes, an ornament drawn by CSS) keeps its
    /// size and only loses its bottom margin. Never throws.
    nonisolated static var chapterEndJS: String {
        """
        (function(){try{var id='shpindle-chapter-end',b=document.body;if(!b||document.getElementById(id))return;
        var media=/^(img|svg|image|video|audio|object|embed|iframe|canvas|hr|math|input)$/i;
        function content(n){
          if(n.nodeType===3){if(!/\\S/.test(n.data))return false;}
          else if(n.nodeType!==1||!media.test(n.localName))return false;
          var e=n.nodeType===1?n:n.parentElement;
          return !e.closest('[hidden],script,style,template');}
        var n=b;while(n.lastChild)n=n.lastChild;
        var w=document.createTreeWalker(b,NodeFilter.SHOW_ELEMENT|NodeFilter.SHOW_TEXT);w.currentNode=n;
        while(n&&n!==b&&!content(n))n=w.previousNode();
        if(!n||n===b)return;
        for(;n&&n!==b;n=n.parentNode){
          if(n.nodeType===1)n.setAttribute('data-shpindle-end','last');
          for(var s=n.nextElementSibling;s;s=s.nextElementSibling){
            if(/^(td|th|tr|tbody|tfoot)$/i.test(s.localName))continue;
            var blank=!/\\S/.test(s.textContent)&&(s.localName==='br'||s.querySelector('br')||/\\u00a0/.test(s.textContent));
            if(blank)s.setAttribute('data-shpindle-blank','');else s.setAttribute('data-shpindle-end','after');}}
        var el=document.createElement('style');el.id=id;el.textContent='\(chapterEndCSS)';
        document.documentElement.appendChild(el);}catch(x){}})();
        """
    }

    /// Runs on `load`, when the book's style sheets are in, and before Readium
    /// places and shows the chapter (its own `load` handler waits a frame).
    nonisolated static var paragraphGapJS: String {
        """
        (function(){function run(){try{var id='shpindle-paragraph-gap',root=document.documentElement;
        if(document.getElementById(id)||!root.style.getPropertyValue('--USER__view'))return;
        var all=document.querySelectorAll('p + p'),pairs=0,plain=[];
        for(var i=0;i<all.length;i++){var p=all[i];
          if(!/\\S/.test(p.textContent)||!/\\S/.test(p.previousElementSibling.textContent))continue;
          var c=getComputedStyle(p);pairs++;
          if(!['textIndent','marginBlockStart','marginBlockEnd','paddingBlockStart','paddingBlockEnd']
            .some(function(k){return parseFloat(c[k])}))plain.push(p);
          if(pairs===60&&plain.length*2<=pairs)return;}
        if(plain.length*2<=pairs)return;
        plain.forEach(function(p){p.setAttribute('data-shpindle-gap','')});
        var el=document.createElement('style');el.id=id;
        el.textContent='[data-shpindle-gap]{margin-block-start:\(paragraphFallbackGap)em !important;}';
        root.appendChild(el);}catch(x){}}
        if(document.readyState==='complete')run();else window.addEventListener('load',run,{once:true});})();
        """
    }
}
#endif
