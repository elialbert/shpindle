import Testing
import Foundation
import MediaPlayer
import ObjectiveC
import UIKit
@testable import Shpindle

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

    /// Calls the closure `commandHandler` returns (what MediaPlayer invokes) off the
    /// main thread, and waits for the handler's effect on the MainActor.
    /// Nonisolated, so the global-queue closure is not main-actor isolated.
    /// `MPRemoteCommandEvent.init()` raises; the handler ignores the event, so an allocated one will do.
    nonisolated private static func event() -> MPRemoteCommandEvent {
        class_createInstance(MPRemoteCommandEvent.self, 0) as! MPRemoteCommandEvent
    }

    nonisolated private static func callOffMain(
        _ closure: @escaping @Sendable (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus
    ) async -> MPRemoteCommandHandlerStatus {
        await withCheckedContinuation { (k: CheckedContinuation<MPRemoteCommandHandlerStatus, Never>) in
            DispatchQueue.global().async {
                precondition(!Thread.isMainThread)
                k.resume(returning: closure(Self.event()))
            }
        }
    }

    @MainActor @Test func commandHandlerRunsTheHandlerOnMainWhenCalledOffMainQueue() async {
        let ran = HandlerRan()
        let closure = SystemRemoteCommandRegistrar.commandHandler {
            #expect(Thread.isMainThread)
            ran.fire()
            return .success
        }
        let status = await Self.callOffMain(closure)
        #expect(status == .success)
        await ran.wait()
        #expect(ran.count == 1)
    }
}

/// Main-actor flag the handler sets; `wait` suspends until it has run.
@MainActor
private final class HandlerRan {
    private(set) var count = 0
    private var waiter: CheckedContinuation<Void, Never>?
    func fire() {
        count += 1
        waiter?.resume()
        waiter = nil
    }
    func wait() async {
        if count > 0 { return }
        await withCheckedContinuation { waiter = $0 }
    }
}
