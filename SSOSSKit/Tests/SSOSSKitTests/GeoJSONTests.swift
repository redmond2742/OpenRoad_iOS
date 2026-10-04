//
//  GeoJSONTests.swift
//  SSOSSKitTests
//

import Testing
import Foundation
@testable import SSOSSKit

@Suite("GeoJSON writing")
struct GeoJSONWritingTests {

    /// The single most consequential detail in the format: RFC 7946 puts
    /// longitude first, which is the reverse of how the rest of this codebase —
    /// and everyone speaking out loud — orders a coordinate. Getting it wrong
    /// silently drops every point in the Indian Ocean.
    @Test("coordinates are written longitude first")
    func longitudeFirst() {
        let feature = GeoJSONFeature(
            point: GeoPoint(latitude: 37.9, longitude: -122.06), properties: []
        )
        let json = GeoJSON.featureCollection([feature])

        #expect(json.contains("[-122.06, 37.9]"))
        #expect(!json.contains("[37.9, -122.06]"))
    }

    @Test("the output is valid JSON with the expected shape")
    func validJSON() throws {
        let features = [
            GeoJSONFeature(
                point: GeoPoint(latitude: 37.9, longitude: -122.06),
                properties: [("kind", .string("asset")), ("n", .integer(3))]
            ),
            GeoJSONFeature(
                point: GeoPoint(latitude: 38.0, longitude: -122.1),
                properties: [("ok", .boolean(true)), ("missing", .null)]
            ),
        ]

        let data = Data(GeoJSON.featureCollection(features).utf8)
        let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let root = try #require(parsed)

        #expect(root["type"] as? String == "FeatureCollection")
        let list = try #require(root["features"] as? [[String: Any]])
        #expect(list.count == 2)

        let first = try #require(list.first)
        #expect(first["type"] as? String == "Feature")
        let geometry = try #require(first["geometry"] as? [String: Any])
        #expect(geometry["type"] as? String == "Point")
        let coordinates = try #require(geometry["coordinates"] as? [Double])
        #expect(coordinates.count == 2)
        #expect(abs(coordinates[0] - (-122.06)) < 1e-9)

        let properties = try #require(first["properties"] as? [String: Any])
        #expect(properties["kind"] as? String == "asset")
        #expect(properties["n"] as? Int == 3)
    }

    @Test("an empty collection is still valid")
    func emptyCollection() throws {
        let data = Data(GeoJSON.featureCollection([]).utf8)
        let root = try #require(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        #expect((root["features"] as? [Any])?.isEmpty == true)
    }

    @Test("quotes, backslashes and newlines in a name do not break the file")
    func escaping() throws {
        let feature = GeoJSONFeature(
            point: GeoPoint(latitude: 1, longitude: 2),
            properties: [("name", .string("A \"quoted\" name\\with a\nnewline\tand tab"))]
        )
        let data = Data(GeoJSON.featureCollection([feature]).utf8)
        let root = try #require(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        let list = try #require(root["features"] as? [[String: Any]])
        let properties = try #require(list[0]["properties"] as? [String: Any])
        #expect(properties["name"] as? String == "A \"quoted\" name\\with a\nnewline\tand tab")
    }

    /// Small coordinates must not come out as `1e-05`.
    @Test("numbers never use exponent notation")
    func noExponents() {
        let feature = GeoJSONFeature(
            point: GeoPoint(latitude: 0.000_01, longitude: -0.000_002), properties: []
        )
        let json = GeoJSON.featureCollection([feature])
        #expect(!json.lowercased().contains("e-"))
        #expect(json.contains("0.00001"))
    }

    @Test("a whole number keeps a decimal point")
    func wholeNumbersStayDecimal() {
        #expect(GeoJSON.number(37) == "37.0")
        #expect(GeoJSON.number(-122.5) == "-122.5")
        #expect(GeoJSON.number(0) == "0.0")
    }
}

@Suite("Observations as GeoJSON")
struct ObservationGeoJSONTests {

    private func observation(
        kind: PhotoKind = .sightDistance,
        status: TagID = .obstructed,
        latitude: Double? = 37.9,
        longitude: Double? = -122.06
    ) -> Observation {
        Observation(
            approach: kind == .sightDistance
                ? ApproachKey(signalID: "23", leg: 0, approachID: "SIG_023-1") : nil,
            status: status,
            kind: kind,
            subjectID: kind == .sightDistance ? nil : "subject-1",
            latitude: latitude,
            longitude: longitude,
            observedAt: Date(timeIntervalSince1970: 1_786_460_409),
            recordingID: UUID(),
            imageFileName: "photo.jpg",
            streetNames: ["Ygnacio Valley Road", "Civic Drive"],
            legName: "NB",
            signalNumber: 23,
            sightDistanceFeet: 460,
            postedSpeedMph: 45
        )
    }

