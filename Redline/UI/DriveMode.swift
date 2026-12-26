import SwiftUI
import UIKit

/// Opens and closes Drive mode, and turns the screen with it.
@MainActor @Observable
final class DriveMode {
    static let shared = DriveMode()
    /// Drive mode opens with the learned car. On unless switched off in Settings.
    nonisolated static let opensWithCarKey = "drive.mode.opensWithCar"

    var isOn = false
    /// Music starts as the screen opens.
    @ObservationIgnored private var playsOnOpen = false

    var orientations: UIInterfaceOrientationMask { isOn ? .landscape : .portrait }

    func open(playing: Bool = false) {
        if isOn {
            if playing { RedlineServices.shared.music.refresh(playing: true) }
            return
        }
        playsOnOpen = playing
        // A sheet that is still up would keep the screen from opening.
        if let root = window?.rootViewController, root.presentedViewController != nil {
            root.dismiss(animated: false) { self.isOn = true }
        } else {
            isOn = true
        }
    }

    /// `redline://drive`, from beatsnav. With `play=1` the song goes on here.
    func open(url: URL) {
        guard url.scheme == "redline", url.host() == "drive" else { return }
        open(playing: url.query()?.contains("play=1") == true)
    }

    func close() {
        isOn = false
        rotate()
    }

    /// The screen shows: turn it, and read what beatsnav shares.
    func appeared() {
        rotate()
        RedlineServices.shared.music.refresh(playing: playsOnOpen)
        playsOnOpen = false
    }

    func rotate() {
        guard let window, let scene = window.windowScene else { return }
        var top = window.rootViewController
        top?.setNeedsUpdateOfSupportedInterfaceOrientations()
        while let next = top?.presentedViewController {
            next.setNeedsUpdateOfSupportedInterfaceOrientations()
            top = next
        }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientations)) { _ in }
    }

    private var window: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first
    }
}

/// Shows Drive mode over the app, and opens it when the car connects or a route starts in the car.
struct DriveModeCover: ViewModifier {
    @Bindable var driveMode: DriveMode
    @Binding var showingDashboard: Bool
    let inCar: Bool
    let navigating: Bool
    @AppStorage(DriveMode.opensWithCarKey) private var opensWithCar = true
    /// Closed by hand in this car, so it stays closed until the car connects again or a route starts.
    @State private var opened = false

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: $driveMode.isOn, onDismiss: driveMode.rotate) { DriveModeView() }
            .onChange(of: inCar, initial: true) { _, connected in
                guard opensWithCar, connected, !opened else { return }
                opened = true
                open()
            }
            .onChange(of: navigating) { _, navigating in
                if navigating, inCar, opensWithCar { open() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .redlineCarLeft)) { _ in opened = false }
    }

    private func open() {
        showingDashboard = false
        driveMode.open()
    }
}

extension Notification.Name {
    /// The car's Bluetooth went away.
    static let redlineCarLeft = Notification.Name("redline.car.left")
}

struct DriveModeSettings: View {
    @AppStorage(DriveMode.opensWithCarKey) private var opensWithCar = true
    @AppStorage(DriveMusic.pausesForVoiceKey) private var pausesForVoice = false

    var body: some View {
        Section {
            Toggle("Open in the car", isOn: $opensWithCar)
                .accessibilityIdentifier("settings.drive.opensWithCar")
            Picker("Music during directions", selection: $pausesForVoice) {
                Text("Lower").tag(false)
                Text("Pause").tag(true)
            }
            .accessibilityIdentifier("settings.drive.voice")
        } header: {
            Text("Drive mode")
        }
    }
}
