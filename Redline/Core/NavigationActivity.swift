import ActivityKit
import Foundation

/// The navigation Live Activity, shared by the app and the RedlineNavigationActivity extension.
/// Keep this file free of app-only imports: the extension compiles it on its own.
struct NavigationActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable, Sendable {
        var arrival: Date
        /// Above 0 in every update but the final arrival one.
        var metersRemaining: Double
        /// Distance to the next maneuver, nil when unknown.
        var maneuverMeters: Double?
        var instruction: String
        /// An SF Symbol name.
        var symbol: String
    }

    var destination: String
}

extension NavigationActivityAttributes.ContentState {
    static func arrived(at date: Date) -> Self {
        Self(arrival: date, metersRemaining: 0, maneuverMeters: nil, instruction: "Arrived", symbol: "mappin.and.ellipse")
    }
}
