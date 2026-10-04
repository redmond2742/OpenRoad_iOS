//
//  GTFSTests.swift
//  SSOSSKitTests
//

import Testing
import Foundation
@testable import SSOSSKit

@Suite("GTFS reader")
struct GTFSReaderTests {

    static func feed() throws -> GTFSFeed {
        try GTFSReader.load(zipData: try fixtureData("county-connection-gtfs.zip"))
    }

    @Test("a real feed's stops are read")
    func stopsAreRead() throws {
        let feed = try Self.feed()

        #expect(feed.agencyName == "County Connection")
        #expect(!feed.stops.isEmpty)
        #expect(feed.issues.allSatisfy { $0.severity != .error })

        let buchanan = try #require(feed.stops.first { $0.stopID == "430" })
        #expect(buchanan.name == "Buchanan Rd and Mcfaul Dr")
        #expect(buchanan.code == "83430")
        #expect(abs(buchanan.point.latitude - 37.998041) < 0.000_001)
        #expect(abs(buchanan.point.longitude - (-121.87536)) < 0.000_001)
    }

    /// A station is not a place a bus pulls up, so it must not become a target.
    @Test("stations are not stops")
    func stationsExcluded() throws {
        let feed = try Self.feed()
        #expect(!feed.stops.contains { $0.stopID == "S1" }, "location_type 1 is a station")
        #expect(feed.stops.allSatisfy { $0.stopID != "S1" })
    }

    /// The whole reason for reading `stop_times` at all. Two stops either side of
    /// the same road must come out pointing in opposite directions, or every
    /// photo of one of them is of the far kerb.
    @Test("stops either side of a road get opposed bearings")
    func oppositeSidesAreOpposed() throws {
        let feed = try Self.feed()

        let west = try #require(feed.stops.first { $0.stopID == "431" })  // and Suzanne Dr
        let east = try #require(feed.stops.first { $0.stopID == "432" })  // and Somersville Rd

        let a = try #require(west.bearing)
        let b = try #require(east.bearing)

        #expect(Geo.bearingDifference(a, b) > 150, "expected roughly opposed, got \(a)° and \(b)°")
        #expect(west.hasUsableBearing)
        #expect(east.hasUsableBearing)
    }

    @Test("a bearing carries how much the trips agreed")
    func consistencyIsReported() throws {
        let feed = try Self.feed()
        let directed = feed.directedStops

        #expect(!directed.isEmpty)
        for stop in directed {
            #expect(stop.tripCount > 0)
            #expect(stop.directionConsistency >= TransitStop.minimumConsistency)
            #expect(stop.directionConsistency <= 1.000_001)
            let bearing = try #require(stop.bearing)
            #expect(bearing >= 0 && bearing < 360)
        }
    }

    @Test("a feed without stop_times yields stops but no directions")
    func withoutStopTimes() throws {
        // stops.txt only.
        let stops = """
        stop_id,stop_name,stop_lat,stop_lon
        1,First and Main,37.9,-122.06
        """
        var issues: [GTSSIssue] = []
        let parsed = GTFSReader.readStops(stops, issues: &issues)

        #expect(parsed.count == 1)
        #expect(parsed[0].bearing == nil)
        #expect(!parsed[0].hasUsableBearing)
    }

    @Test("bad rows are skipped, not fatal")
    func badRowsSkipped() throws {
        let stops = """
        stop_id,stop_name,stop_lat,stop_lon,location_type
        1,Good,37.9,-122.06,0
        2,Off the Earth,999,-122.06,0
        3,Unreadable,abc,-122.06,0
        ,Blank id,37.9,-122.06,0
        1,Duplicate,37.91,-122.07,0
        4,A station,37.9,-122.06,1
        5,Also good,37.92,-122.08,
        """
        var issues: [GTSSIssue] = []
        let parsed = GTFSReader.readStops(stops, issues: &issues)

        #expect(parsed.map(\.stopID) == ["1", "5"], "blank location_type means a plain stop")
        #expect(issues.count { $0.severity == .warning } >= 4)
        #expect(issues.allSatisfy { $0.severity != .error })
    }

