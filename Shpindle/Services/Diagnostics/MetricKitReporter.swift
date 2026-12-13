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
        let epoch = uploader.epoch      // before serialization: a payload belongs to the account it arrived under
        for payload in payloads { ingest(metricJSON: payload.jsonRepresentation(), epoch: epoch) }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let epoch = uploader.epoch
        for payload in payloads { ingest(diagnosticJSON: payload.jsonRepresentation(), epoch: epoch) }
    }

    /// Formats and queues; returns the task so tests can await it.
    @discardableResult
    func ingest(diagnosticJSON data: Data, epoch: Int? = nil) -> Task<Void, Never> {
        submit(data, epoch: epoch, kind: .crash, format: { MetricKitReport.diagnosticLines(fromJSON: $0) })
    }

    @discardableResult
    func ingest(metricJSON data: Data, epoch: Int? = nil) -> Task<Void, Never> {
        submit(data, epoch: epoch, kind: .metrics, format: { MetricKitReport.metricLines(fromJSON: $0) })
    }

    /// The uploader is asked first (stale account, flag off, queue full) so no strings are built
    /// for a payload that would be dropped; the epoch read now fences a late hand-over.
    private func submit(_ data: Data, epoch captured: Int?, kind: DiagnosticsUploader.Kind,
                        format: @escaping @Sendable (Data) -> [String]) -> Task<Void, Never> {
        let date = now()
        let epoch = captured ?? uploader.epoch
        return Task(priority: .utility) { [uploader] in
            guard await uploader.accepts(kind: kind, epoch: epoch) else { return }
            let lines = format(data)
            guard !lines.isEmpty else { return }
            await uploader.submit(lines, kind: kind, at: date, epoch: epoch)
        }
    }
}
