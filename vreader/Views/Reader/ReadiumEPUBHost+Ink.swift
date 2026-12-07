// Purpose: Readium EPUB host integration for translucent highlighter ink
// annotations (task 0023): mounts `InkOverlayView` over the page content box,
// presents `InkDrawToolbarView` when draw mode is active, tracks current page
// pagination slices for §6 page resolution, and persists ink via `PersistenceActor`.
//
// @coordinates-with: ReadiumEPUBHost.swift, ReadiumEPUBHost+Body.swift,
//   InkDrawingSession.swift, InkOverlayView.swift, InkDrawToolbarView.swift,
//   InkPageResolver.swift, InkGeometry.swift

#if canImport(UIKit)
import SwiftUI
import UIKit
import OSLog
@preconcurrency import ReadiumShared

extension ReadiumEPUBHost {

    private static let inkHostLogger = Logger(subsystem: "com.vreader.app", category: "ReadiumInk")

    /// Translucent ink overlay + floating draw toolbar layered inside `ReadiumEPUBHost`.
    @ViewBuilder
    var inkOverlaySection: some View {
        if case .ready(let publication) = viewModel?.state,
           let session = inkSession {
            GeometryReader { proxy in
                let contentBox = currentInkContentBox(containerSize: proxy.size)
                let visible = visibleInkForCurrentPage(
                    session: session,
                    publication: publication
                )
                ZStack {
                    InkOverlayView(
                        contentBox: contentBox,
                        ownRecords: visible.own,
                        teammateRecords: visible.teammate,
                        inProgressPoints: session.inProgressPoints,
                        activeColor: session.selectedColor,
                        activeOpacity: session.opacity,
                        activeNormalizedWidth: session.normalizedWidth,
                        isDarkTheme: settingsStore.theme.isDark,
                        isDrawModeActive: isDrawModeActive,
                        tool: session.tool,
                        onDragChanged: { point in
                            handleInkDragChanged(
                                point: point,
                                contentBoxSize: contentBox.size,
                                session: session,
                                visibleOwn: visible.own
                            )
                        },
                        onDragEnded: { point in
                            handleInkDragEnded(
                                point: point,
                                contentBoxSize: contentBox.size,
                                session: session,
                                visibleOwn: visible.own
                            )
                        }
                    )
                    .ignoresSafeArea()

                    if isDrawModeActive {
                        VStack {
                            Spacer()
                            InkDrawToolbarView(
                                theme: settingsStore.theme,
                                selectedColor: session.selectedColor,
                                tool: session.tool,
                                canUndo: session.canUndo,
                                unanchoredCount: visible.unanchoredOwn.count,
                                onShowUnanchored: {
                                    showUnanchoredInkSheet = true
                                },
                                onSelectColor: { session.selectColor($0) },
                                onUndo: {
                                    Task { @MainActor in
                                        do {
                                            _ = try await session.undoLastStroke()
                                        } catch {
                                            Self.inkHostLogger.error("Ink undo failed: \(error.localizedDescription, privacy: .public)")
                                        }
                                    }
                                },
                                onToggleEraser: { session.toggleEraser() },
                                onDone: {
                                    showUnanchoredInkSheet = false
                                    session.endDrawModeSession()
                                    onExitDrawMode?()
                                }
                            )
                            .padding(.bottom, 16)
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .onChange(of: proxy.size) { _, _ in
                    invalidateRenderedInkPagination()
                }
                .sheet(isPresented: $showUnanchoredInkSheet) {
                    let currentVisible = visibleInkForCurrentPage(
                        session: session,
                        publication: publication
                    )
                    InkUnanchoredListSheet(
                        records: currentVisible.unanchoredOwn,
                        onDelete: { annotationId in
                            Task { @MainActor in
                                do {
                                    _ = try await session.deleteOwnAnnotation(id: annotationId)
                                } catch {
                                    Self.inkHostLogger.error("Failed to delete unanchored ink: \(error.localizedDescription, privacy: .public)")
                                }
                            }
                        },
                        onDismiss: { showUnanchoredInkSheet = false }
                    )
                }
            }
            .allowsHitTesting(isDrawModeActive)
        }
    }

    /// Computes the exact Readium content box excluding top/bottom and horizontal page margins.
    func currentInkContentBox(containerSize: CGSize) -> CGRect {
        let safe = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.safeAreaInsets }
            .first ?? .zero
        let insets = EdgeInsets(
            top: safe.top,
            leading: safe.left,
            bottom: safe.bottom,
            trailing: safe.right
        )
        let isCompactHeight = UITraitCollection.current.verticalSizeClass == .compact
        let isCompactWidth = UITraitCollection.current.horizontalSizeClass == .compact
        return InkContentBoxCalculator.contentBox(
            in: containerSize,
            safeAreaInsets: insets,
            isCompactHeight: isCompactHeight,
            isCompactWidth: isCompactWidth,
            lineFitExtra: 0,
            pageMarginsFactor: ReadiumEPUBReaderViewModel.defaultPageMargins
        )
    }

    /// Invalidates cached rendered page counts across all chapters when layout
    /// changes (rotation, viewport resize, font/typography change) and schedules
    /// a fresh measurement of the active spine WebView.
    func invalidateRenderedInkPagination() {
        inkRenderedPaginationByHref = [:]
        navCommander.onRefreshInkPagination?()
    }

    /// Resolves caller & teammate ink annotations visible on the current Readium
    /// rendered screen page (never treating publication positions as screen pages).
    func visibleInkForCurrentPage(
        session: InkDrawingSession,
        publication: ReadiumShared.Publication
    ) -> (
        own: [InkAnnotationRecord],
        teammate: [TeammateInkAnnotationRecord],
        unanchoredOwn: [InkAnnotationRecord]
    ) {
        guard let currentLocator = lastKnownReadiumLocator else {
            return ([], [], [])
        }
        let currentHref = InkAnchorBuilder.normalizeHref(currentLocator.href.string)
        let availableHrefs = publication.readingOrder.map { InkAnchorBuilder.normalizeHref($0.href) }
        let resolved = InkRenderedPagePagination.resolveCurrentPageAndSlices(
            currentHref: currentHref,
            locatorProgression: currentLocator.locations.progression,
            locatorPosition: currentLocator.locations.position,
            renderedMetricsByHref: inkRenderedPaginationByHref,
            publicationPositionsByHref: inkPublicationPositionsByHref
        )

        return session.visibleInk(
            currentHref: currentHref,
            currentPageIndex: resolved.currentPageIndex,
            availableHrefs: availableHrefs,
            pagesByHref: resolved.pagesByHref
        )
    }

    /// Loads caller + teammate ink annotations and seeds publication position metadata
    /// (used only to attach position ranges onto actual rendered screen-page slices).
    func loadInkForOpenPublication(_ publication: ReadiumShared.Publication) async {
        let persistence = sharedInkPersistence ?? PersistenceActor(modelContainer: modelContainer)
        let coordinator = shpindexSync
        let session = inkSession ?? InkDrawingSession(store: persistence) { [weak coordinator] in
            coordinator?.localInkDidChange()
        }
        inkSession = session
        do {
            try await session.loadAnnotations(
                bookFingerprintKey: fingerprint.canonicalKey,
                bookId: nil,
                fileSha256: fingerprint.contentSHA256
            )
        } catch {
            Self.inkHostLogger.error("Failed to load ink annotations: \(error.localizedDescription, privacy: .public)")
        }

        // Capture publication positions as metadata only (for §6 position disambiguation/fallback).
        // Actual page boundaries come from live rendered WebView metrics in `inkRenderedPaginationByHref`.
        let positionsByOrder = await publication.positionsByReadingOrder()
        if case .success(let groups) = positionsByOrder {
            var map: [String: [InkPublicationPosition]] = [:]
            for group in groups where !group.isEmpty {
                let href = InkAnchorBuilder.normalizeHref(group[0].href.string)
                let count = group.count
                var items: [InkPublicationPosition] = []
                items.reserveCapacity(count)
                for (index, locator) in group.enumerated() {
                    guard let pos = locator.locations.position, pos >= 1 else { continue }
                    let prog = locator.locations.progression ?? (Double(index) / Double(count))
                    items.append(InkPublicationPosition(position: pos, progression: prog))
                }
                if !items.isEmpty {
                    map[href] = items
                }
            }
            inkPublicationPositionsByHref = map
        }
        navCommander.onRefreshInkPagination?()
    }

    func reloadInkAnnotations() async {
        guard let session = inkSession else { return }
        do {
            try await session.loadAnnotations(
                bookFingerprintKey: fingerprint.canonicalKey,
                bookId: nil,
                fileSha256: fingerprint.contentSHA256
            )
        } catch {
            Self.inkHostLogger.error("Failed to reload ink annotations: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func handleInkDragChanged(
        point: CGPoint,
        contentBoxSize: CGSize,
        session: InkDrawingSession,
        visibleOwn: [InkAnnotationRecord]
    ) {
        switch session.tool {
        case .highlighter:
            if session.inProgressPoints.isEmpty {
                session.beginStroke(at: point, contentBoxSize: contentBoxSize)
            } else {
                session.continueStroke(to: point, contentBoxSize: contentBoxSize)
            }
        case .eraser:
            Task { @MainActor in
                do {
                    _ = try await session.continueErasing(
                        to: point,
                        contentBoxSize: contentBoxSize,
                        visibleOwnRecords: visibleOwn
                    )
                } catch {
                    Self.inkHostLogger.error("Ink erase failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    private func handleInkDragEnded(
        point: CGPoint,
        contentBoxSize: CGSize,
        session: InkDrawingSession,
        visibleOwn: [InkAnnotationRecord]
    ) {
        switch session.tool {
        case .highlighter:
            session.continueStroke(to: point, contentBoxSize: contentBoxSize)
            guard let readiumLocator = lastKnownReadiumLocator else {
                session.inProgressPoints = []
                return
            }
            // Capture and clear the completed stroke synchronously BEFORE launching
            // async persistence so a rapidly started next stroke is never merged or cleared.
            let capturedStroke: InkStroke?
            do {
                capturedStroke = try session.consumeInProgressStroke()
            } catch {
                Self.inkHostLogger.error("Ink stroke capture failed: \(error.localizedDescription, privacy: .public)")
                return
            }
            guard let newStroke = capturedStroke else { return }

            let calibratedPt = Double(settingsStore.calibrator.calibratedSize(
                forUnified: settingsStore.typography.fontSize,
                target: .epub
            ))
            let aspect = contentBoxSize.height > 0
                ? Double(contentBoxSize.width / contentBoxSize.height)
                : 0.65
            let clampedAspect = min(max(aspect, 0.11), 9.99)
            let clampedFont = min(max(calibratedPt, 1.0), InkConstants.maxFontSize)

            Task { @MainActor in
                do {
                    let anchor = try InkAnchorBuilder.makeAnchor(from: readiumLocator)
                    let layout = try InkLayout(
                        aspectRatio: clampedAspect,
                        fontSize: clampedFont,
                        layoutId: InkConstants.readiumLayoutId
                    )
                    _ = try await session.commitStroke(
                        newStroke,
                        pageAnchor: anchor,
                        layout: layout,
                        bookId: fingerprint.canonicalKey,
                        bookFingerprintKey: fingerprint.canonicalKey,
                        fileSha256: fingerprint.contentSHA256
                    )
                } catch {
                    Self.inkHostLogger.error("Ink stroke commit failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        case .eraser:
            Task { @MainActor in
                do {
                    _ = try await session.continueErasing(
                        to: point,
                        contentBoxSize: contentBoxSize,
                        visibleOwnRecords: visibleOwn
                    )
                } catch {
                    Self.inkHostLogger.error("Ink erase end failed: \(error.localizedDescription, privacy: .public)")
                }
                session.finishErasing()
            }
        }
    }
}
#endif
