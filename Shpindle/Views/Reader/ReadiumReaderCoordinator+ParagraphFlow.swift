// Purpose: Task 0251 — two page scripts for reflowable chapters. The book's own
// CSS decides paragraph indents and gaps; these only step in where that fails.
//
// - Chapter end: WebKit gives a bottom margin (or padding, or forced break) that
//   does not fit below the last line a column of its own, a blank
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
            + root + ":is([data-shpindle-blank],[data-shpindle-blank] *){margin-block:0 !important;"
            + "padding-block:0 !important;break-before:auto !important;break-after:auto !important;}"
    }

    /// Finds the last thing the chapter shows (text, a picture, or an ornament
    /// drawn by CSS) and drops the space below it. Sizes are never set.
    /// - `end`: that thing and its ancestors lose their bottom margin and forced
    ///   break, and (`"last"`) their bottom padding. Padding stays (`"box"`) on a
    ///   picture or ornament itself and on a box whose only height is padding.
    /// - `blank`: an element after it, with no text or media, loses its margins,
    ///   padding and breaks. A line it holds (`&nbsp;`, `<br>`) stays.
    /// Vertical text is left alone.
    nonisolated static var chapterEndJS: String {
        onChapterLoad(id: "shpindle-chapter-end", """
        var b=document.body,skip='script,style,template,link,#readium-virtual-page',
          media='img,svg,picture,image,video,audio,object,embed,iframe,canvas,hr,math,input,button,select,textarea';
        if([root,b].some(function(e){return getComputedStyle(e).writingMode!=='horizontal-tb'}))return;
        function rendered(e){
          if(e.getClientRects().length)return true;
          for(;e;e=e.parentElement)if(getComputedStyle(e).display==='none')return false;
          return true;}
        // Readium's themes make every background color transparent, but not over a
        // photo background: ask the book's own rules.
        function colored(e){
          function set(v){return !!v&&!/^(transparent|initial|inherit|unset|none)$/.test(v)}
          return set(e.style&&e.style.backgroundColor)||Array.from(document.styleSheets).some(function(sheet){
            try{return Array.from(sheet.cssRules).some(function(r){
              return r.selectorText&&set(r.style.backgroundColor)&&e.matches(r.selectorText)})}catch(x){return false}});}
        function boxDraws(c){return c.backgroundImage!=='none'||c.boxShadow!=='none'
          ||!/^(transparent|rgba\\(.*, 0\\))$/.test(c.backgroundColor)
          ||['Top','Right','Bottom','Left'].some(function(k){return parseFloat(c['border'+k+'Width'])>0});}
        function draws(e){var c=getComputedStyle(e);
          return boxDraws(c)||(c.display==='list-item'&&(c.listStyleType!=='none'||c.listStyleImage!=='none'))
            ||['::before','::after'].some(function(k){var g=getComputedStyle(e,k);
              return g.content!=='none'&&g.content!=='normal'&&g.display!=='none'
                &&(!/^"\\s*"$/.test(g.content)||boxDraws(g));})||colored(e);}
        function content(n){
          var text=n.nodeType===3,e=text?n.parentElement:n;
          if(text?!/\\S/.test(n.data):n.nodeType!==1)return false;
          return !e.closest(skip)&&rendered(e)&&(text||e.matches(media)||draws(e));}
        function padded(e){var c=getComputedStyle(e),p=parseFloat(c.paddingBottom);
          return p>0&&c.display!=='inline'&&e.clientHeight-p-parseFloat(c.paddingTop)<1;}
        var n=b;while(n.lastChild)n=n.lastChild;
        var w=document.createTreeWalker(b,NodeFilter.SHOW_ELEMENT|NodeFilter.SHOW_TEXT);w.currentNode=n;
        while(n&&n!==b&&!content(n))n=w.previousNode();
        if(!n||n===b)return;
        for(var end=n;n&&n!==b;n=n.parentNode){
          if(n.nodeType===1)n.setAttribute('data-shpindle-end',n===end||padded(n)?'box':'last');
          for(var s=n.nextElementSibling;s;s=s.nextElementSibling){
            if(/^(td|th|tr|tbody|tfoot)$/i.test(s.localName)||s.matches(skip+','+media)
              ||s.querySelector(media)||/\\S/.test(s.textContent))continue;
            s.setAttribute('data-shpindle-blank','');}}
        styles('\(chapterEndCSS)');
        """)
    }

    /// Install before `chapterEndJS`, which removes a margin this one reads.
    /// The space between two paragraphs is the bottom of the first and the top of
    /// the second. A long chapter is judged by 60 pairs spread over it first, so
    /// only one that seems to have no cue has every paragraph measured.
    nonisolated static var paragraphGapJS: String {
        onChapterLoad(id: "shpindle-paragraph-gap", """
        var all=Array.from(document.querySelectorAll('p + p')),measured=new Map(),plain;
        function some(p,keys){var c=measured.get(p);if(!c){c=getComputedStyle(p);measured.set(p,c);}
          return keys.some(function(k){return parseFloat(c[k])});}
        function mostlyPlain(list){var pairs=0;plain=[];
          list.forEach(function(p){var before=p.previousElementSibling;
            if(!/\\S/.test(p.textContent)||!/\\S/.test(before.textContent))return;
            pairs++;
            if(!some(p,['textIndent','marginBlockStart','paddingBlockStart'])
              &&!some(before,['marginBlockEnd','paddingBlockEnd']))plain.push(p);});
          return plain.length*2>pairs;}
        if(all.length>60){var sample=[];
          for(var i=0;i<60;i++)sample.push(all[Math.floor(i*all.length/60)]);
          if(!mostlyPlain(sample))return;}
        if(!mostlyPlain(all))return;
        plain.forEach(function(p){p.setAttribute('data-shpindle-gap','')});
        styles('[data-shpindle-gap]{margin-block-start:\(paragraphFallbackGap)em !important;}');
        """)
    }
}
#endif
