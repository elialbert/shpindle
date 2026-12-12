// Purpose: Downloads a not-downloaded book when the user taps it in the library (task 0128).
//
// Key decisions:
// - No new networking: it looks up the server book of the row's Shpindex link and runs it
//   through `ShpindexLibraryModel`, the queue behind the Shpindex sheet's download.
// - The download is a manual choice, so it is recorded as a pin like a sheet download (§21.2).
// - A failure leaves the Book row `.remoteOnly`; the caller words the message.
//
// @coordinates-with: ShpindexLibraryModel.swift, LibraryViewModel.swift, ShpindleApp.swift

import Foundation

extension ShpindexDeviceLibrary {
    func downloadBook(fingerprintKey key: String) async -> BookDownloadOutcome {
        guard let sync, sync.libraryAccount != nil,
              let ids = try? await store.shpindexBookIDs(fingerprintKey: key), !ids.isEmpty else { return .notLinked }
        let client = ShpindexLibraryClient(sync: sync, cacheRoot: cacheRoot)
        var sawError = false
        var target: ShpindexLibraryBook?
        for id in ids {
            guard let uuid = UUID(uuidString: id) else { continue }
            do {
                if let book = try await client.book(id: uuid), book.hasFile,
                   book.file?.validatedFingerprint?.canonicalKey == key {
                    target = book
                    break
                }
            } catch {
                sawError = true
            }
        }
        guard let target else { return sawError ? .failed : .notLinked }
        let model = ShpindexLibraryModel(
            client: client, store: store, importer: importer,
            onDownloaded: { [weak self] id in self?.recordManualPin(bookID: id) },
            // Inside the transfer gate: a waiting sheet download never sees the transient `.local` row.
            rollback: { [weak self] _ in await self?.restoreRemoteOnly(fingerprintKey: key) }
        )
        await model.select(target)
        await model.waitForDownloads()
        if model.downloads.contains(where: { $0.id == target.id }) { return .failed }
        return .downloaded
    }

    /// The importer saves `.local` before the later link and verify steps, so a failure after
    /// it must put the row back: the book stays `.remoteOnly` and no half-finished file is kept.
    private func restoreRemoteOnly(fingerprintKey key: String) async {
        guard !isBookOpen(key),
              let book = try? await store.fetchAllLibraryBooks().first(where: { $0.fingerprintKey == key }),
              book.fileState == .local else { return }
        try? await store.setBookFileState(fingerprintKey: key, newState: .remoteOnly)
        try? FileManager.default.removeItem(at: book.resolvedFileURL)
        NotificationCenter.default.post(name: .bookDidImport, object: nil)
    }
}
