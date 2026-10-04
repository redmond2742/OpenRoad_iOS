//
//  RouteOrderTests.swift
//  SSOSSKitTests
//

import Testing
import Foundation
@testable import SSOSSKit

@Suite("Route ordering")
struct RouteOrderTests {

    /// Stops laid out along a meridian, so distances are easy to reason about.
    static func stop(_ id: Int, latitude: Double) -> ApproachSummary {
        ApproachSummary(
            key: ApproachKey(signalID: "\(id)", leg: 0),
            signalNumber: id,
            streetNames: ["Street \(id)", "Cross"],
            legIndex: .northbound,
            center: GeoPoint(latitude: latitude, longitude: -122.06),
            bearing: 0,
            postedSpeedMph: 35,
            sightDistanceFeet: 325,
            latestStatus: nil,
            lastObservedAt: nil,
            observationCount: 0,
            lastDrivenAt: nil,
            drivenCount: 0,
            obstructedCount: 0,
            hasImage: false,
            priority: PriorityModel().score(
                sightDistanceFeet: 325, observationCount: 0,
                obstructedCount: 0, lastObservedAt: nil
            )
        )
    }

    static let scattered = [
        stop(1, latitude: 37.94),
        stop(2, latitude: 37.90),
        stop(3, latitude: 37.92),
        stop(4, latitude: 37.91),
    ]

    @Test("every stop is visited exactly once")
    func visitsEveryStopOnce() {
        let origin = GeoPoint(latitude: 37.90, longitude: -122.06)
        let ordered = RouteOrder.nearestFirst(from: origin, stops: Self.scattered)

        #expect(ordered.count == Self.scattered.count)
        #expect(Set(ordered.map(\.signalNumber)) == Set(Self.scattered.map(\.signalNumber)))
    }

    @Test("the nearest stop to the origin comes first")
    func nearestComesFirst() {
        // Standing at signal 2's latitude.
        let origin = GeoPoint(latitude: 37.90, longitude: -122.06)
        let ordered = RouteOrder.nearestFirst(from: origin, stops: Self.scattered)

        #expect(ordered.first?.signalNumber == 2)
        // Then working north: 4 (37.91), 3 (37.92), 1 (37.94).
        #expect(ordered.map(\.signalNumber) == [2, 4, 3, 1])
    }

    @Test("starting from the other end reverses the sweep")
    func startingFromTheNorth() {
        let origin = GeoPoint(latitude: 37.95, longitude: -122.06)
        let ordered = RouteOrder.nearestFirst(from: origin, stops: Self.scattered)
        #expect(ordered.map(\.signalNumber) == [1, 3, 4, 2])
    }

    @Test("ordering is deterministic")
    func orderingIsDeterministic() {
        let origin = GeoPoint(latitude: 37.925, longitude: -122.06)
        let first = RouteOrder.nearestFirst(from: origin, stops: Self.scattered).map(\.signalNumber)
        let second = RouteOrder.nearestFirst(from: origin, stops: Self.scattered).map(\.signalNumber)
        #expect(first == second)
    }

    /// Without a location there is nothing to sweep from, so the assignment's
    /// own priority order stands.
    @Test("no origin leaves the order alone")
    func noOriginPreservesOrder() {
        let ordered = RouteOrder.nearestFirst(from: nil, stops: Self.scattered)
        #expect(ordered.map(\.signalNumber) == Self.scattered.map(\.signalNumber))
    }

    @Test("empty and single-stop routes are handled")
    func degenerateRoutes() {
        let origin = GeoPoint(latitude: 37.9, longitude: -122.06)
        #expect(RouteOrder.nearestFirst(from: origin, stops: []).isEmpty)

        let one = [Self.stop(7, latitude: 37.93)]
        #expect(RouteOrder.nearestFirst(from: origin, stops: one).map(\.signalNumber) == [7])
    }

    /// A genuine tie needs identical coordinates: a degree of latitude is not
    /// quite the same length north and south of a point on an ellipsoid, so
    /// "equidistant either side" is not equidistant at all.
    @Test("equal distances keep their incoming order")
    func tiesAreStable() {
        let origin = GeoPoint(latitude: 37.92, longitude: -122.06)
        let sameCorner = [Self.stop(10, latitude: 37.93), Self.stop(11, latitude: 37.93)]

        let ordered = RouteOrder.nearestFirst(from: origin, stops: sameCorner)
        #expect(ordered.map(\.signalNumber) == [10, 11], "the first of the tie wins")

        let reversed = RouteOrder.nearestFirst(from: origin, stops: sameCorner.reversed())
        #expect(reversed.map(\.signalNumber) == [11, 10], "order in, order out")
    }

    @Test("total distance adds the legs up")
    func totalDistance() {
        let origin = GeoPoint(latitude: 37.90, longitude: -122.06)
        let ordered = RouteOrder.nearestFirst(from: origin, stops: Self.scattered)
        let total = RouteOrder.totalDistanceFeet(from: origin, stops: ordered)

        // Origin 37.90 → 37.90 → 37.91 → 37.92 → 37.94 is 0.04 degrees of
        // latitude in total, about 14,600 ft.
        #expect(total > 14_000 && total < 15_500, "got \(total)")
    }

    @Test("total distance of nothing is nothing")
    func totalDistanceOfNothing() {
        #expect(RouteOrder.totalDistanceFeet(from: nil, stops: []) == 0)
    }
}
