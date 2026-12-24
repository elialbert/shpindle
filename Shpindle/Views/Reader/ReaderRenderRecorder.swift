// Purpose: DEBUG-only recorder of what the Readium reader actually puts on
// screen, for the render regression harness (task 0051). XCUITest sets
// `SHPINDLE_RENDER_LOG` to a file path and reads the JSON lines back.
//
// Key decisions:
// - Samples the view hierarchy once per screen frame (CADisplayLink) instead of
//   trusting Readium callbacks: the page is read from the on-screen web view's
//   scroll offset, and "covered" from the restore mask (task 0050).
// - Writes a line only when something changed, so order is the frame order.
// - `settled` means: nothing pending, and the same picture for 1.5 s and 30
//   frames. A loaded machine drops frames, hence both conditions.
// - Highlight state is only visible to JavaScript, so it is polled and trails
//   the page lines by a frame or more.
// - Observes only. Never moves the page, the ink or the decorations.
//
// @coordinates-with: ReadiumReaderCoordinator.swift (start/stop),
//   ShpindleUITests/Reader/ReaderRenderTestCase.swift

#if DEBUG

import ReadiumNavigator
import UIKit
import WebKit

@MainActor
final class ReaderRenderRecorder: NSObject {

    private static var current: ReaderRenderRecorder?

    private weak var coordinator: ReadiumReaderCoordinator?
    private let output: FileHandle
    private let openedAt = CACurrentMediaTime()
    private var link: CADisplayLink?
    private var lastPage = ""
    private var lastDecorations = ""
    private var changedAt = CACurrentMediaTime()
    private var stableFrames = 0
    private var reportedSettled = false
    private var probing = false
    /// Task 0127: the top-of-page text probe runs only for tests that read it,
    /// so it never adds script traffic under the others.
    private let probesText =
        ProcessInfo.processInfo.environment["SHPINDLE_RENDER_TEXT"] != nil
    private var probingText = false
    /// Task 0135: the teammate-highlight text probe, only for tests that read it.
    private let probesTeammates =
        ProcessInfo.processInfo.environment["SHPINDLE_RENDER_TEAMMATES"] != nil
    private var probingTeammates = false
    private var lastTeammates = ""
    /// Task 0166: words a test wants to tap (`|`-separated), found on the page.
    private let aimWords = ProcessInfo.processInfo.environment["SHPINDLE_RENDER_AIMS"]?
        .split(separator: "|").map(String.init).filter { !$0.isEmpty } ?? []
    private var probingAims = false
    private var lastAims = ""
    /// Bumped whenever the page line changes. A text sample belongs to the
    /// generation it was asked for; a reply that comes back under another one
    /// may describe the page before a turn and is dropped (review round 2).
    private var pageGeneration = 0
    /// The generation of the newest completed text sample.
    private var textGeneration = -1
    private var lastText = ""
    private var frames = 0
    /// Off for timing runs: a script per frame slows the open being timed.
    private let probesDecorations =
        ProcessInfo.processInfo.environment["SHPINDLE_RENDER_TIMING"] == nil

