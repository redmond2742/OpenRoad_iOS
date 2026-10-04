//
//  GeoTests.swift
//  SSOSSKitTests
//
//  Geo.swift replaces geopy/gpxpy/geographiclib with plain arithmetic. The
//  Python side pins its equivalent against those libraries on every run
//  (tests/test_core_geo.py); this pins the Swift against the same reference
//  values, so a drift in either implementation shows up here.
//

import Testing
import Foundation
@testable import SSOSSKit

@Suite("Geo")
struct GeoTests {

    // Reference distances from geopy.distance.distance(...).ft, and courses
    // from gpxpy.geo.get_course, for points around Walnut Creek CA.
    struct Reference {
        let lat1, lon1, lat2, lon2: Double
        /// geopy's answer — Karney's method.
        let feet: Double
        /// ssoss.core.geo's answer — the same Vincenty this file ports.
        let pythonCoreFeet: Double
        let course: Double
    }

    // Values produced by geopy 2.4 and gpxpy 1.5, at full precision so the
    // tolerances below measure the algorithms rather than this rounding.
    // See Fixtures/README.md for the command that regenerates them.
    static let references: [Reference] = [
        // Signal 2 centre to a point ~360 ft south, straight down the meridian.
        .init(lat1: 37.90498527081952, lon1: -122.0657067492355,
              lat2: 37.90400000000000, lon2: -122.0657067492355,
              feet: 358.79202617538897, pythonCoreFeet: 358.79202617535117,
              course: 180.0),
        // One degree of longitude on the equator.
        .init(lat1: 0, lon1: 0, lat2: 0, lon2: 1,
              feet: 365_221.42648711795, pythonCoreFeet: 365_221.42648696323,
              course: 90.0),
        // A short diagonal hop, the scale of one GPS sample at 35 mph. The
        // course is a rhumb line, which is why it is not 45 degrees.
        .init(lat1: 37.9040, lon1: -122.0660, lat2: 37.90445, lon2: -122.06555,
              feet: 209.07521136162615, pythonCoreFeet: 209.0752106288772,
              course: 38.27480951213738),
    ]

    /// The parity that matters: this port and the Python core run the same
    /// Vincenty inverse, so they should agree to floating-point noise. Any
    /// real gap here means the two implementations have drifted.
    @Test("geodesic distance matches the Python core exactly", arguments: references)
    func geodesicMatchesPythonCore(_ r: Reference) {
        let mine = Geo.geodesicFeet(r.lat1, r.lon1, r.lat2, r.lon2)
        let relativeError = abs(mine - r.pythonCoreFeet) / r.pythonCoreFeet
        #expect(relativeError < 1e-14, "got \(mine), expected \(r.pythonCoreFeet)")
    }

    /// Vincenty (here) and Karney (geopy) are different solutions to the same
    /// problem and disagree by a few parts in a billion — about a millionth of
    /// a foot at road scale, far below GPS precision. The bound is relative
    /// because the disagreement scales with distance.
    @Test("geodesic distance agrees with geopy", arguments: references)
    func geodesicAgreesWithGeopy(_ r: Reference) {
        let mine = Geo.geodesicFeet(r.lat1, r.lon1, r.lat2, r.lon2)
        let relativeError = abs(mine - r.feet) / r.feet
        #expect(relativeError < 1e-8, "got \(mine), expected \(r.feet)")
    }

    @Test("geodesic distance is exact to a thousandth of a foot at road scale")
    func geodesicIsExactAtRoadScale() {
        for r in Self.references where r.feet < Geo.feetPerMile {
            let mine = Geo.geodesicFeet(r.lat1, r.lon1, r.lat2, r.lon2)
            #expect(abs(mine - r.feet) < 0.001, "got \(mine), expected \(r.feet)")
        }
    }

    @Test("a foot is 0.3048 metres to full precision")
    func footIsExact() {
        // Using the rounded 3.28084 instead puts a constant 3.2e-8 relative
        // bias on every distance in the app, which is what this guards.
        #expect(abs(Geo.metersToFeet * 0.3048 - 1) < 1e-15)
        #expect(abs(Geo.metersToFeet - 3.28084) > 1e-9, "must not be the rounded value")
    }

    @Test("course matches gpxpy", arguments: references)
    func courseMatchesGpxpy(_ r: Reference) {
        let mine = Geo.courseDegrees(r.lat1, r.lon1, r.lat2, r.lon2)
        #expect(abs(mine - r.course) < 0.01, "got \(mine), expected \(r.course)")
    }

    @Test("coincident points are zero apart")
    func coincidentPoints() {
        #expect(Geo.geodesicFeet(37.9, -122.06, 37.9, -122.06) == 0)
    }

