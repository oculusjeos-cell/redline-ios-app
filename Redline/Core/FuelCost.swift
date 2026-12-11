import Foundation

/// What a drive cost in fuel: miles over the car's MPG, at the gas price Redline last saw along a route
/// (or the one set in the Garage). An estimate, so it is shown in whole cents and never claimed exact.
enum FuelCost {
    static let priceKey = "fuel.pricePerGallon"
    static let priceSetKey = "fuel.priceSetByDriver"
    /// Used until a price is seen or set: close to the US average.
    static let fallbackPrice = 3.20

    /// Typical combined MPG by fuel, when the car has none of its own.
    static func typicalMPG(_ fuel: GarageCar.Fuel) -> Double? {
        switch fuel {
        case .gas: 26
        case .diesel: 32
        case .hybrid: 48
        case .electric: nil
        }
    }

    static func pricePerGallon(_ defaults: UserDefaults = .standard) -> Double {
        let saved = defaults.double(forKey: priceKey)
        return saved > 0 ? saved : fallbackPrice
    }

    /// The driver's own price stays until they clear it; otherwise the newest price seen along a route wins.
    static func setPrice(_ price: Double?, byDriver: Bool, _ defaults: UserDefaults = .standard) {
        if !byDriver && defaults.bool(forKey: priceSetKey) { return }
        guard let price, price > 0.5, price < 20 else {
            defaults.removeObject(forKey: priceKey)
            defaults.set(false, forKey: priceSetKey)
            return
        }
        defaults.set(price, forKey: priceKey)
        defaults.set(byDriver, forKey: priceSetKey)
    }

    /// The middle price of a search: a fair stand-in for what the driver pays around here.
    static func typical(_ prices: [Double]) -> Double? {
        let sorted = prices.filter { $0 > 0 }.sorted()
        guard !sorted.isEmpty else { return nil }
        return sorted[sorted.count / 2]
    }

    static func dollars(meters: Double, mpg: Double, price: Double) -> Double? {
        guard meters > 0, mpg > 0, price > 0 else { return nil }
        return meters / 1_609.344 / mpg * price
    }

    /// The car a trip was driven in, by its Bluetooth or CarPlay name, else the default car.
    static func car(for trip: TripSummary, in cars: [GarageCar]) -> GarageCar? {
        if let name = trip.vehicleName, let car = cars.first(where: { $0.connection == name }) { return car }
        return cars.first
    }

    static func mpg(for car: GarageCar?) -> Double? {
        guard let car else { return typicalMPG(.gas) }
        if let own = car.mpg, own > 0 { return own }
        return typicalMPG(car.fuel)
    }

    static func dollars(for trip: TripSummary, cars: [GarageCar], defaults: UserDefaults = .standard) -> Double? {
        guard let mpg = mpg(for: car(for: trip, in: cars)) else { return nil }
        return dollars(meters: trip.distanceMeters, mpg: mpg, price: pricePerGallon(defaults))
    }

    static func text(_ dollars: Double) -> String {
        dollars < 100 ? String(format: "$%.2f", dollars) : "$\(Int(dollars.rounded()))"
    }
}
