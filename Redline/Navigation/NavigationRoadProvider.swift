import Foundation

/// An additional recipient is used only after the driver's explicit opt-in in Sources and coverage.
enum NavigationRoadProvider {
    static let preferenceKey = "navigation.alternateRoadServer.v1"
    static let alternateHost = "maps.mail.ru"
    static let alternateResourceTimeout: TimeInterval = 35
    static let alternateTotalBudget: Duration = .seconds(40)
    static let disclosure = "VK Maps in Russia receives the same rounded nearby map window, your connection IP address and Redline's project User-Agent. Your trips, personal reports and credentials are not sent."

    struct Endpoint: Sendable {
        let url: String
        let timeout: TimeInterval
        let serverTimeout: Int
    }

    static func isAlternateEnabled(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: preferenceKey)  // Also reads a "YES" launch argument; absent is off.
    }

    /// The Overpass servers for posted road data and route cameras. Public instances suit a personal build only:
    /// a published app needs a self-hosted or paid Overpass server here, with OpenStreetMap attribution kept.
    static let overpassServers = ["https://overpass-api.de/api/interpreter",
                                  "https://overpass.private.coffee/api/interpreter"]

    static func endpoints(allowAlternateServer: Bool) -> [Endpoint] {
        let usual = overpassServers.map { Endpoint(url: $0, timeout: 12, serverTimeout: 9) }
        guard allowAlternateServer else { return usual }
        // A documented queue can take 15s. 12s execution leaves 3s of transport margin in the 30s request.
        return [Endpoint(url: "https://maps.mail.ru/osm/tools/overpass/api/interpreter", timeout: 30, serverTimeout: 12)] + usual
    }

    /// A resource budget spans every opted-in attempt. URLSession cancellation stops the losing transfer.
    /// Only byte data crosses this task boundary; the road model is parsed once by the caller.
    static func response(_ request: URLRequest, session: URLSession, remaining: Duration) async throws -> Data {
        guard remaining > .zero else { throw URLError(.timedOut) }
        return try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask { try await NavigationNetwork.response(request, session: session, maxBytes: 4_000_000) }
            group.addTask {
                try await Task.sleep(for: remaining)
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let data = try await group.next() else { throw NavigationSourceError.unavailable }
            return data
        }
    }
}