    static func start(_ coordinator: ReadiumReaderCoordinator) {
        guard let path = ProcessInfo.processInfo.environment["SHPINDLE_RENDER_LOG"] else { return }
        current?.finish()
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil)
        }
        guard let output = FileHandle(forWritingAtPath: path) else { return }
        current = ReaderRenderRecorder(coordinator: coordinator, output: output)
    }

    static func stop(_ coordinator: ReadiumReaderCoordinator) {
        guard current?.coordinator === coordinator else { return }
        current?.finish()
        current = nil
    }

    static var isRecording: Bool { current != nil }

    /// Task 0205: a memory mark (`ReaderMemoryMarks`) with the live reader
    /// objects. Goes to the open reader's log, or straight to the file when none.
    static func memory(point: String, megabytes: Double, live: [String: Int]) {
        let line: [String: Any] = ["event": "memory", "name": point, "megabytes": megabytes, "live": live]
        if let current { current.write(line); return }
        appendWithoutReader(line)
    }

    /// Task 0205: the library list is on screen with no reader over it. Written
    /// while no reader records (the library shows only then), so a relaunch test
    /// can tell whether the library flashed before the restored book.
    static func libraryShown() {
        guard current == nil else { return }
        appendWithoutReader(["event": "library"])
    }

    /// Tasks 0244, 0250: a tap was swallowed (`name` = `edge=<side>` or `reason=inactive`).
    static func tapIgnored(_ name: String) {
        appendLine(["event": "tapIgnored", "name": name])
    }

    /// Task 0214: what a cold restore's first frame showed: the picture of the
    /// page that was left, or the plain theme colour.
    static func restoreCover(picture: Bool) {
        appendLine(["event": "restoreCover", "name": picture ? "picture" : "plain"])
    }

    /// Task 0225: the PDF reader's chrome (HUD) was shown or hidden. A test waits on
    /// this line instead of asking XCUITest, whose snapshots of a busy reader can
    /// take seconds (a slow "is it up yet?" led a test to tap the HUD off again).
    static func chrome(visible: Bool) {
        appendLine(["event": "chrome", "name": visible ? "shown" : "hidden"])
    }

    /// Task 0245: a step of the teammate-note deep link (posted, position seen, landed).
    static func deepLink(_ step: String, _ detail: String) {
        appendLine(["event": "deepLink", "name": step, "detail": detail])
    }

    /// Task 0214: a picture of the page is on disk (written with or without a reader).
    static func snapshotSaved() {
        appendLine(["event": "snapshotSaved"])
    }

    /// Through the recording reader's own handle when there is one: a second
    /// handle's write can land on the same offset and one line is lost.
    private static func appendLine(_ line: [String: Any]) {
        if let current { current.write(line); return }
        appendWithoutReader(line)
    }

    private static func appendWithoutReader(_ line: [String: Any]) {
        guard let path = ProcessInfo.processInfo.environment["SHPINDLE_RENDER_LOG"] else { return }
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil)
        }
        guard let output = FileHandle(forWritingAtPath: path) else { return }
        defer { try? output.close() }
        _ = try? output.seekToEnd()
        var line = line
        line["t"] = 0
        try? output.write(contentsOf: Data((encode(line) + "\n").utf8))
    }

    /// Task 0152: the low-light values the visible page computes (first link's
    /// colour, first image's filter brightness) and its document id (changes on reload).
    /// Task 0224: `filters`, the computed filter of each `rr-` fixture element by id.
    static func lowLight(link: String, image: Double, highlight: Double, doc: String, filters: [String: String] = [:]) {
        current?.write(["event": "lowLight", "linkColor": link, "imageBrightness": image,
                        "highlightBrightness": highlight, "doc": doc, "filters": filters])
    }

    /// Task 0126: a read-aloud line (`start` with the start offset and text
    /// length, `spoken` with each spoken offset). No-op when not recording.
    static func readAloud(_ name: String, offset: Int, length: Int? = nil) {
        var line: [String: Any] = ["event": "tts", "name": name, "offset": offset]
        if let length { line["length"] = length }
        current?.write(line)
    }

    /// Task 0158: a read-aloud engine line. `utterance`: the chunk handed to the
    /// speech engine (`length` UTF-16 units, `rate` = AVSpeechUtterance.rate,
    /// `speed` = the saved speed setting). `state`: the service state in `source`.
    /// `nowPlaying`: the lock-screen info was published (`check` = it carries
    /// cover art). `artwork`: the art closure was called off the main thread
    /// (`check` = it returned an image). `remote`: a remote command ran, its
    /// name in `source` and the resulting state in `detail`.
    static func readAloudEngine(
        _ name: String, source: String? = nil, check: Bool? = nil, detail: String? = nil,
        length: Int? = nil, rate: Double? = nil, speed: Double? = nil
    ) {
        var line: [String: Any] = ["event": "tts", "name": name]
        if let source { line["source"] = source }
        if let check { line["check"] = check }
        if let detail { line["detail"] = detail }
        if let length { line["length"] = length }
        if let rate { line["rate"] = rate }
        if let speed { line["speed"] = speed }
        current?.write(line)
    }

    /// Task 0126: a read-aloud check against the words on the page: `anchor`
    /// (source of the start text; `check` = it is the page's first words) and
    /// `followed` (`text` or `progression` navigation; `check` = the spoken words
    /// are on the page).
    static func readAloudCheck(_ name: String, source: String, passed: Bool, detail: String = "") {
        current?.write(["event": "tts", "name": name, "source": source, "check": passed, "detail": detail])
    }

    /// Task 0133: a follow-along move (`follow`, its step in `source`, `check` =
    /// the page moved), then `followed` (`check` = the spoken words are on the
    /// page once it has finished drawing).
    static func readAloudFollow(_ step: String, moved: Bool, quote: String?) {
        guard let current else { return }
        current.write(["event": "tts", "name": "follow", "source": step, "check": moved])
        guard let quote, let coordinator = current.coordinator else { return }
        Task { @MainActor in
            let shown = await coordinator.waitUntilVisibleForTests(quote)
            readAloudCheck("followed", source: step, passed: shown)
        }
    }

    private init(coordinator: ReadiumReaderCoordinator, output: FileHandle) {
        self.coordinator = coordinator
        self.output = output
        super.init()
        _ = try? output.seekToEnd()
        write(["event": "open"])
        for mark in ReaderOpenTrace.marks { write(mark: mark.name, at: mark.at) }
        ReaderOpenTrace.onMark = { [weak self] name, at in self?.write(mark: name, at: at) }
        let link = CADisplayLink(target: self, selector: #selector(sample))
        link.add(to: .main, forMode: .common)
        self.link = link
        NotificationCenter.default.addObserver(
            self, selector: #selector(becameActive),
            name: UIApplication.didBecomeActiveNotification, object: nil
        )
    }

    @objc private func becameActive() {
        write(["event": "active"])
        noteChange()
    }

    private func finish() {
        NotificationCenter.default.removeObserver(self)
        link?.invalidate()
        link = nil
        ReaderOpenTrace.onMark = nil
        write(["event": "close"])
        try? output.close()
    }

    @objc private func sample() {
        guard let coordinator, let navigator = coordinator.boundNavigator,
              navigator.view.window != nil else { return }

        let covered = navigator.view.layer.mask != nil
        let webView = onScreenWebView(in: navigator.view)
        var line: [String: Any] = [
            "event": "page", "covered": covered, "restoring": coordinator.restoreTarget != nil,
        ]
        if let webView, webView.bounds.width > 0 {
            let scroll = webView.scrollView
            let width = webView.bounds.width
            line["href"] = webView.url?.lastPathComponent ?? ""
            line["page"] = Int((abs(scroll.contentOffset.x) / width).rounded())
            line["pages"] = max(1, Int((scroll.contentSize.width / width).rounded()))
            // Task 0239: points off the page boundary (0 on a page; a slide shows here).
            let offPage = abs(scroll.contentOffset.x) - CGFloat(line["page"] as? Int ?? 0) * width
            line["slide"] = (offPage * 10).rounded() / 10
            // Paged layout must not scroll vertically at all: even 1/3 pt makes
            // the scroll view claim vertical drags (task 0060).
            let overflow = scroll.contentSize.height - webView.bounds.height
            line["overflow"] = (overflow * 100).rounded() / 100
        }
        line["ink"] = drawnInk(coordinator)

        let signature = Self.encode(line)
        if signature != lastPage {
            lastPage = signature
            pageGeneration += 1
            write(line)
            noteChange()
        }
        if let webView, probesDecorations { probeDecorations(webView, covered: covered) }
        if let webView, probesTeammates, frames % 6 == 0 { probeTeammates(webView) }
        if let webView, !aimWords.isEmpty, frames % 6 == 3 { probeAims(webView) }
        // Task 0127: re-read every few frames, so a reflow that keeps the page
        // index (fonts arriving, a late inset) still shows as a change.
        frames += 1
        if let webView, probesText, frames % 6 == 0,
           let href = line["href"] as? String, let page = line["page"] as? Int {
            probeText(webView, covered: covered, href: href, page: page)
        }

        stableFrames += 1
        // With text probing on, settled also means the page's text was read.
        let textIsCurrent = !probesText || textGeneration == pageGeneration
        if !reportedSettled, !covered, webView != nil, coordinator.restoreTarget == nil, textIsCurrent,
           stableFrames >= 30, CACurrentMediaTime() - changedAt >= 1.5 {
            reportedSettled = true
            write(["event": "settled"])
        }
    }

    private func noteChange() {
        changedAt = CACurrentMediaTime()
        stableFrames = 0
        reportedSettled = false
    }

    /// The ink strokes the page layer is drawing right now.
    private func drawnInk(_ coordinator: ReadiumReaderCoordinator) -> [[String: Any]] {
        guard let mount = coordinator.inkLayerMount, let view = mount.host.view,
              view.window != nil, Self.isShown(view) else { return [] }
        return mount.model.visibleInk().own.map { record in
            [
                "id": record.id.uuidString,
                "href": (record.locator.href as NSString).lastPathComponent,
                "progression": record.locator.locations.progression,
            ]
        }
    }

    /// The web view under the middle of the reader. Readium keeps neighbouring
    /// chapters loaded off screen, and hides a chapter until it has loaded.
    private func onScreenWebView(in root: UIView) -> WKWebView? {
        let centre = CGPoint(x: root.bounds.midX, y: root.bounds.midY)
        var pending = [root]
        while let view = pending.popLast() {
            if let webView = view as? WKWebView,
               Self.isShown(webView), webView.scrollView.alpha > 0.01,
               webView.convert(webView.bounds, to: root).contains(centre) {
                return webView
            }
            pending.append(contentsOf: view.subviews)
        }
        return nil
    }

    private static func isShown(_ view: UIView) -> Bool {
        var next: UIView? = view
        while let current = next {
            if current.isHidden || current.alpha < 0.01 { return false }
            next = current.superview
        }
        return true
    }

    private func probeDecorations(_ webView: WKWebView, covered: Bool) {
        guard !probing else { return }
        probing = true
        webView.evaluateJavaScript(Self.decorationScript) { [weak self] value, _ in
            guard let self, self.link != nil else { return }
            self.probing = false
            guard let numbers = value as? [Double], numbers.count == 13 else { return }
            var line: [String: Any] = [
                "event": "decorations",
                "covered": covered,
                "href": webView.url?.lastPathComponent ?? "",
                "drawn": Int(numbers[0]), "visible": Int(numbers[1]), "removed": Int(numbers[2]),
            ]
            let origin = webView.convert(CGPoint.zero, to: nil)
            for (index, name) in ["highlight", "link", "blank", "drag"].enumerated() {
                let x = numbers[3 + index * 2]
                let y = numbers[4 + index * 2]
                guard x >= 0 else { continue }
                line[name] = [(origin.x + x).rounded(), (origin.y + y).rounded()]
            }
            if numbers[11] >= 0 {
                line["linkEdges"] = [origin.x + numbers[11], origin.x + numbers[12]]
            }
            let signature = Self.encode(line)
            guard signature != self.lastDecorations else { return }
            self.lastDecorations = signature
            self.write(line)
            self.noteChange()
        }
    }

    /// Task 0135: for each drawn teammate highlight, the page text its boxes
    /// cover (soft hyphens dropped), written when it changes.
    private func probeTeammates(_ webView: WKWebView) {
        guard !probingTeammates else { return }
        probingTeammates = true
        webView.evaluateJavaScript(Self.teammateScript) { [weak self] value, _ in
            guard let self, self.link != nil else { return }
            self.probingTeammates = false
            guard let reply = value as? [String: Any], let covered = reply["texts"] as? [String] else { return }
            let line: [String: Any] = [
                "event": "teammates", "texts": covered, "badges": reply["badges"] as? [Bool] ?? [],
                "badgesClear": reply["badgesClear"] as? [Bool] ?? [],
                "badgesApart": reply["badgesApart"] as? Bool ?? true,
            ]
            let signature = Self.encode(line)
            guard signature != self.lastTeammates else { return }
            self.lastTeammates = signature
            self.write(line)
            self.noteChange()
        }
    }

    /// Task 0166: the screen centre of every on-page occurrence of each aim word
    /// (in document order), written when it changes.
    private func probeAims(_ webView: WKWebView) {
        guard !probingAims else { return }
        probingAims = true
        webView.callAsyncJavaScript(Self.aimScript, arguments: ["words": aimWords], in: nil, in: .page) { [weak self] result in
            guard let self, self.link != nil else { return }
            self.probingAims = false
            guard case .success(let value) = result, let found = value as? [String: [[Double]]] else { return }
            let origin = webView.convert(CGPoint.zero, to: nil)
            let aims = found.mapValues { points in
                points.compactMap { point in
                    point.count == 2 ? [(origin.x + point[0]).rounded(), (origin.y + point[1]).rounded()] : nil
                }
            }
            let line: [String: Any] = ["event": "aims", "aims": aims]
            let signature = Self.encode(line)
            guard signature != self.lastAims else { return }
            self.lastAims = signature
            self.write(line)
            self.noteChange()
        }
    }

    /// Body for `callAsyncJavaScript` (argument `words`): for each word, the
    /// viewport centre of each occurrence inside one text node that is on screen.
    private static let aimScript = """
    var out = {};
    var width = window.innerWidth, height = window.innerHeight;
    words.forEach(function(word) { out[word] = []; });
    var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    var range = document.createRange();
    var node;
    while ((node = walker.nextNode())) {
        if (node.parentElement && node.parentElement.closest('[data-group]')) { continue; }
        words.forEach(function(word) {
            var from = 0, at;
            while ((at = node.data.indexOf(word, from)) >= 0) {
                from = at + word.length;
                range.setStart(node, at);
                range.setEnd(node, at + word.length);
                var r = range.getClientRects()[0];
                if (!r || r.right < 0 || r.left > width || r.bottom < 0 || r.top > height) { continue; }
                out[word].push([r.left + r.width / 2, r.top + r.height / 2]);
            }
        });
    }
    return out;
    """

    /// One string per teammate highlight container: the characters of the page
    /// whose centre lies inside one of its boxes. Whitespace is collapsed.
    private static let teammateScript = """
    (function() {
        var containers = Array.prototype.slice.call(
            document.querySelectorAll('[data-style="teammate-highlight"]'));
        if (containers.length === 0) { return {texts: [], badges: []}; }
        // Task 0164: is each badge the top-most thing at its own centre (not hidden under a highlight)?
        var badges = Array.prototype.map.call(document.querySelectorAll('.vr-tm-badge'), function(b) {
            var r = b.getBoundingClientRect();
            if (r.width === 0) { return false; }
            // The badge is pointer-events:none (Readium finds taps by geometry), so
            // allow hits for the moment this single synchronous lookup takes.
            var saved = b.style.pointerEvents;
            b.style.pointerEvents = 'auto';
            var hit = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
            b.style.pointerEvents = saved;
            return hit === b;
        });
        // Task 0229: is each badge inside the viewport and clear of every character of the page?
        var badgeRects = Array.prototype.map.call(document.querySelectorAll('.vr-tm-badge'), function(b) {
            return b.getBoundingClientRect();
        });
        var clear = badgeRects.map(function(r) {
            return r.width > 0 && r.left >= 0 && r.top >= 0
                && r.right <= window.innerWidth && r.bottom <= window.innerHeight;
        });
        // Task 0229: no two badges overlap each other.
        var apart = badgeRects.every(function(a, i) {
            return badgeRects.every(function(b, j) {
                return i >= j || a.right <= b.left + 0.5 || a.left >= b.right - 0.5
                    || a.bottom <= b.top + 0.5 || a.top >= b.bottom - 0.5;
            });
        });
        var boxes = containers.map(function(c) {
            return Array.prototype.map.call(c.querySelectorAll('*'), function(b) {
                return b.getBoundingClientRect();
            }).filter(function(r) { return r.width > 0 && r.height > 0; });
        });
        var out = boxes.map(function() { return ''; });
        var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
            acceptNode: function(n) {
                // The badges' own initials are not book text (task 0229).
                if (n.parentElement && n.parentElement.closest('.vr-tm-badge')) { return NodeFilter.FILTER_REJECT; }
                return containers.some(function(c) { return c.contains(n); })
                    ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT;
            }
        });
        var range = document.createRange();
        var node;
        while ((node = walker.nextNode())) {
            var text = node.data;
            for (var i = 0; i < text.length; i++) {
                var code = text.charCodeAt(i);
                if (code === 173 || code === 160 || code <= 32) { continue; }
                range.setStart(node, i);
                range.setEnd(node, i + 1);
                var r = range.getClientRects()[0];
                if (!r) { continue; }
                badgeRects.forEach(function(b, k) {
                    if (r.width > 0 && r.left < b.right - 0.5 && r.right > b.left + 0.5
                        && r.top < b.bottom - 0.5 && r.bottom > b.top + 0.5) { clear[k] = false; }
                });
                var x = r.left + r.width / 2, y = r.top + r.height / 2;
                boxes.forEach(function(list, k) {
                    if (list.some(function(b) {
                        return x >= b.left && x <= b.right && y >= b.top && y <= b.bottom;
                    })) { out[k] += text[i]; }
                });
            }
        }
        return {texts: out, badges: badges, badgesClear: clear, badgesApart: apart};
    })();
    """

    /// Task 0127: the text at the top of the page, written when it changes.
    /// Labelled with the page it was asked for, and kept only if that page is
    /// still the one on screen when the reply comes back.
    private func probeText(_ webView: WKWebView, covered: Bool, href: String, page: Int) {
        guard !probingText else { return }
        probingText = true
        let generation = pageGeneration
        webView.evaluateJavaScript(ReaderFirstVisibleText.script) { [weak self] value, _ in
            guard let self, self.link != nil else { return }
            self.probingText = false
            guard generation == self.pageGeneration, let text = value as? String else { return }
            self.textGeneration = generation
            let line: [String: Any] = [
                "event": "text", "covered": covered, "href": href, "page": page, "text": text,
            ]
            let signature = Self.encode(line)
            guard signature != self.lastText else { return }
            self.lastText = signature
            self.write(line)
            self.noteChange()
        }
    }

    /// `[highlights in the chapter, highlights on screen, highlights removed so
    /// far, highlight x, y, link x, y, blank x, y, drag x, y, link left, right]`. The points are where a test
    /// can touch each thing, in viewport coordinates, or -1. "Blank" is in the
    /// middle of the page, clear of highlights and links. "Drag" is clear text
    /// straight above or below the highlight point: a test drags from there.
    private static let decorationScript = """
    (function() {
        var selector = '[data-style="highlight"]';
        if (window.__shpindleRemoved === undefined) {
            window.__shpindleRemoved = 0;
            new MutationObserver(function(changes) {
                changes.forEach(function(change) {
                    change.removedNodes.forEach(function(node) {
                        if (node.nodeType !== 1) { return; }
                        window.__shpindleRemoved += (node.matches(selector) ? 1 : 0)
                            + node.querySelectorAll(selector).length;
                    });
                });
            }).observe(document.documentElement, { childList: true, subtree: true });
        }
        var width = window.innerWidth, height = window.innerHeight;
        function onScreen(r) {
            return r.width > 0 && r.left >= -1 && r.right <= width + 1
                && r.top >= 0 && r.bottom <= height;
        }
        function centre(rects) {
            var best = [-1, -1], distance = Infinity;
            rects.filter(onScreen).forEach(function(r) {
                var y = r.top + r.height / 2;
                if (Math.abs(y - height / 2) < distance) {
                    distance = Math.abs(y - height / 2);
                    best = [r.left + r.width / 2, y];
                }
            });
            return best;
        }
        var drawn = document.querySelectorAll(selector);
        var boxes = [], visible = 0;
        drawn.forEach(function(item) {
            var own = Array.prototype.map.call(item.querySelectorAll('*'), function(box) {
                return box.getBoundingClientRect();
            });
            if (own.some(onScreen)) { visible += 1; }
            boxes = boxes.concat(own);
        });
        var links = [];
        document.querySelectorAll('a[href]').forEach(function(a) {
            links = links.concat(Array.prototype.slice.call(a.getClientRects()));
        });
        var taken = boxes.concat(links).filter(onScreen);
        function clear(x, y) {
            return taken.every(function(r) {
                return x < r.left - 12 || x > r.right + 12 || y < r.top - 10 || y > r.bottom + 10;
            });
        }
        var blank = [-1, -1];
        for (var step = 0; step < height / 3 && blank[0] < 0; step += 6) {
            [height / 2 - step, height / 2 + step].forEach(function(y) {
                if (blank[0] < 0 && clear(width / 2, y)) { blank = [width / 2, y]; }
            });
        }
        var highlight = [-1, -1], drag = [-1, -1];
        boxes.filter(onScreen).sort(function(a, b) {
            return Math.abs(a.top - height / 2) - Math.abs(b.top - height / 2);
        }).forEach(function(r) {
            var x = r.left + r.width / 2, y = r.top + r.height / 2;
            [60, -60, 48, -48, 72, -72, 36, -36].forEach(function(offset) {
                var start = y + offset;
                if (drag[0] < 0 && start > 0 && start < height && clear(x, start)) {
                    highlight = [x, y];
                    drag = [x, start];
                }
            });
        });
        var link = links.filter(onScreen)[0];
        return [drawn.length, visible, window.__shpindleRemoved]
            .concat(highlight, centre(links), blank, drag, link ? [link.left, link.right] : [-1, -1]);
    })();
    """

    private static func encode(_ line: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys])
        else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private func write(mark name: String, at: CFTimeInterval) {
        guard let tappedAt = ReaderOpenTrace.tappedAt else { return }
        write(["event": "mark", "name": name, "sinceTap": Self.milliseconds(at - tappedAt)])
    }

    private static func milliseconds(_ seconds: CFTimeInterval) -> Double {
        (seconds * 1_000_000).rounded() / 1000
    }

    private func write(_ line: [String: Any]) {
        // Seconds since the reader opened. Not part of the change signature.
        var line = line
        line["t"] = ((CACurrentMediaTime() - openedAt) * 1000).rounded() / 1000
        if line["sinceTap"] == nil, let tappedAt = ReaderOpenTrace.tappedAt {
            line["sinceTap"] = Self.milliseconds(CACurrentMediaTime() - tappedAt)
        }
        try? output.write(contentsOf: Data((Self.encode(line) + "\n").utf8))
    }
}


/// Task 0228: `SHPINDLE_RENDER_SLOW_SHEETS=<factor>` slows every animation in the
/// app's windows while a sheet that asks for it is on screen, so a UI test can
/// touch the page while that sheet is still sliding away.
enum ReaderRenderSlowSheets {
    @MainActor static func set(slow: Bool) {
        guard let factor = ProcessInfo.processInfo.environment["SHPINDLE_RENDER_SLOW_SHEETS"]
            .flatMap(Float.init), factor > 0 else { return }
        for scene in UIApplication.shared.connectedScenes {
            for window in (scene as? UIWindowScene)?.windows ?? [] {
                window.layer.speed = slow ? 1 / factor : 1
            }
        }
    }
}
#endif
