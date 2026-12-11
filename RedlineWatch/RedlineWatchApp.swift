import SwiftUI

@main
struct RedlineWatchApp: App {
    @State private var model = WatchModel()

    var body: some Scene {
        WindowGroup {
            WatchNavView()
                .environment(model)
        }
    }
}
