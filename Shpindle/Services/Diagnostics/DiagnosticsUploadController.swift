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

    private(set) var status = DiagnosticsUploadStatus()
    @ObservationIgnored private(set) var uploader: DiagnosticsUploader?
    @ObservationIgnored private var periodic: Task<Void, Never>?
    @ObservationIgnored private let sleep: DebounceSleep

    init(sleep: @escaping DebounceSleep = DebounceSleeper.system) {
        self.sleep = sleep
    }

    func attach(_ uploader: DiagnosticsUploader) { self.uploader = uploader }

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

    func appBecameActive() {
        flush(.foreground)
        guard periodic == nil else { return }
        periodic = Task { [weak self, sleep] in
            while !Task.isCancelled {
                do { try await sleep(Self.interval) } catch { return }
                guard !Task.isCancelled, let self else { return }
                await self.uploader?.flush(.periodic)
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
    }

    func accountDidChange() { flush(.accountChanged) }

    private func flush(_ reason: DiagnosticsUploader.Reason) {
        guard let uploader else { return }
        Task { await uploader.flush(reason) }
    }
}
