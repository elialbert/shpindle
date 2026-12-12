// Purpose: Run a script on the visible chapter with a time limit (task 0058).
// A script sent before the chapter has loaded waits for the load. If Readium
// replaces that page view first (a web process crash, a reload on return from
// the background), the wait is never completed and cannot be cancelled.
//
// @coordinates-with: ReadiumReaderCoordinator+Restore.swift,
//   ReadiumReaderCoordinator+OpenRestore.swift, ReadiumReaderCoordinator+LineFit.swift

#if canImport(UIKit)
import Foundation
import QuartzCore
import ReadiumNavigator

extension ReadiumReaderCoordinator {
    /// The first answer wins: the script's, or none once the time is up.
    @MainActor
    private final class ScriptReply {
        private(set) var result: Result<Any, Error>?
        private var isDone = false
        private var waiter: CheckedContinuation<Void, Never>?

        func finish(_ result: Result<Any, Error>?) {
            guard !isDone else { return }
            isDone = true
            self.result = result
            waiter?.resume()
            waiter = nil
        }

        func wait() async {
            if !isDone { await withCheckedContinuation { waiter = $0 } }
        }
    }

    /// `evaluateJavaScript`, failing after `limit` and noting that it did.
    func evaluate(
        _ script: String, in navigator: EPUBNavigatorViewController,
        limit requestedLimit: UInt64 = 1_500_000_000
    ) async -> Result<Any, Error> {
        let trace = ReaderOpenTrace.performance ?? layoutPerformance
        let started = CACurrentMediaTime()
        defer { trace?.accumulate("scriptWall", ms: (CACurrentMediaTime() - started) * 1000) }
        let result = await evaluateWithoutNoting(script, in: navigator, limit: requestedLimit)
        unansweredScripts = result == nil ? unansweredScripts + 1 : 0
        return result ?? .failure(CancellationError())
    }

    /// The same time-limited script, leaving the reader's state alone: no
    /// unanswered count, no trace time. For observers (task 0127's reopen
    /// trace), whose scripts must not steer a restore. Nil when time ran out.
    func evaluateWithoutNoting(
        _ script: String, in navigator: EPUBNavigatorViewController,
        limit requestedLimit: UInt64 = 1_500_000_000
    ) async -> Result<Any, Error>? {
        var limit = requestedLimit
        #if DEBUG
        if let override = scriptLimitForTests { limit = override }
        #endif
        let reply = ScriptReply()
        let timer = Task { @MainActor in
            try? await Task.sleep(nanoseconds: limit)
            if !Task.isCancelled { reply.finish(nil) }
        }
        #if DEBUG
        let hangs = scriptHangsForTests?(script) == true
        let gate = scriptGateForTests
        #endif
        Task { @MainActor in
            #if DEBUG
            if hangs { try? await Task.sleep(nanoseconds: 3_600_000_000_000) }
            if let gate { await gate() }
            #endif
            let result = await navigator.evaluateJavaScript(script)
            timer.cancel()
            reply.finish(result)
        }
        await reply.wait()
        return reply.result
    }
}
#endif
