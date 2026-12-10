import Testing
import Foundation
import MediaPlayer
import UIKit
@testable import vreader

/// MediaPlayer invokes artwork and remote-command closures on its own queue.
/// Closures that inherited @MainActor trapped there (hotfix 0124).
@Suite struct TTSArtworkIsolationTests {
    private func makeImage() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { c in
            UIColor.red.setFill(); c.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
    }

    @Test func artworkImageCallableOffMainQueue() async {
        let art = TTSRemoteController.artwork(for: makeImage())
        let size = await withCheckedContinuation { (k: CheckedContinuation<CGSize, Never>) in
            DispatchQueue.global().async { k.resume(returning: art.image(at: CGSize(width: 8, height: 8))?.size ?? .zero) }
        }
        #expect(size.width > 0)
    }

    @Test func infoArtworkCallableOffMainQueue() async {
        let meta = TTSNowPlayingMetadata(bookTitle: "B", author: nil, cover: nil)
        let info = TTSRemoteController.info(metadata: meta, chapter: nil, playing: true, cover: makeImage())
        let art = info[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork
        #expect(art != nil)
        let ok = await withCheckedContinuation { (k: CheckedContinuation<Bool, Never>) in
            DispatchQueue.global().async { k.resume(returning: art?.image(at: CGSize(width: 8, height: 8)) != nil) }
        }
        #expect(ok)
    }

    @Test func commandHandlerCallableOffMainQueue() async {
                let status = await withCheckedContinuation { (k: CheckedContinuation<MPRemoteCommandHandlerStatus, Never>) in
            DispatchQueue.global().async { k.resume(returning: SystemRemoteCommandRegistrar.dispatch { .success }) }
        }
        #expect(status == .success)
    }
}
