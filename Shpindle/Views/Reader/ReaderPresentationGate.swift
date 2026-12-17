// Purpose: Task 0228. Tells the reader's own gestures (page-turn swipe, page
// taps) whether another view controller is presented over the page, including
// while it is still animating away.
//
// Key decisions:
// - A sheet's dismissal animation lets touches through to the page under it
//   before the sheet is gone (prod telemetry 0228: a backward swipe began on the
//   reader in the same few ms as a note sheet's Save). `presentedViewController` stays set
//   until the dismissal completes, so "is the reader's view inside the topmost
//   presented controller" covers both the presented and the dismissing state.
// - Walks from the window's root, not from the reader's controller, so a sheet
//   SwiftUI presents from any ancestor (or above another presentation) counts.
//
// @coordinates-with ReadiumEPUBHost+Navigation.swift, ReadiumReaderCoordinator+ImageViewer.swift

#if canImport(UIKit)
import UIKit

enum ReaderPresentationGate {
    /// The controller presented over `view` (the topmost one), or nil when the
    /// view is frontmost or not in a window.
    @MainActor
    static func coveringController(of view: UIView) -> UIViewController? {
        guard let window = view.window, var top = window.rootViewController else { return nil }
        while let next = top.presentedViewController { top = next }
        guard top !== window.rootViewController else { return nil }
        if top.isViewLoaded, view.isDescendant(of: top.view) { return nil }
        return top
    }
}
#endif
