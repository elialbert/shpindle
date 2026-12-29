// Purpose: Task 0254 — a drop-in for `os.Logger` that also hands each line to the on-disk
// tail, so the minutes before a hang or kill survive the process (`OSLogStore` only reads the
// current process, and one read costs seconds of CPU, so it cannot be polled).
//
// Key decisions:
// - Call sites are unchanged: same method names, same `privacy:` / `format:` interpolation.
//   Only the `Logger(...)` declarations name this type.
// - The message is composed once and passed to os_log as public text. Private values (strings
//   and objects by default, as in os_log) are replaced with `<private>` while composing, and
//   are never evaluated, so they reach neither the OS log nor the file.
// - Debug lines are not kept in the tail (the OS does not keep them either).
//
// @coordinates-with: DiagnosticsTail.swift

import Foundation
import os

struct LogPrivacy: Sendable, Equatable {
    enum Mask: Sendable { case hash, none }
    fileprivate enum Kind: Sendable { case auto, open, hidden }
    fileprivate let kind: Kind

    static let auto = LogPrivacy(kind: .auto)
    static let `public` = LogPrivacy(kind: .open)
    static let `private` = LogPrivacy(kind: .hidden)
    static let sensitive = LogPrivacy(kind: .hidden)
    static func `private`(mask: Mask) -> LogPrivacy { .private }
}

struct LogFloatFormat: Sendable {
    let precision: Int
    static func fixed(precision: Int) -> LogFloatFormat { .init(precision: precision) }
}

struct LogMessage: ExpressibleByStringInterpolation {
    static let redacted = "<private>"
    let text: String

    init(stringLiteral value: String) { text = value }
    init(stringInterpolation: StringInterpolation) { text = stringInterpolation.text }

    struct StringInterpolation: StringInterpolationProtocol {
        var text = ""

        init(literalCapacity: Int, interpolationCount: Int) {
            text.reserveCapacity(literalCapacity + interpolationCount * 12)
        }

        mutating func appendLiteral(_ literal: String) { text += literal }

        /// Strings and objects: private unless marked public.
        mutating func appendInterpolation<T>(_ value: @autoclosure () -> T, privacy: LogPrivacy = .auto) {
            text += privacy.kind == .open ? String(describing: value()) : LogMessage.redacted
        }

        /// Numbers and booleans: public unless marked private.
        mutating func appendInterpolation(_ value: @autoclosure () -> Bool, privacy: LogPrivacy = .auto) {
            appendScalar(value, privacy)
        }

        mutating func appendInterpolation<T: BinaryInteger>(
            _ value: @autoclosure () -> T, privacy: LogPrivacy = .auto
        ) {
            appendScalar(value, privacy)
        }

        mutating func appendInterpolation<T: BinaryFloatingPoint>(
            _ value: @autoclosure () -> T, format: LogFloatFormat? = nil, privacy: LogPrivacy = .auto
        ) {
            guard privacy.kind != .hidden else { text += LogMessage.redacted; return }
            if let format {
                text += String(format: "%.*f", Int32(format.precision), Double(value()))
            } else {
                text += "\(value())"
            }
        }

        private mutating func appendScalar<T>(_ value: () -> T, _ privacy: LogPrivacy) {
            text += privacy.kind == .hidden ? LogMessage.redacted : "\(value())"
        }
    }
}

struct TailLogger: Sendable {
    private let osLog: OSLog
    private let logger: Logger
    private let category: String
    private let tail: DiagnosticsTail?

    init(subsystem: String, category: String, tail: DiagnosticsTail? = .shared) {
        osLog = OSLog(subsystem: subsystem, category: category)
        logger = Logger(osLog)
        self.category = category
        self.tail = tail
    }

    func isEnabled(type: OSLogType) -> Bool { osLog.isEnabled(type: type) }

    func trace(_ message: LogMessage) { emit(.debug, .debug, message) }
    func debug(_ message: LogMessage) { emit(.debug, .debug, message) }
    func info(_ message: LogMessage) { emit(.info, .info, message) }
    func log(_ message: LogMessage) { emit(.default, .notice, message) }
    func notice(_ message: LogMessage) { emit(.default, .notice, message) }
    func warning(_ message: LogMessage) { emit(.error, .error, message) }
    func error(_ message: LogMessage) { emit(.error, .error, message) }
    func critical(_ message: LogMessage) { emit(.fault, .fault, message) }
    func fault(_ message: LogMessage) { emit(.fault, .fault, message) }

    private func emit(_ type: OSLogType, _ level: DiagnosticsLevel, _ message: LogMessage) {
        let text = message.text
        // Before os_log stamps its own entry: the upload watermark is in os_log's times, and
        // the tail's copy of an uploaded line must not be later than it.
        let date = Date()
        logger.log(level: type, "\(text, privacy: .public)")
        guard level != .debug else { return }
        tail?.append(.init(date: date, level: level, category: category, message: text))
    }
}
