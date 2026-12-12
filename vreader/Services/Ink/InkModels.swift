// Purpose: Domain models, validation constants, color palette, and wire-compatible
// Codable types for translucent highlighter ink annotations (task 0023,
// shpindex sync-protocol.md §5 & §6).
//
// Key decisions:
// - Wire format for `strokes` is a flat array of integers `[x0, y0, x1, y1, ...]`
//   in `0...10000` (booleans and floats rejected on decode).
// - `InkHighlightColor` reuses `NamedHighlightColor` palette names + hex stops
//   and adds `purple` and `orange` per task 0023 §3 without altering
//   `NamedHighlightColor`'s pinned 4-case contract.
// - All structs are pure `Sendable` value types safe across actor boundaries.
//
// @coordinates-with: InkGeometry.swift, InkPageResolver.swift,
//   InkAnnotation.swift, ShpindexInkWireDTOs.swift

import Foundation
#if canImport(UIKit)
import UIKit
#endif
import SwiftUI

/// Protocol-defined limits and defaults for `kind: "ink"` annotations (§5, Q23).
enum InkConstants {
    static let coordinateMin: Int = 0
    static let coordinateMax: Int = 10_000
    static let maxPointsPerRecord: Int = 4_000
    static let maxStrokesJSONBytes: Int = 65_536
    static let maxLayoutJSONBytes: Int = 1_024
    static let maxColorLength: Int = 32
    static let maxLayoutIdLength: Int = 128
    static let defaultOpacity: Double = 0.35
    static let defaultNormalizedWidth: Double = 0.03
    static let maxNormalizedWidth: Double = 0.25
    static let minAspectRatio: Double = 0.1
    static let maxAspectRatio: Double = 10.0
    static let maxFontSize: Double = 1_000.0
    static let readiumLayoutId: String = "readium-epub-paginated-v1"
}

/// Errors raised when validating or decoding ink annotation payloads.
enum InkValidationError: Error, Equatable, Sendable {
    case emptyStrokes
    case invalidStrokeLength(Int)
    case coordinateOutOfRange(Int)
    case nonIntegerCoordinate
    case pointBudgetExceeded(Int)
    case strokesByteBudgetExceeded(Int)
    case invalidOpacity(Double)
    case invalidWidth(Double)
    case invalidColor(String)
    case invalidLayout(String)
    case unknownLayoutField(String)
    case invalidLocator(String)

    var userMessage: String {
        switch self {
        case .emptyStrokes:
            return "Ink annotation must contain at least one stroke."
        case .invalidStrokeLength:
            return "Ink stroke coordinates must be non-empty x/y pairs."
        case .coordinateOutOfRange:
            return "Ink coordinate is outside the normalized 0–10000 range."
        case .nonIntegerCoordinate:
            return "Ink coordinates must be integers."
        case .pointBudgetExceeded:
            return "Ink annotation exceeds the 4000-point limit."
        case .strokesByteBudgetExceeded:
            return "Ink strokes payload exceeds the 64 KiB limit."
        case .invalidOpacity:
            return "Ink opacity must be between 0 and 1."
        case .invalidWidth:
            return "Ink stroke width must be between 0 and 0.25."
        case .invalidColor:
            return "Ink color must be a non-empty string up to 32 characters."
        case .invalidLayout(let detail):
            return "Invalid ink layout fingerprint: \(detail)"
        case .unknownLayoutField(let key):
            return "Unknown key in ink layout: \(key)"
        case .invalidLocator(let detail):
            return "Invalid ink anchor locator: \(detail)"
        }
    }
}

/// Highlighter palette colors for ink drawing (task 0023 §3).
/// Reuses `NamedHighlightColor` palette names/hex stops and adds `purple` & `orange`.
enum InkHighlightColor: String, Codable, CaseIterable, Sendable {
    case yellow
    case green
    case blue
    case pink
    case purple
    case orange

    var hex: String {
        switch self {
        case .yellow: return NamedHighlightColor.yellow.hex // #f0d25a
        case .green:  return NamedHighlightColor.green.hex  // #8cc88c
        case .blue:   return NamedHighlightColor.blue.hex   // #8cb4e8
        case .pink:   return NamedHighlightColor.pink.hex   // #e88ca0
        case .purple: return "#b89ce8"
        case .orange: return "#f0a860"
        }
    }

    var accessibilityName: String {
        rawValue.capitalized
    }

    /// Resolves a stored color name or `#RRGGBB` hex string to an RGB triple `(r, g, b)` in `0...1`.
    /// Falls back to yellow for unrecognized strings.
    static func resolvedRGB(for storedColor: String) -> (red: Double, green: Double, blue: Double) {
        let hexString: String
        if let named = InkHighlightColor(rawValue: storedColor) {
            hexString = named.hex
        } else if let parsed = parseHexRGB(storedColor) {
            return parsed
        } else {
            hexString = InkHighlightColor.yellow.hex
        }
        return parseHexRGB(hexString) ?? (0.941, 0.824, 0.353)
    }

