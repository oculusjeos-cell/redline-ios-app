import PhotosUI
import SwiftUI

/// The Garage tab: your cars, each with its photo, a few specs, and what Redline has driven with it.
struct GarageView: View {
    @Environment(Garage.self) private var garage
    @Environment(TripStore.self) private var store
    @Environment(DriveController.self) private var drive
    @Environment(\.cockpit) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var selectedID: UUID?
    @State private var editing: GarageCar?
    @State private var photoItem: PhotosPickerItem?

    private var selected: GarageCar? {
        garage.cars.first { $0.id == selectedID } ?? garage.defaultCar
    }

    var body: some View {
        CockpitPage {
            carPicker
            if let car = selected {
                carCard(car)
                GarageCarLink(car: car)
                GarageCarSpecs(car: car) { editing = car }
                onTheClock(car)
            } else {
                emptyGarage
            }
        }
        .navigationTitle("Garage")
        .sheet(item: $editing) { car in
            GarageCarEditor(car: car, isNew: !garage.cars.contains { $0.id == car.id },
                            learned: drive.vehicle.name) { saved in
                if garage.cars.contains(where: { $0.id == saved.id }) { garage.update(saved) } else { garage.add(saved) }
                selectedID = saved.id
            } remove: { car in
                garage.remove(car)
                selectedID = nil
            }
        }
        .onChange(of: photoItem) { _, item in
            guard let item, let car = selected else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                    garage.setPhoto(image, for: car)
                }
                photoItem = nil
            }
        }
        .onAppear { garage.adoptLearnedCar(drive.vehicle.name) }
        // A VIN without its details, such as one the adapter just read, is looked up on its own.
        .task(id: selected?.vin) {
            guard let car = selected, let vin = car.vin, VIN.isWellFormed(vin), car.specs?.vin != vin,
                  let specs = try? await VehicleLookup.decode(vin) else { return }
            let recalls = await VehicleLookup.recalls(for: specs)
            garage.apply(specs, recalls: recalls, to: car)
        }
    }

    // MARK: Picker

    private var carPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 16) {
                ForEach(garage.cars) { car in
                    Button { withAnimation(.snappy) { selectedID = car.id } } label: {
                        VStack(spacing: 6) {
                            avatar(car)
                                .frame(width: 64, height: 64)
                                .clipShape(Circle())
                                .overlay {
                                    Circle().strokeBorder(car.id == selected?.id ? palette.signal : palette.hairline,
                                                          lineWidth: car.id == selected?.id ? 3 : 1)
                                }
                            Text(car.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(car.id == selected?.id ? palette.ink : palette.inkSoft)
                                .lineLimit(1)
                                .frame(maxWidth: 76)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(car.title)
                    .accessibilityAddTraits(car.id == selected?.id ? .isSelected : [])
                    .accessibilityIdentifier("garage.car")
                }
                Button { editing = GarageCar(name: "", connection: garage.cars.isEmpty ? drive.vehicle.name : nil) } label: {
                    VStack(spacing: 6) {
                        Image(systemName: "plus")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(palette.signal)
                            .frame(width: 64, height: 64)
                            .background(palette.well, in: Circle())
                        Text("Add").font(.caption.weight(.semibold)).foregroundStyle(palette.inkSoft)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add a car")
                .accessibilityIdentifier("garage.add")
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func avatar(_ car: GarageCar) -> some View {
        let _ = garage.photoRevision
        if let image = garage.photo(for: car) {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            Image(systemName: "car.side.fill")
                .font(.system(size: 26))
                .foregroundStyle(palette.signal)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.well)
        }
    }

    // MARK: Card

    private func carCard(_ car: GarageCar) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            photo(car)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(car.title)
                    .font(.system(.title2, design: .rounded, weight: .heavy))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if car.id == garage.defaultCar?.id && garage.cars.count > 1 {
                    Label("Default", systemImage: "star.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color(red: 0.2, green: 0.62, blue: 0.68), in: Capsule())
                }
                Spacer(minLength: 8)
                Button("Edit") { editing = car }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.signal)
                    .padding(.horizontal, 14).frame(minHeight: 36)
                    .background(palette.well, in: Capsule())
                    .accessibilityIdentifier("garage.edit")
            }
            chips(car)
        }
    }

    private func photo(_ car: GarageCar) -> some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        let _ = garage.photoRevision
        return ZStack {
            if let image = garage.photo(for: car) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                LinearGradient(colors: [palette.face, palette.well], startPoint: .topLeading, endPoint: .bottomTrailing)
                VStack(spacing: 8) {
                    Image(systemName: "car.side.fill").font(.system(size: 54)).foregroundStyle(palette.inkFaint)
                    Text("Add a photo of your car").font(.subheadline.weight(.medium)).foregroundStyle(palette.inkSoft)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: typeSize.isAccessibilitySize ? 180 : 210)
        .clipShape(shape)
        .overlay { shape.strokeBorder(palette.hairline, lineWidth: 1).allowsHitTesting(false) }
        .overlay(alignment: .topTrailing) {
            PhotosPicker(selection: $photoItem, matching: .images) {
                Image(systemName: "camera.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(.black.opacity(0.45), in: Circle())
            }
            .accessibilityLabel(car.hasPhoto ? "Change photo" : "Add photo")
            .accessibilityIdentifier("garage.photo")
            .padding(12)
        }
    }

    private func chips(_ car: GarageCar) -> some View {
        let items: [(String, String)] = [
            car.horsepower.map { ("bolt.fill", "\($0) HP") },
            car.year.map { ("calendar", String($0)) },
            ("\(car.fuel.symbol)", car.fuel.rawValue),
            car.connection.map { ("dot.radiowaves.left.and.right", $0) },
        ].compactMap { $0 }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items, id: \.1) { item in
                    Label(item.1, systemImage: item.0)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                        .padding(.horizontal, 12).frame(minHeight: 34)
                        .background(palette.well, in: Capsule())
                }
            }
        }
    }

    // MARK: On the clock

    private func onTheClock(_ car: GarageCar) -> some View {
        let trips = garage.trips(for: car, in: store.trips)
        let miles = Int(TelemetryFormat.miles(trips.reduce(0) { $0 + $1.distanceMeters }).rounded())
        let records = DrivingRecords(trips)
        let time = trips.reduce(0) { $0 + $1.duration }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("On the clock", systemImage: "gauge.with.dots.needle.67percent")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(palette.ink)
                Spacer()
                if records.currentStreak > 1 {
                    Label("\(records.currentStreak)-day streak", systemImage: "flame.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(palette.signalFill, in: Capsule())
                }
            }
            .padding(.top, 6)
            Odometer(miles: miles)
            let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: typeSize.isAccessibilitySize ? 1 : 2)
            LazyVGrid(columns: columns, spacing: 10) {
                RecordCard(caption: "Top speed", value: TelemetryFormat.speed(records.topSpeed?.value ?? 0), unit: "mph",
                           detail: nil, large: false)
                RecordCard(caption: "Drives", value: trips.count.formatted(), unit: trips.count == 1 ? "drive" : "drives",
                           detail: nil, large: false)
                RecordCard(caption: "Time driven", value: TelemetryFormat.duration(time), unit: "total", detail: nil, large: false)
                RecordCard(caption: "Longest drive", value: TelemetryFormat.distance(records.longestDrive?.value ?? 0),
                           unit: "mi", detail: nil, large: false)
            }
        }
    }

    private var emptyGarage: some View {
        InstrumentSurface(.face) {
            VStack(spacing: 12) {
                Image(systemName: "car.side.fill").font(.system(size: 44)).foregroundStyle(palette.signal)
                Text("Your garage is empty").font(.title3.weight(.bold)).foregroundStyle(palette.ink)
                Text("Add your car to see its miles, top speed and drives.")
                    .font(.subheadline).foregroundStyle(palette.inkSoft).multilineTextAlignment(.center)
                Button { editing = GarageCar(name: "", connection: drive.vehicle.name) } label: {
                    Label("Add a car", systemImage: "plus")
                }
                .buttonStyle(CockpitButtonStyle(role: .engage))
            }
            .frame(maxWidth: .infinity)
        }
    }
}

