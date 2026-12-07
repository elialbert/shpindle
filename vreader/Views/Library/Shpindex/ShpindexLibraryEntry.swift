import SwiftUI

/// The library screen's way into the server library. It owns the model, so queued
/// downloads keep running after the sheet closes (including while reading).
struct ShpindexLibraryEntry: View {
    @Environment(\.shpindexSync) private var sync
    @Environment(\.bookImporter) private var importer
    @Environment(\.persistenceActor) private var store

    /// Reloads the phone's library after a server book lands on it.
    let onImported: @MainActor () async -> Void
    /// Opens a book through the library's normal reader navigation.
    let onOpen: (LibraryBookItem) -> Void

    @State private var model: ShpindexLibraryModel?
    @State private var presented: ShpindexLibraryModel?
    @State private var bookToOpen: LibraryBookItem?

    var body: some View {
        VStack(spacing: 0) {
            if sync?.libraryAccount != nil {
                button
            }
        }
        .sheet(item: $presented, onDismiss: openSelectedBook) { model in
            ShpindexLibraryView(model: model) { book in
                bookToOpen = book
                presented = nil
            }
        }
        .onChange(of: sync?.librarySession) { _, _ in
            model?.stop()
        }
    }

    private var button: some View {
        Button(action: present) {
            Label("Shpindex", systemImage: "books.vertical")
        }
        .buttonStyle(.bordered)
        .padding(.bottom, 12)
        .accessibilityIdentifier("shpindexLibraryButton")
    }

    private func present() {
        guard let sync, let store, let importer else { return }
        if model?.client.session != sync.librarySession {
            model?.stop()
            model = ShpindexLibraryModel(
                client: ShpindexLibraryClient(sync: sync), store: store,
                importer: importer, onImported: onImported
            )
        }
        presented = model
    }

    private func openSelectedBook() {
        let book = bookToOpen
        bookToOpen = nil
        Task {
            await onImported()
            if let book { onOpen(book) }
        }
    }
}