    @Test("a tagged photo carries its tag's label and role, not just the id")
    func tagIsResolved() throws {
        var schemes = TagSchemes.default
        schemes.sightDistance.tags[1].label = "Blocked"

        let (features, unlocatable) = GeoJSON.features(
            for: [observation()], schemes: schemes
        )

        #expect(unlocatable == 0)
        let properties = Dictionary(uniqueKeysWithValues: try #require(features.first).properties)

        #expect(properties["tag"] == .string("obstructed"), "the stored id")
        #expect(properties["tag_label"] == .string("Blocked"), "the user's word for it")
        #expect(properties["tag_role"] == .string("problem"))
        #expect(properties["kind"] == .string("sightDistance"))
        #expect(properties["name"] == .string("Ygnacio Valley Road & Civic Drive"))
        #expect(properties["direction"] == .string("NB"))
        #expect(properties["signal_id"] == .string("23"))
        #expect(properties["approach_id"] == .string("SIG_023-1"))
        #expect(properties["sight_distance_ft"] == .number(460))
        #expect(properties["posted_speed_mph"] == .integer(45))
    }

    /// Sight-distance-only columns must not appear on a pavement row, or the
    /// table arrives full of zeroes that read as measurements.
    @Test("pavement and asset rows omit sight-distance columns")
    func kindSpecificProperties() throws {
        for kind in [PhotoKind.pavement, .asset] {
            let (features, _) = GeoJSON.features(
                for: [observation(kind: kind, status: "damaged")], schemes: .default
            )
            let properties = Dictionary(
                uniqueKeysWithValues: try #require(features.first).properties
            )
            #expect(properties["sight_distance_ft"] == nil)
            #expect(properties["posted_speed_mph"] == nil)
            #expect(properties["signal_id"] == nil)
            #expect(properties["subject_id"] == .string("subject-1"))
        }
    }

    /// The reason coordinates were denormalised onto the record in the first
    /// place: an old observation has none, and the feed may be able to supply it.
    @Test("a record with no coordinate falls back, then is counted as unmappable")
    func fallbackAndSkip() throws {
        let old = observation(latitude: nil, longitude: nil)

        let (resolved, missedNone) = GeoJSON.features(
            for: [old], schemes: .default,
            locate: { _ in GeoPoint(latitude: 1, longitude: 2) }
        )
        #expect(resolved.count == 1)
        #expect(missedNone == 0)
        #expect(resolved[0].point.latitude == 1)

        let (none, missed) = GeoJSON.features(for: [old], schemes: .default)
        #expect(none.isEmpty)
        #expect(missed == 1, "unmappable records are reported, not silently dropped")
    }

    @Test("an unknown tag still exports, labelled null")
    func unknownTagIsHonest() throws {
        let (features, _) = GeoJSON.features(
            for: [observation(status: "deleted-long-ago")], schemes: .default
        )
        let properties = Dictionary(uniqueKeysWithValues: try #require(features.first).properties)
        #expect(properties["tag"] == .string("deleted-long-ago"))
        #expect(properties["tag_label"] == GeoJSONValue.null)
        #expect(properties["tag_role"] == .string("indeterminate"))
    }
}

@Suite("GeoJSON naming")
struct GeoJSONNamingTests {

    /// An asset is named for itself. Joining its name and its type with " & "
    /// produced "Speed limit 30 NB & sign · check reflectivity", which reads as
    /// a junction of two streets and is not one.
    @Test("an asset is named for itself, with its type in its own column")
    func assetNaming() throws {
        let asset = Observation(
            approach: nil, status: "present", kind: .asset,
            subjectID: "Speed limit 30 NB",
            latitude: 37.9, longitude: -122.06,
            observedAt: Date(),
            streetNames: ["Speed limit 30 NB", "sign · check reflectivity"]
        )

        let (features, _) = GeoJSON.features(for: [asset], schemes: .default)
        let properties = Dictionary(uniqueKeysWithValues: try #require(features.first).properties)

        #expect(properties["name"] == .string("Speed limit 30 NB"))
        #expect(properties["detail"] == .string("sign · check reflectivity"))
    }

    @Test("an approach is still named for its crossing streets")
    func approachNaming() throws {
        let approach = Observation(
            approach: ApproachKey(signalID: "23", leg: 0), status: .clear,
            latitude: 37.9, longitude: -122.06,
            observedAt: Date(),
            streetNames: ["California Blvd", "Lacassie Ave"]
        )

        let (features, _) = GeoJSON.features(for: [approach], schemes: .default)
        let properties = Dictionary(uniqueKeysWithValues: try #require(features.first).properties)

        #expect(properties["name"] == .string("California Blvd & Lacassie Ave"))
        #expect(properties["detail"] == nil)
    }
}

@Suite("GeoJSON drive export")
struct GeoJSONTrackTests {

    private var track: [GeoPoint] {
        [
            GeoPoint(latitude: 37.90, longitude: -122.06),
            GeoPoint(latitude: 37.91, longitude: -122.07),
            GeoPoint(latitude: 37.92, longitude: -122.08),
        ]
    }

    @Test("a drive writes its track as a LineString before its points")
    func trackFirst() throws {
        let json = GeoJSON.featureCollection(
            track: track,
            trackProperties: [("kind", .string("track")), ("points", .integer(3))],
            features: [
                GeoJSONFeature(
                    point: GeoPoint(latitude: 37.91, longitude: -122.07),
                    properties: [("kind", .string("sight_distance"))]
                )
            ]
        )

        let object = try JSONSerialization.jsonObject(with: Data(json.utf8))
        let root = try #require(object as? [String: Any])
        let features = try #require(root["features"] as? [[String: Any]])
        #expect(features.count == 2)

        let line = try #require(features.first?["geometry"] as? [String: Any])
        #expect(line["type"] as? String == "LineString")
        let coordinates = try #require(line["coordinates"] as? [[Double]])
        #expect(coordinates.count == 3)
        // Longitude first here too.
        #expect(coordinates.first?.first == -122.06)

        let point = try #require(features.last?["geometry"] as? [String: Any])
        #expect(point["type"] as? String == "Point")
    }

    @Test("a track of one point is no line, and is left out")
    func tooShortToDraw() throws {
        let json = GeoJSON.featureCollection(
            track: [GeoPoint(latitude: 37.9, longitude: -122.06)], features: []
        )
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8))
        let root = try #require(object as? [String: Any])
        #expect((root["features"] as? [[String: Any]])?.isEmpty == true)
    }
}
