//
//  GBFSTests.swift
//  SSOSSKitTests
//

import Testing
import Foundation
@testable import SSOSSKit

@Suite("GBFS reader")
struct GBFSReaderTests {

    @Test("a discovery document points at the station feed")
    func discovery() throws {
        let url = GBFSReader.stationFeedURL(
            inDiscovery: try fixtureData("baywheels-gbfs.json")
        )
        #expect(url?.absoluteString == "https://example.test/station_information.json")
    }

    /// GBFS 3.0 drops the language layer, so both shapes have to work.
    @Test("a 3.0 discovery document without a language key also resolves")
    func discoveryWithoutLanguage() throws {
        let json = """
        {"data":{"feeds":[
          {"name":"station_information","url":"https://example.test/si.json"}]}}
        """
        let url = GBFSReader.stationFeedURL(inDiscovery: Data(json.utf8))
        #expect(url?.absoluteString == "https://example.test/si.json")
    }

    @Test("a station feed is not mistaken for a discovery document")
    func stationFeedIsNotDiscovery() throws {
        let data = try fixtureData("baywheels-stations.json")
        #expect(GBFSReader.looksLikeStationFeed(data))
        #expect(GBFSReader.stationFeedURL(inDiscovery: data) == nil)

        let discovery = try fixtureData("baywheels-gbfs.json")
        #expect(!GBFSReader.looksLikeStationFeed(discovery))
    }

    @Test("stations are read, with the awkward rows skipped")
    func stationsAreRead() throws {
        let feed = GBFSReader.stations(from: try fixtureData("baywheels-stations.json"))

        #expect(feed.issues.allSatisfy { $0.severity != .error })
        #expect(!feed.stations.isEmpty)

        // Blank id, off-Earth coordinates and the duplicate are all dropped.
        #expect(!feed.stations.contains { $0.name == "Blank id" })
        #expect(!feed.stations.contains { $0.name == "Off the Earth" })
        #expect(!feed.stations.contains { $0.name == "Duplicate" })
        #expect(feed.issues.contains { $0.severity == .warning })

        // A numeric station_id and a string coordinate are both legal in the
        // wild even though the spec says otherwise.
        let numeric = try #require(feed.stations.first { $0.stationID == "9001" })
        #expect(numeric.name == "Numeric id")
        #expect(abs(numeric.point.latitude - 37.80) < 0.000_001)

        // A station with no name still gets one.
        let unnamed = try #require(feed.stations.first { $0.stationID == "no-name" })
        #expect(unnamed.name == "Station no-name")
    }

    @Test("a real station carries its name, code and capacity")
    func realStation() throws {
        let feed = GBFSReader.stations(from: try fixtureData("baywheels-stations.json"))
        let diridon = try #require(
            feed.stations.first { $0.name == "San Jose Diridon Station" }
        )
        #expect(diridon.capacity == 35)
        #expect(abs(diridon.point.latitude - 37.329732) < 0.000_001)
    }

    @Test("garbage is reported rather than crashing")
    func garbage() {
        let feed = GBFSReader.stations(from: Data("not json".utf8))
        #expect(feed.stations.isEmpty)
        #expect(feed.issues.contains { $0.severity == .error })
        #expect(GBFSReader.stationFeedURL(inDiscovery: Data("not json".utf8)) == nil)
    }
}

@Suite("Bike share stations as targets")
struct GBFSAdaptingTests {

    static func specs(distance: Double = 75) throws -> [IntersectionSpec] {
        let feed = GBFSReader.stations(from: try fixtureData("baywheels-stations.json"))
        return GBFSReader.intersections(from: feed, captureDistanceFeet: distance)
    }

    /// The whole point of the omnidirectional model: a dock can be driven past
    /// either way, and there is nothing in GBFS to say which.
    @Test("a station is photographable from any direction")
    func allFourLegs() throws {
        for spec in try Self.specs() {
            #expect(spec.kind == .asset)
            #expect(spec.source == "gbfs")
            #expect(spec.captureDistancesFeet.compactMap { $0 }.count == 4)
            for leg in LegIndex.allCases {
                #expect(spec.hasLeg(leg), "\(leg.name) must be able to produce a photo")
            }
            #expect(spec.bearings == [0, 90, 180, 270])
        }
    }

    @Test("the requested capture distance is what the engine will use")
    func captureDistance() throws {
        for distance in [50.0, 75.0, 100.0] {
            let spec = try #require(try Self.specs(distance: distance).first)
            for leg in LegIndex.allCases {
                #expect(spec.sightDistanceFeet(leg: leg) == Int(distance))
            }
        }
    }

    @Test("the station id survives as the identity, and the name as the label")
    func identity() throws {
        let specs = try Self.specs()
        let diridon = try #require(specs.first { $0.streetNames[0] == "San Jose Diridon Station" })
        #expect(diridon.streetNames[1].contains("bike share"))
        #expect(diridon.streetNames[1].contains("35 docks"))
        #expect(!diridon.sourceID.isEmpty)
    }

    @Test("ids are allocated from the caller's starting point without collisions")
    func ids() throws {
        let feed = GBFSReader.stations(from: try fixtureData("baywheels-stations.json"))
        let specs = GBFSReader.intersections(from: feed, startingAt: 7_000)
        #expect(specs.first?.idNum == 7_000)
        #expect(Set(specs.map(\.idNum)).count == specs.count)
    }
}
