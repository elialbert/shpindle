//
//  Shpindle (task 0173): not part of upstream Readium.
//

import Foundation
import ReadiumShared

/// A reflowable EPUB position as a place in the chapter's text: the offset of
/// the first visible character in the chapter's normalized text (text nodes in
/// document order, whitespace runs collapsed, one U+FFFC per replaced element),
/// with a little text either side to verify and repair it.
///
/// It is stored in the locator (`locations.otherLocations["shpindleAnchor"]`),
/// so it is saved and synced wherever a locator is. The navigator attaches one
/// to every location it reports for a paginated reflowable resource, and a
/// locator carrying one is placed from the live layout (see `readium-anchor.js`).
/// Its progression stays in the locator as the fallback, for readers and
/// positions without an anchor.
public struct ContentAnchor: Equatable, Sendable {
    /// The key in `Locator.Locations.otherLocations`.
    public static let key = "shpindleAnchor"
    public static let version = 1
    /// Bounds for untrusted input (synced or imported locators).
    public static let maxOffset = 50_000_000
    /// Context bound in UTF-16 code units, the units the page script counts
    /// and searches in (a grapheme count would let one base character carry
    /// thousands of combining marks).
    public static let maxContext = 64

    public let offset: Int
    /// The chapter's normalized text length when it was saved.
    public let length: Int
    public let prefix: String
    public let suffix: String

    public init?(offset: Int, length: Int, prefix: String, suffix: String) {
        guard (0 ... Self.maxOffset).contains(offset), (0 ... Self.maxOffset).contains(length),
              prefix.utf16.count <= Self.maxContext, suffix.utf16.count <= Self.maxContext
        else { return nil }
        self.offset = offset
        self.length = length
        self.prefix = prefix
        self.suffix = suffix
    }

    /// From the page script or a stored locator's JSON object.
    public init?(json: Any?) {
        guard let fields = json as? [String: Any],
              Self.int(fields["v"]) == Self.version,
              let offset = Self.int(fields["offset"]),
              let length = Self.int(fields["length"]),
              let prefix = fields["prefix"] as? String,
              let suffix = fields["suffix"] as? String
        else { return nil }
        self.init(offset: offset, length: length, prefix: prefix, suffix: suffix)
    }

    /// The anchor `locator` carries, if any and valid.
    public init?(locator: Locator) {
        self.init(json: locator.locations.otherLocations[Self.key]?.any)
    }

    public var json: [String: Any] {
        ["v": Self.version, "offset": offset, "length": length, "prefix": prefix, "suffix": suffix]
    }

    /// `locator` carrying this anchor.
    public func attached(to locator: Locator) -> Locator {
        var other = locator.locations.otherLocations
        other[Self.key] = JSONValue(json)
        return locator.copy(locations: { $0.otherLocations = other })
    }

    /// `locator` without an anchor.
    public static func removed(from locator: Locator) -> Locator {
        guard locator.locations.otherLocations[key] != nil else { return locator }
        var other = locator.locations.otherLocations
        other[key] = nil
        return locator.copy(locations: { $0.otherLocations = other })
    }

    /// The page script, for tests that run it in a web view of their own.
    public static var scriptSource: String { EPUBReflowableSpreadView.anchorScript }

    private static func int(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double == double.rounded(), abs(double) <= Double(Int32.max) else { return nil }
        return Int(double)
    }
}

/// Where a content anchor is in the live layout (the DEBUG invariant: its
/// character must be on the page on screen after a restore or a relayout).
public struct ContentAnchorCheck: Equatable, Sendable {
    /// `restore`, `relayout` or `settled`.
    public let reason: String
    public let href: String
    /// The anchor's character is on the page on screen.
    public let isVisible: Bool
    /// The anchor's page and the page on screen (0-based), of `pageCount`.
    public let page: Int?
    public let currentPage: Int
    public let pageCount: Int
    /// Where the anchor resolved, how (`exact`, `context`, `suffix`, `prefix`
    /// or `offset`), and the first character on screen.
    public let offset: Int
    public let mode: String
    public let firstVisibleOffset: Int?

    public init(
        reason: String, href: String, isVisible: Bool, page: Int?, currentPage: Int, pageCount: Int,
        offset: Int, mode: String, firstVisibleOffset: Int?
    ) {
        self.reason = reason
        self.href = href
        self.isVisible = isVisible
        self.page = page
        self.currentPage = currentPage
        self.pageCount = pageCount
        self.offset = offset
        self.mode = mode
        self.firstVisibleOffset = firstVisibleOffset
    }

    init?(json: Any?, reason: String? = nil, href: String) {
        guard let fields = json as? [String: Any],
              let reason = reason ?? fields["reason"] as? String,
              let isVisible = fields["visible"] as? Bool,
              let currentPage = (fields["current"] as? NSNumber)?.intValue,
              let pageCount = (fields["pageCount"] as? NSNumber)?.intValue,
              let offset = (fields["offset"] as? NSNumber)?.intValue,
              let mode = fields["mode"] as? String
        else { return nil }
        self.init(
            reason: reason, href: href, isVisible: isVisible, page: (fields["page"] as? NSNumber)?.intValue,
            currentPage: currentPage, pageCount: pageCount, offset: offset, mode: mode,
            firstVisibleOffset: (fields["firstVisible"] as? NSNumber)?.intValue
        )
    }
}
