// Purpose: Task 0218 — tells the sync coordinator when the device's network path
// changes (Wi-Fi, cellular, or a VPN tunnel such as Tailscale coming up), so changes
// buffered while Shpindex was unreachable go out without waiting for the next
// foreground. The first path reported is the current one, not a change.
//
// @coordinates-with: ShpindexSyncCoordinator+Retry.swift, ShpindleApp.swift

import Foundation
import Network

@MainActor
final class ShpindexNetworkMonitor {
    /// What the coordinator needs from an `NWPath`, taken on the monitor's queue.
    struct PathState: Equatable, Sendable {
        let satisfied: Bool
        /// "type:name" of each available interface; a new tunnel (utun) changes it.
        let interfaces: [String]

        init(satisfied: Bool, interfaces: [String]) {
            self.satisfied = satisfied
            self.interfaces = interfaces
        }

        nonisolated init(_ path: NWPath) {
            satisfied = path.status == .satisfied
            interfaces = path.availableInterfaces.map { "\(Self.name($0.type)):\($0.name)" }
        }

        private nonisolated static func name(_ type: NWInterface.InterfaceType) -> String {
            switch type {
            case .wifi: "wifi"
            case .cellular: "cellular"
            case .wiredEthernet: "wired"
            case .loopback: "loopback"
            case .other: "other"
            @unknown default: "unknown"
            }
        }
    }

    private let onChange: @MainActor (_ satisfied: Bool) -> Void
    private var monitor: NWPathMonitor?
    private var last: PathState?

    init(onChange: @escaping @MainActor (_ satisfied: Bool) -> Void) {
        self.onChange = onChange
    }

    func start() {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let state = PathState(path)
            Task { @MainActor in self?.receive(state) }
        }
        monitor.start(queue: DispatchQueue(label: "com.elialbert.shpindle.network-path", qos: .utility))
        self.monitor = monitor
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        last = nil
    }

    /// Reports a path that differs from the previous one. Internal for tests.
    func receive(_ state: PathState) {
        defer { last = state }
        guard let last, last != state else { return }
        onChange(state.satisfied)
    }
}
