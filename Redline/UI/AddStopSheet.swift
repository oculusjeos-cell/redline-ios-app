import SwiftUI

/// Picks a place to drive through on the way: a search like the Map's, with saved places first.
/// The chosen place is added after any stops already on the route.
struct AddStopSheet: View {
    let navigation: DriveNavigation
    let saved: SavedPlaces
    let choose: (NavigationPlace) -> Void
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
        .onDisappear { search?.clear() }
    }

    private func pick(_ place: NavigationPlace) {
        choose(place)
        dismiss()
    }
}
