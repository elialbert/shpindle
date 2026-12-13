// Purpose: Task 0189 — turns MetricKit payload JSON (`jsonRepresentation()`) and the launch
// heartbeat into the text lines the diagnostics uploader sends (kinds `crash`, `metrics`, `log`).
// Pure functions over Data/Strings so a JSON fixture runs the same path in the simulator,
// where MetricKit delivers nothing.
//
// Key decisions:
// - A diagnostic (crash, hang, CPU exception, disk-write exception) is one record: compact JSON
//   `{"category","timeStampBegin","timeStampEnd","diagnostic"}`. A metrics payload is one record.
// - The server cuts a line at 4096 bytes, and call stack trees are bigger, so a record that does
//   not fit is split into numbered parts `part i/n id=<hex> <chunk>`, in order (line_no keeps it).
//   A record is capped at `maxRecordBytes`; the remainder is dropped and the header says so.
// - Nothing here touches the main thread or any global state.
//
// @coordinates-with: MetricKitReporter.swift, DiagnosticsUploader.swift

import CryptoKit
import Foundation

enum MetricKitReport {
    /// Top-level arrays of an `MXDiagnosticPayload`.
    static let diagnosticCategories = [
        "crashDiagnostics", "hangDiagnostics", "cpuExceptionDiagnostics", "diskWriteExceptionDiagnostics",
    ]
    static let chunkBytes = 3500
    static let maxRecordBytes = 200 * 1024

    /// Lines for an `MXDiagnosticPayload`'s JSON, empty if it is not a JSON object or has none.
    static func diagnosticLines(fromJSON data: Data) -> [String] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        var out: [String] = []
        for category in diagnosticCategories {
            guard let items = root[category] as? [Any] else { continue }
            for item in items {
                var record: [String: Any] = ["category": category, "diagnostic": item]
                if let begin = root["timeStampBegin"] { record["timeStampBegin"] = begin }
                if let end = root["timeStampEnd"] { record["timeStampEnd"] = end }
                out += lines(forRecord: record)
            }
        }
        return out
    }

    /// Lines for an `MXMetricPayload`'s JSON (launch time, hang rate, memory, ...).
    static func metricLines(fromJSON data: Data) -> [String] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        return lines(forRecord: root)
    }

    /// `launch build=<CFBundleVersion> version=<short> cold=<bool>`.
    static func launchLine(build: String, version: String, cold: Bool) -> String {
        "launch build=\(build) version=\(version) cold=\(cold)"
    }

    static func lines(forRecord record: [String: Any]) -> [String] {
        guard JSONSerialization.isValidJSONObject(record),
              let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        if data.count <= DiagnosticsUploader.maxLineBytes { return [text] }
        let truncated = data.count > maxRecordBytes
        let kept = truncated ? DiagnosticsUploader.truncated(text, toBytes: maxRecordBytes) : text
        var chunks: [String] = []
        var scalars = Substring(kept).unicodeScalars[...]
        while !scalars.isEmpty {
            var piece = String.UnicodeScalarView()
            var used = 0
            while let scalar = scalars.first, used + UTF8.width(scalar) <= chunkBytes {
                used += UTF8.width(scalar)
                piece.append(scalar)
                scalars = scalars.dropFirst()
            }
            chunks.append(String(piece))
        }
        let id = SHA256.hash(data: data).prefix(4).map { String(format: "%02x", $0) }.joined()
        return chunks.enumerated().map { index, chunk in
            "part \(index + 1)/\(chunks.count) id=\(id)\(truncated ? " truncated" : "") \(chunk)"
        }
    }
}
