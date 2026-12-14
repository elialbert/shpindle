// Purpose: Task 0205/0214 — what a cold launch that reopens the book left open
// shows until the reader is up: the reader theme's colour and, when one is
// stored and still matches, the picture of the page that was left, at the
// place the reader drew it. So the app's first frame already shows the page
// (task 0214), not a blank cover between iOS's saved picture and the page.
//
// Key decisions:
// - Drawn above the library's low-light dimmer: the reader's own background
//   is not dimmed, and the picture already holds its own dimming (re-dimmed by
//   `redim` when it was taken brighter than now).
// - A window of another size than the picture's (rotated since) shows the
//   colour only; the reader checks the picture again for its own size. The
//   rotation re-renders the cover (its GeometryReader), so the check runs again.
//
// @coordinates-with: LibraryView.swift, OpenSnapshotRestore.swift

#if canImport(UIKit)
import SwiftUI
import UIKit

struct LibraryRestoreCover: View {
    let theme: ReaderThemeV2
    var source = OpenSnapshotLaunchPicture.shared

    var body: some View {
        GeometryReader { proxy in
            // The window, not `proxy.size`: the first layout pass reports 0x0 here.
            let window = OpenSnapshotOverlay.windowSize
            let shown = source.picture.flatMap { $0.placement.fits(window: window) ? $0 : nil }
            ZStack(alignment: .topLeading) {
                Color(uiColor: theme.backgroundColor)
                if let shown {
                    let origin = proxy.frame(in: .global).origin
                    Image(uiImage: shown.image)
                        .resizable()
                        .frame(width: CGFloat(shown.key.width), height: CGFloat(shown.key.height))
                        .overlay { Color.black.opacity(shown.redim) }
                        .offset(x: shown.placement.x - origin.x, y: shown.placement.y - origin.y)
                        .accessibilityHidden(true)
                }
            }
            .onAppear {
                OpenRestoreTimeline.coverShown(picture: shown != nil)
                #if DEBUG
                ReaderRenderRecorder.restoreCover(picture: shown != nil)
                #endif
            }
        }
        .ignoresSafeArea()
        .accessibilityIdentifier("libraryRestoreCover")
    }
}
#endif
