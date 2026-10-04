import Testing
import Foundation
@testable import SSOSSKit

@Suite("Signals still ahead")
struct SignalsAheadTests {

    /// A signal `feet` from the origin, on `bearing`.
    private func signal(_ id: Int, feet: Double, bearing: Double) -> IntersectionSpec {
        let centre = Geo.destination(
            from: Self.origin, bearingDegrees: bearing, meters: feet / Geo.metersToFeet
        )
        return IntersectionSpec(
            idNum: id,
            streetNames: ["A", "B"],
            center: centre,
            speeds: [35, 35, 35, 35],
            bearings: [0, 90, 180, 270],
            source: "test",
            sourceID: "\(id)"
        )
    }

    private static let origin = GeoPoint(latitude: 37.9, longitude: -122.06)

    @Test("only the ones in front are counted")
    func aheadNotBehind() {
        let signals = [
            signal(1, feet: 500, bearing: 0),      // dead ahead
            signal(2, feet: 1_500, bearing: 20),   // ahead, off to one side
            signal(3, feet: 800, bearing: 180),    // behind
            signal(4, feet: 800, bearing: 90),     // abeam, on the cross street
        ]

        let count = SignalsAhead.count(
            from: Self.origin, headingDegrees: 0, radiusFeet: 2_640, signals: signals
        )
        #expect(count == 2)
    }

    @Test("out of range is out of the count")
    func radiusApplies() {
        let signals = [
            signal(1, feet: 500, bearing: 0),
            signal(2, feet: 5_000, bearing: 0),  // ahead, but a mile away
        ]

        #expect(
            SignalsAhead.count(
                from: Self.origin, headingDegrees: 0, radiusFeet: 2_640, signals: signals
            ) == 1
        )
    }

    /// The whole point of the cone: the same signals, driven the other way, are
    /// behind you.
    @Test("turning round empties the road ahead")
    func headingDecidesIt() {
        let signals = (1...5).map { signal($0, feet: Double($0) * 400, bearing: 0) }

        #expect(
            SignalsAhead.count(
                from: Self.origin, headingDegrees: 0, radiusFeet: 2_640, signals: signals
            ) == 5
        )
        #expect(
            SignalsAhead.count(
                from: Self.origin, headingDegrees: 180, radiusFeet: 2_640, signals: signals
            ) == 0
        )
    }

    @Test("the edge of the cone")
    func coneEdges() {
        // Just inside and just outside the forward cone.
        let inside = [signal(1, feet: 600, bearing: SignalsAhead.forwardConeDegrees - 2)]
        let outside = [signal(1, feet: 600, bearing: SignalsAhead.forwardConeDegrees + 2)]

        #expect(
            SignalsAhead.count(
                from: Self.origin, headingDegrees: 0, radiusFeet: 2_640, signals: inside
            ) == 1
        )
        #expect(
            SignalsAhead.count(
                from: Self.origin, headingDegrees: 0, radiusFeet: 2_640, signals: outside
            ) == 0
        )
    }

    @Test("the thresholds the border colours come from")
    func supplyThresholds() {
        #expect(SignalsAhead.supply(ahead: 0) == .ending)
        #expect(SignalsAhead.supply(ahead: 1) == .ending)
        #expect(SignalsAhead.supply(ahead: 2) == .low)
        #expect(SignalsAhead.supply(ahead: 3) == .low)
        #expect(SignalsAhead.supply(ahead: 4) == .plenty)
        #expect(SignalsAhead.supply(ahead: 40) == .plenty)
    }

    @Test("driving out of the study area ends in the red")
    func leavingTheStudyArea() {
        // Five signals behind, none in front: the drive has run out of work.
        let signals = (1...5).map { signal($0, feet: Double($0) * 400, bearing: 180) }

        #expect(
            SignalsAhead.supply(
                from: Self.origin, headingDegrees: 0, radiusFeet: 2_640, signals: signals
            ) == .ending
        )
    }
}
