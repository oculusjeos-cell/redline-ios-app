import Foundation
import MapKit
import Observation
import SwiftUI
import UIKit

/// Share ETA: a message with the arrival time and a map link to the destination, sent through the share sheet.
/// Once shared, the key lights up when the arrival moves by `updateMinutes`, so a fresh time is one tap away.
@MainActor @Observable
final class ShareETA {
    static let shared = ShareETA()
    /// The arrival moved this many minutes from the one last sent: worth an update.
    nonisolated static let updateMinutes = 5.0

    /// The arrival in the last message sent on this route.
    private(set) var sentArrival: Date?
    private(set) var sentDestination: String?
    /// Set to open the share sheet, from the trip bar's key or from Siri.
    var request: UUID?

    func ask() { request = UUID() }

    func sent(arrival: Date?, destination: String) {
        sentArrival = arrival
        sentDestination = destination
    }

    func reset() {
        sentArrival = nil
        sentDestination = nil
    }

    /// Whether the arrival has moved enough since the last message to send a new one.
    func needsUpdate(arrival: Date?, destination: String?) -> Bool {
        guard let sentArrival, let arrival, destination == sentDestination else { return false }
        return Self.moved(from: sentArrival, to: arrival)
    }

    nonisolated static func moved(from sent: Date, to now: Date) -> Bool {
        abs(now.timeIntervalSince(sent)) >= updateMinutes * 60
    }

    /// The message: where to, when, and a link that opens the place in Maps.
    nonisolated static func message(destination: String, arrival: Date?, coordinate: CLLocationCoordinate2D?,
                                     update: Bool, now: Date = Date()) -> String {
        var lines: [String] = []
        if let arrival {
            let time = arrival.formatted(date: .omitted, time: .shortened)
            let minutes = max(1, Int((arrival.timeIntervalSince(now) / 60).rounded()))
            lines.append(update ? "Update: now arriving at \(destination) around \(time) (\(minutes) min)."
                                : "On my way to \(destination). Arriving around \(time) (\(minutes) min).")
        } else {
            lines.append("On my way to \(destination).")
        }
        if let link = mapLink(destination: destination, coordinate: coordinate) { lines.append(link.absoluteString) }
        return lines.joined(separator: "\n")
    }

    nonisolated static func mapLink(destination: String, coordinate: CLLocationCoordinate2D?) -> URL? {
        guard let coordinate else { return nil }
        var parts = URLComponents(string: "https://maps.apple.com/")
        parts?.queryItems = [
            URLQueryItem(name: "ll", value: String(format: "%.6f,%.6f", coordinate.latitude, coordinate.longitude)),
            URLQueryItem(name: "q", value: destination),
        ]
        return parts?.url
    }
}

/// Puts the share sheet for Share ETA on a view, opened by `ShareETA.request`.
struct ShareETASheet: ViewModifier {
    let navigation: DriveNavigation
    @State private var item: ShareItem?

    struct ShareItem: Identifiable {
        let id = UUID()
        let text: String
        let arrival: Date?
        let destination: String
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: ShareETA.shared.request) { _, request in
                guard request != nil, navigation.isNavigating else { return }
                ShareETA.shared.request = nil
                let destination = navigation.destination?.title ?? "my destination"
                let update = ShareETA.shared.sentDestination == destination && ShareETA.shared.sentArrival != nil
                item = ShareItem(text: ShareETA.message(destination: destination, arrival: navigation.estimatedArrival,
                                                        coordinate: navigation.destinationCoordinate, update: update),
                                 arrival: navigation.estimatedArrival, destination: destination)
            }
            .onChange(of: navigation.isNavigating) { _, guiding in
                if !guiding { ShareETA.shared.reset() }
            }
            .sheet(item: $item) { item in
                ActivitySheet(text: item.text) { completed in
                    if completed { ShareETA.shared.sent(arrival: item.arrival, destination: item.destination) }
                }
                .presentationDetents([.medium, .large])
                .ignoresSafeArea()
            }
    }
}

/// The system share sheet, reporting whether the message went out.
private struct ActivitySheet: UIViewControllerRepresentable {
    let text: String
    let done: (Bool) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in done(completed) }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
