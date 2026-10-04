//
//  SignalProjectionTests.swift
//  SSOSSKitTests
//

import Foundation
import Testing
@testable import SSOSSKit

@Suite("Signal projection")
struct SignalProjectionTests {

    static let here = GeoPoint(latitude: 37.9, longitude: -122.06)
    /// Roughly an iPhone wide lens.
    static let fov = 68.0
    static let aspect = 16.0 / 9.0

    /// A signal `feet` away on `bearing` from the origin.
    static func signal(_ feet: Double, bearing: Double) -> GeoPoint {
        Geo.destination(
            from: here, bearingDegrees: bearing, meters: feet / Geo.metersToFeet
        )
    }

    static func project(
        distance: Double = 200, at bearing: Double = 0, course: Double = 0,
        tuning: SignalProjection.Tuning = .default
    ) -> SignalSighting {
        SignalProjection.project(
            from: here, courseDegrees: course,
            to: signal(distance, bearing: bearing),
            horizontalFOVDegrees: fov, aspect: aspect, tuning: tuning
        )
    }

    // MARK: - The signed angle

    @Test("left is negative and right is positive")
    func signedDifferenceHasASide() {
        #expect(SignalProjection.signedBearingDifference(from: 0, to: 20) == 20)
        #expect(SignalProjection.signedBearingDifference(from: 0, to: 340) == -20)
        #expect(SignalProjection.signedBearingDifference(from: 90, to: 60) == -30)
    }

    @Test("the signed angle wraps across north")
    func signedDifferenceWraps() {
        // The case an unsigned difference gets right and a naive subtraction
        // gets 350 degrees wrong.
        #expect(SignalProjection.signedBearingDifference(from: 350, to: 10) == 20)
        #expect(SignalProjection.signedBearingDifference(from: 10, to: 350) == -20)
        #expect(abs(SignalProjection.signedBearingDifference(from: 0, to: 180)) == 180)
    }

    // MARK: - Where the box lands

    @Test("a signal dead ahead sits in the middle of the frame")
    func deadAheadIsCentred() {
        let sighting = Self.project()
        #expect(sighting.isInView)
        #expect(abs(sighting.region.midX - 0.5) < 0.01)
        #expect(abs(sighting.offAxisDegrees) < 0.5)
    }

    @Test("a signal to the right lands right of centre, still inside the frame")
    func offAxisMovesTheBox() {
        let sighting = Self.project(at: 20)
        #expect(sighting.isInView)
        #expect(sighting.offAxisDegrees > 0)
        #expect(sighting.region.midX > 0.5)
        #expect(sighting.region.midX < 1.0)
    }

    @Test("left and right are mirror images")
    func sidesAreSymmetric() {
        let right = Self.project(at: 15)
        let left = Self.project(at: 345)
        #expect(abs((right.region.midX - 0.5) + (left.region.midX - 0.5)) < 0.001)
    }

    @Test("a signal off the side of the lens is not in view")
    func wideOfTheLensIsNotInView() {
        // Past the usable field. `SignalsAhead` would still count this one —
        // its 60 degree cone is deliberately wide for route guidance — which is
        // exactly why the camera needs its own narrower test.
        let sighting = Self.project(at: 60)
        #expect(!sighting.isInView)
    }

    @Test("the head climbs the frame as the vehicle closes on it")
    func headRisesWithProximity() {
        // Standing under a mast arm, the head is overhead; from a block back it
        // is near the horizon. Image y grows downwards, so closer is smaller.
        let far = Self.project(distance: 400)
        let near = Self.project(distance: 60)
        #expect(near.region.midY < far.region.midY)
    }

    @Test("a signal too far off is not read")
    func distanceLimits() {
        #expect(!Self.project(distance: 900).isInView)
        // And too close, where the head is above the top of the frame.
        #expect(!Self.project(distance: 5).isInView)
    }

    @Test("a signal behind the vehicle is never in view")
    func behindIsNotInView() {
        let sighting = Self.project(at: 180, course: 0)
        #expect(!sighting.isInView)
        #expect(abs(sighting.offAxisDegrees) > 90)
    }

    @Test("the box always stays inside the image")
    func boxIsClamped() {
        for bearing in stride(from: 0.0, to: 360.0, by: 5) {
            for distance in [50.0, 120, 300, 480] {
                let region = Self.project(distance: distance, at: bearing).region
                #expect(region.x >= 0 && region.y >= 0, "bearing \(bearing)")
                #expect(region.x + region.width <= 1.0001, "bearing \(bearing)")
                #expect(region.y + region.height <= 1.0001, "bearing \(bearing)")
            }
        }
    }

    @Test("distance is reported whether or not the head is in view")
    func distanceIsAlwaysReported() {
        // A caller deciding what to watch needs the distance even for the
        // signals it is going to reject.
        let behind = Self.project(distance: 250, at: 180)
        #expect(abs(behind.distanceFeet - 250) < 2)
    }

    @Test("a wider lens pulls an off-axis head towards the middle")
    func fieldOfViewMatters() {
        func midX(fov: Double) -> Double {
            SignalProjection.project(
                from: Self.here, courseDegrees: 0, to: Self.signal(200, bearing: 20),
                horizontalFOVDegrees: fov, aspect: Self.aspect
            ).region.midX
        }
        // The same signal is nearer the edge through a narrow lens.
        #expect(midX(fov: 50) > midX(fov: 90))
    }
}