    @Test("haversine stays within half a percent of the exact distance")
    func haversineApproximatesGeodesic() {
        for r in Self.references {
            let exact = Geo.geodesicFeet(r.lat1, r.lon1, r.lat2, r.lon2)
            let cheap = Geo.haversineFeet(r.lat1, r.lon1, r.lat2, r.lon2)
            #expect(abs(cheap - exact) / exact < 0.005)
        }
    }

    @Test("bearing difference wraps around north")
    func bearingDifferenceWraps() {
        #expect(Geo.bearingDifference(350, 10) == 20)
        #expect(Geo.bearingDifference(10, 350) == 20)
        #expect(Geo.bearingDifference(0, 180) == 180)
        #expect(Geo.bearingDifference(45, 45) == 0)
    }

    @Test("perpendicular distance to a line")
    func perpendicularDistance() {
        // An east-west line, with a point north of its midpoint.
        let left = GeoPoint(latitude: 37.9000, longitude: -122.0600)
        let right = GeoPoint(latitude: 37.9000, longitude: -122.0590)
        let northOfMidpoint = GeoPoint(latitude: 37.9010, longitude: -122.0595)

        let d = Geo.perpendicularDistanceFeet(left, right, northOfMidpoint)
        let expected = Geo.geodesicFeet(
            37.9000, -122.0595, northOfMidpoint.latitude, northOfMidpoint.longitude
        )
        #expect(abs(d - expected) / expected < 0.01)
    }

    @Test("a zero-length line means no stop bar")
    func degenerateLineIsZero() {
        let p = GeoPoint(latitude: 37.9, longitude: -122.06)
        let elsewhere = GeoPoint(latitude: 37.91, longitude: -122.06)
        #expect(Geo.perpendicularDistanceFeet(p, p, elsewhere) == 0)
    }

    @Test("interpolation is linear between the endpoints")
    func interpolation() {
        let a = GeoPoint(latitude: 0, longitude: 0)
        let b = GeoPoint(latitude: 0, longitude: 10)
        #expect(Geo.interpolate(a, b, ratio: 0.5).longitude == 5)
        #expect(Geo.interpolate(a, b, ratio: 0).longitude == 0)
        #expect(Geo.interpolate(a, b, ratio: 1).longitude == 10)
    }

    @Test("speed converts from metres per second to feet per second")
    func speedConversion() {
        // 15.6 m/s is ~34.9 mph, the speed the desktop test drives use.
        #expect(abs(Geo.metersPerSecondToFeetPerSecond(15.6) - 51.181) < 0.01)
    }
}

@Suite("LegIndex")
struct LegIndexTests {

    @Test("nearest leg bins a bearing by quadrant")
    func nearestBinsByQuadrant() {
        // Signal 2 of the Walnut Creek export.
        #expect(LegIndex.nearest(to: 342) == .northbound)
        #expect(LegIndex.nearest(to: 70) == .eastbound)
        #expect(LegIndex.nearest(to: 159) == .southbound)
        #expect(LegIndex.nearest(to: 238) == .westbound)
    }

    @Test("nearest leg wraps at north")
    func nearestWrapsAtNorth() {
        #expect(LegIndex.nearest(to: 0) == .northbound)
        #expect(LegIndex.nearest(to: 359.9) == .northbound)
        #expect(LegIndex.nearest(to: 360) == .northbound)
    }

    @Test("leg names and cardinals are in SSOSS order")
    func namesAreInOrder() {
        #expect(LegIndex.allCases.map(\.name) == ["NB", "EB", "SB", "WB"])
        #expect(LegIndex.allCases.map(\.cardinalBearing) == [0, 90, 180, 270])
    }
}

@Suite("SightDistance")
struct SightDistanceTests {

    @Test("posted speed maps to the CA-MUTCD distance")
    func postedSpeedMapsToDistance() {
        #expect(SightDistance.feet(forSpeedMph: 25) == 215)
        #expect(SightDistance.feet(forSpeedMph: 35) == 325)
        #expect(SightDistance.feet(forSpeedMph: 60) == 715)
    }

    @Test("an absent or unknown leg can never produce a sighting")
    func absentLegIsZero() {
        #expect(SightDistance.feet(forSpeedMph: SightDistance.noApproachSpeed) == 0)
        #expect(SightDistance.feet(forSpeedMph: nil) == 0)
    }

    @Test("a speed outside the table falls back to the default")
    func unknownSpeedFallsBack() {
        #expect(SightDistance.feet(forSpeedMph: 33) == SightDistance.defaultFeet)
    }

    @Test("search bounds bracket the table")
    func searchBounds() {
        #expect(SightDistance.maxSearchDistanceFeet == 1072.5)
        #expect(SightDistance.minSearchDistanceFeet == 87.5)
    }
}
