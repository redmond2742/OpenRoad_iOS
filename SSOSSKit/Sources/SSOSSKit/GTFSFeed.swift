//
//  GTFSFeed.swift
//  SSOSSKit
//
//  Bus stops as things to photograph, from a standard GTFS feed.
//
//  GTFS describes a transit network, not an inspection round, so two things have
//  to be recovered before a stop can be driven past and photographed.
//
//  **Which side of the road it is on.** `stops.txt` gives a point and nothing
//  else — no bearing, no side. But a stop is only ever served in the direction
//  its buses travel, and `stop_times.txt` records the order stops are visited on
//  every trip. The bearing from the previous stop to this one is therefore the
//  direction a vehicle is heading as it arrives, and averaging that over every
//  trip that serves the stop is a good estimate of the direction to photograph
//  from. In the County Connection feed this recovers a bearing for all 1,220
//  stops, and the pair either side of a road come out correctly opposed —
//  Buchanan Rd westbound 270°, eastbound 90°.
//
//  **How far short to shoot from.** There is no equivalent of a posted speed or
//  a MUTCD table here: it is a survey decision, so it is supplied by the caller
//  and defaults to 75 ft.
//
//  Only `stops.txt` and `stop_times.txt` are read. `shapes.txt` is the largest
//  file in a feed and would give smoother bearings, but it is keyed to route
//  geometry rather than to stops and is not worth five megabytes of parsing for
//  an answer the stop order already gives.
//

import Foundation

// MARK: - Records

/// One boarding location, ready to be photographed.
public struct TransitStop: Codable, Hashable, Sendable, Identifiable {
    public var stopID: String
    /// The rider-facing code on the pole, when the feed carries one. Often what
    /// an inspector is actually looking for.
    public var code: String?
    public var name: String
    public var point: GeoPoint

    /// Direction of travel of a vehicle arriving at this stop, or nil when the
    /// feed gives no way to tell.
    public var bearing: Double?

    /// How consistently the trips serving this stop agree on that direction,
    /// from 0 to 1.
    ///
    /// The resultant length of the averaged unit bearings. One means every trip
    /// approaches identically; near zero means the stop is served in opposing
    /// directions — a loop terminus, or a single pole used by both directions —
    /// and the bearing is not meaningful.
    public var directionConsistency: Double

    /// How many trip legs contributed to the bearing.
    public var tripCount: Int

    public var id: String { stopID }

    public init(
        stopID: String,
        code: String? = nil,
        name: String,
        point: GeoPoint,
        bearing: Double? = nil,
        directionConsistency: Double = 0,
        tripCount: Int = 0
    ) {
        self.stopID = stopID
        self.code = code
        self.name = name
        self.point = point
        self.bearing = bearing
        self.directionConsistency = directionConsistency
        self.tripCount = tripCount
    }

    /// Below this the averaged bearing is noise rather than a direction.
    ///
    /// Two opposed trips cancel to zero; the threshold keeps a stop whose trips
    /// mostly agree and rejects one used in both directions.
    public static let minimumConsistency = 0.6

    public var hasUsableBearing: Bool {
        bearing != nil && directionConsistency >= Self.minimumConsistency
    }
}

/// What a GTFS feed yields for our purposes: stops, and what went wrong.
public struct GTFSFeed: Sendable {
    public var agencyName: String?
    public var stops: [TransitStop]
    public var issues: [GTSSIssue]

    public init(agencyName: String? = nil, stops: [TransitStop] = [], issues: [GTSSIssue] = []) {
        self.agencyName = agencyName
        self.stops = stops
        self.issues = issues
    }

    /// Stops whose direction of travel could be recovered.
    public var directedStops: [TransitStop] { stops.filter(\.hasUsableBearing) }
}

// MARK: - Reader

public enum GTFSReader {

    /// The distance short of a stop a photo is taken from, when the caller does
    /// not say. A survey decision, not a derived one.
    public static let defaultCaptureDistanceFeet: Double = 75

    public static func load(zipData: Data) throws -> GTFSFeed {
        let zip = try MiniZip(data: zipData)
        var issues: [GTSSIssue] = []

        guard let stopsText = try zip.text(named: "stops.txt") else {
            issues.append(.init(.error, "stops.txt", "not found in the archive"))
            return GTFSFeed(issues: issues)
        }

        var stops = readStops(stopsText, issues: &issues)

        // Optional: without it every stop simply has no bearing, which the
        // caller reports rather than silently dropping.
        if let timesText = try zip.text(named: "stop_times.txt") {
            applyBearings(from: timesText, to: &stops, issues: &issues)
        } else {
            issues.append(
                .init(.warning, "stop_times.txt",
                      "not found, so no stop has a direction of travel")
            )
        }

        let agency = (try? zip.text(named: "agency.txt")).flatMap { $0 }
            .flatMap { agencyName(from: $0) }

        return GTFSFeed(agencyName: agency, stops: stops, issues: issues)
    }

