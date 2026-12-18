// Purpose: Tests for PDFReaderViewModel — open/close lifecycle, position persistence,
// session tracking integration, page tracking, pages/hr metrics, password flow, edge cases.
//
// @coordinates-with: PDFReaderViewModel.swift, MockPositionStore.swift

import Testing
import Foundation
@testable import Shpindle

// MARK: - Fixtures

private let pdfFingerprint = DocumentFingerprint(
    contentSHA256: "pdf_vm_test_sha256_000000000000000000000000000000000000000000",
    fileByteCount: 50000,
    format: .pdf
)

private let testURL = URL(fileURLWithPath: "/tmp/test.pdf")

// MARK: - Helpers

@MainActor
private func makeViewModel(
    fingerprint: DocumentFingerprint = pdfFingerprint,
    positionSaveDebounceNs: UInt64 = 2_000_000_000,
    sleep: @escaping DebounceSleep = DebounceSleeper.system
) -> (PDFReaderViewModel, MockPositionStore) {
    let positionStore = MockPositionStore()

    let vm = PDFReaderViewModel(
        bookFingerprint: fingerprint,
        positionStore: positionStore,
        deviceId: "test-device",
        positionSaveDebounceNs: positionSaveDebounceNs,
        positionSaveSleep: sleep
    )

    return (vm, positionStore)
}

// MARK: - Initial State

@Suite("PDFReaderViewModel - Initial State")
@MainActor
struct PDFReaderViewModelInitialStateTests {

    @Test("initial state has nil document and zero pages")
    func initialState() async {
        let (vm, _) = makeViewModel()

        #expect(vm.isLoading == false)
        #expect(vm.errorMessage == nil)
        #expect(vm.currentPageIndex == 0)
        #expect(vm.totalPages == 0)
        #expect(vm.isDocumentLoaded == false)
        #expect(vm.needsPassword == false)
    }
}

// MARK: - Open Lifecycle

@Suite("PDFReaderViewModel - Open")
@MainActor
struct PDFReaderViewModelOpenTests {

    @Test("open sets total pages and clears loading")
    func openSetsPages() async {
        let (vm, _) = makeViewModel()

        vm.documentDidLoad(totalPages: 10)

        #expect(vm.totalPages == 10)
        #expect(vm.currentPageIndex == 0)
        #expect(vm.isDocumentLoaded == true)
        #expect(vm.errorMessage == nil)
    }

    @Test("open restores saved page position")
    func openRestoresPosition() async {
        let (vm, positionStore) = makeViewModel()

        // Seed a saved position at page 5
        guard let savedLocator = LocatorFactory.pdf(
            fingerprint: pdfFingerprint,
            page: 5,
            totalProgression: 0.5
        ) else {
            Issue.record("Failed to create test locator")
            return
        }
        await positionStore.seed(
            bookFingerprintKey: pdfFingerprint.canonicalKey,
            locator: savedLocator
        )

        // Must load document before restoring position (clamping depends on totalPages)
        vm.documentDidLoad(totalPages: 10)
        let restored = await vm.restorePosition()
        #expect(restored == 5)
    }

    @Test("open restores position clamped to total pages")
    func openRestoresPositionClamped() async {
        let (vm, positionStore) = makeViewModel()

        // Seed a saved position beyond total pages
        guard let savedLocator = LocatorFactory.pdf(
            fingerprint: pdfFingerprint,
            page: 99,
            totalProgression: 0.99
        ) else {
            Issue.record("Failed to create test locator")
            return
        }
        await positionStore.seed(
            bookFingerprintKey: pdfFingerprint.canonicalKey,
            locator: savedLocator
        )

        vm.documentDidLoad(totalPages: 5)
        let restored = await vm.restorePosition()

        // Should clamp to last valid page (totalPages - 1 = 4)
        guard let restoredPage = restored else {
            Issue.record("Expected non-nil restored page")
            return
        }
        #expect(restoredPage <= 4)
    }

    @Test("open updates lastOpenedAt")
    func openUpdatesLastOpened() async {
        let (vm, positionStore) = makeViewModel()
        vm.documentDidLoad(totalPages: 10)

        await vm.updateLastOpened()

        let count = await positionStore.updateLastOpenedCallCount
        #expect(count == 1)
    }
}

// MARK: - Close Lifecycle

@Suite("PDFReaderViewModel - Close")
@MainActor
struct PDFReaderViewModelCloseTests {

    @Test("close saves final position")
    func closeSavesPosition() async {
        let (vm, positionStore) = makeViewModel()
        vm.documentDidLoad(totalPages: 10)

        vm.pageDidChange(to: 3)

        await vm.close()

        let saveCount = await positionStore.saveCallCount
        #expect(saveCount >= 1)
    }
}

