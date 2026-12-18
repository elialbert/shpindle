// Purpose: Task 0078 — stable "page" numbers for the scrubber and Go to page.
// A page map is an ordered list of (label, whole-book fraction). PDF pages,
// Readium positions (~1024-char chunks) and EPUB print page-list entries all
// reduce to this one shape, so the scrubber label, the VoiceOver value and
// the Go to page field share one lookup. Display only: nothing here is synced.
//
// @coordinates-with: ReaderBottomChrome.swift, ReadiumEPUBHost+PageMap.swift,
//   GoToPageSheet.swift, PDFProgressHelper.swift

import Foundation

struct ReaderPageMap: Equatable, Codable, Sendable {
    struct Entry: Equatable, Codable, Sendable {
        let label: String
        /// Whole-book fraction 0...1 where this page starts.
        let fraction: Double
    }

    /// An unresolved print page-list item (resource href, fragment stripped).
    struct PageListItem: Sendable {
        let label: String
        let href: String
    }

    enum Resolution: Equatable {
        case jump(Double)
        case invalid(String)
    }

    let entries: [Entry]
    /// True when the labels are the publication's own print page numbers.
    let usesPrintLabels: Bool

    init(entries: [Entry], usesPrintLabels: Bool = false) {
        self.entries = entries
            .filter { $0.fraction.isFinite && !$0.label.isEmpty }
            .sorted { $0.fraction < $1.fraction }
        self.usesPrintLabels = usesPrintLabels
    }

    var count: Int { entries.count }

    // MARK: Builders

    /// PDF: real page index, 1-based. Fractions match `PDFProgressHelper`.
    static func pdf(totalPages: Int) -> ReaderPageMap {
        guard totalPages > 0 else { return ReaderPageMap(entries: []) }
        return ReaderPageMap(entries: (0..<totalPages).map {
            Entry(label: String($0 + 1),
                  fraction: PDFProgressHelper.progressForPage(currentPageIndex: $0, totalPages: totalPages))
        })
    }

    /// Readium positions: page N is the Nth position.
    static func positions(fractions: [Double]) -> ReaderPageMap {
        let sorted = fractions.filter { $0.isFinite }.sorted()
        return ReaderPageMap(entries: sorted.enumerated().map {
            Entry(label: String($0.offset + 1), fraction: min(max($0.element, 0), 1))
        })
    }

    /// EPUB print page-list. `resourceStarts` maps a resource href to the
    /// fraction where it begins; entries in one resource are spread evenly
    /// across it. Entries whose resource is unknown are dropped.
    static func pageList(
        items: [PageListItem], resourceStarts: [String: Double], resourceOrder: [String]
    ) -> ReaderPageMap {
        func resource(_ href: String) -> String {
            href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
                .first.map(String.init) ?? href
        }
        var grouped: [String: [PageListItem]] = [:]
        for item in items {
            let key = resource(item.href)
            guard resourceStarts[key] != nil else { continue }
            grouped[key, default: []].append(item)
        }
        var entries: [Entry] = []
        for (index, key) in resourceOrder.enumerated() {
            guard let group = grouped[key], let start = resourceStarts[key] else { continue }
            let end = resourceOrder[(index + 1)...].lazy.compactMap { resourceStarts[$0] }.first ?? 1
            let span = max(0, end - start)
            for (i, item) in group.enumerated() {
                entries.append(Entry(
                    label: item.label,
                    fraction: min(max(start + span * Double(i) / Double(group.count), 0), 1)))
            }
        }
        return ReaderPageMap(entries: entries, usesPrintLabels: true)
    }

    /// EPUB: the publication's print page-list when it has one that resolves
    /// to at least two pages, otherwise Readium positions. `resources` is the
    /// reading order with each resource's position fractions.
    static func make(
        resources: [(href: String, fractions: [Double])], printPages: [PageListItem]
    ) -> ReaderPageMap {
        if printPages.count >= 2 {
            var starts: [String: Double] = [:]
            var order: [String] = []
            for resource in resources {
                guard let first = resource.fractions.filter(\.isFinite).min() else { continue }
                starts[resource.href] = first
                order.append(resource.href)
            }
            let map = pageList(items: printPages, resourceStarts: starts, resourceOrder: order)
            if map.count >= 2 { return map }
        }
        return positions(fractions: resources.flatMap(\.fractions))
    }

    // MARK: Lookup

    /// 1-based index of the last page starting at or before `fraction`.
    /// Readium snaps a jump's column start slightly before the position
    /// boundary, so a fraction within a fiftieth of a page short of a page's
    /// start counts as that page (Go to page N must read N, not N-1).
    func pageNumber(forFraction fraction: Double) -> Int? {
        guard !entries.isEmpty else { return nil }
        let target = min(max(fraction.isFinite ? fraction : 0, 0), 1) + 1e-9 + 0.02 / Double(entries.count)
        var low = 0, high = entries.count  // first index with fraction > target
        while low < high {
            let mid = (low + high) / 2
            if entries[mid].fraction <= target { low = mid + 1 } else { high = mid }
        }
        return max(low, 1)
    }

    func label(forFraction fraction: Double) -> String? {
        pageNumber(forFraction: fraction).map { entries[$0 - 1].label }
    }

    /// "Page 123 of 456", or nil while no map is available.
    func title(forFraction fraction: Double) -> String? {
        label(forFraction: fraction).map { label in
            // Print page lists number pages their own way: the total is the
            // last page's label, and is dropped when that isn't a number.
            guard usesPrintLabels else { return "Page \(label) of \(count)" }
            if let last = entries.last?.label, Int(last) != nil { return "Page \(label) of \(last)" }
            return "Page \(label)"
        }
    }

    /// Hint for the Go to page field, e.g. "1–456".
    var rangeHint: String {
        guard let first = entries.first, let last = entries.last else { return "" }
        return usesPrintLabels ? "\(first.label)–\(last.label)" : "1–\(count)"
    }

    /// Match typed input to a page. Inline error text for anything else.
    func resolve(input: String) -> Resolution {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalid = Resolution.invalid(
            entries.isEmpty ? "Pages aren't ready yet." : "Enter a page from \(rangeHint).")
        guard !text.isEmpty, !entries.isEmpty else { return invalid }
        if let hit = entries.first(where: { $0.label.caseInsensitiveCompare(text) == .orderedSame }) {
            return .jump(hit.fraction)
        }
        if let number = Int(text), number > 0,
           let hit = entries.first(where: { $0.label == String(number) }) {
            return .jump(hit.fraction)
        }
        return invalid
    }
}
