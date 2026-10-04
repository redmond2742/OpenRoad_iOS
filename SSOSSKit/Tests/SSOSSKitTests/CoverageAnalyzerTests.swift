//
//  CoverageAnalyzerTests.swift
//  SSOSSKitTests
//

import Foundation
import Testing
@testable import SSOSSKit

@Suite("Approach coverage")
struct CoverageAnalyzerTests {

    static let centre = GeoPoint(latitude: 37.9, longitude: -122.06)

    /// A four-legged signal, every leg real and surveyed on its cardinal.
    static func signal(
        legs: [LegIndex] = LegIndex.allCases, at centre: GeoPoint = CoverageAnalyzerTests.centre
    ) -> IntersectionSpec {
        IntersectionSpec(
            idNum: 1,
            streetNames: ["California Blvd", "Ygnacio Valley Rd"],
            center: centre,
            speeds: LegIndex.allCases.map {
                legs.contains($0) ? 35 : SightDistance.noApproachSpeed
            },
            bearings: LegIndex.allCases.map(\.cardinalBearing),
            sourceID: "S1"
        )
    }

    /// A straight run on `bearing` that passes through `centre`, one fix a second.
    ///
    /// `fromFeet` is how far back down the leg it starts — which is what the
    /// run-up gate is about — and `toFeet` how far past the junction it carries
    /// on.
    static func run(
        through centre: GeoPoint = CoverageAnalyzerTests.centre,
        bearing: Double,
        fromFeet: Double = 600,
        toFeet: Double = 200,
        speedMph: Double = 30,
        start: TimeInterval = 1_000,
        firstIndex: Int = 0
    ) -> [TrackPoint] {
        let speedMps = speedMph / Geo.msToMph
        let origin = Geo.destination(
            from: centre,
            bearingDegrees: (bearing + 180).truncatingRemainder(dividingBy: 360),
            meters: fromFeet / Geo.metersToFeet
        )
        let totalMeters = (fromFeet + toFeet) / Geo.metersToFeet

        var points: [TrackPoint] = []
        var travelled = 0.0
        var step = 0

        while travelled <= totalMeters {
            points.append(
                TrackPoint(
                    index: firstIndex + step,
                    timestamp: start + Double(step),
                    point: Geo.destination(
                        from: origin, bearingDegrees: bearing, meters: travelled
                    ),
                    speedMps: speedMps
                )
            )
            travelled += speedMps
            step += 1
        }
        return points
    }

    static func keys(_ passes: [ApproachPass]) -> Set<Int> {
        Set(passes.map(\.key.leg))
    }

    // MARK: - The basic claim

    @Test("driving north through a junction covers the northbound leg and no other")
    func northboundRunCoversOneLeg() {
        let passes = CoverageAnalyzer.passes(
            track: Self.run(bearing: 0), intersections: [Self.signal()]
        )

        #expect(passes.count == 1)
        let pass = try! #require(passes.first)
        #expect(pass.key.leg == LegIndex.northbound.rawValue)
        #expect(pass.key.signalID == "S1")
        #expect(pass.source == .track)
        // It really went through the junction, not past the end of the street.
        #expect(pass.closestFeet < SightingEngine.throughJunctionFeet)
    }

    @Test("the southbound leg of the same junction is not claimed")
    func oppositeLegIsNotClaimed() {
        // The whole point of checking heading against the leg's own bearing.
        // Traffic the other way is 180° off and lands on the far kerb.
        let passes = CoverageAnalyzer.passes(
            track: Self.run(bearing: 0), intersections: [Self.signal()]
        )
        #expect(!Self.keys(passes).contains(LegIndex.southbound.rawValue))
    }

    @Test("crossing on the cross street covers that street's leg, not the other one's")
    func crossStreetCoversItsOwnLeg() {
        let passes = CoverageAnalyzer.passes(
            track: Self.run(bearing: 90), intersections: [Self.signal()]
        )

        #expect(Self.keys(passes) == [LegIndex.eastbound.rawValue])
    }

    @Test("every heading finds its own leg")
    func eachHeadingFindsItsLeg() {
        for leg in LegIndex.allCases {
            let passes = CoverageAnalyzer.passes(
                track: Self.run(bearing: leg.cardinalBearing),
                intersections: [Self.signal()]
            )
            #expect(Self.keys(passes) == [leg.rawValue], "\(leg.name)")
        }
    }

    // MARK: - What must not count

    @Test("joining the road at the corner is not driving the approach")
    func runUpIsRequired() {
        // Pulling out of a driveway fifty feet short and turning at the signal.
        // The approach is exactly the stretch that was not driven.
        let passes = CoverageAnalyzer.passes(
            track: Self.run(bearing: 0, fromFeet: 50), intersections: [Self.signal()]
        )
        #expect(passes.isEmpty)
    }

