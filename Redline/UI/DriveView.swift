import CoreLocation
import SwiftUI

struct DriveView: View {
    @Environment(DriveController.self) private var drive
    @Environment(TripStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.openURL) private var openURL
    @Environment(\.cockpit) private var palette

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            CockpitPage {
                cluster(at: context.date)

                Button(action: record) {
                    Label(drive.isRecording ? "End trip" : "Start trip",
                          systemImage: drive.isRecording ? "stop.fill" : "record.circle")
                }
                .buttonStyle(CockpitButtonStyle(role: drive.isRecording ? .halt : .engage))
                .accessibilityIdentifier("drive.record")

                if drive.authorization == .notDetermined && !drive.isRecording {
                    Button("Enable location access", action: drive.requestLocationAccess)
                        .buttonStyle(CockpitButtonStyle(role: .quiet))
                } else if requiresLocationSettings, let settings = URL(string: UIApplication.openSettingsURLString) {
                    Button("Open location settings") { openURL(settings) }
                        .buttonStyle(CockpitButtonStyle(role: .quiet))
                }

                if let trip = drive.liveTrip { tripMetrics(trip, at: context.date) }
                dayMetrics(at: context.date)
            }
        }
        .navigationTitle("Redline")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Image(systemName: "steeringwheel")
                    .font(.title3.weight(.medium))
                    .foregroundStyle(palette.signal)
                    .accessibilityHidden(true)
            }
        }
    }

    // MARK: Instrument cluster

    private func cluster(at now: Date) -> some View {
        let speed = currentSpeed(at: now)
        let fix = speed == nil ? nil : drive.latestPoint
        return InstrumentSurface(.face) {
            VStack(spacing: 0) {
                status
                SpeedInstrument(speedMPS: speed, peakMPS: drive.liveTrip?.maximumSpeedMPS)
                    .padding(.top, 6)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "location.fill")
                        .accessibilityHidden(true)
                    Text(locationStatus(at: now))
                        .multilineTextAlignment(.center)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.inkSoft)
                .frame(maxWidth: .infinity)
                .padding(.top, 2)
                vitals(fix)
                    .padding(.top, 16)
            }
        }
    }

    private var status: some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            HStack(spacing: 8) {
                StatusBeacon(active: drive.isRecording)
                Text(drive.isRecording ? "Recording" : "Live speed")
                    .font(CockpitType.status)
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !stacked { Spacer(minLength: 8) }
            if drive.isRecording {
                InstrumentTag(tripSource)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// What started the trip in progress.
    private var tripSource: String {
        if drive.isVehicleTrip { return "Vehicle" }
        return drive.isAutomaticTrip ? "Automatic" : "Manual"
    }

    /// Heading, elevation and longitudinal g from the latest fix. Blank while the fix is stale.
    private func vitals(_ fix: TripPoint?) -> some View {
        let heading = fix.flatMap { $0.heading }
        let acceleration = fix.flatMap { $0.accelerationMPS2 }
        return readoutLayout(spacing: 8) {
            InstrumentWell {
                InstrumentReadout(title: "Heading",
                                  value: heading.map { TelemetryFormat.bearing($0) + "°" } ?? TelemetryFormat.blank,
                                  unit: heading.map { TelemetryFormat.compass($0) },
                                  scale: .compact,
                                  spoken: heading.map { "\(TelemetryFormat.bearing($0)) degrees \(TelemetryFormat.compass($0))" } ?? "Unavailable")
            }
            InstrumentWell {
                InstrumentReadout(title: "Elevation",
                                  value: fix.map { TelemetryFormat.feet($0.altitude) } ?? TelemetryFormat.blank,
                                  unit: "ft",
                                  scale: .compact,
                                  spoken: fix.map { "\(TelemetryFormat.feet($0.altitude)) feet" } ?? "Unavailable")
            }
            InstrumentWell {
                InstrumentReadout(title: "G-force",
                                  value: acceleration.map { TelemetryFormat.gForce($0) } ?? TelemetryFormat.blank,
                                  unit: "g",
                                  scale: .compact,
                                  spoken: acceleration.map { "\(TelemetryFormat.gForce($0)) g" } ?? "Unavailable")
            }
        }
    }

    // MARK: Panels

    private func tripMetrics(_ trip: TripSummary, at now: Date) -> some View {
        InstrumentSurface {
            VStack(alignment: .leading, spacing: 16) {
                InstrumentHeader(title: "Current trip",
                                 detail: "Since \(trip.startedAt.formatted(date: .omitted, time: .shortened))")
                readoutLayout {
                    InstrumentReadout(title: "Distance", value: TelemetryFormat.distance(trip.distanceMeters), unit: "mi", scale: .primary,
                                      spoken: "\(TelemetryFormat.distance(trip.distanceMeters)) miles")
                    InstrumentReadout(title: "Elapsed", value: TelemetryFormat.span(now.timeIntervalSince(trip.startedAt)), scale: .primary,
                                      spoken: TelemetryFormat.spokenSpan(now.timeIntervalSince(trip.startedAt)))
                }
                InstrumentRule()
                readoutLayout {
                    speedReadout("Top speed", trip.maximumSpeedMPS)
                    speedReadout("Average", trip.averageSpeedMPS)
                    speedReadout("Moving avg.", trip.movingAverageSpeedMPS, spokenTitle: "Moving average")
                }
            }
        }
    }

    private func dayMetrics(at now: Date) -> some View {
        let today = store.today(at: now, active: drive.liveTrip)
        let best = max(store.trips.map(\.maximumSpeedMPS).max() ?? 0, drive.liveTrip?.maximumSpeedMPS ?? 0)
        return InstrumentSurface {
            VStack(alignment: .leading, spacing: 16) {
                InstrumentHeader(title: "Today",
                                 detail: now.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                readoutLayout {
                    InstrumentReadout(title: "Distance", value: TelemetryFormat.distance(today.distanceMeters), unit: "mi",
                                      spoken: "\(TelemetryFormat.distance(today.distanceMeters)) miles")
                    InstrumentReadout(title: "Driving time", value: TelemetryFormat.span(today.duration),
                                      spoken: TelemetryFormat.spokenSpan(today.duration))
                }
                InstrumentRule()
                speedReadout("Lifetime top speed", best)
            }
        }
    }

    private func speedReadout(_ title: String, _ metersPerSecond: Double, spokenTitle: String? = nil) -> some View {
        InstrumentReadout(title: title, value: TelemetryFormat.speed(metersPerSecond), unit: "mph",
                          spoken: "\(TelemetryFormat.speed(metersPerSecond)) miles per hour")
            .accessibilityLabel(spokenTitle ?? title)
    }

    private func readoutLayout<Content: View>(spacing: CGFloat = 10, @ViewBuilder content: () -> Content) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing + 4))
            : AnyLayout(HStackLayout(alignment: .top, spacing: spacing))
        return layout { content() }
    }

    // MARK: State

    private func record() {
        if drive.isRecording { drive.stopTrip() } else { drive.startManualTrip() }
    }

    private func currentSpeed(at now: Date) -> Double? {
        guard let point = drive.latestPoint,
              now.timeIntervalSince(point.timestamp) < 10 else { return nil }
        return drive.liveSpeedMPS
    }

    private func locationStatus(at now: Date) -> String {
        if drive.authorization == .notDetermined { return "Location access required" }
        if currentSpeed(at: now) == nil { return drive.statusText }
        guard let point = drive.latestPoint, point.horizontalAccuracy > 0 else { return "GPS connected" }
        return "GPS ±\(TelemetryFormat.feet(point.horizontalAccuracy)) ft"
    }

    private var requiresLocationSettings: Bool {
        switch drive.authorization {
        case .authorizedAlways, .authorizedWhenInUse: !drive.isPrecise
        case .denied, .restricted: true
        default: false
        }
    }
}

