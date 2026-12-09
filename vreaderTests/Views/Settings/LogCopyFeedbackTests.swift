// Purpose: Task 0088 — copying an empty log says so instead of looking like
// nothing happened, and leaves the pasteboard alone.

import Testing
@testable import vreader

@Suite("LogCopyFeedback — task 0088")
struct LogCopyFeedbackTests {

    @Test func emptyLog_copiesNothing_saysNoLines() {
        var written: [String] = []
        let result = LogCopyFeedback.copy("", hasLines: false) { written.append($0) }
        #expect(result == .empty)
        #expect(written.isEmpty)
        #expect(result.title(idle: "Copy Logs", copied: "Logs Copied") == "No log lines yet")
    }

    @Test func headerOnlyLog_countsAsEmpty() {
        var written: [String] = []
        let result = LogCopyFeedback.copy("vreader diagnostics — 0 entries", hasLines: false) {
            written.append($0)
        }
        #expect(result == .empty)
        #expect(written.isEmpty)
    }

    @Test func logWithLines_isCopied() {
        var written: [String] = []
        let result = LogCopyFeedback.copy("a\nb", hasLines: true) { written.append($0) }
        #expect(result == .copied)
        #expect(written == ["a\nb"])
        #expect(result.title(idle: "Copy Logs", copied: "Logs Copied") == "Logs Copied")
    }

    @Test func idle_showsIdleTitle() {
        #expect(LogCopyFeedback.idle.title(idle: "Copy Logs", copied: "Logs Copied") == "Copy Logs")
    }
}
