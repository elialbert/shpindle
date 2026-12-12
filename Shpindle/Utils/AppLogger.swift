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
    static let reader = Logger(subsystem: "com.elialbert.shpindle", category: "reader")
    static let epub = Logger(subsystem: "com.elialbert.shpindle", category: "epub")
    static let pdf = Logger(subsystem: "com.elialbert.shpindle", category: "pdf")
    static let search = Logger(subsystem: "com.elialbert.shpindle", category: "search")
    static let importer = Logger(subsystem: "com.elialbert.shpindle", category: "importer")
    static let persistence = Logger(subsystem: "com.elialbert.shpindle", category: "persistence")
    static let tts = Logger(subsystem: "com.elialbert.shpindle", category: "tts")
    static let general = Logger(subsystem: "com.elialbert.shpindle", category: "general")
}
