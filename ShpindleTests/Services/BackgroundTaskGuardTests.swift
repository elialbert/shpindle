import Testing
import UIKit
@testable import Shpindle

/// Task 92 review P2-A: a background task that waits on a sync must end exactly
/// once, whether the work finishes first or iOS expires it first.
@MainActor
struct BackgroundTaskGuardTests {
    final class Recorder {
        var expire: (@MainActor @Sendable () -> Void)?
        var ended: [UIBackgroundTaskIdentifier] = []
    }

    private func make(id: Int = 7) -> (BackgroundTaskGuard, Recorder) {
        let recorder = Recorder()
        let guardian = BackgroundTaskGuard(
            name: "test",
            begin: { _, handler in
                recorder.expire = handler
                return UIBackgroundTaskIdentifier(rawValue: id)
            },
            end: { recorder.ended.append($0) }
        )
        return (guardian, recorder)
    }

    @Test func workFinishingEndsTheTaskOnce() {
        let (guardian, recorder) = make()
        guardian.end()
        guardian.end()
        recorder.expire?()
        #expect(recorder.ended == [UIBackgroundTaskIdentifier(rawValue: 7)])
    }

    @Test func expiryEndsTheTaskOnceAndLaterEndIsANoOp() {
        let (guardian, recorder) = make()
        #expect(recorder.expire != nil)
        recorder.expire?()
        recorder.expire?()
        guardian.end()
        #expect(recorder.ended == [UIBackgroundTaskIdentifier(rawValue: 7)])
    }

    @Test func invalidIdIsNeverEnded() {
        let (guardian, recorder) = make(id: UIBackgroundTaskIdentifier.invalid.rawValue)
        guardian.end()
        recorder.expire?()
        #expect(recorder.ended.isEmpty)
    }
}
