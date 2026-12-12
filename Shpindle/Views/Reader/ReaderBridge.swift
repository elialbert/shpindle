import Foundation
import CoreFoundation

struct ReaderBridgeMessage: Sendable {
    enum Kind: String, Sendable { case load, reflow, scrollEnd = "scrollend" }

    let kind: Kind
    let href: String
    let instance: String
    let generation: Int
    let sequence: Int
    let mutationCount: Int
    let height: Double
    let lineHeight: Double?
    let fontSize: Double?
    let pagination: InkRenderedPageMetrics

    init?(body: Any) {
        guard let fields = body as? [String: Any], fields.count == 13,
              Self.number(fields["v"]) == 1,
              let name = fields["kind"] as? String, let kind = Kind(rawValue: name),
              let href = fields["href"] as? String, href.hasPrefix("/"), href.utf8.count <= 8192,
              let instance = fields["iid"] as? String, instance.utf8.count == 36, UUID(uuidString: instance) != nil,
              let rawGeneration = Self.number(fields["gen"]), let generation = Int(exactly: rawGeneration),
              generation >= 0,
              let rawSequence = Self.number(fields["seq"]), let sequence = Int(exactly: rawSequence),
              sequence > 0,
              let rawMutation = Self.number(fields["m"]), let mutationCount = Int(exactly: rawMutation),
              mutationCount >= 0,
              let width = Self.number(fields["vw"]), width >= 1, width <= 100_000,
              let height = Self.number(fields["vh"]), height >= 1, height <= 100_000,
              let scrollWidth = Self.number(fields["sw"]), scrollWidth >= 1, scrollWidth <= 100_000_000,
              let scrollX = Self.number(fields["scrollX"]), scrollX >= 0, scrollX <= scrollWidth + width,
              let lineHeight = Self.dimension(fields["lineHeight"]),
              let fontSize = Self.dimension(fields["fontSize"])
        else { return nil }
        self.kind = kind
        self.href = href
        self.instance = instance
        self.generation = generation
        self.sequence = sequence
        self.mutationCount = mutationCount
        self.height = height
        self.lineHeight = lineHeight
        self.fontSize = fontSize
        pagination = InkRenderedPageMetrics(
            pageCount: max(1, Int((scrollWidth / width).rounded())),
            scrollOffsetX: scrollX, viewportWidth: width, scrollWidth: scrollWidth)
    }

    /// A new document has its own counter. Its initial layout is observed at least once.
    func hasLayoutChange(since previous: ReaderBridgeMessage?) -> Bool {
        guard let previous else { return false }
        return mutationCount > (previous.instance == instance ? previous.mutationCount : 0)
    }

    private static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              n.doubleValue.isFinite else { return nil }
        return n.doubleValue
    }

    /// Outer nil means a malformed field. Inner nil represents CSS "normal".
    private static func dimension(_ value: Any?) -> Double?? {
        if value is NSNull { return .some(nil) }
        guard let n = number(value), n >= 0, n <= 100_000 else { return nil }
        return .some(n)
    }
}

struct ReaderBridgeState {
    enum Decision: Equatable { case accept, staleGeneration, duplicateSequence }

    private(set) var generation = 0
    private var lastSequence: [String: Int] = [:]
    private var recentInstances: [String] = []
    var instanceCount: Int { lastSequence.count }

    mutating func bump() -> Int {
        generation += 1
        return generation
    }

    mutating func decide(_ message: ReaderBridgeMessage) -> Decision {
        guard message.generation >= generation || message.kind == .load else { return .staleGeneration }
        guard message.sequence > (lastSequence[message.instance] ?? 0) else { return .duplicateSequence }
        if let index = recentInstances.firstIndex(of: message.instance) {
            recentInstances.remove(at: index)
        } else if recentInstances.count == 64 {
            lastSequence.removeValue(forKey: recentInstances.removeFirst())
        }
        recentInstances.append(message.instance)
        lastSequence[message.instance] = message.sequence
        return .accept
    }
}

enum ReaderBridge {
    static let enabled: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.environment["SHPINDLE_BRIDGE"] != "0"
        #else
        false
        #endif
    }()

    static let handlerName = "shpindleBridge"
    static let worldName = "shpindle-bridge"

    static func source(generation: Int) -> String {
        "window.__vrGenSeed = \(generation);\n" + script
    }

    private static let script = """
    (() => {
        if (window.__vrBridge) return;
        const bytes = crypto.getRandomValues(new Uint8Array(16));
        const hex = Array.from(bytes, n => n.toString(16).padStart(2, "0")).join("");
        const iid = [hex.slice(0,8), hex.slice(8,12), hex.slice(12,16),
                     hex.slice(16,20), hex.slice(20)].join("-");
        const priority = { reflow: 0, load: 1, scrollend: 2 };
        let gen = window.__vrGenSeed || 0, seq = 0, mutations = 0, pending = null;
        function post(kind) {
            if (pending !== null) {
                if (priority[kind] > priority[pending]) pending = kind;
                return;
            }
            pending = kind;
            requestAnimationFrame(() => requestAnimationFrame(() => {
                const event = pending;
                pending = null;
                const root = document.scrollingElement || document.documentElement;
                const paragraph = document.querySelector("p") || document.body;
                const style = paragraph && getComputedStyle(paragraph);
                const lh = style ? parseFloat(style.lineHeight) : NaN;
                const fs = style ? parseFloat(style.fontSize) : NaN;
                if (!(window.innerWidth > 0 && window.innerHeight > 0 && root.scrollWidth > 0)) return;
                window.webkit.messageHandlers.shpindleBridge.postMessage({
                    v: 1, kind: event, href: location.pathname, gen, seq: ++seq, iid, m: mutations,
                    vw: window.innerWidth, vh: window.innerHeight, sw: root.scrollWidth,
                    scrollX: Math.abs(window.scrollX || 0),
                    lineHeight: Number.isFinite(lh) ? lh : null,
                    fontSize: Number.isFinite(fs) ? fs : null
                });
            }));
        }
        window.__vrBridge = { setGen(next) {
            if (next < gen) return;
            gen = next;
            post("reflow");
        } };
        function layoutChanged() {
            mutations++;
            post("reflow");
        }
        new ResizeObserver(layoutChanged).observe(document.documentElement);
        new MutationObserver(layoutChanged).observe(document.documentElement, { attributes: true });
        window.addEventListener("resize", () => post("reflow"));
        window.addEventListener("scrollend", () => post("scrollend"), { passive: true });
        (document.fonts?.ready || Promise.resolve()).then(() => post("load"));
    })();
    """
}
