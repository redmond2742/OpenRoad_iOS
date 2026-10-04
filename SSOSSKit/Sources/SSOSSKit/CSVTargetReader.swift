//
//  CSVTargetReader.swift
//  SSOSSKit
//

import Foundation

/// Reads a CSV of fixed roadside assets — signs, pavement markings, anything
/// that does not move and needs periodic eyes on it.
///
/// ```csv
/// name,latitude,longitude,bearing,distance_ft,type,notes
/// Stop sign NB at Elm,37.9012,-122.0611,0,150,sign,faded
/// Left-turn arrow,37.9034,-122.0598,270,90,marking,
/// ```
///
/// `bearing` is the **direction of travel** of the vehicle that should
/// photograph the asset, matching the GTSS approach convention — a sign read by
/// northbound traffic is 0, not 180. That is what lets each row become a
/// one-leg `IntersectionSpec` and flow through the existing detection pipeline
/// untouched.
public enum CSVTargetReader {

    public struct Result: Sendable {
        public var targets: [IntersectionSpec]
        public var issues: [GTSSIssue]
    }

    /// Used when a row leaves `distance_ft` blank.
    public static let defaultCaptureDistanceFeet: Double = 150

    /// Column names accepted for each field, lowercased and stripped.
    private static let aliases: [String: Set<String>] = [
        "name": ["name", "id", "label", "description", "asset"],
        "latitude": ["latitude", "lat", "y"],
        "longitude": ["longitude", "lon", "lng", "long", "x"],
        "bearing": ["bearing", "heading", "direction", "compass_bearing", "travel_direction"],
        "distance": ["distance_ft", "distance", "capture_distance_ft", "distance_feet"],
        "type": ["type", "category", "kind", "asset_type"],
        "notes": ["notes", "note", "comment", "comments"],
    ]

