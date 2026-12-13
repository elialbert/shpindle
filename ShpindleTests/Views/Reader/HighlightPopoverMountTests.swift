// Task 0209: the reader's highlight coordinator is made after the first render
// (the PDF one once the document loads). Attaching the popover only when it
// exists swapped the view tree, so SwiftUI threw the reader content away and
// built it again: a second PDFView parsing a second PDFDocument on every open.
// The popover is now always attached and finds the coordinator when it comes.

import Foundation
import SwiftData
import SwiftUI
import Testing
import UIKit
@testable import Shpindle

@MainActor
@Suite("Highlight popover attach keeps the reader mounted")
struct HighlightPopoverMountTests {

    @Observable
    @MainActor
    final class Model {
        var mutating: (any HighlightMutating)?
        var bodies = 0
        var made = 0
    }

    struct Content: UIViewRepresentable {
        let model: Model
        func makeUIView(context: Context) -> UIView {
            model.made += 1
            return UIView()
        }
        func updateUIView(_ view: UIView, context: Context) {}
    }

    struct Host: View {
        let model: Model
        let container: ModelContainer
        var body: some View {
            let _ = model.bodies += 1
            Content(model: model)
                .unifiedHighlightPopoverPresenterIfAvailable(
                    modelContainer: container, bookFingerprintKey: "k",
                    mutating: model.mutating, theme: .default)
        }
    }

    @MainActor
    final class Mutating: HighlightMutating {
        var deleted: [UUID] = []
        func changeColor(highlightID: UUID, to color: String) async -> HighlightMutationOutcome { .notFound }
        func updateNote(highlightID: UUID, note: String?) async -> HighlightMutationOutcome { .notFound }
        func deleteHighlight(highlightID: UUID) async -> HighlightMutationOutcome {
            deleted.append(highlightID)
            return .notFound
        }
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            #expect(ContinuousClock.now < deadline, "timed out waiting for \(what)")
            guard ContinuousClock.now < deadline else { return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test("The coordinator arriving after the first render does not rebuild the content")
    func coordinatorArrivingLaterKeepsTheContent() async throws {
        let model = Model()
        let container = try PersistenceTestHelper.makeContainer()
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 300, height: 300)
        window.rootViewController = UIHostingController(rootView: Host(model: model, container: container))
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        try await waitUntil("the first render") { model.made == 1 }
        let bodies = model.bodies
        model.mutating = Mutating()
        try await waitUntil("the render with the coordinator") { model.bodies > bodies }
        window.layoutIfNeeded()
        #expect(model.made == 1)
    }

    @Test("The popover acts on the coordinator set after it was attached; with none it fails")
    func lateCoordinatorReceivesActions() async {
        let slot = LateHighlightMutating()
        let id = UUID()
        #expect(await slot.deleteHighlight(highlightID: id) == .failed)
        #expect(await slot.changeColor(highlightID: id, to: "pink") == .failed)
        #expect(await slot.updateNote(highlightID: id, note: "n") == .failed)

        let target = Mutating()
        slot.target = target
        #expect(await slot.deleteHighlight(highlightID: id) == .notFound)
        #expect(target.deleted == [id])
    }

    @Test("The slot does not keep a closed reader's coordinator alive")
    func slotHoldsTheCoordinatorWeakly() {
        let slot = LateHighlightMutating()
        var target: Mutating? = Mutating()
        slot.target = target
        target = nil
        #expect(slot.target == nil)
    }
}
