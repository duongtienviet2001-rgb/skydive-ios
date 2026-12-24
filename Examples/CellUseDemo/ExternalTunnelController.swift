import Foundation
import PhoneProbeCore

/// User starts/stops LocalDevVPN. Verify the expected local route.
@MainActor
final class ExternalTunnelController {
    static let deviceAddress = "10.7.0.1"
    enum Status: Equatable { case connected, disconnected }
    enum Failure: Error { case routeUnavailable }

    var status: Status {
        guard let route = try? ConnectionRoute(mode: .localVPN, peer: Self.deviceAddress),
              VPNRouteCheck.status(for: route) == .tunnel else {
            return .disconnected
        }
        return .connected
    }

    func connect(displayName: String) async throws {
        for _ in 0..<10 {
            try Task.checkCancellation()
            if status == .connected { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        try Task.checkCancellation()
        throw Failure.routeUnavailable
    }
}
