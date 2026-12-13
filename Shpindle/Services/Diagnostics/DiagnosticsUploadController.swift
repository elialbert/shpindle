// Purpose: Task 0188 — the main-actor face of the diagnostics uploader: the status line
// Settings shows, and the triggers (foreground, background, every ~5 min while active).
// The work itself runs in `DiagnosticsUploader`, off the main thread.
//
// @coordinates-with: DiagnosticsUploader.swift, ShpindleApp.swift, SettingsView.swift,
//   ShpindexSyncCoordinator+Diagnostics.swift

import Foundation
import Observation

@MainActor
@Observable
final class DiagnosticsUploadController {
    static let interval: Duration = .seconds(300)
    /// After the app becomes active the first flush waits, so it cannot contend with a
    /// book opening.
    static let foregroundDelay: Duration = .seconds(5)

    private(set) var status = DiagnosticsUploadStatus()
    @ObservationIgnored private(set) var uploader: DiagnosticsUploader?
    @ObservationIgnored private(set) var metricKit: MetricKitReporter?
    @ObservationIgnored private var periodic: Task<Void, Never>?
    @ObservationIgnored private let sleep: DebounceSleep

    init(sleep: @escaping DebounceSleep = DebounceSleeper.system) {
        self.sleep = sleep
    }

    func attach(_ uploader: DiagnosticsUploader) {
        self.uploader = uploader
        let reporter = MetricKitReporter(uploader: uploader)
        metricKit = reporter
        reporter.start()
        // The launch heartbeat: one log line per process start, queued off main.
        let info = Bundle.main.infoDictionary
        let line = MetricKitReport.launchLine(
            build: info?["CFBundleVersion"] as? String ?? "",
            version: info?["CFBundleShortVersionString"] as? String ?? "", cold: true)
        let epoch = uploader.epoch
        Task(priority: .utility) { await uploader.submit([line], kind: .log, at: Date(), epoch: epoch) }
    }

    /// Task 0190: "Report a problem".
    @ObservationIgnored private(set) var reports: DiagnosticsReportSender?
    func attach(reports: DiagnosticsReportSender) { self.reports = reports }

    /// Sends a report; the work runs in the sender's actor, off the main thread.
    func submitReport(note: String, context: ReportContext) async -> ReportOutcome {
        guard let reports else { return .signedOut }
        return await reports.submit(note: note, context: context, perf: ReaderPerformance.recentSamples())
    }

    /// The uploader reports from its own actor.
    nonisolated func report(_ status: DiagnosticsUploadStatus) async {
        await MainActor.run { self.status = status }
    }

    /// "Diagnostics: sending to host (last sent 14:05)", or "off".
    var statusLine: String {
        guard let host = status.host else { return "Diagnostics: off" }
        guard let sent = status.lastSent else { return "Diagnostics: sending to \(host)" }
        return "Diagnostics: sending to \(host) (last sent \(sent.formatted(date: .omitted, time: .shortened)))"
    }

    /// Nothing runs now: a timer, off the main thread's critical path, flushes after
    /// `foregroundDelay` and then every `interval`.
    func appBecameActive() {
        periodic?.cancel()
        periodic = Task(priority: .utility) { [weak self, sleep] in
            do { try await sleep(Self.foregroundDelay) } catch { return }
            var reason = DiagnosticsUploader.Reason.foreground
            while !Task.isCancelled {
                guard let self, let uploader = await self.uploader else { return }
                await uploader.flush(reason)
                await self.reports?.retryPending()
                reason = .periodic
                do { try await sleep(Self.interval) } catch { return }
            }
        }
    }

    func appLeftForeground() {
        periodic?.cancel()
        periodic = nil
    }

    /// Returns when the flush is done, so the caller can end its background task.
    func flushInBackground() async {
        appLeftForeground()
        await uploader?.flush(.background)
        await reports?.retryPending()
    }

    /// Called the moment an account transition starts or ends: the uploader drops its
    /// session and boundary first, then looks at the new account.
    /// Returns once the uploader has dropped its session, so a caller can await it before
    /// the transition proceeds; the follow-up flush then runs in the background.
    func accountDidChange() async {
        await reports?.accountChanged()
        guard let uploader else { return }
        await uploader.accountChanged()
        Task(priority: .utility) { await uploader.flush(.accountChanged) }
    }
}