    @Test("a full run-up does count")
    func runUpBoundary() {
        // The other side of the same gate, so the test above is pinning the
        // run-up and not something else about a short track.
        let passes = CoverageAnalyzer.passes(
            track: Self.run(bearing: 0, fromFeet: 400), intersections: [Self.signal()]
        )
        #expect(passes.count == 1)
    }

    @Test("driving a parallel street does not count")
    func parallelStreetIsNotCoverage() {
        // Same heading, right bearing, never gets to the junction.
        let parallel = Geo.destination(
            from: Self.centre, bearingDegrees: 90, meters: 300 / Geo.metersToFeet
        )
        let passes = CoverageAnalyzer.passes(
            track: Self.run(through: parallel, bearing: 0), intersections: [Self.signal()]
        )
        #expect(passes.isEmpty)
    }

    @Test("turning at the junction does not claim the leg turned onto")
    func turningDoesNotClaimTheNewLeg() {
        // North up to the signal, then east away from it. The eastbound
        // approach is west of the junction and was never on it.
        var track = Self.run(bearing: 0, fromFeet: 600, toFeet: 0)
        let last = track[track.count - 1]
        let away = Self.run(
            through: Geo.destination(
                from: Self.centre, bearingDegrees: 90, meters: 400 / Geo.metersToFeet
            ),
            bearing: 90,
            fromFeet: 400,
            toFeet: 0,
            start: last.timestamp + 1,
            firstIndex: last.index + 1
        )
        track.append(contentsOf: away)

        let passes = CoverageAnalyzer.passes(track: track, intersections: [Self.signal()])
        #expect(Self.keys(passes) == [LegIndex.northbound.rawValue])
    }

    @Test("a heading well off a leg's bearing does not claim it")
    func adjacentLegIsNotClaimed() {
        // Found on a real drive: heading 342° up a street that runs NNW was
        // inside the sighting engine's 75° cone of a westbound leg surveyed at
        // 270°, and claimed it. Telling somebody they have already driven a
        // road they have not is the expensive direction to be wrong in.
        let passes = CoverageAnalyzer.passes(
            track: Self.run(bearing: 342), intersections: [Self.signal()]
        )
        #expect(Self.keys(passes) == [LegIndex.northbound.rawValue])
    }

    @Test("no heading can ever claim two legs at once")
    func atMostOneLegPerHeading() {
        // Legs sit about 90° apart, so the tolerance has to stay under 45°.
        for heading in stride(from: 0.0, to: 360.0, by: 5) {
            let passes = CoverageAnalyzer.passes(
                track: Self.run(bearing: heading), intersections: [Self.signal()]
            )
            #expect(passes.count <= 1, "heading \(heading) claimed \(passes.count) legs")
        }
    }

    @Test("a leg the feed does not have is never reported")
    func placeholderLegsAreSkipped() {
        // A GTSS signal fills a missing leg's bearing with the plain cardinal,
        // which looks entirely real — so a walk over all four legs invents this
        // approach and then reports it as driven.
        let oneLegged = Self.signal(legs: [.northbound])
        #expect(!oneLegged.hasApproach(.eastbound), "premise: the leg is absent")
        #expect(oneLegged.bearing(leg: .eastbound) == 90, "premise: it still has a bearing")

        let passes = CoverageAnalyzer.passes(
            track: Self.run(bearing: 90), intersections: [oneLegged]
        )
        #expect(passes.isEmpty)
    }

    @Test("an empty or one-point track produces nothing")
    func degenerateTracks() {
        #expect(CoverageAnalyzer.passes(track: [], intersections: [Self.signal()]).isEmpty)
        let single = Array(Self.run(bearing: 0).prefix(1))
        #expect(CoverageAnalyzer.passes(track: single, intersections: [Self.signal()]).isEmpty)
    }

    // MARK: - Passes

    @Test("two visits ten minutes apart are two passes of one approach")
    func repeatVisitsAreSeparatePasses() {
        var track = Self.run(bearing: 0)
        let last = track[track.count - 1]
        track.append(
            contentsOf: Self.run(
                bearing: 0, start: last.timestamp + 600, firstIndex: last.index + 1
            )
        )

        let passes = CoverageAnalyzer.passes(track: track, intersections: [Self.signal()])
        #expect(passes.count == 2)
        #expect(Self.keys(passes) == [LegIndex.northbound.rawValue])
    }

    @Test("waiting at a red light is not a second visit")
    func stoppedAtALightIsOnePass() {
        // A stationary vehicle has no course of its own, and it is still on the
        // approach it drove in on.
        var track = Self.run(bearing: 0, fromFeet: 600, toFeet: 0)
        let last = track[track.count - 1]
        for step in 1...45 {
            track.append(
                TrackPoint(
                    index: last.index + step,
                    timestamp: last.timestamp + Double(step),
                    point: last.point,
                    speedMps: 0
                )
            )
        }

        let passes = CoverageAnalyzer.passes(track: track, intersections: [Self.signal()])
        #expect(passes.count == 1)
    }

