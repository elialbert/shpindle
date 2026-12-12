// Purpose: Page-start anchor construction and deterministic §6 page resolution
// with fallback and non-destructive missing-href retention for ink annotations.
//
// Spec rules (sync-protocol.md §6, task 0023 §5):
// - Anchor locator MUST carry `href` (container-root-relative, no leading `/`,
//   no scheme) and `locations.progression` in `[0, 1]`; SHOULD carry `type`,
//   `locations.position` (when known, >= 1), and `locations.totalProgression`.
// - Page resolution:
//   1. If `href` is absent from the current rendition → `.missingHref` (retain
//      in local storage; never discard).
//   2. Match page in `href` whose progression range contains `locations.progression`
//      (using `locations.position` to disambiguate when multiple slices match).
//   3. If progression cannot resolve to an exact page, fall back to
//      `locations.position` within `href` when present and resolvable.
//   4. Otherwise clamp/snap to the nearest valid page in `href` (page 0 if out of range).
//
// @coordinates-with: InkModels.swift, ReadiumEPUBHost+Ink.swift

import Foundation
import ReadiumShared

/// Builds valid §6 page-start `InkLocator` anchors from Readium or raw inputs.
enum InkAnchorBuilder {

    /// Normalizes a Readium/EPUB href to container-root-relative form
    /// (strips any leading `/` and URL fragment `#...`).
    static func normalizeHref(_ rawHref: String) -> String {
        var normalized = rawHref.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hashIndex = normalized.firstIndex(of: "#") {
            normalized = String(normalized[..<hashIndex])
        }
        while normalized.hasPrefix("/") {
            normalized.removeFirst()
        }
        return normalized
    }

    /// Constructs a §6 page-start anchor from a Readium `Locator`.
    /// Requires valid `href` and `locations.progression` in `[0, 1]`.
    static func makeAnchor(
        from readiumLocator: ReadiumShared.Locator,
        openingPageText: String? = nil
    ) throws -> InkLocator {
        let href = normalizeHref(readiumLocator.href.string)
        guard let progression = readiumLocator.locations.progression else {
            throw InkValidationError.invalidLocator("locations.progression is required for ink anchors")
        }
        let mediaType = readiumLocator.mediaType.string
        let validPosition = readiumLocator.locations.position.flatMap { $0 >= 1 ? $0 : nil }
        let validTotalProgression = readiumLocator.locations.totalProgression.flatMap {
            ($0.isFinite && $0 >= 0 && $0 <= 1) ? $0 : nil
        }
        let locations = try InkLocator.Locations(
            progression: progression,
            totalProgression: validTotalProgression,
            position: validPosition
        )
        let text: InkLocator.TextQuote?
        if let opening = openingPageText, !opening.isEmpty {
            text = InkLocator.TextQuote(before: nil, highlight: nil, after: String(opening.prefix(256)))
        } else if let after = readiumLocator.text.after, !after.isEmpty {
            text = InkLocator.TextQuote(before: nil, highlight: nil, after: String(after.prefix(256)))
        } else {
            text = nil
        }
        return try InkLocator(
            href: href,
            type: mediaType.isEmpty ? "application/xhtml+xml" : mediaType,
            title: readiumLocator.title,
            locations: locations,
            text: text
        )
    }

    /// Pure non-Readium builder for unit tests and format-agnostic callers.
    static func makeAnchor(
        href rawHref: String,
        mediaType: String? = "application/xhtml+xml",
        title: String? = nil,
        progression: Double?,
        totalProgression: Double? = nil,
        position: Int? = nil,
        textAfter: String? = nil
    ) throws -> InkLocator {
        let href = normalizeHref(rawHref)
        guard let progression else {
            throw InkValidationError.invalidLocator("locations.progression is required for ink anchors")
        }
        let locations = try InkLocator.Locations(
            progression: progression,
            totalProgression: totalProgression,
            position: position
        )
        let text = textAfter.flatMap { $0.isEmpty ? nil : InkLocator.TextQuote(before: nil, highlight: nil, after: $0) }
        return try InkLocator(
            href: href,
            type: mediaType,
            title: title,
            locations: locations,
            text: text
        )
    }
}

/// Pagination slice for a single page within an EPUB spine resource (`href`).
struct InkChapterPageSlice: Equatable, Sendable {
    let pageIndex: Int
    let startProgression: Double
    let endProgression: Double
    let positions: ClosedRange<Int>?

    init(
        pageIndex: Int,
        startProgression: Double,
        endProgression: Double,
        positions: ClosedRange<Int>? = nil
    ) {
        self.pageIndex = pageIndex
        self.startProgression = startProgression
        self.endProgression = endProgression
        self.positions = positions
    }

    /// Builds evenly spaced page slices `[i/N, (i+1)/N]` for a chapter with `pageCount` pages.
    static func uniformSlices(pageCount: Int, basePosition: Int? = nil) -> [InkChapterPageSlice] {
        let count = max(1, pageCount)
        return (0..<count).map { index in
            let start = Double(index) / Double(count)
            let end = Double(index + 1) / Double(count)
            let range = basePosition.map { ($0 + index)...($0 + index) }
            return InkChapterPageSlice(
                pageIndex: index,
                startProgression: start,
                endProgression: end,
                positions: range
            )
        }
    }
}

