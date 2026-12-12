// Purpose: The optional "Haptic on page turn" tap (task 0062). Readers report
// turns here; this decides whether to buzz.
//
// Key decisions:
// - A light impact gives a more distinct tap than the original soft impact.
// - Callers report only turns the reader asked for and kept. Jumps and
//   restores never come here.
// - Generator calls run on a later main-actor turn, never inside the page
//   turn that reported them.
// - Nothing touches UIKit while the setting is off.
//
// @coordinates-with PageTurnDriver.swift, PDFReaderContainerView.swift,
//   ReadiumNavigatorRepresentable.swift

#if canImport(UIKit)
import UIKit

@MainActor
protocol PageTurnHapticSink: AnyObject {
    func prepare()
    func tap()
}

@MainActor
final class ImpactPageTurnHapticSink: PageTurnHapticSink {
    static let intensity: CGFloat = 0.65
    private lazy var generator = UIImpactFeedbackGenerator(style: .light)

    func prepare() { generator.prepare() }
    func tap() { generator.impactOccurred(intensity: Self.intensity) }
}

/// One per reader, so each keeps its own generator.
@MainActor
final class PageTurnHaptic {
    private let settingsStore: ReaderSettingsStore?
    private let sink: any PageTurnHapticSink
    private let schedule: @MainActor (@escaping @MainActor () -> Void) -> Void

    init(
        settingsStore: ReaderSettingsStore? = nil,
        sink: any PageTurnHapticSink = ImpactPageTurnHapticSink(),
        schedule: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void = { work in
            Task { @MainActor in work() }
        }
    ) {
        self.settingsStore = settingsStore
        self.sink = sink
        self.schedule = schedule
    }

    /// A turn was requested: warm the generator so the tap is not late.
    func turnStarted() {
        guard settingsStore?.hapticOnPageTurn == true else { return }
        schedule { [sink] in sink.prepare() }
    }

    func turnCompleted() {
        guard settingsStore?.hapticOnPageTurn == true else { return }
        schedule { [sink] in sink.tap() }
    }

    /// A user turn on a page-indexed reader (PDF), which moves at once. No tap
    /// when the page did not change (first or last page).
    func turn(_ navigator: BasePageNavigator, enabled: Bool, _ move: (BasePageNavigator) -> Void) {
        if enabled { schedule { [sink] in sink.prepare() } }
        let before = navigator.currentPage
        move(navigator)
        if enabled, navigator.currentPage != before { schedule { [sink] in sink.tap() } }
    }
}
#endif
