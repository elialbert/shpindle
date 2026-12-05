// Purpose: View modifier bundling the legacy EPUB reader's bilingual hooks —
// the lazy VM construction, the More-menu toggle, the
// `.readerBilingualDidChange` / prefetch / re-translate observers, and the
// first-enable setup sheet. Encapsulates the modifier graph so the
// `EPUBReaderContainerView` body stays under SwiftUI's type-inference budget.
//
// Task 0001: moved out of the deleted `EPUBReaderContainerView+ContinuousBilingual.swift`
// (EPUB scroll mode / the #71 continuous-scroll stitch was removed), minus the
// per-section materialize / evict observers that only the stitch used.
//
// @coordinates-with: EPUBReaderContainerView+Bilingual.swift,
//   ReaderNotifications.swift

#if canImport(UIKit)
import SwiftUI

struct EPUBBilingualSurfacesModifier: ViewModifier {
    let bookFingerprintKey: String
    let spineCount: Int?
    let ensureViewModel: () -> Void
    let onMoreBilingualToggle: () -> Void
    let onBilingualDidChange: () -> Void
    /// Feature #77 WI-4: the prefetch-state bus — drives the inline loading
    /// shimmer as the in-flight unit set changes (the FULL set is carried).
    let onPrefetchDidChange: (Set<TranslationUnitID>) -> Void
    /// Feature #56 WI-15: routes a re-translate result to the format's
    /// bilingual VM so the open chapter re-renders without waiting for the
    /// next prefetch trigger.
    let onReTranslateApplied: (TranslationUnitID, [String]) -> Void
    @Binding var showSetupSheet: Bool
    let sheetView: () -> AnyView
    /// Feature #99 WI-4 (Gate-4 r1 High): every dismissal path — incl.
    /// swipe-down — funnels through the host's mode-aware teardown.
    let onSheetDismiss: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: spineCount) { _, _ in ensureViewModel() }
            .onReceive(
                NotificationCenter.default.publisher(for: .readerMoreBilingual)
            ) { _ in onMoreBilingualToggle() }
            .onReceive(
                NotificationCenter.default.publisher(for: .readerBilingualDidChange)
            ) { notification in
                let key = notification.userInfo?["fingerprintKey"] as? String
                guard key == bookFingerprintKey else { return }
                onBilingualDidChange()
            }
            // Feature #77 WI-4: the prefetch-state bus drives the inline loading
            // shimmer for the legacy EPUB engine (override-off path).
            .onReceive(
                NotificationCenter.default.publisher(for: .readerBilingualPrefetchDidChange)
            ) { notification in
                let key = notification.userInfo?["fingerprintKey"] as? String
                guard key == bookFingerprintKey else { return }
                let inFlight = notification.userInfo?["inFlightUnits"]
                    as? Set<TranslationUnitID> ?? []
                onPrefetchDidChange(inFlight)
            }
            .onReceive(
                NotificationCenter.default.publisher(for: .readerBilingualReTranslateApplied)
            ) { notification in
                guard let info = notification.userInfo,
                      info["fingerprintKey"] as? String == bookFingerprintKey,
                      let unit = info["unit"] as? TranslationUnitID,
                      let segments = info["segments"] as? [String]
                else { return }
                onReTranslateApplied(unit, segments)
            }
            .sheet(isPresented: $showSetupSheet,
                   onDismiss: onSheetDismiss) { sheetView() }
    }
}
#endif
