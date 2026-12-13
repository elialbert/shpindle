// Purpose: Task 0078 — builds the EPUB page map (print page-list when the
// publication has one, otherwise Readium positions) after the book is ready,
// off the open path, caches it per book, and publishes it to the container.
// Also handles `.readerGoToFraction`. Display only; nothing is synced.
//
// @coordinates-with: ReaderPageMap.swift, ReadiumEPUBHost.swift,
//   ReadiumEPUBHost+BottomChrome.swift, GoToPageSheet.swift
#if canImport(UIKit)
import SwiftUI
import OSLog
@preconcurrency import ReadiumShared

enum ReaderPageMapBuilder {
    @MainActor
    static func build(from publication: Publication) async -> ReaderPageMap? {
        guard case .success(let byResource) = await publication.positionsByReadingOrder() else { return nil }
        let order = publication.readingOrder
        let resources: [(href: String, fractions: [Double])] = zip(order, byResource).map { link, locators in
            (href: link.href, fractions: locators.compactMap { $0.locations.totalProgression })
        }
        let printPages: [ReaderPageMap.PageListItem] = publication.pageList.compactMap { link in
            guard let title = link.title?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty else { return nil }
            return .init(label: title, href: link.href)
        }
        let map = ReaderPageMap.make(resources: resources, printPages: printPages)
        return map.count > 0 ? map : nil
    }
}

/// Per-book disk cache. Positions depend on the publication only, never on
/// font or size, so the map stays valid across settings changes.
enum ReaderPageMapCache {
    private static func url(for key: String) -> URL? {
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let safe = key.map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined().prefix(120)
        return dir.appendingPathComponent("PageMaps", isDirectory: true)
            .appendingPathComponent("\(safe)-v1.json")
    }

    static func load(key: String) -> ReaderPageMap? {
        guard let url = url(for: key), let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count < 8_000_000 else { return nil }
        return try? JSONDecoder().decode(ReaderPageMap.self, from: data)
    }

    static func store(_ map: ReaderPageMap, key: String) {
        guard let url = url(for: key), let data = try? JSONEncoder().encode(map) else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

extension ReadiumEPUBHost {
    struct TimeLeftSetup: Hashable { let ready: Bool; let on: Bool }

    /// Task 0108: the readout runs while the setting is on. Task 0120: EPUB is
    /// always paged, so the stored layout (default `.scroll`, synced across
    /// devices) no longer switches it off behind the toggle's back.
    var timeLeftActive: Bool {
        TimeLeftGate.isActive(
            showTimeLeft: settingsStore.showTimeLeft, layout: settingsStore.epubLayout, format: .epub)
    }

    /// Task 0108: switches the estimator with the setting. Off clears the readout.
    /// Task 0120: turned on mid-book, the page on screen starts the clock, so
    /// two turns are enough for a figure.
    func configureTimeLeft(enabled: Bool) {
        let tracker = navCommander.speedTracker
        ReadingSpeedTracker.log("""
            gate showTimeLeft=\(settingsStore.showTimeLeft) \
            storedLayout=\(settingsStore.epubLayout.rawValue) active=\(enabled)
            """)
        tracker.configure(bookKey: fingerprint.canonicalKey)
        tracker.setEnabled(enabled)
        guard enabled else { timeLeft = nil; return }
        timeLeft = hasReadingLocation
            ? tracker.relocated(progress: readingProgress)
            : tracker.readout(progress: readingProgress)
    }

    /// Task 0108: book length in Readium positions (~1024 chars each), fetched
    /// only while the setting is on.
    @MainActor
    func loadTimeLeftBookLength() async {
        guard timeLeftActive, case .ready(let publication) = viewModel?.state else { return }
        guard case .success(let positions) = await publication.positions(), !Task.isCancelled else { return }
        navCommander.speedTracker.setBookPositions(positions.count)
        timeLeft = navCommander.speedTracker.readout(progress: readingProgress)
    }

    var isPublicationReady: Bool {
        if case .ready = viewModel?.state { return true }
        return false
    }

    /// Attaches the page-map lifecycle to the host body.
    func withPageMap<Content: View>(_ content: Content) -> some View {
        content
            .task(id: isPublicationReady, priority: .utility) { await loadPageMap() }
            .onChange(of: pageMap) { _, map in
                NotificationCenter.default.post(
                    name: .readerPageMapDidChange, object: map, userInfo: ReaderEventSource.userInfo(readerToken))
            }
            .onReceive(NotificationCenter.default.publisher(for: .readerGoToFraction)) { note in
                guard let fraction = note.object as? Double, isPublicationReady else { return }
                seekBottomChrome(toFraction: fraction, source: .goToPage)
            }
    }

    @MainActor
    func loadPageMap() async {
        guard pageMap == nil, case .ready(let publication) = viewModel?.state else { return }
        let key = fingerprint.canonicalKey
        if let cached = await Task.detached(priority: .utility, operation: {
            ReaderPageMapCache.load(key: key)
        }).value {
            pageMap = cached
            return
        }
        guard let map = await ReaderPageMapBuilder.build(from: publication), !Task.isCancelled else { return }
        pageMap = map
        Task.detached(priority: .utility) { ReaderPageMapCache.store(map, key: key) }
    }
}
#endif