/// Result of resolving an `InkLocator` against the current rendition's pages (§6).
enum InkPageResolutionResult: Equatable, Sendable {
    case resolved(href: String, pageIndex: Int, fallback: FallbackKind)
    /// `href` does not exist in the current rendition — retain non-destructively outside page overlay.
    case missingHref(href: String)

    enum FallbackKind: Equatable, Sendable {
        case exactProgression
        case positionDisambiguated
        case positionFallback
        case clampedNearestPage
    }
}

/// Resolves ink anchor locators to pages in the current rendition per §6.
enum InkPageResolver {

    private static let epsilon: Double = 1e-9

    /// Resolves `locator` against the rendition's `availableHrefs` and per-href page slices.
    static func resolve(
        locator: InkLocator,
        availableHrefs: [String],
        pagesByHref: [String: [InkChapterPageSlice]]
    ) -> InkPageResolutionResult {
        let normalizedTarget = InkAnchorBuilder.normalizeHref(locator.href)
        let normalizedAvailable = Set(availableHrefs.map { InkAnchorBuilder.normalizeHref($0) })

        guard normalizedAvailable.contains(normalizedTarget) else {
            return .missingHref(href: normalizedTarget)
        }

        // Look up slices using normalized href key.
        let slices: [InkChapterPageSlice]
        if let exact = pagesByHref[normalizedTarget] {
            slices = exact
        } else if let matchedKey = pagesByHref.keys.first(where: { InkAnchorBuilder.normalizeHref($0) == normalizedTarget }),
                  let found = pagesByHref[matchedKey] {
            slices = found
        } else {
            slices = []
        }

        guard !slices.isEmpty else {
            return .resolved(href: normalizedTarget, pageIndex: 0, fallback: .clampedNearestPage)
        }

        let ordered = slices.sorted { $0.pageIndex < $1.pageIndex }
        let p = locator.locations.progression
        let lastSliceIndex = ordered.count - 1

        // Step 1: exact progression range match.
        let matchingSlices = ordered.enumerated().compactMap { (offset, slice) -> InkChapterPageSlice? in
            let isLast = (offset == lastSliceIndex)
            let inLower = p + epsilon >= slice.startProgression
            let inUpper = isLast
                ? (p - epsilon <= slice.endProgression)
                : (p < slice.endProgression - epsilon || (abs(p - slice.endProgression) <= epsilon && slice.endProgression == slice.startProgression))
            return (inLower && inUpper) ? slice : nil
        }

        if matchingSlices.count == 1 {
            return .resolved(
                href: normalizedTarget,
                pageIndex: matchingSlices[0].pageIndex,
                fallback: .exactProgression
            )
        }

        if matchingSlices.count > 1 {
            if let pos = locator.locations.position,
               let disambiguated = matchingSlices.first(where: { $0.positions?.contains(pos) == true }) {
                return .resolved(
                    href: normalizedTarget,
                    pageIndex: disambiguated.pageIndex,
                    fallback: .positionDisambiguated
                )
            }
            return .resolved(
                href: normalizedTarget,
                pageIndex: matchingSlices[0].pageIndex,
                fallback: .exactProgression
            )
        }

        // Step 2: progression couldn't resolve to an exact page → fallback to `locations.position` in `href`.
        if let pos = locator.locations.position,
           let posMatch = ordered.first(where: { $0.positions?.contains(pos) == true }) {
            return .resolved(
                href: normalizedTarget,
                pageIndex: posMatch.pageIndex,
                fallback: .positionFallback
            )
        }

        // Step 3: clamp/snap to nearest valid page in `href` (page 0 if out of range / non-finite).
        if !p.isFinite || p < ordered[0].startProgression {
            return .resolved(href: normalizedTarget, pageIndex: ordered[0].pageIndex, fallback: .clampedNearestPage)
        }

        var nearestSlice = ordered[0]
        var bestDistance = Double.greatestFiniteMagnitude
        for slice in ordered {
            let dist: Double
            if p < slice.startProgression {
                dist = slice.startProgression - p
            } else if p > slice.endProgression {
                dist = p - slice.endProgression
            } else {
                dist = 0
            }
            if dist < bestDistance {
                bestDistance = dist
                nearestSlice = slice
            }
        }
        return .resolved(href: normalizedTarget, pageIndex: nearestSlice.pageIndex, fallback: .clampedNearestPage)
    }

    /// Partitions a book's ink annotations into annotations visible on `(currentHref, currentPageIndex)`
    /// and annotations whose `href` is missing from the rendition (retained non-destructively).
    static func partition<T>(
        items: [T],
        locatorOf: (T) -> InkLocator,
        currentHref: String,
        currentPageIndex: Int,
        availableHrefs: [String],
        pagesByHref: [String: [InkChapterPageSlice]]
    ) -> (onCurrentPage: [T], unanchoredMissingHref: [T]) {
        let normalizedCurrent = InkAnchorBuilder.normalizeHref(currentHref)
        var onPage: [T] = []
        var missing: [T] = []
        for item in items {
            let resolution = resolve(
                locator: locatorOf(item),
                availableHrefs: availableHrefs,
                pagesByHref: pagesByHref
            )
            switch resolution {
            case .resolved(let href, let pageIndex, _):
                if href == normalizedCurrent && pageIndex == currentPageIndex {
                    onPage.append(item)
                }
            case .missingHref:
                missing.append(item)
            }
        }
        return (onPage, missing)
    }
}
