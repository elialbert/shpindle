// Purpose: Task 0189 — turns MetricKit payload JSON (`jsonRepresentation()`) and the launch
// heartbeat into the text lines the diagnostics uploader sends (kinds `crash`, `metrics`, `log`).
// Pure functions over Data/Strings so a JSON fixture runs the same path in the simulator,
// where MetricKit delivers nothing.
//
// Key decisions:
// - ALLOWLIST, never pass-through. MetricKit JSON carries free text (Objective-C exception
//   message/arguments/composed message, termination text, ...) that can hold book text, paths or
//   account data. Each record is REBUILT from known fields only: numbers, booleans and strings
//   that match a strict per-field pattern (UUIDs, known `Namespace X, Code 0x..`,
//   durations) or equal our own bundle values (app build/version/id, executable name; nothing else is
//   copied from the payload: OS, device, region, other binary names are dropped). Anything unknown or off-pattern is dropped, so a new Apple field is dropped too.
// - Bounded before building: input over `maxInputBytes` is replaced by a one-line note; at most
//   `maxRecords` records and `maxTotalBytes` of output per payload; each record has a node budget
//   (frames) and a depth limit. Records are produced one at a time and stop at the caps.
// - The server cuts a line at 4096 bytes, so a record that does not fit is split into numbered
//   parts `part i/n id=<hex> <chunk>`, in order (line_no keeps it), capped at `maxRecordBytes`.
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
    static let maxInputBytes = 2 * 1024 * 1024
    static let maxRecords = 16
    static let maxTotalBytes = 256 * 1024
    static let maxNodesPerRecord = 3000
    static let maxDepth = 64
    static let maxCallStacks = 32

    // MARK: - Entry points

    /// Lines for an `MXDiagnosticPayload`'s JSON, empty if it is not a JSON object or has none.
    static func diagnosticLines(fromJSON data: Data) -> [String] {
        if data.count > maxInputBytes { return [oversizedNote(data.count)] }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        var out: [String] = []
        var total = 0
        var records = 0
        for category in diagnosticCategories {
            guard let items = root[category] as? [Any] else { continue }
            for item in items {
                guard records < maxRecords, total < maxTotalBytes else { return out }
                guard let item = item as? [String: Any] else { continue }
                records += 1
                var budget = maxNodesPerRecord
                var record: [String: Any] = ["category": category]
                if let v = Rule.timestamp.apply(root["timeStampBegin"]) { record["timeStampBegin"] = v }
                if let v = Rule.timestamp.apply(root["timeStampEnd"]) { record["timeStampEnd"] = v }
                record["diagnostic"] = diagnostic(item, budget: &budget)
                let lines = lines(forRecord: record)
                let size = lines.reduce(0) { $0 + $1.utf8.count }
                guard total + size <= maxTotalBytes else { return out }   // whole record or nothing
                total += size
                out += lines
            }
        }
        return out
    }

    /// Lines for an `MXMetricPayload`'s JSON (launch time, hang rate, memory, ...).
    static func metricLines(fromJSON data: Data) -> [String] {
        if data.count > maxInputBytes { return [oversizedNote(data.count)] }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let clean = metricSanitized(root)
        return clean.isEmpty ? [] : lines(forRecord: clean)
    }

    /// `launch build=<CFBundleVersion> version=<short> cold=<bool>`.
    static func launchLine(build: String, version: String, cold: Bool) -> String {
        "launch build=\(build) version=\(version) cold=\(cold)"
    }

    private static func oversizedNote(_ bytes: Int) -> String {
        "{\"category\":\"dropped\",\"reason\":\"oversized\",\"bytes\":\(bytes)}"
    }

    // MARK: - Allowlist

    /// What a field may hold. `apply` returns the value to keep, or nil to drop it.
    enum Rule {
        case number, bool, timestamp, appBuild, appVersion, appBundle, executable, uuid, terminationReason, duration

        private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }
        private static let patterns: [Rule: NSRegularExpression] = [
            .timestamp: regex(#"^[0-9:TZ.+ -]{8,40}$"#),
            .uuid: regex(#"^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$"#),
            .terminationReason: regex(#"^Namespace (SIGNAL|CODESIGNING|DYLD|JETSAM|FRONTBOARD|SPRINGBOARD|RUNNINGBOARD|WATCHDOG|TCC|ASSERTIOND|MEMORY|OBJC|LIBSYSTEM|EXC_CRASH|EXC_BAD_ACCESS), Code (0x[0-9a-fA-F]{1,16}|[0-9]{1,10})$"#),
            .duration: regex(#"^-?[0-9]{1,18}(\.[0-9]{1,9})? ?(ms|sec|s|min|hr|kB|MB|GB|bytes|count|%|mach|apl|nJ|J)?$"#),
        ]

        func apply(_ value: Any?) -> Any? {
            guard let value else { return nil }
            switch self {
            case .number:
                guard let n = value as? NSNumber, !Rule.isBool(n), n.doubleValue.isFinite else { return nil }
                return n
            case .bool:
                guard let n = value as? NSNumber, Rule.isBool(n) else { return nil }
                return n
            case .appBuild: return Rule.same(value, Rule.trusted("CFBundleVersion"))
            case .appVersion: return Rule.same(value, Rule.trusted("CFBundleShortVersionString"))
            case .appBundle: return Rule.same(value, Bundle.main.bundleIdentifier)
            case .executable: return Rule.same(value, Rule.trusted("CFBundleExecutable"))
            default:
                if self == .duration, let n = value as? NSNumber, !Rule.isBool(n), n.doubleValue.isFinite { return n }
                guard let s = value as? String, let re = Rule.patterns[self],
                      re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil else { return nil }
                return s
            }
        }

        /// Identity strings are never copied from the payload: they are kept only if they equal our own.
        private static func same(_ value: Any, _ own: String?) -> Any? {
            guard let s = value as? String, let own, !own.isEmpty, s == own else { return nil }
            return s
        }
        private static func trusted(_ key: String) -> String? { Bundle.main.object(forInfoDictionaryKey: key) as? String }

        private static func isBool(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }
    }

    /// `diagnosticMetaData` fields that are safe; the Objective-C exception reason block and every
    /// unknown key are deliberately absent.
    private static let metaRules: [String: Rule] = [
        "appBuildVersion": .appBuild, "appVersion": .appVersion, "bundleIdentifier": .appBundle,
        "exceptionType": .number, "exceptionCode": .number, "signal": .number,
        "terminationReason": .terminationReason,
        "hangDuration": .duration, "totalCPUTime": .duration, "totalSampledTime": .duration,
        "writesCaused": .duration,
    ]

    private static func diagnostic(_ item: [String: Any], budget: inout Int) -> [String: Any] {
        var out: [String: Any] = [:]
        if let meta = item["diagnosticMetaData"] as? [String: Any] {
            var clean: [String: Any] = [:]
            for (key, rule) in metaRules { if let v = rule.apply(meta[key]) { clean[key] = v } }
            out["diagnosticMetaData"] = clean
        }
        if let tree = item["callStackTree"] as? [String: Any] {
            var clean: [String: Any] = [:]
            if let v = Rule.bool.apply(tree["callStackPerThread"]) { clean["callStackPerThread"] = v }
            var stacks: [[String: Any]] = []
            for stack in (tree["callStacks"] as? [Any] ?? []).prefix(maxCallStacks) {
                guard let stack = stack as? [String: Any], budget > 0 else { break }
                var s: [String: Any] = [:]
                if let v = Rule.bool.apply(stack["threadAttributed"]) { s["threadAttributed"] = v }
                s["callStackRootFrames"] = frames(stack["callStackRootFrames"], depth: 0, budget: &budget)
                stacks.append(s)
            }
            clean["callStacks"] = stacks
            out["callStackTree"] = clean
        }
        return out
    }

    /// Binary name/uuid/offset frames only, depth- and count-bounded.
    private static func frames(_ raw: Any?, depth: Int, budget: inout Int) -> [[String: Any]] {
        guard depth < maxDepth, let list = raw as? [Any] else { return [] }
        var out: [[String: Any]] = []
        for case let frame as [String: Any] in list {
            guard budget > 0 else { break }
            budget -= 1
            var f: [String: Any] = [:]
            if let v = Rule.uuid.apply(frame["binaryUUID"]) { f["binaryUUID"] = v }
            if let v = Rule.executable.apply(frame["binaryName"]) { f["binaryName"] = v }
            for key in ["offsetIntoBinaryTextSegment", "address", "sampleCount"] {
                if let v = Rule.number.apply(frame[key]) { f[key] = v }
            }
            let subs = frames(frame["subFrames"], depth: depth + 1, budget: &budget)
            if !subs.isEmpty { f["subFrames"] = subs }
            out.append(f)
        }
        return out
    }

    /// Metrics: explicit paths only. Unknown keys (and `signpostMetrics`, whose category/name strings
    /// are developer-defined) are dropped, and a string survives only as a number + approved unit.
    private static let metricMetaRules: [String: Rule] = [
        "appBuildVersion": .appBuild, "appVersion": .appVersion, "bundleIdentifier": .appBundle,
    ]
    private static let metricGroups: [String: Set<String>] = [
        "applicationLaunchMetrics": ["histogrammedTimeToFirstDrawKey", "histogrammedApplicationResumeTime",
                                     "histogrammedOptimizedTimeToFirstDrawKey", "histogrammedExtendedLaunch"],
        "applicationResponsivenessMetrics": ["histogrammedApplicationHangTime"],
        "applicationTimeMetrics": ["cumulativeForegroundTime", "cumulativeBackgroundTime",
                                   "cumulativeBackgroundAudioTime", "cumulativeBackgroundLocationTime"],
        "cellularConditionMetrics": ["histogrammedCellularConditionTime"],
        "cpuMetrics": ["cumulativeCPUTime", "cumulativeCPUInstructions"],
        "diskIOMetrics": ["cumulativeLogicalWrites"],
        "displayMetrics": ["averagePixelLuminance"],
        "gpuMetrics": ["cumulativeGPUTime"],
        "locationActivityMetrics": ["cumulativeBestAccuracyTime", "cumulativeBestAccuracyForNavigationTime",
                                    "cumulativeNearestTenMetersAccuracyTime", "cumulativeHundredMetersAccuracyTime",
                                    "cumulativeKilometerAccuracyTime", "cumulativeThreeKilometersAccuracyTime"],
        "memoryMetrics": ["peakMemoryUsage", "averageSuspendedMemory"],
        "networkTransferMetrics": ["cumulativeWifiUpload", "cumulativeWifiDownload",
                                   "cumulativeCellularUpload", "cumulativeCellularDownload"],
        "animationMetrics": ["scrollHangTimeRatio"],
    ]
    /// Inside a metric value: statistics and histogram buckets.
    private static let metricValueKeys: Set<String> = [
        "averageValue", "sampleCount", "standardDeviation", "histogramNumBuckets", "histogramValue",
        "bucketStart", "bucketEnd", "bucketCount",
    ]

    private static func metricSanitized(_ root: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        for key in ["timeStampBegin", "timeStampEnd"] { if let v = Rule.timestamp.apply(root[key]) { out[key] = v } }
        if let v = Rule.appVersion.apply(root["latestApplicationVersion"]) { out["latestApplicationVersion"] = v }
        if let v = Rule.bool.apply(root["includesMultipleApplicationVersions"]) { out["includesMultipleApplicationVersions"] = v }
        if let meta = root["metaData"] as? [String: Any] {
            var clean: [String: Any] = [:]
            for (k, rule) in metricMetaRules { if let v = rule.apply(meta[k]) { clean[k] = v } }
            if !clean.isEmpty { out["metaData"] = clean }
        }
        for (group, names) in metricGroups {
            guard let dict = root[group] as? [String: Any] else { continue }
            var clean: [String: Any] = [:]
            for name in names {
                var budget = 600
                if let v = metricValue(dict[name], depth: 0, budget: &budget) { clean[name] = v }
            }
            if !clean.isEmpty { out[group] = clean }
        }
        return out
    }

    private static func metricValue(_ value: Any?, depth: Int, budget: inout Int) -> Any? {
        guard let value, depth <= 5, budget > 0 else { return nil }
        budget -= 1
        switch value {
        case let dict as [String: Any]:
            var out: [String: Any] = [:]
            for (k, v) in dict {
                let isBucketIndex = k.utf8.count <= 4 && !k.isEmpty && k.allSatisfy { $0.isASCII && $0.isNumber }
                guard metricValueKeys.contains(k) || isBucketIndex else { continue }
                if let clean = metricValue(v, depth: depth + 1, budget: &budget) { out[k] = clean }
            }
            return out.isEmpty ? nil : out
        case let n as NSNumber:
            return Rule.number.apply(n)
        case is String:
            return Rule.duration.apply(value)
        default:
            return nil
        }
    }

    // MARK: - Chunking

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