    /// Cheap enough to run on an arbitrary download before committing to it.
    public static func looksLikeFeed(zipData: Data) -> Bool {
        guard let zip = try? MiniZip(data: zipData) else { return false }
        return zip.contains("stops.txt")
    }

    // MARK: Stops

    static func readStops(_ text: String, issues: inout [GTSSIssue]) -> [TransitStop] {
        let rows = CSV.rows(
            text, required: ["stop_id", "stop_lat", "stop_lon"],
            file: "stops.txt", issues: &issues
        )

        var stops: [TransitStop] = []
        var seen: Set<String> = []

        for (line, row) in rows {
            let id = row["stop_id"] ?? ""
            guard !id.isEmpty else {
                issues.append(.init(.warning, "stops.txt", "blank stop_id, row skipped", line: line))
                continue
            }

            // A station or an entrance is not a place a bus pulls up. Absent
            // means 0, a plain stop, per the spec.
            let locationType = row["location_type"] ?? ""
            guard locationType.isEmpty || locationType == "0" else { continue }

            guard let latitude = Double(row["stop_lat"] ?? ""),
                  let longitude = Double(row["stop_lon"] ?? "")
            else {
                issues.append(
                    .init(.warning, "stops.txt", "stop \(id) has unreadable coordinates", line: line)
                )
                continue
            }
            guard abs(latitude) <= 90, abs(longitude) <= 180,
                  !(latitude == 0 && longitude == 0)
            else {
                issues.append(
                    .init(.warning, "stops.txt", "stop \(id) is off the Earth", line: line)
                )
                continue
            }
            guard seen.insert(id).inserted else {
                issues.append(
                    .init(.warning, "stops.txt", "duplicate stop_id \(id), later row ignored",
                          line: line)
                )
                continue
            }

            let name = row["stop_name"].flatMap { $0.isEmpty ? nil : $0 } ?? "Stop \(id)"
            let code = row["stop_code"].flatMap { $0.isEmpty ? nil : $0 }

            stops.append(
                TransitStop(
                    stopID: id, code: code, name: name,
                    point: GeoPoint(latitude: latitude, longitude: longitude)
                )
            )
        }

        if stops.isEmpty, !rows.isEmpty {
            issues.append(.init(.error, "stops.txt", "no usable stops"))
        }
        return stops
    }

    // MARK: Bearings