/// The primary instrument: arc gauge with the reading set in the middle of the dial.
private struct SpeedInstrument: View {
    let speedMPS: Double?
    /// Fastest speed of the trip in progress, shown as a marker on the rim.
    let peakMPS: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.cockpit) private var palette
    @ScaledMetric(relativeTo: .largeTitle) private var digits = 88.0

    private static let fullScaleMPH = 120
    private static let redlineMPH = 100

    private func share(_ metersPerSecond: Double) -> Double {
        min(1, max(0, TelemetryFormat.mph(metersPerSecond) / Double(Self.fullScaleMPH)))
    }

    var body: some View {
        // At accessibility sizes the unit leaves the dial and sits under it at full
        // scaled size, so nothing inside the fixed dial opening can overflow.
        let roomy = typeSize.isAccessibilitySize
        let level = share(speedMPS ?? 0)
        VStack(spacing: 2) {
            gauge(level: level, unitInside: !roomy)
            if roomy {
                Text("Miles per hour")
                    .font(.system(.body, design: .monospaced, weight: .bold))
                    .foregroundStyle(palette.inkSoft)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 6)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Current speed")
        .accessibilityValue(speedMPS.map { "\(TelemetryFormat.speed($0)) miles per hour" } ?? "Waiting for GPS")
        .accessibilityIdentifier("drive.speed")
    }

    private func gauge(level: Double, unitInside: Bool) -> some View {
        SpeedGauge(fraction: level,
                   peak: peakMPS.map { share($0) },
                   fullScale: Self.fullScaleMPH,
                   majorStep: 20,
                   redlineFrom: Double(Self.redlineMPH) / Double(Self.fullScaleMPH),
                   palette: palette)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: level)
            .aspectRatio(1.3, contentMode: .fit)
            .frame(maxWidth: 380)
            .overlay {
                GeometryReader { proxy in
                    let dial = DialGeometry(size: proxy.size)
                    VStack(spacing: 0) {
                        Text(speedMPS.map { TelemetryFormat.speed($0) } ?? TelemetryFormat.blank)
                            .font(.system(size: min(digits, 112), weight: .medium, design: .monospaced))
                            .tracking(-3)
                            .lineLimit(1)
                            .minimumScaleFactor(0.4)
                            .foregroundStyle(speedMPS == nil ? palette.inkSoft : palette.ink)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                        if unitInside {
                            Text("MPH")
                                .font(.system(.caption, design: .monospaced, weight: .bold))
                                .tracking(3)
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                                .foregroundStyle(palette.inkSoft)
                        }
                    }
                    // The reading is boxed to the clear centre of the dial and shrinks to fit it.
                    .frame(width: max(80, (dial.radius - 54) * 2), height: dial.radius * 1.02)
                    .position(x: dial.center.x, y: dial.center.y + dial.radius * 0.08)
                }
            }
    }
}
