import Network
import Observation

/// モバイル回線かどうか (画質の切り替えに使う)。
@Observable
final class NetworkMonitor {
    static let shared = NetworkMonitor()
    private(set) var isExpensive = false
    private(set) var isConnected = true
    @ObservationIgnored private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { @Sendable path in
            let expensive = path.isExpensive, connected = path.status == .satisfied
            Task { @MainActor in
                NetworkMonitor.shared.isExpensive = expensive
                NetworkMonitor.shared.isConnected = connected
            }
        }
        monitor.start(queue: DispatchQueue(label: "NetworkMonitor"))
    }
}
