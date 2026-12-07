import OSLog
import SwiftUI

struct ShpindexLibraryView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: ShpindexLibraryModel
    let onOpen: (LibraryBookItem) -> Void

    var body: some View {
        NavigationStack {
            content
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .onAppear { model.isVisible = true }
        .onDisappear { model.close() }
        .onChange(of: model.bookToOpen) { _, book in
            guard let book else { return }
            model.bookToOpen = nil
            onOpen(book)
        }
        .onChange(of: model.client.sync.libraryAccount) { _, account in
            // Signed in again from here: this model belongs to the old session.
            if account != nil, model.client.session != model.client.sync.librarySession { dismiss() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.client.sync.libraryAccount != nil {
            library
        } else {
            ShpindexAccountView(coordinator: model.client.sync)
        }
    }

    private var library: some View {
        List {
            downloadsSection
            Section {
                ForEach(model.books) { book in
                    bookRow(book)
                }
                listFooter
            }
        }
        .navigationTitle("Shpindex")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $model.browse.search, prompt: "Title, author, or series")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Sort", selection: $model.browse.sort) {
                        ForEach(ShpindexLibrarySort.allCases) { sort in
                            Text(sort.label).tag(sort)
                        }
                    }
                } label: {
                    Label("Sort books", systemImage: "arrow.up.arrow.down")
                }
            }
        }
        .task(id: model.browse) {
            await model.reload(model.browse, debounce: true)
        }
        .refreshable { await model.reload(model.browse) }
    }

    private var listFooter: some View {
        Group {
            if let error = model.listError {
                VStack(alignment: .leading, spacing: 8) {
                    Text(error).foregroundStyle(.secondary)
                    Button("Retry") {
                        Task {
                            if model.hasLoaded { await model.loadMore() }
                            else { await model.reload(model.browse) }
                        }
                    }
                }
            } else if let nextPage = model.nextPage {
                ProgressView()
                    .task(id: nextPage) { await model.loadMore() }
            } else if model.isLoading {
                ProgressView()
            } else if model.hasLoaded, model.books.isEmpty {
                Text(model.browse.search.isEmpty ? "No books on this server." : "No matching books.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var downloadsSection: some View {
        if !model.downloads.isEmpty {
            Section("Downloads") {
                ForEach(model.downloads) { download in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(download.book.title)
                        switch download.state {
                        case .queued:
                            Text("Queued").foregroundStyle(.secondary)
                        case .active(let fraction):
                            ProgressView(value: fraction) {
                                Text("Downloading")
                            } currentValueLabel: {
                                Text(fraction, format: .percent.precision(.fractionLength(0)))
                            }
                        case .failed(let message):
                            Text(message).foregroundStyle(.secondary)
                            Button("Retry") { model.retry(download) }
                                .buttonStyle(.borderless)
                        }
                        Button("Cancel", role: .cancel) { model.cancel(download.id) }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
    }

    private func bookRow(_ book: ShpindexLibraryBook) -> some View {
        Button { Task { await model.select(book) } } label: {
            HStack(spacing: 12) {
                ShpindexCoverView(book: book, client: model.client)
                VStack(alignment: .leading, spacing: 4) {
                    Text(book.title).foregroundStyle(.primary)
                    if !book.authors.isEmpty {
                        Text(book.authors.map(\.name).joined(separator: ", "))
                            .foregroundStyle(.secondary)
                    }
                    if model.readableCopy(of: book) != nil {
                        Label("On this phone", systemImage: "checkmark.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .disabled(model.downloads.contains { $0.id == book.id })
    }
}

private struct ShpindexCoverView: View {
    let book: ShpindexLibraryBook
    let client: ShpindexLibraryClient
    @State private var cover: UIImage?
    private static let logger = Logger(subsystem: "com.vreader.app", category: "ShpindexCover")

    var body: some View {
        Group {
            if let cover {
                Image(uiImage: cover).resizable().scaledToFit()
            } else {
                Image(systemName: "book.closed")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.quaternary)
            }
        }
        .frame(width: 44, height: 64)
        .clipShape(.rect(cornerRadius: 4))
        .accessibilityHidden(true)
        .task(id: book.id) {
            cover = client.cachedCover(for: book).flatMap { UIImage(data: $0) }
            do {
                cover = try await client.cover(for: book).flatMap { UIImage(data: $0) }
            } catch {
                if !Task.isCancelled { Self.logger.debug("Could not refresh a Shpindex cover") }
            }
        }
    }
}
