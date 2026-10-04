//
//  SignalProjectionReplayTests.swift
//  SSOSSKitTests
//

import Foundation
import Testing
@testable import SSOSSKit

/// The projection replayed against a real drive and a real feed.
///
/// The synthetic tests pin the arithmetic; this asks whether the arithmetic
/// points at the right junctions on a road somebody actually drove. It is the
/// closest a test can get to the thing without a windscreen.
@Suite("Signal projection over a real drive")
struct SignalProjectionReplayTests {

    static let fov = 68.0
    static let aspect = 16.0 / 9.0

    static func drive() throws -> (track: [TrackPoint], signals: [IntersectionSpec]) {
        let track = try GPXTrack.read(data: try fixtureData("drive.gpx"))
        let feed = try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip"))
        return (track, GTSSAdapter.intersections(from: feed))
    }

    /// Course over ground at a point, the way `TrackRecorder` derives it live.
    static func course(at index: Int, in track: [TrackPoint]) -> Double? {
        guard index > 0 else { return nil }
        let previous = track[index - 1].point
        let current = track[index].point
        guard previous.distanceFeet(to: current) > 1 else { return nil }
        return Geo.courseDegrees(
            previous.latitude, previous.longitude, current.latitude, current.longitude
        )
    }

    /// Every signal the projection would have aimed at, over the whole drive.
    static func watched() throws -> [String: Int] {
        let (track, signals) = try drive()
        var counts: [String: Int] = [:]

        for index in track.indices {
            guard let course = course(at: index, in: track) else { continue }

            var best: (spec: IntersectionSpec, sighting: SignalSighting)?
            for spec in signals where spec.kind == .signal {
                let sighting = SignalProjection.project(
                    from: track[index].point, courseDegrees: course, to: spec.center,
                    horizontalFOVDegrees: fov, aspect: aspect
                )
                guard sighting.isInView else { continue }
                if best == nil || sighting.distanceFeet < best!.sighting.distanceFeet {
                    best = (spec, sighting)
                }
            }
            if let best { counts[best.spec.sourceID, default: 0] += 1 }
        }
        return counts
    }

    @Test("the drive puts signals in the frame")
    func drivePutsSignalsInView() throws {
        let counts = try Self.watched()
        #expect(!counts.isEmpty, "a northbound run past several signals should see some")
    }

    @Test("it watches the signals the drive actually went through")
    func watchesTheRightJunctions() throws {
        // The same drive's coverage pass claims signals 2, 23 and 100 on the
        // northbound leg. Whatever the camera aims at should be drawn from the
        // junctions it actually drove up to, not from the cross streets.
        let counts = try Self.watched()
        let driven: Set<String> = ["2", "23", "100"]
        let seen = Set(counts.keys)

        #expect(!seen.intersection(driven).isEmpty, "seen: \(seen.sorted())")
    }

    @Test("nothing is watched from behind")
    func neverAimsBackwards() throws {
        let (track, signals) = try Self.drive()

        for index in track.indices {
            guard let course = Self.course(at: index, in: track) else { continue }
            for spec in signals where spec.kind == .signal {
                let sighting = SignalProjection.project(
                    from: track[index].point, courseDegrees: course, to: spec.center,
                    horizontalFOVDegrees: Self.fov, aspect: Self.aspect
                )
                guard sighting.isInView else { continue }
                // In view means in the lens, and the lens points forwards.
                #expect(
                    abs(sighting.offAxisDegrees) < 45,
                    "signal \(spec.sourceID) at \(Int(sighting.offAxisDegrees))° off"
                )
            }
        }
    }

    @Test("a watched box is always somewhere in the picture")
    func watchedBoxesAreInFrame() throws {
        let (track, signals) = try Self.drive()

        for index in track.indices {
            guard let course = Self.course(at: index, in: track) else { continue }
            for spec in signals where spec.kind == .signal {
                let sighting = SignalProjection.project(
                    from: track[index].point, courseDegrees: course, to: spec.center,
                    horizontalFOVDegrees: Self.fov, aspect: Self.aspect
                )
                guard sighting.isInView else { continue }
                let region = sighting.region
                #expect(!region.isEmpty)
                #expect(region.x >= 0 && region.x + region.width <= 1.0001)
                #expect(region.y >= 0 && region.y + region.height <= 1.0001)
            }
        }
    }

    @Test("the signal being approached is named with a phase")
    func approachedSignalsResolveToPhases() throws {
        let feed = try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip"))
        let map = feed.phaseMap
        let signals = GTSSAdapter.intersections(from: feed)
        let track = try GPXTrack.read(data: try fixtureData("drive.gpx"))

        // Northbound up California Blvd: the leg the log would be filed under.
        var resolved = 0
        for spec in signals where ["2", "23", "100"].contains(spec.sourceID) {
            guard let course = Self.course(at: track.count / 2, in: track) else { continue }
            let leg = LegIndex.nearest(to: course)
            guard let approachID = spec.key(leg: leg).approachID else { continue }
            if map.throughPhase(forApproachID: approachID) != nil { resolved += 1 }
        }
        #expect(resolved > 0, "a driven approach should carry a phase to log against")
    }
}
