// Purpose: Format-specific host views that own ViewModel lifecycle via @State.
// Each host creates its ViewModel on appear and passes it to the format container.
// Extracted from ReaderContainerView (WI-004) to reduce file size.
//
// @coordinates-with ReaderContainerView.swift, PDFReaderContainerView.swift

#if canImport(UIKit)
import SwiftUI
import SwiftData
import UIKit

/// Owns PDFReaderViewModel lifecycle via @State.
struct PDFReaderHost: View {
    let fileURL: URL
    let fingerprint: DocumentFingerprint
    let modelContainer: ModelContainer
    let ttsService: TTSService
    /// Bug #198: settingsStore threaded so the PDF reader can theme the
    /// PDFView gutter on Light / Sepia / Dark switches. Optional to keep
    /// previews and ad-hoc test harnesses source-compatible.
    var settingsStore: ReaderSettingsStore?
    var isChromeVisible = true

    @State private var viewModel: PDFReaderViewModel?

    var body: some View {
        Group {
            if let viewModel {
                PDFReaderContainerView(
                    fileURL: fileURL, viewModel: viewModel, modelContainer: modelContainer,
                    ttsService: ttsService, settingsStore: settingsStore,
                    isChromeVisible: isChromeVisible
                )
            } else {
                ProgressView()
            }
        }
        .task {
            guard viewModel == nil else { return }
            let persistence = PersistenceActor(modelContainer: modelContainer)
            let tracker = ReadingSessionTracker(
                clock: SystemClock(),
                store: SwiftDataSessionStore(modelContainer: modelContainer),
                deviceId: ReaderContainerView.deviceId
            )
            viewModel = PDFReaderViewModel(
                bookFingerprint: fingerprint,
                positionStore: persistence,
                sessionTracker: tracker,
                deviceId: ReaderContainerView.deviceId
            )
        }
    }
}

#endif
