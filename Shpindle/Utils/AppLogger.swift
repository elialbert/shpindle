/// Centralized Logger instances for structured logging via os_log.
/// Use these instead of print() so logs are captured by `simctl log stream`.
///
/// Usage:
///   AppLogger.reader.debug("chapter loaded: \(index)")
///   AppLogger.epub.error("JS eval failed: \(error)")
///
/// Filter in terminal:
///   xcrun simctl spawn booted log stream --predicate 'subsystem == "com.elialbert.shpindle"'
///   xcrun simctl spawn booted log stream --predicate 'subsystem == "com.elialbert.shpindle" AND category == "reader"'

import OSLog

enum AppLogger {
    static let reader = TailLogger(subsystem: "com.elialbert.shpindle", category: "reader")
    static let epub = TailLogger(subsystem: "com.elialbert.shpindle", category: "epub")
    static let pdf = TailLogger(subsystem: "com.elialbert.shpindle", category: "pdf")
    static let search = TailLogger(subsystem: "com.elialbert.shpindle", category: "search")
    static let importer = TailLogger(subsystem: "com.elialbert.shpindle", category: "importer")
    static let persistence = TailLogger(subsystem: "com.elialbert.shpindle", category: "persistence")
    static let tts = TailLogger(subsystem: "com.elialbert.shpindle", category: "tts")
    static let general = TailLogger(subsystem: "com.elialbert.shpindle", category: "general")
}
