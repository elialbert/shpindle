// Purpose: Task 0088 — copying an empty log says so instead of looking like
// nothing happened, and leaves the pasteboard alone.

import Testing
@testable import Shpindle

@Suite("LogCopyFeedback — task 0088")
struct LogCopyFeedbackTests {

    @Test func emptyLog_copiesNothing_saysNoLines() {
        var written: [String] = []
        let result = LogCopyFeedback.copy("", lineCount: 0) { written.append($0) }
        #expect(result == .empty)
        #expect(written.isEmpty)
        #expect(result.title(idle: "Copy Logs", copied: "Logs Copied") == "No log lines yet")
    }

    @Test func headerOnlyLog_countsAsEmpty() {
        var written: [String] = []
        let result = LogCopyFeedback.copy("Shpindle diagnostics — 0 entries", lineCount: 0) {
            written.append($0)
        }
        #expect(result == .empty)
        #expect(written.isEmpty)
    }

    @Test func logWithLines_isCopied() {
        var written: [String] = []
        let result = LogCopyFeedback.copy("a\nb", lineCount: 2) { written.append($0) }
        #expect(result == .copied(lines: 2))
        #expect(written == ["a\nb"])
        #expect(result.title(idle: "Copy Logs", copied: "Logs Copied") == "Logs Copied (2 lines)")
    }

    @Test func idle_showsIdleTitle() {
        #expect(LogCopyFeedback.idle.title(idle: "Copy Logs", copied: "Logs Copied") == "Copy Logs")
    }
}

@MainActor
@Suite("CopyResetTimer — task 0113")
struct CopyResetTimerTests {
    @Test func secondRestartCancelsFirst_andGetsItsOwnFullDelay() async throws {
        let timer = CopyResetTimer(delay: .milliseconds(300))
        var fired = 0
        timer.restart { fired += 1 }
        try await Task.sleep(for: .milliseconds(150))
        let restarted = ContinuousClock.now
        timer.restart { fired += 1 }
        await timer.settled()
        #expect(fired == 1)
        #expect(ContinuousClock.now - restarted >= .milliseconds(290))
    }
}
