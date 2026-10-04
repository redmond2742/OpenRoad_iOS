//
//  GBFSFeed.swift
//  SSOSSKit
//
//  Bike share docking stations as things to photograph.
//
//  GBFS is JSON over HTTP rather than a zip, and it is a *discovery* format: the
//  link an operator publishes usually points at `gbfs.json`, which lists where
//  everything else lives. So reading one is two steps — find the
//  `station_information` feed, then read it — and this file does both halves
//  without doing any networking itself, so the kit stays dependency-free and the
//  parsing stays testable.
//
//  **Stations have no direction.** GTFS at least records the order buses call at
//  stops, which is enough to work out which way traffic runs. GBFS has nothing
//  equivalent: a dock is a point, and a rider walks to it from anywhere. So
//  rather than guess a bearing and photograph the wrong kerb half the time, a
//  station is made *omnidirectional* — all four legs, same capture distance.
//  The detection pipeline then matches whichever leg the vehicle is actually
//  travelling on, so one drive past yields one photo, from the side it was
//  driven.
//

import Foundation

// MARK: - Records

/// One docking station.
public struct BikeShareStation: Codable, Hashable, Sendable, Identifiable {
    public var stationID: String
    public var name: String
    /// The operator's own short code, when there is one — often what is printed
    /// on the dock itself.
    public var shortName: String?
    public var point: GeoPoint
    /// Docks at this station, which is the closest thing to a size.
    public var capacity: Int?

    public var id: String { stationID }

    public init(
        stationID: String,
        name: String,
        shortName: String? = nil,
        point: GeoPoint,
        capacity: Int? = nil
    ) {
        self.stationID = stationID
        self.name = name
        self.shortName = shortName
        self.point = point
        self.capacity = capacity
    }
}

public struct GBFSFeed: Sendable {
    public var systemName: String?
    public var stations: [BikeShareStation]
    public var issues: [GTSSIssue]

    public init(
        systemName: String? = nil,
        stations: [BikeShareStation] = [],
        issues: [GTSSIssue] = []
    ) {
        self.systemName = systemName
        self.stations = stations
        self.issues = issues
    }
}

// MARK: - Reader

public enum GBFSReader {

    public static let defaultCaptureDistanceFeet: Double = 75

    /// Where `station_information` lives, given a `gbfs.json` discovery document.
    ///
    /// Returns nil when the payload is not a discovery document — including when
    /// it is already the station feed, which the caller then reads directly.
    ///
    /// Handles both shapes in the wild: GBFS 1.x and 2.x nest the feed list under
    /// a language key (`data.en.feeds`), while 3.0 drops the language layer
    /// (`data.feeds`).
    public static func stationFeedURL(inDiscovery data: Data) -> URL? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["data"] as? [String: Any]
        else { return nil }

        func url(in feeds: [[String: Any]]) -> URL? {
            for feed in feeds
            where (feed["name"] as? String) == "station_information" {
                if let text = feed["url"] as? String { return URL(string: text) }
            }
            return nil
        }