/// Miles on the clock as an odometer: one rounded tile per digit, at least six.
struct Odometer: View {
    let miles: Int
    @Environment(\.cockpit) private var palette

    var body: some View {
        let digits = Array(String(format: "%06d", max(0, min(miles, 9_999_999))))
        HStack(spacing: 6) {
            ForEach(Array(digits.enumerated()), id: \.offset) { index, digit in
                Text(String(digit))
                    .font(.system(size: 34, weight: .heavy, design: .rounded).monospacedDigit())
                    .foregroundStyle(leading(digits, index) ? palette.inkFaint : palette.ink)
                    .frame(maxWidth: 48, minHeight: 56)
                    .frame(maxWidth: .infinity)
                    .background(palette.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentTransition(.numericText())
            }
            Text("mi").font(.headline.weight(.bold)).foregroundStyle(palette.inkSoft)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Miles on the clock")
        .accessibilityValue("\(miles) miles")
        .accessibilityIdentifier("garage.odometer")
    }

    /// Leading zeros sit back, so the real figure reads first.
    private func leading(_ digits: [Character], _ index: Int) -> Bool {
        digits[...index].allSatisfy { $0 == "0" } && index < digits.count - 1
    }
}

/// Adds or edits a car.
struct GarageCarEditor: View {
    @State var car: GarageCar
    let isNew: Bool
    let learned: String?
    let save: (GarageCar) -> Void
    let remove: (GarageCar) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var yearText = ""
    @State private var horsepowerText = ""
    @State private var mpgText = ""
    @State private var priceText = ""
    @State private var confirmingDelete = false
    @State private var vinText = ""
    @State private var looking = false
    @State private var lookupError: String?

    private var vinReady: Bool { VIN.isWellFormed(vinText) }

    var body: some View {
        NavigationStack {
            Form {
                vinSection
                Section {
                    TextField("Name, like Daily or Weekend car", text: $car.name)
                        .accessibilityIdentifier("garage.editor.name")
                    TextField("Make", text: $car.make)
                    TextField("Model", text: $car.model)
                    TextField("Year", text: $yearText).keyboardType(.numberPad)
                }
                Section {
                    Picker("Fuel", selection: $car.fuel) {
                        ForEach(GarageCar.Fuel.allCases) { Label($0.rawValue, systemImage: $0.symbol).tag($0) }
                    }
                    TextField("Horsepower", text: $horsepowerText).keyboardType(.numberPad)
                }
                if car.fuel != .electric {
                    Section {
                        LabeledContent("MPG") {
                            TextField(FuelCost.typicalMPG(car.fuel).map { "\(Int($0))" } ?? "", text: $mpgText)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .accessibilityIdentifier("garage.editor.mpg")
                        }
                        Picker("Grade", selection: Binding(get: { car.pumpGrade }, set: { car.grade = $0 })) {
                            ForEach(FuelGrade.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .accessibilityIdentifier("garage.editor.grade")
                        LabeledContent("Gas price") {
                            TextField(String(format: "%.2f", FuelCost.pricePerGallon()), text: $priceText)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .accessibilityIdentifier("garage.editor.price")
                        }
                    } header: { Text("Fuel cost") }
                }
                Section {
                    if let learned {
                        Toggle("Uses \(learned)", isOn: Binding(
                            get: { car.connection?.caseInsensitiveCompare(learned) == .orderedSame },
                            set: { car.connection = $0 ? learned : nil }))
                    } else {
                        Text("Links after your next drive").foregroundStyle(.secondary)
                    }
                } header: { Text("Connection") }
                if !isNew {
                    Section {
                        Button("Remove car", role: .destructive) { confirmingDelete = true }
                    }
                }
            }
            .navigationTitle(isNew ? "Add a car" : "Edit car")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let typed = VIN.normalized(vinText)
                        if typed.isEmpty { car.vin = nil; car.specs = nil; car.recalls = nil }
                        else if VIN.isWellFormed(typed), typed != car.vin {
                            car.vin = typed
                            if car.specs?.vin != typed { car.specs = nil; car.recalls = nil }
                        }
                        car.year = Int(yearText.trimmingCharacters(in: .whitespaces)).flatMap { (1900...2100).contains($0) ? $0 : nil }
                        car.horsepower = Int(horsepowerText.trimmingCharacters(in: .whitespaces)).flatMap { (1...5000).contains($0) ? $0 : nil }
                        car.mpg = Double(mpgText.trimmingCharacters(in: .whitespaces)).flatMap { (5...150).contains($0) ? $0 : nil }
                        let price = priceText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "$", with: "")
                        if !price.isEmpty, let dollars = Double(price) { FuelCost.setPrice(dollars, byDriver: true) }
                        save(car)
                        dismiss()
                    }
                    .accessibilityIdentifier("garage.editor.save")
                }
            }
            .confirmationDialog("Remove \(car.title)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { remove(car); dismiss() }
            } message: { Text("Your trips stay. Only the car and its photo are removed.") }
            .onAppear {
                vinText = car.vin ?? ""
                yearText = car.year.map(String.init) ?? ""
                horsepowerText = car.horsepower.map(String.init) ?? ""
                mpgText = car.mpg.map { $0.formatted(.number.precision(.fractionLength(0...1))) } ?? ""
            }
        }
    }
}