    @Test("a stop served both ways is left without a bearing")
    func opposingTripsCancel() throws {
        var stops = [
            TransitStop(stopID: "A", name: "A", point: GeoPoint(latitude: 37.90, longitude: -122.06)),
            TransitStop(stopID: "B", name: "B", point: GeoPoint(latitude: 37.91, longitude: -122.06)),
            TransitStop(stopID: "C", name: "C", point: GeoPoint(latitude: 37.92, longitude: -122.06)),
        ]
        // One trip northbound through B, one southbound through B.
        let times = """
        trip_id,stop_id,stop_sequence
        north,A,1
        north,B,2
        north,C,3
        south,C,1
        south,B,2
        south,A,3
        """
        var issues: [GTSSIssue] = []
        GTFSReader.applyBearings(from: times, to: &stops, issues: &issues)

        let b = try #require(stops.first { $0.stopID == "B" })
        #expect(b.tripCount == 2)
        #expect(b.directionConsistency < TransitStop.minimumConsistency)
        #expect(!b.hasUsableBearing, "a pole used in both directions has no one direction")
    }

    @Test("looksLikeFeed recognises a feed and rejects a GTSS zip")
    func sniffing() throws {
        #expect(GTFSReader.looksLikeFeed(zipData: try fixtureData("county-connection-gtfs.zip")))
        #expect(!GTFSReader.looksLikeFeed(zipData: try fixtureData("walnut-creek.zip")))
        // And the GTSS sniffer must not claim a GTFS feed.
        #expect(!GTSSReader.looksLikeFeed(zipData: try fixtureData("county-connection-gtfs.zip")))
    }
}

@Suite("GTFS stops as targets")
struct GTFSAdaptingTests {

    static func specs(distance: Double = 75) throws -> [IntersectionSpec] {
        let feed = try GTFSReader.load(zipData: try fixtureData("county-connection-gtfs.zip"))
        return GTFSReader.intersections(from: feed, captureDistanceFeet: distance)
    }

    @Test("each directed stop becomes a one-legged asset spec")
    func stopsBecomeSpecs() throws {
        let feed = try GTFSReader.load(zipData: try fixtureData("county-connection-gtfs.zip"))
        let specs = GTFSReader.intersections(from: feed)

        #expect(specs.count == feed.directedStops.count)

        for spec in specs {
            #expect(spec.kind == .asset, "a bus stop is a roadside asset, not a signal")
            #expect(spec.source == "gtfs")
            #expect(spec.captureDistancesFeet.compactMap { $0 }.count == 1, "exactly one leg")
            #expect(spec.speeds.allSatisfy { $0 == SightDistance.noApproachSpeed })
            #expect(spec.streetNames.count == 2)
            #expect(!spec.streetNames[0].isEmpty)
        }
    }

