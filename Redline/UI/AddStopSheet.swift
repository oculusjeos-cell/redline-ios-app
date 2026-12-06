import SwiftUI

/// Picks a place to drive through on the way: a search like the Map's, with saved places first.
/// Then it asks whether to stop there before the destination or go on to it after, since that changes the route.
/// Before adds it after any stops already on the route; after makes it the new end of the trip.
struct AddStopSheet: View {
    let navigation: DriveNavigation
    let saved: SavedPlaces
    let choose: (_ place: NavigationPlace, _ afterDestination: Bool) -> Void
    @State private var picked: NavigationPlace?
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var search: NavigationSearch?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                TextField("Search for a stop", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($focused)
                    .onSubmit { search?.submit(query, near: navigation.searchCoordinate) }
                    .accessibilityIdentifier("navigation.stopSearchField")
                if let search {
                    InlineDestinationResults(query: query, search: search, visited: [], saved: saved.places,
                                             recents: saved.recents, activeGuidance: false,
                                             choose: pick, submit: { search.submit(query, near: navigation.searchCoordinate) },
                                             localError: nil, maximumHeight: 520)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .navigationTitle("Add a stop")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("navigation.stopCancel")
                }
            }
        }
        .onAppear {
            if search == nil { search = navigation.makeStopSearch() }
            focused = true
        }
        .onChange(of: query) { _, value in search?.update(value, near: navigation.searchCoordinate) }
        .confirmationDialog(picked.map { "When do you want to stop at \($0.title)?" } ?? "Add a stop",
                            isPresented: Binding(get: { picked != nil }, set: { if !$0 { picked = nil } }),
                            titleVisibility: .visible, presenting: picked) { place in
            Button("Before \(destinationTitle)") { add(place, after: false) }
                .accessibilityIdentifier("navigation.stopBefore")
            Button("After \(destinationTitle)") { add(place, after: true) }
                .accessibilityIdentifier("navigation.stopAfter")
            Button("Cancel", role: .cancel) { picked = nil }
        } message: { _ in
            Text("Before stops on the way. After goes on from \(destinationTitle) and ends the trip there.")
        }
        .onDisappear { search?.clear() }
    }

    private var destinationTitle: String { navigation.destination?.title ?? "your destination" }

    private func pick(_ place: NavigationPlace) {
        focused = false
        picked = place
    }

    private func add(_ place: NavigationPlace, after: Bool) {
        picked = nil
        choose(place, after)
        dismiss()
    }
}