// MARK: - Page Navigation

@Suite("PDFReaderViewModel - Page Navigation")
@MainActor
struct PDFReaderViewModelPageTests {

    @Test("pageDidChange updates current page index")
    func pageDidChangeUpdatesState() async {
        let (vm, _) = makeViewModel()
        vm.documentDidLoad(totalPages: 10)

        vm.pageDidChange(to: 5)

        #expect(vm.currentPageIndex == 5)
    }

    @Test("pageDidChange clamps negative index to 0")
    func pageDidChangeClampsNegative() async {
        let (vm, _) = makeViewModel()
        vm.documentDidLoad(totalPages: 10)

        vm.pageDidChange(to: -1)

        #expect(vm.currentPageIndex == 0)
    }

    @Test("pageDidChange clamps beyond total pages")
    func pageDidChangeClampsBeyondTotal() async {
        let (vm, _) = makeViewModel()
        vm.documentDidLoad(totalPages: 5)

        vm.pageDidChange(to: 99)

        #expect(vm.currentPageIndex == 4) // 0-based: max is totalPages - 1
    }

    @Test("totalProgression computes correctly at midpoint")
    func totalProgressionMidpoint() async {
        let (vm, _) = makeViewModel()
        vm.documentDidLoad(totalPages: 10)

        vm.pageDidChange(to: 5)

        guard let progression = vm.totalProgression else {
            Issue.record("Expected non-nil totalProgression")
            return
        }
        // 5 / max(10 - 1, 1) ≈ 0.556
        #expect(progression > 0.50)
        #expect(progression < 0.60)
    }

    @Test("totalProgression is 0 at first page")
    func totalProgressionAtStart() async {
        let (vm, _) = makeViewModel()
        vm.documentDidLoad(totalPages: 10)

        #expect(vm.totalProgression == 0.0)
    }

    @Test("totalProgression is nil for empty PDF")
    func totalProgressionEmpty() async {
        let (vm, _) = makeViewModel()
        vm.documentDidLoad(totalPages: 0)

        #expect(vm.totalProgression == nil)
    }

    @Test("page indicator string shows correct format")
    func pageIndicatorString() async {
        let (vm, _) = makeViewModel()
        vm.documentDidLoad(totalPages: 10)

        vm.pageDidChange(to: 3)

        #expect(vm.pageIndicator == "4 / 10") // 1-based display
    }
}

// MARK: - Password Flow

@Suite("PDFReaderViewModel - Password")
@MainActor
struct PDFReaderViewModelPasswordTests {

    @Test("needsPassword is set when document is locked")
    func lockedDocumentSetsNeedsPassword() async {
        let (vm, _) = makeViewModel()

        vm.documentNeedsPassword()

        #expect(vm.needsPassword == true)
        #expect(vm.isDocumentLoaded == false)
    }

    @Test("submitPassword clears needsPassword on success")
    func submitPasswordSuccess() async {
        let (vm, _) = makeViewModel()
        vm.documentNeedsPassword()

        vm.passwordAccepted(totalPages: 10)

        #expect(vm.needsPassword == false)
        #expect(vm.totalPages == 10)
        #expect(vm.isDocumentLoaded == true)
    }

    @Test("passwordRejected keeps needsPassword true")
    func passwordRejected() async {
        let (vm, _) = makeViewModel()
        vm.documentNeedsPassword()

        vm.passwordRejected()

        #expect(vm.needsPassword == true)
        #expect(vm.errorMessage != nil)
    }

    @Test("a rejected password shows no full-screen error overlay (the prompt stays usable)")
    func rejectedPasswordShowsNoErrorOverlay() async {
        let (vm, _) = makeViewModel()
        vm.documentNeedsPassword()

        vm.passwordRejected()

        #expect(vm.showsErrorOverlay == false)
    }

    @Test("a load failure still shows the error overlay")
    func loadFailureShowsErrorOverlay() async {
        let (vm, _) = makeViewModel()

        vm.documentDidFailToLoad(error: "Could not open")

        #expect(vm.showsErrorOverlay == true)
    }
}

// MARK: - Edge Cases

@Suite("PDFReaderViewModel - Edge Cases")
@MainActor
struct PDFReaderViewModelEdgeCaseTests {

    @Test("single page PDF works correctly")
    func singlePagePDF() async {
        let (vm, _) = makeViewModel()
        vm.documentDidLoad(totalPages: 1)

        vm.pageDidChange(to: 0)

        #expect(vm.currentPageIndex == 0)
        #expect(vm.totalPages == 1)
        #expect(vm.pageIndicator == "1 / 1")
    }

