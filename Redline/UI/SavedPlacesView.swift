import Contacts
import ContactsUI
import CoreLocation
import MapKit
import SwiftUI

struct SavedPlacesView: View {
    let saved: SavedPlaces
    let choose: (SavedPlace) -> Void
    let edit: (SavedPlace) -> Void
    let chooseOnMap: (SavedPlace.Kind) -> Void
    let imported: (SavedPlace) -> Void
    let showParking: () -> Void
    @Environment(DriveController.self) private var drive
    @Environment(\.dismiss) private var dismiss
    @State private var contactKind: SavedPlace.Kind?
    @State private var selectedPostal: (SavedPlace.Kind, CNPostalAddress)?
    @State private var geocoder = CLGeocoder()
    @State private var importTask: Task<Void, Never>?
    @State private var importing = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let pin = drive.parkedCar.pin {
                    Section("Parked car") {
                        Button(action: showParking) {
                            key("Parked \(pin.parkedAt.formatted(date: .abbreviated, time: .shortened))", symbol: "car.fill")
                        }
                    }
                } else if let status = drive.parkedCar.status {
                    Section("Parking") { Text(status).font(.footnote) }
                }
                Section {
                    ForEach([SavedPlace.Kind.home, .work]) { kind in
                        if let place = saved.places.first(where: { $0.kind == kind }) { placeRow(place) }
                        else { Button { chooseOnMap(kind) } label: { key("Set \(kind.rawValue)", symbol: kind.symbol) } }
                    }
                }
                Section("Family") {
                    ForEach(saved.places.filter { $0.kind == .family }) { placeRow($0) }
                    Button { chooseOnMap(.family) } label: { Label("Add family place", systemImage: SavedPlace.Kind.family.symbol) }
                }
                Section("Favorites") {
                    ForEach(saved.places.filter { $0.kind == .favorite }) { placeRow($0) }
                    Button { chooseOnMap(.favorite) } label: { Label("Add favorite", systemImage: "star") }
                }
                Section {
                    ForEach([SavedPlace.Kind.home, .work]) { kind in
                        Button { contactKind = kind } label: {
                            key("Import \(kind.rawValue) from a selected contact", symbol: "person.crop.rectangle")
                        }
                        .disabled(importing)
                    }
                    if importing { ProgressView("Finding selected address") }
                } header: { Text("Optional contact import") } footer: {
                    Text("You choose one postal address labeled Home or Work in the system picker. Redline does not read your address book. Only the selected address is sent to Apple to find its map location, then saved locally after you confirm.")
                }
                if saved.rejectedRecords > 0 { Text("\(saved.rejectedRecords) invalid saved-place records could not be loaded.").font(.footnote) }
            }
            .navigationTitle("Saved")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $contactKind, onDismiss: resolveSelectedPostal) { kind in
                PostalContactPicker(kind: kind) { address in selectedPostal = (kind, address); contactKind = nil }
            }
            .alert("Address unavailable", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") { error = nil }
            } message: { Text(error ?? "") }
            .onDisappear { importTask?.cancel(); geocoder.cancelGeocode() }
        }
    }
    /// A list key with its words in ink and only the symbol in the accent, so a sheet of actions does
    /// not read as a wall of red. The two Add keys keep the accent: they are the actions here.
    /// `Color.primary` is the label color; the `.primary` style inside a button is the button's tint.
    private func key(_ title: String, symbol: String) -> some View {
        Label {
            Text(title).foregroundStyle(Color.primary).fixedSize(horizontal: false, vertical: true)
        } icon: { Image(systemName: symbol) }
    }
    private func placeRow(_ place: SavedPlace) -> some View {
        Button { choose(place) } label: {
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    Text(place.name).foregroundStyle(Color.primary)
                    if !place.address.isEmpty { Text(place.address).font(.caption).foregroundStyle(Color.secondary) }
                }
                .fixedSize(horizontal: false, vertical: true)
            } icon: { Image(systemName: place.kind.symbol) }
        }
        .accessibilityIdentifier("saved.place.\(place.id.uuidString)")
        .swipeActions {
            Button("Delete", role: .destructive) { saved.remove(place.id) }
            Button("Edit") { edit(place) }.tint(.blue)
        }
        .contextMenu {
            Button("Edit", systemImage: "pencil") { edit(place) }
            Button("Delete saved place", systemImage: "trash", role: .destructive) { saved.remove(place.id) }
        }
    }
    private func resolveSelectedPostal() {
        guard let (kind, address) = selectedPostal else { return }
        selectedPostal = nil
        importing = true
        importTask = Task {
            let deadline = Task { do { try await Task.sleep(for: .seconds(15)); geocoder.cancelGeocode() } catch { } }
            defer { deadline.cancel(); importing = false }
            do {
                let marks = try await geocoder.geocodePostalAddress(address)
                try Task.checkCancellation()
                guard let mark = marks.first, let location = mark.location else { throw SavedPlaces.SaveError.invalid }
                let display = CNPostalAddressFormatter.string(from: address, style: .mailingAddress).replacingOccurrences(of: "\n", with: ", ")
                imported(SavedPlace(kind: kind, name: kind.rawValue, address: display,
                                    latitude: location.coordinate.latitude, longitude: location.coordinate.longitude))
            } catch { if !Task.isCancelled { self.error = "Apple could not locate the selected address. Choose an address on the map instead." } }
        }
    }
}