    /// Average the direction of arrival over every trip that serves each stop.
    ///
    /// Scanned one record at a time: `stop_times.txt` is the second largest file
    /// in a feed, and only three of its columns matter.
    static func applyBearings(
        from text: String, to stops: inout [TransitStop], issues: inout [GTSSIssue]
    ) {
        var indexByID: [String: Int] = [:]
        for (offset, stop) in stops.enumerated() { indexByID[stop.stopID] = offset }

        // trip_id → the stops it calls at, in sequence order.
        var trips: [String: [(sequence: Int, stopID: String)]] = [:]
        var header: [String: Int]?
        var malformed = 0

        CSV.forEachRecord(text) { fields in
            guard let columns = header else {
                var found: [String: Int] = [:]
                for (index, name) in fields.enumerated() {
                    found[name.trimmingCharacters(in: .whitespaces)] = index
                }
                header = found
                return
            }
            guard let tripIndex = columns["trip_id"],
                  let stopIndex = columns["stop_id"],
                  let sequenceIndex = columns["stop_sequence"],
                  fields.count > max(tripIndex, max(stopIndex, sequenceIndex))
            else {
                malformed += 1
                return
            }

            let stopID = fields[stopIndex].trimmingCharacters(in: .whitespaces)
            guard indexByID[stopID] != nil,
                  let sequence = Int(fields[sequenceIndex].trimmingCharacters(in: .whitespaces))
            else { return }

            trips[fields[tripIndex].trimmingCharacters(in: .whitespaces), default: []]
                .append((sequence, stopID))
        }

        guard let columns = header,
              columns["trip_id"] != nil, columns["stop_id"] != nil,
              columns["stop_sequence"] != nil
        else {
            issues.append(
                .init(.warning, "stop_times.txt",
                      "missing trip_id, stop_id or stop_sequence, so no stop has a direction",
                      line: 1)
            )
            return
        }
        if malformed > 0 {
            issues.append(
                .init(.warning, "stop_times.txt", "\(malformed) unreadable row(s) ignored")
            )
        }

        // Unit vectors summed per stop, so the average is a circular mean and
        // 350° and 10° average to 0° rather than to 180°.
        var components = [(x: Double, y: Double, count: Int)](
            repeating: (0, 0, 0), count: stops.count
        )

        func course(_ a: GeoPoint, _ b: GeoPoint) -> Double {
            Geo.courseDegrees(a.latitude, a.longitude, b.latitude, b.longitude)
        }

        func add(_ bearing: Double, to offset: Int) {
            let radians = bearing * .pi / 180
            components[offset].x += cos(radians)
            components[offset].y += sin(radians)
            components[offset].count += 1
        }

        for var calls in trips.values {
            guard calls.count > 1 else { continue }
            calls.sort { $0.sequence < $1.sequence }

            for (previous, current) in zip(calls, calls.dropFirst()) {
                guard let from = indexByID[previous.stopID],
                      let to = indexByID[current.stopID],
                      stops[from].point != stops[to].point
                else { continue }
                add(course(stops[from].point, stops[to].point), to: to)
            }

            // The first stop of a trip has no predecessor, so take the heading
            // towards its successor instead — a terminus is still on one side of
            // the road.
            if let first = indexByID[calls[0].stopID],
               let second = indexByID[calls[1].stopID],
               stops[first].point != stops[second].point,
               components[first].count == 0 {
                add(course(stops[first].point, stops[second].point), to: first)
            }
        }

        for offset in stops.indices {
            let (x, y, count) = components[offset]
            guard count > 0 else { continue }
            let resultant = (x * x + y * y).squareRoot()
            stops[offset].tripCount = count
            stops[offset].directionConsistency = resultant / Double(count)
            guard resultant > 0 else { continue }
            stops[offset].bearing = (atan2(y, x) * 180 / .pi + 360)
                .truncatingRemainder(dividingBy: 360)
        }

        let undirected = stops.count { !$0.hasUsableBearing }
        if undirected > 0 {
            issues.append(
                .init(.warning, "stop_times.txt",
                      "\(undirected) stop(s) are served in more than one direction and were "
                          + "left without a bearing")
            )
        }
    }

    static func agencyName(from text: String) -> String? {
        var ignored: [GTSSIssue] = []
        let rows = CSV.rows(text, required: [], file: "agency.txt", issues: &ignored)
        return rows.first?.row["agency_name"].flatMap { $0.isEmpty ? nil : $0 }
    }

    // MARK: Adapting

    /// Turn stops into the one-legged specs the detection pipeline understands.
    ///
    /// Modelled exactly as a CSV asset is, and for the same reason: the engine
    /// already tolerates a spec with a single populated leg, so a bus stop needs
    /// no parallel code path through candidate search, the crossing test, frame
    /// extraction or EXIF.
    ///
    /// A stop with no usable bearing is left out. Photographing it would mean
    /// guessing which side of the road it is on, and a picture of the opposite
    /// kerb is worse than no picture.
    public static func intersections(
        from feed: GTFSFeed,
        captureDistanceFeet: Double = defaultCaptureDistanceFeet,
        startingAt firstID: Int = 0
    ) -> [IntersectionSpec] {
        feed.directedStops.enumerated().compactMap { offset, stop in
            guard let bearing = stop.bearing else { return nil }
            let leg = LegIndex.nearest(to: bearing)

            var speeds = Array(repeating: SightDistance.noApproachSpeed, count: 4)
            var bearings = Array(repeating: Double.nan, count: 4)
            var distances: [Double?] = [nil, nil, nil, nil]
            var approachIDs: [String?] = [nil, nil, nil, nil]

            bearings[leg.rawValue] = bearing
            distances[leg.rawValue] = captureDistanceFeet
            approachIDs[leg.rawValue] = stop.stopID
            speeds[leg.rawValue] = SightDistance.noApproachSpeed

            // Second name is the detail line the gallery and reviewer show.
            let detail = ["bus stop", stop.code.map { "#\($0)" }]
                .compactMap { $0 }
                .joined(separator: " · ")

            return IntersectionSpec(
                idNum: firstID + offset,
                streetNames: [stop.name, detail],
                center: stop.point,
                speeds: speeds,
                bearings: bearings,
                approachIDs: approachIDs,
                source: "gtfs",
                sourceID: stop.stopID,
                captureDistancesFeet: distances,
                kind: .asset
            )
        }
    }
}