    static func swiftUIColor(for storedColor: String, lowLightFactor: Double = 1) -> Color {
        let rgb = LowLight.dimmed(resolvedRGB(for: storedColor), factor: lowLightFactor)
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }

    #if canImport(UIKit)
    static func uiColor(for storedColor: String) -> UIColor {
        let rgb = resolvedRGB(for: storedColor)
        return UIColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1.0)
    }
    #endif

    private static func parseHexRGB(_ input: String) -> (red: Double, green: Double, blue: Double)? {
        var trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#") { trimmed.removeFirst() }
        guard trimmed.count == 6, let value = UInt32(trimmed, radix: 16) else {
            return nil
        }
        return (
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0
        )
    }
}

/// Normalized integer point in the authored page content box (`0...10000`).
struct InkPoint: Equatable, Hashable, Sendable {
    let x: Int
    let y: Int

    init(x: Int, y: Int) {
        self.x = min(max(x, InkConstants.coordinateMin), InkConstants.coordinateMax)
        self.y = min(max(y, InkConstants.coordinateMin), InkConstants.coordinateMax)
    }

    /// Validating initializer that rejects out-of-range coordinates instead of clamping.
    init(validatingX x: Int, y: Int) throws {
        guard (InkConstants.coordinateMin...InkConstants.coordinateMax).contains(x) else {
            throw InkValidationError.coordinateOutOfRange(x)
        }
        guard (InkConstants.coordinateMin...InkConstants.coordinateMax).contains(y) else {
            throw InkValidationError.coordinateOutOfRange(y)
        }
        self.x = x
        self.y = y
    }
}

/// A single highlighter stroke encoded on the wire as a flat array `[x0, y0, x1, y1, ...]`.
struct InkStroke: Equatable, Hashable, Sendable, Codable {
    let points: [InkPoint]

    init(points: [InkPoint]) throws {
        guard !points.isEmpty else {
            throw InkValidationError.invalidStrokeLength(0)
        }
        self.points = points
    }

    /// Convenience for flat integer coordinate arrays `[x0, y0, ...]`.
    init(flatCoordinates coords: [Int]) throws {
        guard coords.count >= 2, coords.count % 2 == 0 else {
            throw InkValidationError.invalidStrokeLength(coords.count)
        }
        var pts: [InkPoint] = []
        pts.reserveCapacity(coords.count / 2)
        var i = 0
        while i < coords.count {
            pts.append(try InkPoint(validatingX: coords[i], y: coords[i + 1]))
            i += 2
        }
        self.points = pts
    }

    var flatCoordinates: [Int] {
        var result: [Int] = []
        result.reserveCapacity(points.count * 2)
        for p in points {
            result.append(p.x)
            result.append(p.y)
        }
        return result
    }

    var pointCount: Int { points.count }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var coords: [Int] = []
        while !container.isAtEnd {
            // Explicitly reject booleans and floats per §5.
            if (try? container.decode(Bool.self)) != nil {
                throw InkValidationError.nonIntegerCoordinate
            }
            let intVal: Int
            do {
                intVal = try container.decode(Int.self)
            } catch {
                throw InkValidationError.nonIntegerCoordinate
            }
            coords.append(intVal)
        }
        try self.init(flatCoordinates: coords)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        for p in points {
            try container.encode(p.x)
            try container.encode(p.y)
        }
    }
}

/// Layout fingerprint recording authored page geometry (§5, Q24).
/// Exact allowed keys: `aspect_ratio`, `font_size`, `layout_id`.
struct InkLayout: Equatable, Hashable, Sendable, Codable {
    let aspectRatio: Double
    let fontSize: Double
    let layoutId: String

    private enum CodingKeys: String, CodingKey {
        case aspectRatio = "aspect_ratio"
        case fontSize = "font_size"
        case layoutId = "layout_id"
    }

    private struct DynamicKey: CodingKey {
        var stringValue: String
        init?(stringValue: String) { self.stringValue = stringValue }
        var intValue: Int? { nil }
        init?(intValue: Int) { nil }
    }

    init(aspectRatio: Double, fontSize: Double, layoutId: String = InkConstants.readiumLayoutId) throws {
        guard aspectRatio.isFinite,
              aspectRatio > InkConstants.minAspectRatio,
              aspectRatio < InkConstants.maxAspectRatio else {
            throw InkValidationError.invalidLayout("aspect_ratio must be finite in (0.1, 10.0)")
        }
        guard fontSize.isFinite,
              fontSize > 0,
              fontSize <= InkConstants.maxFontSize else {
            throw InkValidationError.invalidLayout("font_size must be finite in (0, 1000]")
        }
        guard !layoutId.isEmpty, layoutId.count <= InkConstants.maxLayoutIdLength else {
            throw InkValidationError.invalidLayout("layout_id must be 1..128 chars")
        }
        self.aspectRatio = aspectRatio
        self.fontSize = fontSize
        self.layoutId = layoutId
    }

