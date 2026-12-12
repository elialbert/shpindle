// Task 0173 spike: an EPUB position as a place in the chapter's text (see
// content-anchor.js and docs/spikes/0173-content-anchor.md). Stored in the
// locator's `otherLocations`, so it rides along wherever a locator is saved or
// synced without a schema change.

import Foundation
import ReadiumShared

struct ContentAnchor: Equatable, Sendable {
    /// The key in `Locator.Locations.otherLocations`.
    static let key = "shpindleAnchor"
    static let version = 1
    /// Bounds for untrusted input (synced or imported locators).
    static let maxOffset = 50_000_000
    static let maxContext = 64

    let offset: Int
    let length: Int
    let prefix: String
    let suffix: String

    init?(offset: Int, length: Int, prefix: String, suffix: String) {
        guard (0...Self.maxOffset).contains(offset), (0...Self.maxOffset).contains(length),
              prefix.count <= Self.maxContext, suffix.count <= Self.maxContext else { return nil }
        self.offset = offset
        self.length = length
        self.prefix = prefix
        self.suffix = suffix
    }

    /// From the script's `capture()` / a stored locator's JSON object.
    init?(json: Any?) {
        guard let fields = json as? [String: Any],
              Self.int(fields["v"]) == Self.version,
              let offset = Self.int(fields["offset"]),
              let length = Self.int(fields["length"]),
              let prefix = fields["prefix"] as? String,
              let suffix = fields["suffix"] as? String else { return nil }
        self.init(offset: offset, length: length, prefix: prefix, suffix: suffix)
    }

    init?(locator: ReadiumShared.Locator) {
        self.init(json: locator.locations.otherLocations[Self.key]?.any)
    }

    var json: [String: Any] {
        ["v": Self.version, "offset": offset, "length": length, "prefix": prefix, "suffix": suffix]
    }

    /// `locator` carrying this anchor.
    func attached(to locator: ReadiumShared.Locator) -> ReadiumShared.Locator {
        var other = locator.locations.otherLocations
        other[Self.key] = JSONValue(json)
        return locator.copy(locations: { $0.otherLocations = other })
    }

    private static func int(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double == double.rounded(), abs(double) <= Double(Int32.max) else { return nil }
        return Int(double)
    }
}

/// The page script, shared with the patched Readium of the spike.
enum ContentAnchorScript {
    static let source: String = {
        guard let url = Bundle.main.url(forResource: "content-anchor", withExtension: "js"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text
    }()
}