    public static func read(_ text: String, file: String = "targets.csv") -> Result {
        var issues: [GTSSIssue] = []

        // Tolerate CRLF, a UTF-8 BOM, and trailing blank lines — all three turn
        // up in files exported from a spreadsheet.
        let cleaned = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))

        let lines = cleaned.split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }

        guard let header = lines.first else {
            return Result(targets: [], issues: [
                GTSSIssue(.error, file, "The file is empty.")
            ])
        }

        let columns = splitRow(header).map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        }

        func index(of field: String) -> Int? {
            guard let names = aliases[field] else { return nil }
            return columns.firstIndex { names.contains($0) }
        }

        guard let latitudeIndex = index(of: "latitude"),
              let longitudeIndex = index(of: "longitude")
        else {
            return Result(targets: [], issues: [
                GTSSIssue(
                    .error, file,
                    "No latitude and longitude columns found. Expected a header row "
                        + "naming at least latitude, longitude and bearing."
                )
            ])
        }

        let bearingIndex = index(of: "bearing")
        if bearingIndex == nil {
            issues.append(
                GTSSIssue(
                    .warning, file,
                    "No bearing column: every asset is treated as northbound, so a "
                        + "drive in any other direction will not photograph it."
                )
            )
        }

        let nameIndex = index(of: "name")
        let distanceIndex = index(of: "distance")
        let typeIndex = index(of: "type")
        let notesIndex = index(of: "notes")

        var targets: [IntersectionSpec] = []

        for (offset, line) in lines.dropFirst().enumerated() {
            let row = splitRow(line)
            let number = offset + 2  // 1-based, and the header is line 1

            func value(_ index: Int?) -> String? {
                guard let index, index < row.count else { return nil }
                let text = row[index].trimmingCharacters(in: .whitespaces)
                return text.isEmpty ? nil : text
            }

            // One bad row should not cost the user the whole file, so it is
            // skipped with a warning naming the line.
            guard let latitudeText = value(latitudeIndex),
                  let latitude = Double(latitudeText),
                  let longitudeText = value(longitudeIndex),
                  let longitude = Double(longitudeText)
            else {
                issues.append(
                    GTSSIssue(.warning, file, "Unreadable coordinates.", line: number)
                )
                continue
            }

            guard (-90...90).contains(latitude), (-180...180).contains(longitude) else {
                issues.append(
                    GTSSIssue(
                        .warning, file,
                        "\(latitude), \(longitude) is not on Earth — latitude and "
                            + "longitude may be the wrong way round.",
                        line: number
                    )
                )
                continue
            }

            let bearing = value(bearingIndex).flatMap(Double.init) ?? 0
            let normalised = bearing.truncatingRemainder(dividingBy: 360)
            let travelBearing = normalised < 0 ? normalised + 360 : normalised

            // Zero reads as "not supplied", not as an error. It is what people
            // write in a column they have no value for — a tap mark says where
            // something is and has no opinion about how far back to photograph
            // it — and dropping the row over it loses real data to a
            // placeholder. A negative distance is still nonsense.
            let stated = value(distanceIndex).flatMap(Double.init)
            let distance = (stated == nil || stated == 0)
                ? defaultCaptureDistanceFeet
                : stated!
            guard distance > 0 else {
                issues.append(
                    GTSSIssue(
                        .warning, file, "Capture distance cannot be negative.", line: number
                    )
                )
                continue
            }

            let name = value(nameIndex) ?? "Asset \(number - 1)"
            let type = value(typeIndex)
            let notes = value(notesIndex)

            targets.append(
                spec(
                    localID: targets.count + 1,
                    name: name,
                    type: type,
                    notes: notes,
                    latitude: latitude,
                    longitude: longitude,
                    travelBearing: travelBearing,
                    captureDistanceFeet: distance
                )
            )
        }

        if targets.isEmpty && issues.isEmpty {
            issues.append(GTSSIssue(.error, file, "No rows after the header."))
        }

        return Result(targets: targets, issues: issues)
    }

    /// One asset as a single-leg spec.
    ///
    /// The leg is whichever cardinal the travel bearing is nearest, and the
    /// other three are left at the no-approach sentinel. `Approach` already
    /// matches on the real bearing rather than the leg's cardinal, so an asset
    /// on a road running at 47 degrees is still detected correctly; the leg
    /// slot only decides how it is labelled.
    private static func spec(
        localID: Int,
        name: String,
        type: String?,
        notes: String?,
        latitude: Double,
        longitude: Double,
        travelBearing: Double,
        captureDistanceFeet: Double
    ) -> IntersectionSpec {
        let leg = LegIndex.nearest(to: travelBearing)

        var speeds = Array(repeating: SightDistance.noApproachSpeed, count: 4)
        // Not 0 — that is due north, a perfectly good bearing that would
        // compete with the real leg. `nan` says "this leg is not there".
        var bearings = Array(repeating: Double.nan, count: 4)
        var distances: [Double?] = [nil, nil, nil, nil]
        var approachIDs: [String?] = [nil, nil, nil, nil]

        // The speed is left unknown on purpose: an asset has no posted approach
        // speed, and the explicit distance is what drives detection.
        bearings[leg.rawValue] = travelBearing
        distances[leg.rawValue] = captureDistanceFeet
        approachIDs[leg.rawValue] = name
        speeds[leg.rawValue] = SightDistance.noApproachSpeed

        let secondName = [type, notes].compactMap { $0 }.joined(separator: " · ")

        return IntersectionSpec(
            idNum: localID,
            streetNames: [name, secondName],
            center: GeoPoint(latitude: latitude, longitude: longitude),
            speeds: speeds,
            bearings: bearings,
            approachIDs: approachIDs,
            source: "csv",
            sourceID: name,
            captureDistancesFeet: distances,
            kind: .asset
        )
    }

    // MARK: - Parsing

    /// Split one CSV row, honouring double-quoted fields so a name containing a
    /// comma survives.
    static func splitRow(_ line: String) -> [String] {
        var fields: [String] = []
        var current = ""
        var inQuotes = false
        var iterator = line.makeIterator()

        while let character = iterator.next() {
            if character == "\"" {
                inQuotes.toggle()
            } else if character == "," && !inQuotes {
                fields.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        fields.append(current)
        return fields
    }
}