    init(from decoder: Decoder) throws {
        let rawContainer = try decoder.container(keyedBy: DynamicKey.self)
        let allowed: Set<String> = ["aspect_ratio", "font_size", "layout_id"]
        for key in rawContainer.allKeys where !allowed.contains(key.stringValue) {
            throw InkValidationError.unknownLayoutField(key.stringValue)
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let aspectRatio = try container.decode(Double.self, forKey: .aspectRatio)
        let fontSize = try container.decode(Double.self, forKey: .fontSize)
        let layoutId = try container.decode(String.self, forKey: .layoutId)
        try self.init(aspectRatio: aspectRatio, fontSize: fontSize, layoutId: layoutId)
    }
}

/// Readium Locator JSON shape used as the page-start anchor for `ink` annotations (§6).
struct InkLocator: Equatable, Hashable, Sendable, Codable {
    struct Locations: Equatable, Hashable, Sendable, Codable {
        let progression: Double
        let totalProgression: Double?
        let position: Int?
        let partialCfi: String?

        init(
            progression: Double,
            totalProgression: Double? = nil,
            position: Int? = nil,
            partialCfi: String? = nil
        ) throws {
            guard progression.isFinite, progression >= 0.0, progression <= 1.0 else {
                throw InkValidationError.invalidLocator("locations.progression must be finite in [0, 1]")
            }
            if let tp = totalProgression {
                guard tp.isFinite, tp >= 0.0, tp <= 1.0 else {
                    throw InkValidationError.invalidLocator("locations.totalProgression must be finite in [0, 1]")
                }
            }
            if let pos = position {
                guard pos >= 1 else {
                    throw InkValidationError.invalidLocator("locations.position must be >= 1")
                }
            }
            self.progression = progression
            self.totalProgression = totalProgression
            self.position = position
            self.partialCfi = partialCfi
        }
    }

    struct TextQuote: Equatable, Hashable, Sendable, Codable {
        let before: String?
        let highlight: String?
        let after: String?
    }

    let href: String
    let type: String?
    let title: String?
    let locations: Locations
    let text: TextQuote?

    init(
        href: String,
        type: String? = "application/xhtml+xml",
        title: String? = nil,
        locations: Locations,
        text: TextQuote? = nil
    ) throws {
        guard !href.isEmpty else {
            throw InkValidationError.invalidLocator("href must be non-empty")
        }
        guard !href.hasPrefix("/") else {
            throw InkValidationError.invalidLocator("href must not start with '/'")
        }
        guard !href.contains("://") else {
            throw InkValidationError.invalidLocator("href must not include a scheme")
        }
        self.href = href
        self.type = type
        self.title = title
        self.locations = locations
        self.text = text
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let href = try container.decode(String.self, forKey: .href)
        let type = try container.decodeIfPresent(String.self, forKey: .type)
        let title = try container.decodeIfPresent(String.self, forKey: .title)
        let locations = try container.decode(Locations.self, forKey: .locations)
        let text = try container.decodeIfPresent(TextQuote.self, forKey: .text)
        try self.init(href: href, type: type, title: title, locations: locations, text: text)
    }
}

/// Validates a full set of strokes against §5 point and byte budgets.
enum InkPayloadValidator {
    static func totalPoints(in strokes: [InkStroke]) -> Int {
        strokes.reduce(0) { $0 + $1.pointCount }
    }

    static func compactStrokesJSON(_ strokes: [InkStroke]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = []
        return try encoder.encode(strokes)
    }

    static func validateStrokes(_ strokes: [InkStroke]) throws -> Data {
        guard !strokes.isEmpty else {
            throw InkValidationError.emptyStrokes
        }
        let count = totalPoints(in: strokes)
        guard count >= 1, count <= InkConstants.maxPointsPerRecord else {
            throw InkValidationError.pointBudgetExceeded(count)
        }
        let encoded = try compactStrokesJSON(strokes)
        guard encoded.count <= InkConstants.maxStrokesJSONBytes else {
            throw InkValidationError.strokesByteBudgetExceeded(encoded.count)
        }
        return encoded
    }

    static func validateParameters(color: String, opacity: Double, width: Double) throws {
        guard !color.isEmpty, color.count <= InkConstants.maxColorLength else {
            throw InkValidationError.invalidColor(color)
        }
        guard opacity.isFinite, opacity > 0.0, opacity <= 1.0 else {
            throw InkValidationError.invalidOpacity(opacity)
        }
        guard width.isFinite, width > 0.0, width <= InkConstants.maxNormalizedWidth else {
            throw InkValidationError.invalidWidth(width)
        }
    }
}
