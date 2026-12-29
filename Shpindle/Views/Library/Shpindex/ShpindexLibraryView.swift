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
                    if model.selection == nil {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { dismiss() }
                        }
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
            failedSection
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
        .keepingToolbarWhileSearching()
        .safeAreaInset(edge: .bottom) {
            if model.selection != nil { selectionBar }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if model.selection == nil {
                    Button("Select") { model.beginSelection() }
                        .accessibilityIdentifier("shpindexSelectButton")
                } else {
                    Button("Cancel") { model.endSelection() }
                        .accessibilityIdentifier("shpindexSelectCancelButton")
                }
            }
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

    private var selectionBar: some View {
        VStack(spacing: 6) {
            if let notice = model.selectionNotice {
                Text(notice).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if model.isSelectingAll {
                    ProgressView()
                } else if model.allResultsSelected {
                    Button("Deselect All") { model.deselectResults() }
                        .accessibilityIdentifier("shpindexSelectAllButton")
                } else {
                    Button("Select All") { Task { await model.selectAllResults() } }
                        .disabled(!model.hasLoaded)
                        .accessibilityIdentifier("shpindexSelectAllButton")
                }
                Spacer()
                let count = model.selectedBooks.count
                Button("Download \(count)") { model.downloadSelected() }
                    .buttonStyle(.borderedProminent)
                    .disabled(count == 0 || model.isSelectingAll)
                    .accessibilityIdentifier("shpindexDownloadSelectedButton")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var pendingDownloads: [ShpindexLibraryModel.Download] {
        model.downloads.filter { model.isDownloading($0.id) }
    }

    private var failedDownloads: [ShpindexLibraryModel.Download] {
        model.downloads.filter { !model.isDownloading($0.id) }
    }

    @ViewBuilder
    private var downloadsSection: some View {
        if !pendingDownloads.isEmpty {
            Section("Downloads") {
                ForEach(pendingDownloads) { download in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(download.book.title)
                        downloadStatus(download.state)
                        Button("Cancel", role: .cancel) { model.cancel(download.id) }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var failedSection: some View {
        if !failedDownloads.isEmpty {
            Section("Failed") {
                ForEach(failedDownloads) { download in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(download.book.title)
                        downloadStatus(download.state)
                        HStack(spacing: 20) {
                            Button("Retry") { model.retry(download) }
                            Button("Cancel", role: .cancel) { model.cancel(download.id) }
                        }
                        .buttonStyle(.borderless)
                    }
                }
                if failedDownloads.count > 1 {
                    Button("Retry All (\(failedDownloads.count))") { model.retryFailed() }
                }
            }
        }
    }

    @ViewBuilder
    private func downloadStatus(_ state: ShpindexLibraryModel.Download.State) -> some View {
        switch state {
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
        }
    }

    private func bookRow(_ book: ShpindexLibraryBook) -> some View {
        let isSelecting = model.selection != nil
        let isSelectable = model.isSelectable(book)
        let isSelected = model.isSelected(book)
        let download = model.downloads.first { $0.id == book.id }
        return Button {
            if isSelecting {
                model.toggleSelection(book)
            } else {
                Task { await model.select(book) }
            }
        } label: {
            HStack(spacing: 12) {
                if isSelecting {
                    Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                        .font(.title3)
                        .foregroundStyle(isSelectable ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                        .accessibilityHidden(true)
                }
                ShpindexCoverView(book: book, client: model.client)
                VStack(alignment: .leading, spacing: 4) {
                    Text(book.title).foregroundStyle(.primary)
                    if !book.authors.isEmpty {
                        Text(book.authors.map(\.name).joined(separator: ", "))
                            .foregroundStyle(.secondary)
                    }
                    if !book.hasFile {
                        Label("No file", systemImage: "exclamationmark.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if model.readableCopy(of: book) != nil {
                        Label("On this phone", systemImage: "checkmark.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if let download {
                        downloadStatus(download.state)
                            .font(.caption)
                    }
                }
            }
        }
        .disabled(!book.hasFile || (isSelecting ? !isSelectable : download != nil))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("shpindexBookRow-\(book.bookID)")
    }
}

private struct ShpindexCoverView: View {
    let book: ShpindexLibraryBook
    let client: ShpindexLibraryClient
    @State private var cover: UIImage?
    private static let logger = TailLogger(subsystem: "com.elialbert.shpindle", category: "ShpindexCover")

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

private extension View {
    /// An active search hides the navigation bar by default, which would put
    /// "Select" out of reach exactly when the results are narrowed.
    @ViewBuilder
    func keepingToolbarWhileSearching() -> some View {
        if #available(iOS 17.1, *) {
            searchPresentationToolbarBehavior(.avoidHidingContent)
        } else {
            self
        }
    }
}