    @Test("empty PDF (0 pages) handles gracefully")
    func emptyPDF() async {
        let (vm, _) = makeViewModel()
        vm.documentDidLoad(totalPages: 0)

        #expect(vm.totalPages == 0)
        #expect(vm.totalProgression == nil)
        #expect(vm.pageIndicator == "0 / 0")
    }

    @Test("close without open is safe")
    func closeWithoutOpen() async {
        let (vm, _) = makeViewModel()

        // Should not crash
        await vm.close()

        #expect(vm.errorMessage == nil)
    }

    @Test("pageDidChange before documentDidLoad is safe")
    func pageChangeBeforeLoad() async {
        let (vm, _) = makeViewModel()

        // Should not crash, should be ignored
        vm.pageDidChange(to: 5)

        #expect(vm.currentPageIndex == 0)
    }

    @Test("rapid page changes don't crash")
    func rapidPageChanges() async {
        let (vm, _) = makeViewModel()
        vm.documentDidLoad(totalPages: 100)

        for i in 0..<100 {
            vm.pageDidChange(to: i)
        }

        #expect(vm.currentPageIndex >= 0)
    }

    @Test("locator construction uses page field")
    func locatorUsesPageField() async {
        let (vm, _) = makeViewModel()
        vm.documentDidLoad(totalPages: 10)

        vm.pageDidChange(to: 7)

        let locator = vm.makeCurrentLocator()
        #expect(locator.page == 7)
        #expect(locator.totalProgression != nil)
        #expect(locator.charOffsetUTF16 == nil)
        #expect(locator.href == nil)
    }

}

// MARK: - Position Service Integration (WI-008a)

@Suite("PDFReaderViewModel - Position Service")
@MainActor
struct PDFReaderViewModelPositionServiceTests {

    @Test("pageDidChange triggers debounced save via position service")
    func pageDidChangeTriggersScheduledSave() async {
        let clock = ManualSleeper()
        let (vm, positionStore) = makeViewModel(positionSaveDebounceNs: 2_000_000_000, sleep: clock.sleep)
        vm.documentDidLoad(totalPages: 10)

        vm.pageDidChange(to: 5)
        await clock.waitUntilSleeping()
        #expect(await positionStore.saveCallCount == 0)   // not before the debounce elapses
        await clock.fireAll()
        await pollUntil { await positionStore.saveCallCount >= 1 }

        let saveCount = await positionStore.saveCallCount
        #expect(saveCount >= 1)
        let saved = await positionStore.position(forKey: pdfFingerprint.canonicalKey)
        #expect(saved?.page == 5)
    }

    @Test("close saves position immediately via position service")
    func closeSavesViaPositionService() async {
        let (vm, positionStore) = makeViewModel(positionSaveDebounceNs: 500_000_000)
        vm.documentDidLoad(totalPages: 10)

        vm.pageDidChange(to: 7)
        await vm.close()

        // close() uses saveNow — save must be complete after await
        let saveCount = await positionStore.saveCallCount
        #expect(saveCount >= 1)
        let saved = await positionStore.position(forKey: pdfFingerprint.canonicalKey)
        #expect(saved?.page == 7)
    }

    @Test("onBackground saves position immediately via position service")
    func onBackgroundSavesViaPositionService() async {
        let (vm, positionStore) = makeViewModel(positionSaveDebounceNs: 500_000_000)
        vm.documentDidLoad(totalPages: 10)

        vm.pageDidChange(to: 3)
        await vm.onBackground()

        let saveCount = await positionStore.saveCallCount
        #expect(saveCount >= 1)
        let saved = await positionStore.position(forKey: pdfFingerprint.canonicalKey)
        #expect(saved?.page == 3)
    }

    @Test("rapid page changes coalesce saves")
    func rapidPageChangesCoalesceSaves() async {
        let clock = ManualSleeper()
        let (vm, positionStore) = makeViewModel(positionSaveDebounceNs: 100_000_000, sleep: clock.sleep)
        vm.documentDidLoad(totalPages: 100)

        // Rapid page changes — only the last should persist via debounce
        for i in 0..<10 {
            vm.pageDidChange(to: i)
        }

        await clock.waitUntilSleeping()
        await clock.fireAll()
        await pollUntil { await positionStore.saveCallCount >= 1 }

        let saveCount = await positionStore.saveCallCount
        #expect(saveCount == 1)
        let saved = await positionStore.position(forKey: pdfFingerprint.canonicalKey)
        #expect(saved?.page == 9)
    }
}

// MARK: - Locator Construction

@Suite("PDFReaderViewModel - Locator")
@MainActor
struct PDFReaderViewModelLocatorTests {