struct SavedPlaceEditor: View {
    let saved: SavedPlaces
    let replace: (SavedPlace) -> Void
    @State var place: SavedPlace
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    var body: some View {
        NavigationStack {
            Form {
                Section("Place") {
                    TextField("Name", text: $place.name).accessibilityIdentifier("saved.name")
                    Picker("Category", selection: $place.kind) { ForEach(SavedPlace.Kind.allCases) { Label($0.rawValue, systemImage: $0.symbol).tag($0) } }
                    Text(place.address.isEmpty ? "Resolved map location" : place.address).font(.subheadline).foregroundStyle(.secondary)
                    Button("Choose another address on map") { replace(place) }
                }
                Section { Text("Saved on this iPhone. Home and Work each have one preset. Family and Favorites can contain multiple named places.").font(.footnote) }
            }
            .navigationTitle("Save place")
            .onChange(of: place.kind) { _, kind in
                if kind == .home || kind == .work { place.name = kind.rawValue }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do { place.name = place.name.trimmingCharacters(in: .whitespacesAndNewlines); try saved.save(place); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }
                    .disabled(!place.isValid).accessibilityIdentifier("saved.save")
                }
            }
            .alert("Could not save place", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") { error = nil }
            } message: { Text(error ?? "") }
        }
    }
}

private struct PostalContactPicker: UIViewControllerRepresentable {
    let kind: SavedPlace.Kind
    let selected: (CNPostalAddress) -> Void
    @Environment(\.dismiss) private var dismiss
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> CNContactPickerViewController {
        let picker = CNContactPickerViewController()
        picker.delegate = context.coordinator
        picker.displayedPropertyKeys = [CNContactPostalAddressesKey]
        picker.predicateForEnablingContact = NSPredicate(format: "postalAddresses.@count > 0")
        picker.predicateForSelectionOfContact = NSPredicate(value: false)
        picker.predicateForSelectionOfProperty = NSPredicate(format: "key == %@ AND label == %@", CNContactPostalAddressesKey, kind == .home ? CNLabelHome : CNLabelWork)
        return picker
    }
    func updateUIViewController(_ controller: CNContactPickerViewController, context: Context) { }
    final class Coordinator: NSObject, CNContactPickerDelegate {
        let parent: PostalContactPicker
        init(_ parent: PostalContactPicker) { self.parent = parent }
        func contactPickerDidCancel(_ picker: CNContactPickerViewController) { parent.dismiss() }
        func contactPicker(_ picker: CNContactPickerViewController, didSelect property: CNContactProperty) {
            guard property.key == CNContactPostalAddressesKey,
                  property.label == (parent.kind == .home ? CNLabelHome : CNLabelWork),
                  let address = property.value as? CNPostalAddress else { return }
            parent.selected(address)
        }
    }
}
