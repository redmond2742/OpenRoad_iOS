//
//  GeoJSON.swift
//  SSOSSKit
//
//  Findings, in the one format every GIS reads.
//
//  Until now nothing left this app except JPEGs, a GPX and JSON shaped for its
//  own use. That makes it a place data goes to rest rather than a survey tool:
//  the point of driving a corridor is that somebody else can put the result on a
//  map next to their own layers.
//
//  Written by hand rather than through `JSONEncoder` for one reason — RFC 7946
//  fixes coordinate order as [longitude, latitude], which is the opposite of how
//  every other type here stores it, and of how anyone says it out loud. Doing it
//  explicitly in one place, once, is safer than a `Codable` conformance whose
//  correctness depends on the declaration order of two `Double`s.
//

import Foundation

// MARK: - Values

/// What a feature property can hold.
///
/// A closed set rather than `Any`: GeoJSON properties end up in a shapefile's
/// dBase table or a PostGIS column soon enough, and a value that cannot be
/// typed is a value that arrives as text and has to be cast back by hand.
public enum GeoJSONValue: Hashable, Sendable {
    case string(String)
    case number(Double)
    case integer(Int)
    case boolean(Bool)
    case null

    var encoded: String {
        switch self {
        case .string(let text): GeoJSON.quote(text)
        case .number(let value):
            value.isFinite ? GeoJSON.number(value) : "null"
        case .integer(let value): String(value)
        case .boolean(let value): value ? "true" : "false"
        case .null: "null"
        }
    }
}

/// One mapped thing, with its attributes.
public struct GeoJSONFeature: Sendable {
    public var point: GeoPoint
    /// Ordered, so the columns come out in a sensible order in a GIS table
    /// rather than however a dictionary felt like hashing them.
    public var properties: [(String, GeoJSONValue)]

    public init(point: GeoPoint, properties: [(String, GeoJSONValue)]) {
        self.point = point
        self.properties = properties
    }
}

// MARK: - Writing

public enum GeoJSON {

    /// A `FeatureCollection` of points, pretty-printed.
    ///
    /// Readable on purpose: these files get opened in a text editor to check
    /// what came out at least as often as they get loaded into QGIS.
    public static func featureCollection(_ features: [GeoJSONFeature]) -> String {
        collection(features.map(encode))
    }

    /// A `FeatureCollection` of one drive: the line it drove, then the points it
    /// produced along it.
    ///
    /// A drive is a path before it is a set of points, and a GIS that is handed
    /// only the points cannot draw where the vehicle went between them. The line
    /// comes first so it draws underneath the points it explains.
    ///
    /// A track of fewer than two points is no line at all and is left out.
    public static func featureCollection(
        track: [GeoPoint],
        trackProperties: [(String, GeoJSONValue)] = [],
        features: [GeoJSONFeature]
    ) -> String {
        var encoded: [String] = []
        if track.count > 1 {
            encoded.append(encodeLine(track, properties: trackProperties))
        }
        encoded += features.map(encode)
        return collection(encoded)
    }

    /// Wrap already-encoded features in the collection they belong to.
    private static func collection(_ features: [String]) -> String {
        var out = "{\n  \"type\": \"FeatureCollection\",\n  \"features\": [\n"
        for (offset, feature) in features.enumerated() {
            out += feature
            out += offset == features.count - 1 ? "    }\n" : "    },\n"
        }
        out += "  ]\n}\n"
        return out
    }

    /// One point feature, up to but not including its closing brace — which the
    /// collection adds, with or without a comma.
    private static func encode(_ feature: GeoJSONFeature) -> String {
        var out = "    {\n"
        out += "      \"type\": \"Feature\",\n"
        out += "      \"geometry\": { \"type\": \"Point\", \"coordinates\": ["
        // RFC 7946 §3.1.1: longitude first. The one thing to get right.
        out += "\(number(feature.point.longitude)), \(number(feature.point.latitude))"
        out += "] },\n"
        out += "      \"properties\": {"

        if feature.properties.isEmpty {
            out += "}\n"
        } else {
            out += "\n"
            for (index, pair) in feature.properties.enumerated() {
                out += "        \(quote(pair.0)): \(pair.1.encoded)"
                out += index == feature.properties.count - 1 ? "\n" : ",\n"
            }
            out += "      }\n"
        }
        return out
    }

    /// The track, as a `LineString` feature in the same shape as the points.
    private static func encodeLine(
        _ points: [GeoPoint], properties: [(String, GeoJSONValue)]
    ) -> String {
        var out = "    {\n"
        out += "      \"type\": \"Feature\",\n"
        out += "      \"geometry\": { \"type\": \"LineString\", \"coordinates\": [\n"
        for (index, point) in points.enumerated() {
            out += "        [\(number(point.longitude)), \(number(point.latitude))]"
            out += index == points.count - 1 ? "\n" : ",\n"
        }
        out += "      ] },\n"
        out += "      \"properties\": {"

        if properties.isEmpty {
            out += "}\n"
        } else {
            out += "\n"
            for (index, pair) in properties.enumerated() {
                out += "        \(quote(pair.0)): \(pair.1.encoded)"
                out += index == properties.count - 1 ? "\n" : ",\n"
            }
            out += "      }\n"
        }
        return out
    }

