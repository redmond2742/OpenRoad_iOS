//
//  ParityTests.swift
//  SSOSSKitTests
//
//  The test that matters: run the same GPX track against the same GTSS feed and
//  get the same sightings the Python produces.
//
//  The fixtures are the Python's own output, written by
//  `ssoss --gtss ... --gpx ... --sightings-json ...` — see Fixtures/README.md.
//  Both sides encode Sighting with the same JSON keys, so the comparison is a
//  decode away.
//

import Testing
import Foundation
@testable import SSOSSKit

@Suite("Parity with the Python implementation")
struct ParityTests {

    static func walnutCreekEngine() throws -> SightingEngine {
        let feed = try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip"))
        return SightingEngine(intersections: GTSSAdapter.intersections(from: feed))
    }

    static func expected(_ name: String) throws -> [Sighting] {
        try JSONDecoder().decode([Sighting].self, from: try fixtureData(name))
    }

    /// Both tracks drive north up California Blvd through the Walnut Creek
    /// feed — one at a constant 35 mph, one decelerating, so the acceleration
    /// term is exercised too.
    @Test("sightings match", arguments: [
        ("drive.gpx", "drive-sightings.json"),
        ("decel.gpx", "decel-sightings.json"),
    ])
    func sightingsMatchPython(track: String, expectedFile: String) throws {
        let engine = try Self.walnutCreekEngine()
        let points = try GPXTrack.read(data: try fixtureData(track))
        let expected = try Self.expected(expectedFile)

        let actual = engine.sightings(for: points)

        #expect(!expected.isEmpty, "the fixture should not be empty")
        #expect(
            actual.count == expected.count,
            "got \(actual.map(\.objectID)), expected \(expected.map(\.objectID))"
        )

        for (mine, theirs) in zip(actual, expected) {
            #expect(mine.objectID == theirs.objectID)
            #expect(mine.leg == theirs.leg)
            #expect(mine.legName == theirs.legName)
            #expect(mine.sightDistanceFeet == theirs.sightDistanceFeet)
            #expect(mine.streetNames == theirs.streetNames)
            #expect(
                abs(mine.timestamp - theirs.timestamp) < 0.001,
                "\(mine.objectID): got \(mine.timestamp), expected \(theirs.timestamp)"
            )
            #expect(
                mine.descriptionText == theirs.descriptionText,
                "filenames must match so images are named identically"
            )
        }
    }

    @Test("the GPX reader recovers the track the Python read")
    func gpxReaderMatches() throws {
        let points = try GPXTrack.read(data: try fixtureData("drive.gpx"))

        #expect(points.count == 55)
        #expect(points[0].speedMps == 15.6)
        // The first trkpt of the fixture: 400 m short of signal 2, on the
        // northbound approach bearing of 342 degrees.
        #expect(points[0].point.latitude == 37.90155787)
        #expect(points[0].point.longitude == -122.06430132)
        #expect(points[1].timestamp - points[0].timestamp == 1.0)
    }

    @Test("a track round-trips through the writer")
    func gpxRoundTrips() throws {
        let original = try GPXTrack.read(data: try fixtureData("drive.gpx"))
        let written = GPXTrack.write(original)
        let reread = try GPXTrack.read(data: Data(written.utf8))

        #expect(reread.count == original.count)
        for (a, b) in zip(original, reread) {
            #expect(abs(a.point.latitude - b.point.latitude) < 1e-7)
            #expect(abs(a.point.longitude - b.point.longitude) < 1e-7)
            #expect(abs(a.timestamp - b.timestamp) < 0.001)
            #expect(abs(a.speedMps - b.speedMps) < 0.001)
        }
    }

    /// The end-of-track bug that used to fabricate sightings: at the last point
    /// there is no next position, and everything still ahead was reported.
    @Test("a track ending short reports nothing it never reached")
    func trackEndingShortReportsNothing() throws {
        let engine = try Self.walnutCreekEngine()
        let full = try GPXTrack.read(data: try fixtureData("drive.gpx"))

        // Cut the track before it reaches the later signals.
        let truncated = Array(full.prefix(20))
        let sightings = engine.sightings(for: truncated)
        let expected = try Self.expected("drive-sightings.json")

        let reported = Set(sightings.map(\.objectID))
        let all = Set(expected.map(\.objectID))
        #expect(reported.isSubset(of: all), "no intersection appears that the full run missed")
        #expect(
            reported.count < all.count,
            "a shorter drive must not report more than the full one"
        )
    }

    @Test("a single point cannot produce a sighting")
    func singlePointIsEmpty() throws {
        let engine = try Self.walnutCreekEngine()
        let one = [TrackPoint(
            index: 0, timestamp: 0,
            point: GeoPoint(latitude: 37.905, longitude: -122.0657), speedMps: 15
        )]
        #expect(engine.sightings(for: one).isEmpty)
        #expect(engine.sightings(for: []).isEmpty)
    }

    @Test("intersections are found by id, not by position")
    func lookupIsByID() throws {
        let engine = try Self.walnutCreekEngine()
        #expect(engine.intersection(id: 2)?.sourceID == "2")
        #expect(engine.intersection(id: 41)?.sourceID == "41")
        #expect(engine.intersection(id: 9999) == nil)
    }

    @Test("location interpolates between samples")
    func locationInterpolates() throws {
        let points = try GPXTrack.read(data: try fixtureData("drive.gpx"))
        let midway = (points[10].timestamp + points[11].timestamp) / 2

        let located = try #require(SightingEngine.location(at: midway, in: points))
        let expectedLatitude = (points[10].point.latitude + points[11].point.latitude) / 2
        #expect(abs(located.latitude - expectedLatitude) < 1e-9)
    }
}