    /// The capture distance is a survey decision, so the caller's value has to
    /// win over the MUTCD speed table the sight-distance path would consult.
    @Test("the requested capture distance is what the engine will use")
    func captureDistanceIsHonoured() throws {
        for distance in [50.0, 75.0, 100.0] {
            let spec = try #require(try Self.specs(distance: distance).first)
            let leg = try #require(
                LegIndex.allCases.first { spec.captureDistancesFeet[$0.rawValue] != nil }
            )
            #expect(spec.sightDistanceFeet(leg: leg) == Int(distance))
            #expect(spec.hasLeg(leg))
        }
    }

    @Test("the stop id survives as the identity, and the name as the label")
    func identityAndLabel() throws {
        let feed = try GTFSReader.load(zipData: try fixtureData("county-connection-gtfs.zip"))
        let specs = GTFSReader.intersections(from: feed)

        let spec = try #require(specs.first { $0.sourceID == "430" })
        #expect(spec.streetNames[0] == "Buchanan Rd and Mcfaul Dr")
        #expect(spec.streetNames[1].contains("bus stop"))
        #expect(spec.streetNames[1].contains("83430"), "the pole code is what an inspector reads")
    }

    @Test("ids are allocated from the caller's starting point")
    func idsAreAllocated() throws {
        let feed = try GTFSReader.load(zipData: try fixtureData("county-connection-gtfs.zip"))
        let specs = GTFSReader.intersections(from: feed, startingAt: 5_000)

        #expect(specs.first?.idNum == 5_000)
        #expect(Set(specs.map(\.idNum)).count == specs.count, "no collisions")
    }

    /// A stop with no recoverable direction is left out rather than guessed at.
    @Test("undirected stops are not turned into targets")
    func undirectedStopsExcluded() throws {
        let feed = GTFSFeed(stops: [
            TransitStop(stopID: "A", name: "A",
                        point: GeoPoint(latitude: 37.9, longitude: -122.06),
                        bearing: 90, directionConsistency: 1, tripCount: 4),
            TransitStop(stopID: "B", name: "B",
                        point: GeoPoint(latitude: 37.9, longitude: -122.07),
                        bearing: 90, directionConsistency: 0.1, tripCount: 4),
            TransitStop(stopID: "C", name: "C",
                        point: GeoPoint(latitude: 37.9, longitude: -122.08)),
        ])

        let specs = GTFSReader.intersections(from: feed)
        #expect(specs.map(\.sourceID) == ["A"])
    }
}

@Suite("A stop is photographed from its own side of the road")
struct GTFSDirectionTests {

    /// A drive past `stop`, along `bearing`, starting far enough back to cross
    /// the capture distance on the way in.
    private func drive(
        past stop: GeoPoint, bearing: Double, speedMph: Double = 30
    ) -> [TrackPoint] {
        let speedMps = speedMph / Geo.msToMph
        // Start 600 feet back along the direction of travel, which is the
        // reciprocal of the bearing being driven.
        var location = Geo.destination(
            from: stop, bearingDegrees: (bearing + 180).truncatingRemainder(dividingBy: 360),
            meters: 600 / Geo.metersToFeet
        )

        return (0..<40).map { index in
            let point = TrackPoint(
                index: index, timestamp: 1_000 + Double(index),
                point: location, speedMps: speedMps
            )
            location = Geo.destination(
                from: location, bearingDegrees: bearing, meters: speedMps
            )
            return point
        }
    }

    /// One real stop out of the fixture feed, with the direction its buses run.
    private func stop() throws -> (spec: IntersectionSpec, bearing: Double) {
        let feed = try GTFSReader.load(zipData: try fixtureData("county-connection-gtfs.zip"))
        let stop = try #require(feed.directedStops.first)
        let spec = try #require(
            GTFSReader.intersections(from: feed).first { $0.sourceID == stop.stopID }
        )
        return (spec, try #require(stop.bearing))
    }

    @Test("driving the way the buses run photographs it")
    func alongTheBusDirection() throws {
        let (spec, bearing) = try stop()
        let sightings = SightingEngine(intersections: [spec])
            .sightings(for: drive(past: spec.center, bearing: bearing))

        #expect(sightings.count == 1)
    }

    /// The picture from across the street. A stop is one kerb, and a vehicle
    /// travelling the other way is on the far side of the road looking at the
    /// back of it — so there is nothing here to photograph.
    @Test("driving the opposite way photographs nothing")
    func againstTheBusDirection() throws {
        let (spec, bearing) = try stop()
        let opposite = (bearing + 180).truncatingRemainder(dividingBy: 360)
        let sightings = SightingEngine(intersections: [spec])
            .sightings(for: drive(past: spec.center, bearing: opposite))

        #expect(sightings.isEmpty)
    }
}
