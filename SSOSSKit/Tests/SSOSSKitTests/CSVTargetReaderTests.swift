//
//  CSVTargetReaderTests.swift
//  SSOSSKitTests
//

import Foundation
import Testing
@testable import SSOSSKit

@Suite("CSV asset targets")
struct CSVTargetReaderTests {

    static let sample = """
        name,latitude,longitude,bearing,distance_ft,type,notes
        Stop sign NB at Elm,37.9012,-122.0611,0,150,sign,faded
        Left-turn arrow,37.9034,-122.0598,270,90,marking,
        """

    @Test("a well-formed file reads every row")
    func readsRows() {
        let result = CSVTargetReader.read(Self.sample)
        #expect(result.targets.count == 2)
        #expect(!result.issues.contains { $0.severity == .error })

        let first = try! #require(result.targets.first)
        #expect(first.kind == .asset)
        #expect(first.streetNames.first == "Stop sign NB at Elm")
        #expect(abs(first.center.latitude - 37.9012) < 1e-9)
    }

    @Test("bearing is the direction of travel, so it picks that leg")
    func bearingIsTravelDirection() {
        let result = CSVTargetReader.read(Self.sample)

        // 0 degrees means a northbound driver photographs it, so the asset
        // occupies the northbound leg — not the southbound one it faces.
        let northbound = try! #require(result.targets.first)
        #expect(northbound.hasLeg(.northbound))
        #expect(!northbound.hasLeg(.southbound))
        #expect(northbound.bearing(leg: .northbound) == 0)

        let westbound = result.targets[1]
        #expect(westbound.hasLeg(.westbound))
        #expect(westbound.bearing(leg: .westbound) == 270)
    }

    @Test("the explicit distance beats the speed table")
    func distanceOverridesTable() {
        let result = CSVTargetReader.read(Self.sample)
        #expect(result.targets[0].sightDistanceFeet(leg: .northbound) == 150)
        #expect(result.targets[1].sightDistanceFeet(leg: .westbound) == 90)
    }

    @Test("a blank distance falls back to the default")
    func blankDistanceUsesDefault() {
        let text = """
            name,latitude,longitude,bearing,distance_ft
            No distance,37.9,-122.06,90,
            """
        let result = CSVTargetReader.read(text)
        let target = try! #require(result.targets.first)
        #expect(
            target.sightDistanceFeet(leg: .eastbound)
                == Int(CSVTargetReader.defaultCaptureDistanceFeet)
        )
    }

    @Test("an asset has no posted speed but is still analysable")
    func assetsHaveNoSpeed() {
        let result = CSVTargetReader.read(Self.sample)
        let target = try! #require(result.targets.first)

        // The whole point of the distance override: no speed, yet the leg can
        // still produce a sighting.
        #expect(target.postedSpeed(leg: .northbound) == nil)
        #expect(target.hasLeg(.northbound))
    }

    @Test("column order and aliases do not matter")
    func headerIsFlexible() {
        let text = """
            lon,Lat,Heading,Name
            -122.06,37.9,180,Southbound marker
            """
        let result = CSVTargetReader.read(text)
        let target = try! #require(result.targets.first)
        #expect(target.streetNames.first == "Southbound marker")
        #expect(target.hasLeg(.southbound))
        #expect(abs(target.center.longitude + 122.06) < 1e-9)
    }

    @Test("CRLF and a BOM read the same as plain text")
    func toleratesSpreadsheetExports() {
        let text = "\u{FEFF}" + Self.sample.replacingOccurrences(of: "\n", with: "\r\n")
        let result = CSVTargetReader.read(text)
        #expect(result.targets.count == 2)
    }

    @Test("a quoted name containing a comma survives")
    func quotedFields() {
        let text = """
            name,latitude,longitude,bearing
            "Elm St & Oak Ave, NE corner",37.9,-122.06,0
            """
        let result = CSVTargetReader.read(text)
        #expect(result.targets.first?.streetNames.first == "Elm St & Oak Ave, NE corner")
    }

    @Test("one bad row is skipped, the rest of the file is kept")
    func badRowsAreSkippedNotFatal() {
        let text = """
            name,latitude,longitude,bearing
            Good,37.9,-122.06,0
            Broken,not-a-number,-122.06,0
            Swapped,-122.06,37.9,0
            Also good,37.91,-122.07,90
            """
        let result = CSVTargetReader.read(text)

        // Losing the whole import to one typo in a hand-made file would be the
        // wrong trade.
        #expect(result.targets.count == 2)
        #expect(result.issues.count(where: { $0.severity == .warning }) == 2)
        #expect(!result.issues.contains { $0.severity == .error })
    }

    @Test("a file with no coordinates is an error, not a silent empty import")
    func missingColumnsIsAnError() {
        let result = CSVTargetReader.read("name,notes\nSomething,here")
        #expect(result.targets.isEmpty)
        #expect(result.issues.contains { $0.severity == .error })
    }

    @Test("a missing bearing column warns rather than failing")
    func missingBearingWarns() {
        let result = CSVTargetReader.read("name,latitude,longitude\nA,37.9,-122.06")
        #expect(result.targets.count == 1)
        #expect(result.issues.contains { $0.severity == .warning })
    }

    @Test("an asset's three unused legs can never win the match")
    func absentLegsNeverMatch() {
        // The bug this pins: unused legs were left at bearing 0 — due north, a
        // real bearing — so a drive at 340 degrees matched an absent leg 20
        // degrees away instead of the real one 42 degrees away, and reported
        // the asset as eastbound with a capture distance of zero.
        let target = try! #require(
            CSVTargetReader.read(
                """
                name,latitude,longitude,bearing,distance_ft
                Sign,37.9050,-122.0600,22,150
                """
            ).targets.first
        )

        let leg = Approach.nearestLeg(heading: 340, bearings: target.bearings)
        #expect(LegIndex(rawValue: leg) == .northbound)
        #expect(target.sightDistanceFeet(leg: .northbound) == 150)

        // And the absent ones really are absent, not merely unlikely.
        #expect(!target.hasLeg(.eastbound))
        #expect(!target.hasLeg(.southbound))
        #expect(!target.hasLeg(.westbound))
    }

    @Test("an asset is detectable by the engine that finds signals")
    func assetsFlowThroughTheEngine() {
        // The reason assets are modelled as one-leg specs at all: no parallel
        // detection path. A northbound run at 35 mph passing the target should
        // produce exactly one sighting, at the stated distance.
        let target = CSVTargetReader.read(
            """
            name,latitude,longitude,bearing,distance_ft
            Sign,37.9050,-122.0600,0,150
            """
        ).targets

        let speedMps = 35 / Geo.msToMph
        var points: [TrackPoint] = []
        var location = GeoPoint(latitude: 37.9000, longitude: -122.0600)
        for index in 0..<40 {
            points.append(
                TrackPoint(
                    index: index, timestamp: 1_000 + Double(index),
                    point: location, speedMps: speedMps
                )
            )
            location = Geo.destination(from: location, bearingDegrees: 0, meters: speedMps)
        }

        let sightings = SightingEngine(intersections: target).sightings(for: points)
        #expect(sightings.count == 1)
        #expect(abs((sightings.first?.sightDistanceFeet ?? 0) - 150) < 30)
    }
}