extension GarageCarEditor {
    @ViewBuilder
    var vinSection: some View {
        Section {
            HStack {
                TextField("17 characters", text: $vinText)
                    .font(.body.monospaced())
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .onChange(of: vinText) { _, typed in
                        let clean = VIN.normalized(typed)
                        if clean != typed { vinText = clean }
                        lookupError = nil
                    }
                    .accessibilityIdentifier("garage.editor.vin")
                if looking {
                    ProgressView()
                } else {
                    Button("Look up") { Task { await lookUp() } }
                        .disabled(!vinReady)
                        .accessibilityIdentifier("garage.editor.lookup")
                }
            }
            if let reported = car.reportedVIN, reported != vinText {
                Button {
                    vinText = reported
                    Task { await lookUp() }
                } label: {
                    Label("Use the VIN your car reports: \(reported)", systemImage: "cable.connector")
                        .font(.footnote)
                }
            }
            if let lookupError {
                Text(lookupError).font(.footnote).foregroundStyle(.red)
            } else if vinText.count == 17 && !vinReady {
                Text("A VIN never has I, O or Q. Those are 1 and 0.").font(.footnote).foregroundStyle(.orange)
            } else if vinReady && !VIN.checkDigitMatches(vinText) {
                Text("The check digit doesn't match. Double check the VIN, unless the car was built for outside North America.")
                    .font(.footnote).foregroundStyle(.orange)
            }
            if let specs = car.specs, specs.vin == vinText {
                ForEach(specs.rows, id: \.0) { row in
                    LabeledContent(row.0, value: row.1)
                }
                if let recalls = car.recalls {
                    LabeledContent("Recalls", value: recalls.isEmpty ? "None listed" : "\(recalls.count)")
                }
            }
        } header: {
            Text("VIN")
        }
    }

