import Foundation

enum TripFiles {
    private static let signature = "REDLINE-DRIVE-BACKUP/1"

    static func outputURL(filename: String) throws -> URL {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("RedlineFiles", isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        if let children = try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey]) {
            for child in children {
                if let created = try? child.resourceValues(forKeys: [.creationDateKey]).creationDate,
                   Date().timeIntervalSince(created) > 86_400 {
                    try? files.removeItem(at: child)
                }
            }
        }
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder.appendingPathComponent(filename)
    }

    static func export(_ trip: TripDetail, format: TripExportFormat) throws -> URL {
        let url = try outputURL(filename: "Redline-\(trip.summary.id.uuidString.prefix(8)).\(format.rawValue)")
        let data: Data
        switch format {
        case .json:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .custom { date, encoder in
                var value = encoder.singleValueContainer()
                try value.encode(isoFormatter().string(from: date))
            }
            data = try encoder.encode(trip)
        case .csv: data = Data(csv(trip).utf8)
        case .gpx: data = Data(gpx(trip).utf8)
        }
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return url
    }

    private static func isoFormatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }

    private static func csv(_ trip: TripDetail) -> String {
        let date = isoFormatter()
        func quote(_ value: String) -> String { "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        func userText(_ value: String) -> String {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if let first = trimmed.first, "=+-@".contains(first) { return "'" + value }
            return value
        }
        func number(_ value: Double?) -> String { value.map { String($0) } ?? "" }
        let summary = trip.summary
        var rows = ["type,time_utc,end_time_utc,latitude,longitude,speed_mph,altitude_m,horizontal_accuracy_m,vertical_accuracy_m,heading_deg,acceleration_mps2,new_segment,distance_miles,duration_s,moving_duration_s,max_mph,average_mph,moving_average_mph,name,start_address,end_address,interrupted"]
        func row(_ fields: [String]) -> String {
            (fields + Array(repeating: "", count: max(0, 22 - fields.count))).map(quote).joined(separator: ",")
        }
        let mph = 2.2369362920544
        rows.append(row(["trip", date.string(from: summary.startedAt), date.string(from: summary.endedAt), "", "", "", "", "", "", "", "", "",
                         number(summary.distanceMeters / 1609.344), number(summary.duration), number(summary.movingDuration),
                         number(summary.maximumSpeedMPS * mph), number(summary.averageSpeedMPS * mph), number(summary.movingAverageSpeedMPS * mph),
                         userText(summary.displayName), userText(summary.startAddress ?? ""), userText(summary.endAddress ?? ""), String(summary.interrupted)]))
        for point in trip.points {
            rows.append(row(["fix", date.string(from: point.timestamp), "", number(point.latitude), number(point.longitude), number(point.speedMPS * mph),
                             point.verticalAccuracy == nil ? "" : number(point.altitude), number(point.horizontalAccuracy), number(point.verticalAccuracy),
                             number(point.heading), number(point.accelerationMPS2), String(point.isSegmentStart)]))
        }
        for stop in trip.stops {
            rows.append(row(["stop", date.string(from: stop.startedAt), date.string(from: stop.endedAt), number(stop.latitude), number(stop.longitude),
                             "", "", "", "", "", "", "", "", number(stop.duration)]))
        }
        for event in trip.events {
            rows.append(row([event.kind.rawValue, date.string(from: event.timestamp), "", number(event.latitude), number(event.longitude),
                             number(event.speedMPS * mph), "", "", "", "", number(event.accelerationMPS2)]))
        }
        return rows.joined(separator: "\r\n") + "\r\n"
    }

    private static func gpx(_ trip: TripDetail) -> String {
        let locale = Locale(identifier: "en_US_POSIX")
        func coordinate(_ value: Double) -> String { String(format: "%.8f", locale: locale, value) }
        func longitude(_ value: Double) -> String { coordinate(value >= 179.999999995 ? -180 : value) }
        func xml(_ text: String) -> String {
            let legal = text.unicodeScalars.filter { scalar in
                let n = scalar.value
                return n == 9 || n == 10 || n == 13 || (32...0xD7FF).contains(n) || (0xE000...0xFFFD).contains(n) || n >= 0x10000
            }
            return String(String.UnicodeScalarView(legal))
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        let date = isoFormatter()
        let name = xml(trip.summary.displayName)
        var output = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Redline" xmlns="http://www.topografix.com/GPX/1/1" xmlns:redline="https://redline.invalid/gpx/1">
        <metadata><name>\(name)</name><time>\(date.string(from: trip.summary.startedAt))</time></metadata>
        """
        for stop in trip.stops {
            output += "\n<wpt lat=\"\(coordinate(stop.latitude))\" lon=\"\(longitude(stop.longitude))\"><time>\(date.string(from: stop.startedAt))</time><name>Stop</name><extensions><redline:duration>\(stop.duration)</redline:duration></extensions></wpt>"
        }
        for event in trip.events {
            output += "\n<wpt lat=\"\(coordinate(event.latitude))\" lon=\"\(longitude(event.longitude))\"><time>\(date.string(from: event.timestamp))</time><name>\(event.kind.rawValue.capitalized)</name><extensions><redline:acceleration>\(event.accelerationMPS2)</redline:acceleration></extensions></wpt>"
        }
        output += "\n<trk><name>\(name)</name>"
        var segmentOpen = false
        for point in trip.points {
            if point.isSegmentStart, segmentOpen { output += "\n</trkseg>"; segmentOpen = false }
            if !segmentOpen { output += "\n<trkseg>"; segmentOpen = true }
            output += "\n<trkpt lat=\"\(coordinate(point.latitude))\" lon=\"\(longitude(point.longitude))\">"
            if point.verticalAccuracy != nil { output += "<ele>\(coordinate(point.altitude))</ele>" }
            output += "<time>\(date.string(from: point.timestamp))</time><extensions><redline:speed>\(point.speedMPS)</redline:speed><redline:horizontalAccuracy>\(point.horizontalAccuracy)</redline:horizontalAccuracy>"
            if let heading = point.heading { output += "<redline:heading>\(heading)</redline:heading>" }
            if let accuracy = point.verticalAccuracy { output += "<redline:verticalAccuracy>\(accuracy)</redline:verticalAccuracy>" }
            if let acceleration = point.accelerationMPS2 { output += "<redline:acceleration>\(acceleration)</redline:acceleration>" }
            output += "</extensions></trkpt>"
        }
        if segmentOpen { output += "\n</trkseg>" }
        return output + "\n</trk>\n</gpx>\n"
    }

    static func writeBackup(to url: URL, count: Int, record: (Int) throws -> TripDetail) throws {
        try Data().write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        let encoder = JSONEncoder()
        try file.write(contentsOf: Data("\(signature)\n\(count)\n".utf8))
        for index in 0..<count {
            try file.write(contentsOf: encoder.encode(record(index)))
            try file.write(contentsOf: Data([10]))
        }
        try file.synchronize()
    }

    static func readBackup(from url: URL, importRecord: (TripDetail) throws -> Void) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let decoder = JSONDecoder()
        var lineNumber = 0
        var expected: Int?
        var seen: Set<UUID> = []
        var line = Data()

        while let chunk = try file.read(upToCount: 65_536), !chunk.isEmpty {
            var start = chunk.startIndex
            while let newline = chunk[start...].firstIndex(of: 10) {
                line.append(contentsOf: chunk[start..<newline])
                switch lineNumber {
                case 0:
                    guard String(decoding: line, as: UTF8.self) == signature else { throw ArchiveError.invalidBackup }
                case 1:
                    guard let count = Int(String(decoding: line, as: UTF8.self)), count >= 0 else { throw ArchiveError.invalidBackup }
                    expected = count
                default:
                    guard let expected, seen.count < expected,
                          let trip = try? decoder.decode(TripDetail.self, from: line), valid(trip),
                          seen.insert(trip.summary.id).inserted else { throw ArchiveError.invalidBackup }
                    try importRecord(trip)
                }
                lineNumber += 1
                line.removeAll(keepingCapacity: true)
                start = chunk.index(after: newline)
            }
            line.append(contentsOf: chunk[start...])
            if line.count > 64 * 1024 * 1024 { throw ArchiveError.invalidBackup }
        }
        guard line.isEmpty, let expected, expected == seen.count else { throw ArchiveError.invalidBackup }
    }

    private static func valid(_ trip: TripDetail) -> Bool {
        let s = trip.summary
        let observedDuration = s.endedAt.timeIntervalSince(s.startedAt)
        guard [s.startPlaceName, s.endPlaceName].allSatisfy({ $0.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.count <= 200 } ?? true }) else { return false }
        // This also bounds values used as axes and as discrete time labels by the UI.
        guard (0...31_536_000).contains(observedDuration), abs(observedDuration - s.duration) < 1,
              s.distanceMeters <= 350 * s.duration + 100,
              s.maximumSpeedMPS <= TelemetryFilter.maximumPlausibleSpeed,
              s.averageSpeedMPS <= 350, s.movingAverageSpeedMPS <= 350 else { return false }
        guard s.name.count <= 100, s.startedAt <= s.endedAt, s.duration >= 0, s.movingDuration >= 0, s.movingDuration <= s.duration,
              [s.distanceMeters, s.maximumSpeedMPS, s.averageSpeedMPS, s.movingAverageSpeedMPS].allSatisfy({ $0.isFinite && $0 >= 0 }),
              s.pointCount == trip.points.count, s.stopCount == trip.stops.count, s.eventCount == trip.events.count else { return false }
        var last: Date?
        var ids: Set<UUID> = []
        for point in trip.points {
            guard (s.startedAt...s.endedAt).contains(point.timestamp), last.map({ $0 < point.timestamp }) ?? point.isSegmentStart,
                  ids.insert(point.id).inserted, Geo.valid(latitude: point.latitude, longitude: point.longitude),
                  (0...TelemetryFilter.maximumPlausibleSpeed).contains(point.speedMPS), (0...45).contains(point.horizontalAccuracy),
                  point.altitude.isFinite, point.heading.map({ (0..<360).contains($0) }) ?? true,
                  point.verticalAccuracy.map({ $0 >= 0 && $0.isFinite }) ?? true,
                  point.accelerationMPS2.map({ abs($0) <= 12 }) ?? true else { return false }
            last = point.timestamp
        }
        return trip.stops.allSatisfy { stop in
            Geo.valid(latitude: stop.latitude, longitude: stop.longitude) && stop.startedAt >= s.startedAt && stop.endedAt <= s.endedAt && stop.duration >= 0
        } && trip.events.allSatisfy { event in
            Geo.valid(latitude: event.latitude, longitude: event.longitude) && (s.startedAt...s.endedAt).contains(event.timestamp)
                && abs(event.accelerationMPS2) <= 12 && (0...TelemetryFilter.maximumPlausibleSpeed).contains(event.speedMPS)
        }
    }
}
