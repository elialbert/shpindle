// Purpose: Task 0188 — gives the diagnostics uploader the signed-in account's server and
// token, and its transport (the sync URLSession).
//
// @coordinates-with: DiagnosticsUploader.swift, DiagnosticsUploadController.swift

import Foundation

extension ShpindexSyncCoordinator {
    /// Wires the uploader to this account. Perf samples are kept from launch when an
    /// account exists, so the first ones are not lost while the server flag is read.
    func attachDiagnostics(_ controller: DiagnosticsUploadController) {
        diagnostics = controller
        // Task 0254: the lines from here on belong to the account signed in now.
        let tail = DiagnosticsTail.shared
        tail.setAccount(requiresSignIn ? nil : account?.tokenKey)
        tail.monitorApp(watchdog: MainThreadWatchdog(tail: tail))
        let uploader = DiagnosticsUploader(
            credentials: { [weak self] in await self?.diagnosticsSession() },
            transport: transport,
            defaults: .standard,
            perf: ReaderPerformance.uploadBuffer,
            tail: tail,
            onStatus: { [controller] status in await controller.report(status) }
        )
        controller.attach(uploader)
        controller.attach(reports: DiagnosticsReportSender(
            credentials: { [weak self] in await self?.diagnosticsSession() }, transport: transport))
        #if DEBUG
        // Open benchmarks write their own log and must not share the device with uploads.
        if ReaderPerformance.isBenchmarking { return }
        #endif
        ReaderPerformance.uploadBuffer.setCapturing(account != nil && !requiresSignIn)
    }

    /// The server and token of the signed-in account, nil when signed out.
    func diagnosticsSession() async -> DiagnosticsUploadSession? {
        #if DEBUG
        if ReaderPerformance.isBenchmarking { return nil }
        #endif
        guard let account, !requiresSignIn, !isUpdatingAccount, pendingSignIn == nil,
              let token = try? await tokens.token(for: account.tokenKey), !token.isEmpty,
              self.account == account else { return nil }
        return DiagnosticsUploadSession(server: account.serverURL, token: token, accountKey: account.tokenKey)
    }
}