    func lookUp() async {
        let vin = VIN.normalized(vinText)
        guard VIN.isWellFormed(vin) else { return }
        looking = true
        defer { looking = false }
        do {
            let specs = try await VehicleLookup.decode(vin)
            let recalls = await VehicleLookup.recalls(for: specs)
            car.vin = vin
            car.specs = specs
            car.recalls = recalls
            car.fill(from: specs)
            yearText = car.year.map(String.init) ?? yearText
            horsepowerText = car.horsepower.map(String.init) ?? horsepowerText
            lookupError = nil
        } catch {
            lookupError = error.localizedDescription
        }
    }
}

/// The car's live link: an OBD adapter such as an OBDLink CX. Once linked, it reconnects at every drive and
/// its readings replace the GPS estimates for speed, braking and idle time across Redline.
struct GarageCarLink: View {
    let car: GarageCar
    @Environment(Garage.self) private var garage
    @Environment(OBDAdapter.self) private var obd
    @Environment(\.cockpit) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var choosing = false

    private var linked: Bool { car.adapterID != nil }
    private var connectedHere: Bool { linked && obd.connectedID == car.adapterID }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Live from the car", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(palette.ink)
                Spacer()
                statusBadge
            }
            .padding(.top, 6)
            if car.vinMismatch, let reported = car.reportedVIN {
                InstrumentSurface(.face) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("This car reports a different VIN", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.orange)
                        Text("Saved \(car.vin ?? "")\nCar \(reported)")
                            .font(.footnote.monospaced())
                            .foregroundStyle(palette.inkSoft)
                        Text("The adapter may be in another car, or the saved VIN has a typo.")
                            .font(.footnote)
                            .foregroundStyle(palette.inkSoft)
                        Button("Use the car's VIN") { garage.useReportedVIN(for: car) }
                            .buttonStyle(CockpitButtonStyle(role: .engage))
                            .accessibilityIdentifier("garage.obd.useVIN")
                    }
                }
            }
            if linked {
                readouts
                details
                HStack(spacing: 10) {
                    if !connectedHere && obd.state != .connecting && obd.state != .waiting {
                        Button { if let id = car.adapterID { obd.scan(connectingTo: id) } } label: {
                            Label("Reconnect", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(CockpitButtonStyle(role: .engage))
                        .accessibilityIdentifier("garage.obd.reconnect")
                    }
                    Button(role: .destructive) {
                        obd.disconnect()
                        garage.unlinkAdapter(from: car)
                    } label: {
                        Label("Forget adapter", systemImage: "xmark")
                    }
                    .buttonStyle(CockpitButtonStyle(role: .quiet))
                    .accessibilityIdentifier("garage.obd.forget")
                }
            } else {
                InstrumentSurface(.face) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Plug in an OBD adapter for live speed, RPM and braking from the car.")
                            .font(.subheadline)
                            .foregroundStyle(palette.inkSoft)
                        Button { choosing = true; obd.scan() } label: {
                            Label("Connect adapter", systemImage: "antenna.radiowaves.left.and.right")
                                .frame(maxWidth: .infinity)
                        }
                        // Quiet until there is an adapter: the Garage's loudest key should not be one for hardware
                        // the driver may not own yet.
                        .buttonStyle(CockpitButtonStyle(role: .quiet))
                        .accessibilityIdentifier("garage.obd.connect")
                    }
                }
            }
        }
        .sheet(isPresented: $choosing, onDismiss: { if obd.state == .scanning { obd.disconnect() } }) { chooser }
    }

    private var statusBadge: some View {
        let live = connectedHere && obd.state == .live
        let title = !linked ? "Not set up" : connectedHere || obd.state == .waiting || obd.state == .connecting ? obd.state.title : "Not connected"
        return Label(title, systemImage: live ? "circle.fill" : "circle")
            .font(.caption.weight(.bold))
            .foregroundStyle(live ? .white : palette.inkSoft)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(live ? Color.green.opacity(0.85) : palette.well, in: Capsule())
            .accessibilityIdentifier("garage.obd.status")
    }

    private var readouts: some View {
        let snap = connectedHere ? obd.snapshot : OBDSnapshot()
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: typeSize.isAccessibilitySize ? 2 : 3)
        return LazyVGrid(columns: columns, spacing: 10) {
            tile("Speed", snap.speedKph.map { TelemetryFormat.speed($0 / 3.6) }, "mph")
            tile("RPM", snap.rpm.map { $0.formatted(.number.precision(.fractionLength(0))) }, "rpm")
            tile("Coolant", snap.coolantC.map { ($0 * 9 / 5 + 32).formatted(.number.precision(.fractionLength(0))) }, "°F")
            tile("Fuel", snap.fuelPercent.map { $0.formatted(.number.precision(.fractionLength(0))) }, "%")
            tile("Load", snap.loadPercent.map { $0.formatted(.number.precision(.fractionLength(0))) }, "%")
            tile("Throttle", snap.throttlePercent.map { $0.formatted(.number.precision(.fractionLength(0))) }, "%")
        }
    }

    private func tile(_ caption: String, _ value: String?, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(caption.uppercased())
                .font(.caption2.weight(.bold))
                .tracking(1)
                .foregroundStyle(palette.inkFaint)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value ?? "--")
                    .font(.system(.title2, design: .rounded, weight: .heavy).monospacedDigit())
                    .foregroundStyle(value == nil ? palette.inkFaint : palette.ink)
                    .contentTransition(.numericText())
                Text(unit).font(.caption.weight(.semibold)).foregroundStyle(palette.inkSoft)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(palette.well, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var details: some View {
        let rows: [(String, String)] = [
            car.adapterName.map { ("Adapter", $0) },
            car.odometerKm.map { ("Car odometer", "\(TelemetryFormat.distance($0 * 1000)) mi") },
        ].compactMap { $0 }
        if !rows.isEmpty {
            VStack(spacing: 0) {
                ForEach(rows, id: \.0) { row in
                    HStack {
                        Text(row.0).foregroundStyle(palette.inkSoft)
                        Spacer()
                        Text(row.1).foregroundStyle(palette.ink).monospaced().textSelection(.enabled)
                    }
                    .font(.subheadline)
                    .padding(.vertical, 10)
                    if row.0 != rows.last?.0 { Divider() }
                }
            }
            .padding(.horizontal, 14)
            .background(palette.well, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private var chooser: some View {
        NavigationStack {
            List {
                Section {
                    if obd.found.isEmpty {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text(obd.state == .scanning ? "Looking for adapters nearby" : obd.state.title)
                                .foregroundStyle(.secondary)
                        }
                    }
                    ForEach(obd.found) { adapter in
                        Button {
                            garage.link(adapter: adapter.id, name: adapter.name, to: car)
                            obd.connect(adapter.id)
                            choosing = false
                        } label: {
                            HStack {
                                Label(adapter.name, systemImage: "cable.connector")
                                Spacer()
                                Image(systemName: adapter.rssi > -70 ? "wifi" : "wifi.exclamationmark")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityIdentifier("garage.obd.adapter")
                    }
                } footer: {
                    Text("Turn the car on with the adapter plugged in.")
                }
            }
            .navigationTitle("Connect adapter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { choosing = false } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Everything NHTSA's free decoder knows about the car's VIN, and its recalls.
struct GarageCarSpecs: View {
    let car: GarageCar
    let edit: () -> Void
    @Environment(\.cockpit) private var palette
    @State private var openRecall: VehicleRecall?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Specs", systemImage: "list.bullet.rectangle")
                .font(.title3.weight(.bold))
                .foregroundStyle(palette.ink)
                .padding(.top, 6)
            if let specs = car.specs, specs.vin == car.vin {
                VStack(spacing: 0) {
                    row("VIN", specs.vin, mono: true)
                    ForEach(specs.rows, id: \.0) { item in
                        Divider()
                        row(item.0, item.1)
                    }
                }
                .padding(.horizontal, 14)
                .background(palette.well, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                recalls
            } else if car.vin != nil {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Looking up your VIN").font(.subheadline).foregroundStyle(palette.inkSoft)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(palette.well, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            } else {
                Button(action: edit) {
                    Label("Add your VIN for the full specs and recalls", systemImage: "barcode.viewfinder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(CockpitButtonStyle(role: .quiet))
                .accessibilityIdentifier("garage.addVIN")
            }
        }
        .sheet(item: $openRecall) { recall in
            NavigationStack {
                List {
                    Section("Summary") { Text(recall.summary) }
                    if let consequence = recall.consequence, !consequence.isEmpty { Section("Risk") { Text(consequence) } }
                    if let remedy = recall.remedy, !remedy.isEmpty { Section("Fix") { Text(remedy) } }
                    Section { LabeledContent("NHTSA campaign", value: recall.campaign) } footer: {
                        Text("Recalls are listed for the model and year. A dealer can tell you if your VIN is affected and still open. Repairs for safety recalls are free.")
                    }
                }
                .navigationTitle(recall.component)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { openRecall = nil } } }
            }
        }
    }

    @ViewBuilder
    private var recalls: some View {
        if let recalls = car.recalls {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Recalls").font(.headline).foregroundStyle(palette.ink)
                    Spacer()
                    Text(recalls.isEmpty ? "None listed" : "\(recalls.count)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(recalls.isEmpty ? .green : .orange)
                }
                ForEach(recalls) { recall in
                    Button { openRecall = recall } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(recall.component).font(.subheadline.weight(.semibold)).foregroundStyle(palette.ink)
                                    .lineLimit(2).multilineTextAlignment(.leading)
                                Text(recall.campaign).font(.caption.monospaced()).foregroundStyle(palette.inkSoft)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(palette.inkFaint)
                        }
                        .padding(12)
                        .background(palette.well, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .accessibilityIdentifier("garage.recalls")
        }
    }

    private func row(_ label: String, _ value: String, mono: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(palette.inkSoft)
            Spacer(minLength: 12)
            Text(value)
                .font(mono ? .subheadline.monospaced() : .subheadline)
                .foregroundStyle(palette.ink)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.subheadline)
        .padding(.vertical, 10)
    }
}