    // MARK: - Photographs

    @Test("a photograph of an approach is coverage too")
    func sightingsImplyCoverage() {
        let sighting = Sighting(
            objectID: 1,
            objectType: "intersection",
            timestamp: 2_000,
            sightDistanceFeet: 325,
            descriptionText: "NB approach",
            leg: LegIndex.northbound.rawValue,
            streetNames: ["California Blvd", "Ygnacio Valley Rd"]
        )
        let passes = CoverageAnalyzer.passes(
            sightings: [sighting], intersections: [Self.signal()]
        )

        #expect(passes.count == 1)
        #expect(passes.first?.source == .sighting)
        #expect(passes.first?.key.leg == LegIndex.northbound.rawValue)
    }

    @Test("several frames of one approach are one visit, not several")
    func sightingsCollapsePerApproach() {
        // A drive with extra close-up distances switched on photographs the
        // same approach at 325 ft, 150 ft and again at the junction.
        let frames = [325.0, 150.0, 0.0].enumerated().map { offset, distance in
            Sighting(
                objectID: 1,
                objectType: "intersection",
                timestamp: 2_000 + Double(offset),
                sightDistanceFeet: distance,
                descriptionText: "NB approach",
                leg: LegIndex.northbound.rawValue,
                streetNames: ["California Blvd", "Ygnacio Valley Rd"]
            )
        }
        let passes = CoverageAnalyzer.passes(
            sightings: frames, intersections: [Self.signal()]
        )
        #expect(passes.count == 1)
        #expect(passes.first?.drivenAt == Date(timeIntervalSince1970: 2_002))
    }

    @Test("a photograph filed under a leg the feed does not have is dropped")
    func sightingsRespectMissingLegs() {
        let sighting = Sighting(
            objectID: 1,
            objectType: "intersection",
            timestamp: 2_000,
            sightDistanceFeet: 325,
            descriptionText: "EB approach",
            leg: LegIndex.eastbound.rawValue,
            streetNames: ["California Blvd", "Ygnacio Valley Rd"]
        )
        let passes = CoverageAnalyzer.passes(
            sightings: [sighting], intersections: [Self.signal(legs: [.northbound])]
        )
        #expect(passes.isEmpty)
    }

    // MARK: - Folding

    @Test("folding keeps the most recent visit and counts them all")
    func foldTakesTheLatest() {
        let key = ApproachKey(signalID: "S1", leg: 0, approachID: "A1")
        let folded = CoverageAnalyzer.fold([
            ApproachPass(
                key: key, drivenAt: Date(timeIntervalSince1970: 1_000),
                closestFeet: 80, headingDegrees: 0, source: .track
            ),
            ApproachPass(
                key: key, drivenAt: Date(timeIntervalSince1970: 5_000),
                closestFeet: 120, headingDegrees: 0, source: .sighting
            ),
        ])

        let coverage = try! #require(
            CoverageAnalyzer.coverage(for: key, in: folded)
        )
        #expect(coverage.lastDrivenAt == Date(timeIntervalSince1970: 5_000))
        #expect(coverage.passCount == 2)
        #expect(coverage.closestFeet == 80)
        #expect(coverage.hasTrackPass)
    }

    @Test("a pass recorded without an agency id still meets a key that has one")
    func foldMeetsAcrossKeyForms() {
        // The reason coverage is filed under every form of its key, exactly as
        // observations are: a drive processed against an older feed carries only
        // signal and leg.
        let old = ApproachKey(signalID: "S1", leg: 0, approachID: nil)
        let new = ApproachKey(signalID: "S1", leg: 0, approachID: "A1")

        let folded = CoverageAnalyzer.fold([
            ApproachPass(
                key: old, drivenAt: Date(timeIntervalSince1970: 1_000),
                closestFeet: 80, headingDegrees: 0, source: .track
            ),
        ])
        #expect(CoverageAnalyzer.coverage(for: new, in: folded) != nil)
    }

    @Test("photographs alone never claim a track pass")
    func foldRemembersWhereItCameFrom() {
        let key = ApproachKey(signalID: "S1", leg: 0, approachID: nil)
        let folded = CoverageAnalyzer.fold([
            ApproachPass(
                key: key, drivenAt: Date(timeIntervalSince1970: 1_000),
                closestFeet: 325, headingDegrees: 0, source: .sighting
            ),
        ])
        #expect(CoverageAnalyzer.coverage(for: key, in: folded)?.hasTrackPass == false)
    }
}
