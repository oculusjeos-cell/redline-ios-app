import Foundation
import Observation
import UIKit

/// A car in the Garage: what the driver says about it, and the Bluetooth or CarPlay name that ties trips to it.
struct GarageCar: Codable, Identifiable, Equatable, Sendable {
    enum Fuel: String, Codable, CaseIterable, Identifiable, Sendable {
        case gas = "Gas", diesel = "Diesel", hybrid = "Hybrid", electric = "Electric"
        var id: Self { self }
        var symbol: String {
            switch self {
            case .gas, .diesel: "fuelpump.fill"
            case .hybrid: "leaf.fill"
            case .electric: "bolt.fill"
            }
        }
    }

    var id = UUID()
    var name: String
    var make: String = ""
    var model: String = ""
    var year: Int?
    var fuel: Fuel = .gas
    var horsepower: Int?
    /// The car's Bluetooth or CarPlay name, as trips record it. Nil matches no trip by name.
    var connection: String?
    var hasPhoto = false
    /// The OBD adapter plugged into this car, such as an OBDLink CX. Redline reconnects to it on its own.
    var adapterID: UUID?
    var adapterName: String?
    /// Read from the car through the adapter.
    var vin: String?
    var odometerKm: Double?

    var title: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let built = [make, model].filter { !$0.isEmpty }.joined(separator: " ")
        return built.isEmpty ? "My car" : built
    }
}

/// The driver's cars, saved on this iPhone with their photos. The first car is the default: it takes the
/// trips no other car's connection claims.
@MainActor @Observable
final class Garage {
    private(set) var cars: [GarageCar] = []
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let folder: URL?
    /// Bumps when a photo changes, so views reload the image.
    private(set) var photoRevision = 0

    static let key = "garage.cars.v1"

    init(defaults: UserDefaults = .standard, folder: URL? = Garage.defaultFolder) {
        self.defaults = defaults
        self.folder = folder
        if let data = defaults.data(forKey: Self.key), let saved = try? JSONDecoder().decode([GarageCar].self, from: data) {
            cars = saved
        }
    }

    nonisolated static var defaultFolder: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Garage", isDirectory: true)
    }

    var defaultCar: GarageCar? { cars.first }

    /// The learned car shows in the Garage on its own the first time, so there is nothing to set up.
    func adoptLearnedCar(_ name: String?) {
        guard cars.isEmpty, let name, !name.isEmpty else { return }
        cars = [GarageCar(name: name, connection: name)]
        save()
    }

    func add(_ car: GarageCar) {
        cars.append(car)
        save()
    }

    func update(_ car: GarageCar) {
        guard let index = cars.firstIndex(where: { $0.id == car.id }) else { return }
        cars[index] = car
        save()
    }

    func makeDefault(_ car: GarageCar) {
        guard let index = cars.firstIndex(where: { $0.id == car.id }), index > 0 else { return }
        cars.insert(cars.remove(at: index), at: 0)
        save()
    }

    func remove(_ car: GarageCar) {
        cars.removeAll { $0.id == car.id }
        if let url = photoURL(for: car.id) { try? FileManager.default.removeItem(at: url) }
        save()
    }

    // MARK: OBD

    /// The car that has an adapter, the default first.
    var linkedCar: GarageCar? { cars.first { $0.adapterID != nil } }

    func link(adapter id: UUID, name: String, to car: GarageCar) {
        for var other in cars where other.adapterID == id && other.id != car.id {
            other.adapterID = nil
            other.adapterName = nil
            update(other)
        }
        guard var linked = cars.first(where: { $0.id == car.id }) else { return }
        linked.adapterID = id
        linked.adapterName = name
        update(linked)
    }

    func unlinkAdapter(from car: GarageCar) {
        guard var linked = cars.first(where: { $0.id == car.id }) else { return }
        linked.adapterID = nil
        linked.adapterName = nil
        update(linked)
    }

    /// Keeps what the car reports about itself: its VIN, and its odometer when the car shares it.
    func record(vin: String?, odometerKm: Double?, adapter id: UUID) {
        guard var car = cars.first(where: { $0.adapterID == id }) else { return }
        var changed = false
        if let vin, car.vin != vin { car.vin = vin; changed = true }
        if let odometerKm, odometerKm > 0, abs((car.odometerKm ?? 0) - odometerKm) >= 1 { car.odometerKm = odometerKm; changed = true }
        if changed { update(car) }
    }

    // MARK: Photos

    func photoURL(for id: UUID) -> URL? { folder?.appendingPathComponent("\(id.uuidString).jpg") }

    func photo(for car: GarageCar) -> UIImage? {
        guard car.hasPhoto, let url = photoURL(for: car.id) else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    /// Saves a photo scaled to 1600 px on its long side, as JPEG.
    func setPhoto(_ image: UIImage, for car: GarageCar) {
        guard let folder, let url = photoURL(for: car.id) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let scale = min(1, 1600 / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let resized = UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let data = resized.jpegData(compressionQuality: 0.85), (try? data.write(to: url, options: .atomic)) != nil else { return }
        var updated = car
        updated.hasPhoto = true
        update(updated)
        photoRevision += 1
    }

    // MARK: Trips

    /// The trips a car drove: those its connection named, and for the default car also the trips no car's
    /// connection claims. With one car, every trip is its.
    func trips(for car: GarageCar, in all: [TripSummary]) -> [TripSummary] {
        guard cars.count > 1 else { return all }
        let claimed = Set(cars.compactMap { $0.connection?.lowercased() })
        return all.filter { trip in
            if let vehicle = trip.vehicleName?.lowercased(), claimed.contains(vehicle) {
                return car.connection?.lowercased() == vehicle
            }
            return car.id == defaultCar?.id
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(cars) { defaults.set(data, forKey: Self.key) }
    }
}
