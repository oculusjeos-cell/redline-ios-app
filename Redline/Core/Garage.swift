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
    /// The car's VIN, typed in the editor or read from the car through the adapter.
    var vin: String?
    var odometerKm: Double?
    /// The VIN the adapter read, kept apart when it differs from `vin` so the driver can choose.
    var reportedVIN: String?
    /// What NHTSA's free decoder knows about `vin`, and its recalls for the model.
    var specs: VehicleSpecs?
    var recalls: [VehicleRecall]?
    /// Combined miles per gallon, for trip fuel costs. Nil uses a typical figure for the fuel.
    var mpg: Double?
    /// The grade bought at the pump, for gas prices along a route. Nil follows the fuel.
    var grade: FuelGrade?

    /// The grade to price: the driver's choice, else what the fuel implies.
    var pumpGrade: FuelGrade { grade ?? (fuel == .diesel ? .diesel : .regular) }

    /// The adapter read a VIN that is not the one saved for this car.
    var vinMismatch: Bool { reportedVIN != nil && vin != nil && reportedVIN != vin }

    /// Make, model, year, fuel and power from a decoded VIN, where it has them.
    mutating func fill(from specs: VehicleSpecs) {
        if let make = specs.make { self.make = make }
        if let model = [specs.model, specs.series].compactMap({ $0 }).joined(separator: " ").nilIfBlank { self.model = model }
        if let year = specs.year { self.year = year }
        if let fuel = specs.garageFuel { self.fuel = fuel }
        if let horsepower = specs.horsepower { self.horsepower = horsepower }
    }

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
    /// A VIN read from the car fills an empty VIN; one that differs from the saved VIN waits for the
    /// driver's choice instead of replacing it.
    func record(vin: String?, odometerKm: Double?, adapter id: UUID) {
        guard var car = cars.first(where: { $0.adapterID == id }) else { return }
        var changed = false
        if let vin, VIN.isWellFormed(vin) {
            if car.vin == nil { car.vin = vin; changed = true }
            if car.reportedVIN != vin { car.reportedVIN = vin; changed = true }
        }
        if let odometerKm, odometerKm > 0, abs((car.odometerKm ?? 0) - odometerKm) >= 1 { car.odometerKm = odometerKm; changed = true }
        if changed { update(car) }
    }

    /// Takes the VIN the car reported over the saved one.
    func useReportedVIN(for car: GarageCar) {
        guard var updated = cars.first(where: { $0.id == car.id }), let reported = updated.reportedVIN else { return }
        updated.vin = reported
        updated.specs = nil
        updated.recalls = nil
        update(updated)
    }

    /// Saves a decoded VIN and fills the car's make, model, year, fuel and power from it. The car's own
    /// name stays.
    func apply(_ specs: VehicleSpecs, recalls: [VehicleRecall]?, to car: GarageCar) {
        guard var updated = cars.first(where: { $0.id == car.id }), updated.vin == specs.vin else { return }
        updated.specs = specs
        if let recalls { updated.recalls = recalls }
        updated.fill(from: specs)
        update(updated)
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

    /// Writes a photo that came from iCloud sync, as it is.
    func setPhotoData(_ data: Data, for id: UUID) {
        guard let folder, let url = photoURL(for: id) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard (try? data.write(to: url, options: .atomic)) != nil else { return }
        photoRevision += 1
    }

    /// Takes the whole list of cars, as iCloud sync merged it.
    func replaceAll(_ cars: [GarageCar]) {
        guard cars != self.cars else { return }
        self.cars = cars
        save()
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

private extension String {
    var nilIfBlank: String? { trimmingCharacters(in: .whitespaces).isEmpty ? nil : self }
}
