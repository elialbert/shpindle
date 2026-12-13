// Purpose: Task 0189 — subscribes to MetricKit and hands crash/hang/CPU/disk diagnostics (kind
// `crash`) and daily metrics (kind `metrics`) to the diagnostics uploader.
//
// Key decisions:
// - MetricKit calls the subscriber on its own queue, never the main thread. This class has no
//   actor isolation and holds only immutable state; formatting runs on the callback's thread and
//   the hand-over is one `Task` into the uploader actor. Nothing touches the main actor.
// - Registration is dispatched off main too.
// - The uploader drops it all unless the server flag says diagnostics are allowed.
// - `ingest(...)` is the same path with raw JSON: tests and the simulator (which gets no
//   payloads) feed fixtures through it.
//
// @coordinates-with: MetricKitReport.swift, DiagnosticsUploader.swift, DiagnosticsUploadController.swift

import Foundation
import MetricKit

final class MetricKitReporter: NSObject, MXMetricManagerSubscriber, Sendable {
    private let uploader: DiagnosticsUploader
    private let now: @Sendable () -> Date

    init(uploader: DiagnosticsUploader, now: @escaping @Sendable () -> Date = { Date() }) {
        self.uploader = uploader
        self.now = now
        super.init()
    }

    /// Starts receiving payloads, off the main thread.
    func start() {
        Task.detached(priority: .utility) { [self] in MXMetricManager.shared.add(self) }
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        for payload in payloads { ingest(metricJSON: payload.jsonRepresentation()) }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads { ingest(diagnosticJSON: payload.jsonRepresentation()) }
    }

    /// Formats and queues; returns the task so tests can await it.
    @discardableResult
    func ingest(diagnosticJSON data: Data) -> Task<Void, Never> {
        submit(MetricKitReport.diagnosticLines(fromJSON: data), kind: .crash)
    }

    @discardableResult
    func ingest(metricJSON data: Data) -> Task<Void, Never> {
        submit(MetricKitReport.metricLines(fromJSON: data), kind: .metrics)
    }

    private func submit(_ lines: [String], kind: DiagnosticsUploader.Kind) -> Task<Void, Never> {
        let date = now()
        return Task(priority: .utility) { [uploader] in
            guard !lines.isEmpty else { return }
            await uploader.submit(lines, kind: kind, at: date)
        }
    }
}