    @Test("locator has correct totalProgression")
    func locatorTotalProgression() async {
        let (vm, _) = makeViewModel()
        vm.documentDidLoad(totalPages: 20)

        vm.pageDidChange(to: 10)

        let locator = vm.makeCurrentLocator()
        #expect(locator.page == 10)

        guard let tp = locator.totalProgression else {
            Issue.record("Expected non-nil totalProgression")
            return
        }
        // 10 / max(20 - 1, 1) ≈ 0.526
        let expected = 10.0 / 19.0
        #expect(abs(tp - expected) < 0.001)
    }

    @Test("locator at page 0 has totalProgression 0")
    func locatorFirstPage() async {
        let (vm, _) = makeViewModel()
        vm.documentDidLoad(totalPages: 10)

        let locator = vm.makeCurrentLocator()
        #expect(locator.page == 0)
        #expect(locator.totalProgression == 0.0)
    }

    @Test("locator for empty PDF has page 0 and nil totalProgression")
    func locatorEmptyPDF() async {
        let (vm, _) = makeViewModel()
        vm.documentDidLoad(totalPages: 0)

        let locator = vm.makeCurrentLocator()
        #expect(locator.page == 0)
        #expect(locator.totalProgression == nil)
    }
}

// MARK: - Open Position Settling (task 0082)

/// The page is shown before its saved position may have loaded. Until the
/// position lands, or the reader moves, the opening page is a placeholder.
@Suite("PDFReaderViewModel - Open position settling")
@MainActor
struct PDFReaderViewModelOpenSettlingTests {

    private func seedPage(_ page: Int, in store: MockPositionStore) async {
        guard let locator = LocatorFactory.pdf(
            fingerprint: pdfFingerprint, page: page, totalProgression: 0.5
        ) else {
            Issue.record("Failed to create test locator")
            return
        }
        await store.seed(bookFingerprintKey: pdfFingerprint.canonicalKey, locator: locator)
    }

    @Test("closing before the saved position lands keeps the saved position")
    func closeBeforeRestoreKeepsSavedPosition() async {
        let (vm, store) = makeViewModel()
        await seedPage(5, in: store)
        vm.documentDidLoad(totalPages: 10)
        vm.pageDidChange(to: 0) // PDFKit reporting the opening page

        await vm.close()

        #expect(await store.saveCallCount == 0)
        let saved = await store.position(forKey: pdfFingerprint.canonicalKey)
        #expect(saved?.page == 5)
    }

    @Test("backgrounding before the saved position lands keeps the saved position")
    func backgroundBeforeRestoreKeepsSavedPosition() async {
        let clock = ManualSleeper()
        let (vm, store) = makeViewModel(positionSaveDebounceNs: 10_000_000, sleep: clock.sleep)
        await seedPage(5, in: store)
        vm.documentDidLoad(totalPages: 10)
        vm.pageDidChange(to: 0)
        // A debounced save would exist right now; keep it so we can finish it.
        let stray = vm.pendingPositionSaveForTests

        await vm.onBackground()
        if let stray {
            // Wait until it has armed (unless background already cancelled it),
            // so fireAll can't miss it.
            if !stray.isCancelled { await clock.waitUntilSleeping() }
            await clock.fireAll()   // the debounce elapses...
            await stray.value       // ...and its write completes before we read
        }

        let saved = await store.position(forKey: pdfFingerprint.canonicalKey)
        #expect(saved?.page == 5)
    }

    @Test("a page the reader moved to before the restore is saved on close")
    func readerMoveBeforeRestoreIsSaved() async {
        let (vm, store) = makeViewModel()
        await seedPage(5, in: store)
        vm.documentDidLoad(totalPages: 10)
        vm.pageDidChange(to: 2)

        await vm.close()

        let saved = await store.position(forKey: pdfFingerprint.canonicalKey)
        #expect(saved?.page == 2)
    }

    @Test("a restore landing after the reader moved does not move them back")
    func lateRestoreDoesNotJump() async {
        let (vm, store) = makeViewModel()
        await seedPage(5, in: store)
        vm.documentDidLoad(totalPages: 10)
        vm.pageDidChange(to: 2)

        let restored = await vm.restorePosition()

        #expect(restored == nil)
        #expect(vm.currentPageIndex == 2)
    }

    @Test("once restored, closing saves the restored page")
    func closeAfterRestoreSaves() async {
        let (vm, store) = makeViewModel()
        await seedPage(5, in: store)
        vm.documentDidLoad(totalPages: 10)
        _ = await vm.restorePosition()

        await vm.close()

        #expect(await store.saveCallCount == 1)
        let saved = await store.position(forKey: pdfFingerprint.canonicalKey)
        #expect(saved?.page == 5)
    }
}