    /// Enough decimal places for about a centimetre, and no exponent.
    ///
    /// `"\(1e-5)"` in Swift is `1e-05`, which is valid JSON but which some
    /// consumers of GeoJSON still mishandle, so the format is pinned.
    static func number(_ value: Double) -> String {
        guard value.isFinite else { return "null" }
        var text = String(format: "%.8f", value)
        // Trim trailing zeros, but leave at least one decimal place so a whole
        // number still reads as a number and not an integer id.
        while text.contains("."), text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text += "0" }
        return text
    }

    /// A JSON string literal, with the escapes the spec requires.
    static func quote(_ text: String) -> String {
        var out = "\""
        for character in text.unicodeScalars {
            switch character {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if character.value < 0x20 {
                    out += String(format: "\\u%04x", character.value)
                } else {
                    out.unicodeScalars.append(character)
                }
            }
        }
        return out + "\""
    }
}

// MARK: - Observations as features

extension GeoJSON {

    /// Turn tagged photos into mappable features.
    ///
    /// - Parameters:
    ///   - observations: what to export, already filtered by the caller.
    ///   - scheme: resolves each `TagID` to its label and role, so the file
    ///     carries the words the user chose rather than internal ids alone.
    ///   - locate: falls back to the loaded feed for records written before
    ///     observations carried their own coordinate. Anything that still
    ///     cannot be placed is left out and counted.
    public static func features(
        for observations: [Observation],
        schemes: TagSchemes,
        locate: (Observation) -> GeoPoint? = { _ in nil }
    ) -> (features: [GeoJSONFeature], unlocatable: Int) {
        var features: [GeoJSONFeature] = []
        var unlocatable = 0
        let formatter = SSOSSCoding.makeFormatter()

        for observation in observations {
            guard let point = observation.point ?? locate(observation) else {
                unlocatable += 1
                continue
            }

            let scheme = schemes[observation.kind]
            let tag = scheme.tag(for: observation.status)

            var properties: [(String, GeoJSONValue)] = [
                ("id", .string(observation.id.uuidString)),
                ("kind", .string(observation.kind.rawValue)),
                ("tag", .string(observation.status.rawValue)),
                ("tag_label", tag.map { .string($0.label) } ?? .null),
                ("tag_role", .string(scheme.role(of: observation.status).rawValue)),
                ("observed_at", .string(formatter.string(from: observation.observedAt))),
                ("reviewed_at", .string(formatter.string(from: observation.reviewedAt))),
                ("amended", .boolean(observation.wasAmended)),
            ]

            // An approach is named for the two streets that cross; an asset or a
            // bus stop is named for itself, with its type as a separate column.
            // Joining those two with " & " produced "Speed limit 30 NB & sign".
            let names = observation.streetNames.filter { !$0.isEmpty }
            switch observation.kind {
            case .sightDistance, .signal:
                // Both are photos of a junction, so both are named for the two
                // streets that cross there.
                let name = observation.streetsDescription
                if !name.isEmpty { properties.append(("name", .string(name))) }
            case .asset, .pavement:
                if let first = names.first {
                    properties.append(("name", .string(first)))
                }
                if names.count > 1 {
                    properties.append(("detail", .string(names.dropFirst().joined(separator: " · "))))
                }
            }
            if !observation.legName.isEmpty {
                properties.append(("direction", .string(observation.legName)))
            }
            if let subjectID = observation.subjectID {
                properties.append(("subject_id", .string(subjectID)))
            }
            if observation.kind == .signal {
                // What it was taken from, which is the whole point of a close-up.
                properties.append(("capture_distance_ft", .number(observation.sightDistanceFeet)))
            }
            if let approach = observation.approach {
                properties.append(("signal_id", .string(approach.signalID)))
                if let approachID = approach.approachID {
                    properties.append(("approach_id", .string(approachID)))
                }
            }
            if observation.kind == .sightDistance {
                properties.append(("sight_distance_ft", .number(observation.sightDistanceFeet)))
                properties.append(
                    ("posted_speed_mph", observation.postedSpeedMph.map { .integer($0) } ?? .null)
                )
            }
            if let note = observation.note, !note.isEmpty {
                properties.append(("note", .string(note)))
            }
            if let recordingID = observation.recordingID {
                properties.append(("recording_id", .string(recordingID.uuidString)))
            }
            if let file = observation.imageFileName {
                properties.append(("photo", .string(file)))
            }

            features.append(GeoJSONFeature(point: point, properties: properties))
        }

        return (features, unlocatable)
    }
}