        // 3.0: data.feeds
        if let feeds = payload["feeds"] as? [[String: Any]], let found = url(in: feeds) {
            return found
        }
        // 1.x / 2.x: data.<language>.feeds — prefer English, else whatever is first.
        let languages = (payload["en"] as? [String: Any]).map { [$0] }
            ?? payload.values.compactMap { $0 as? [String: Any] }
        for language in languages {
            if let feeds = language["feeds"] as? [[String: Any]], let found = url(in: feeds) {
                return found
            }
        }
        return nil
    }

    /// Whether a payload looks like a station feed rather than a discovery file.
    public static func looksLikeStationFeed(_ data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["data"] as? [String: Any]
        else { return false }
        return payload["stations"] is [[String: Any]]
    }

    /// Read `station_information.json`.
    public static func stations(from data: Data) -> GBFSFeed {
        var issues: [GTSSIssue] = []

        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["data"] as? [String: Any],
              let raw = payload["stations"] as? [[String: Any]]
        else {
            issues.append(
                .init(.error, "station_information.json", "no station list in the response")
            )
            return GBFSFeed(issues: issues)
        }

        var stations: [BikeShareStation] = []
        var seen: Set<String> = []
        var skipped = 0

        for entry in raw {
            // `station_id` is a string in the spec, but operators publish numbers.
            let identifier = (entry["station_id"] as? String)
                ?? (entry["station_id"] as? Int).map(String.init)
                ?? (entry["station_id"] as? Double).map { String(Int($0)) }

            guard let identifier, !identifier.isEmpty,
                  let latitude = double(entry["lat"]),
                  let longitude = double(entry["lon"])
            else {
                skipped += 1
                continue
            }
            guard abs(latitude) <= 90, abs(longitude) <= 180,
                  !(latitude == 0 && longitude == 0)
            else {
                skipped += 1
                continue
            }
            guard seen.insert(identifier).inserted else {
                skipped += 1
                continue
            }

            stations.append(
                BikeShareStation(
                    stationID: identifier,
                    name: (entry["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                        ?? "Station \(identifier)",
                    shortName: (entry["short_name"] as? String)
                        .flatMap { $0.isEmpty ? nil : $0 },
                    point: GeoPoint(latitude: latitude, longitude: longitude),
                    capacity: (entry["capacity"] as? Int)
                        ?? double(entry["capacity"]).map { Int($0) }
                )
            )
        }

        if skipped > 0 {
            issues.append(
                .init(.warning, "station_information.json",
                      "\(skipped) station(s) skipped as unreadable or duplicated")
            )
        }
        if stations.isEmpty {
            issues.append(.init(.error, "station_information.json", "no usable stations"))
        }
        return GBFSFeed(stations: stations, issues: issues)
    }

    /// The system's display name, from `system_information.json`.
    public static func systemName(from data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["data"] as? [String: Any]
        else { return nil }
        return (payload["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func double(_ value: Any?) -> Double? {
        if let number = value as? Double { return number }
        if let number = value as? Int { return Double(number) }
        if let text = value as? String { return Double(text) }
        return nil
    }

    // MARK: Adapting

    /// Turn stations into targets that trigger from any direction.
    ///
    /// All four legs are populated with the same capture distance, so the
    /// candidate search matches whichever way the vehicle is travelling and one
    /// pass produces exactly one photo — taken from the side the dock was
    /// actually driven past.
    public static func intersections(
        from feed: GBFSFeed,
        captureDistanceFeet: Double = defaultCaptureDistanceFeet,
        startingAt firstID: Int = 0
    ) -> [IntersectionSpec] {
        feed.stations.enumerated().map { offset, station in
            var speeds = Array(repeating: SightDistance.noApproachSpeed, count: 4)
            var bearings = [Double](repeating: 0, count: 4)
            var distances: [Double?] = [nil, nil, nil, nil]
            var approachIDs: [String?] = [nil, nil, nil, nil]

            for leg in LegIndex.allCases {
                // Due north, east, south, west — the direction of travel each
                // leg stands for.
                bearings[leg.rawValue] = Double(leg.rawValue) * 90
                distances[leg.rawValue] = captureDistanceFeet
                approachIDs[leg.rawValue] = station.stationID
                speeds[leg.rawValue] = SightDistance.noApproachSpeed
            }

            let detail = ["bike share", station.shortName.map { "#\($0)" },
                          station.capacity.map { "\($0) docks" }]
                .compactMap { $0 }
                .joined(separator: " · ")

            return IntersectionSpec(
                idNum: firstID + offset,
                streetNames: [station.name, detail],
                center: station.point,
                speeds: speeds,
                bearings: bearings,
                approachIDs: approachIDs,
                source: "gbfs",
                sourceID: station.stationID,
                captureDistancesFeet: distances,
                kind: .asset
            )
        }
    }
}
