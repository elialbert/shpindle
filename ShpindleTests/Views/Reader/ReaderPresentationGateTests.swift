// Purpose: Task 0228. `ReaderPresentationGate` says a controller covers the
// reader while a sheet is up over it and while that sheet is still animating
// away (the window in which a note's Save let a swipe through to the page), and
// nothing once it is gone or when the reader is itself the frontmost controller.

#if canImport(UIKit)
import Testing
import UIKit
@testable import Shpindle

@Suite("ReaderPresentationGate")
@MainActor
struct ReaderPresentationGateTests {

    private func makeReader() -> (window: UIWindow, root: UIViewController, page: UIView) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        let root = UIViewController()
        let page = UIView(frame: root.view.bounds)
        root.view.addSubview(page)
        window.rootViewController = root
        window.makeKeyAndVisible()
        return (window, root, page)
    }

    private func present(_ sheet: UIViewController, from presenter: UIViewController) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            presenter.present(sheet, animated: false) { done.resume() }
        }
    }

    private func dismiss(_ presenter: UIViewController, animated: Bool) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            presenter.dismiss(animated: animated) { done.resume() }
        }
    }

    @Test func nothingPresentedLeavesThePageUncovered() {
        let reader = makeReader()
        defer { reader.window.isHidden = true }
        #expect(ReaderPresentationGate.coveringController(of: reader.page) == nil)
    }

    @Test func aViewOutsideAnyWindowIsNotCovered() {
        #expect(ReaderPresentationGate.coveringController(of: UIView()) == nil)
    }

    @Test func aSheetCoversThePageUntilItsDismissalHasFinished() async {
        let reader = makeReader()
        defer { reader.window.isHidden = true }
        let sheet = UIViewController()
        sheet.modalPresentationStyle = .pageSheet
        await present(sheet, from: reader.root)
        #expect(ReaderPresentationGate.coveringController(of: reader.page) === sheet)

        // The note sheet's Save: the dismissal is animating, the sheet still covers.
        let (dismissed, finish) = AsyncStream.makeStream(of: Never.self)
        reader.root.dismiss(animated: true) { finish.finish() }
        #expect(sheet.isBeingDismissed)
        #expect(ReaderPresentationGate.coveringController(of: reader.page) === sheet)

        for await _ in dismissed {}
        #expect(ReaderPresentationGate.coveringController(of: reader.page) == nil)
    }

    @Test func theTopmostOfStackedPresentationsIsTheCover() async {
        let reader = makeReader()
        defer { reader.window.isHidden = true }
        let first = UIViewController()
        let second = UIViewController()
        await present(first, from: reader.root)
        await present(second, from: first)
        #expect(ReaderPresentationGate.coveringController(of: reader.page) === second)
        await dismiss(reader.root, animated: false)
    }

    @Test func aReaderThatIsItselfPresentedIsNotCoveredByItsOwnController() async {
        let reader = makeReader()
        defer { reader.window.isHidden = true }
        let cover = UIViewController()
        cover.modalPresentationStyle = .fullScreen
        let page = UIView(frame: cover.view.bounds)
        cover.view.addSubview(page)
        await present(cover, from: reader.root)
        #expect(ReaderPresentationGate.coveringController(of: page) == nil)

        let sheet = UIViewController()
        await present(sheet, from: cover)
        #expect(ReaderPresentationGate.coveringController(of: page) === sheet)
        await dismiss(reader.root, animated: false)
    }
}
#endif
