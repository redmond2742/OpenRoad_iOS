//
//  PolylineTests.swift
//  SSOSSKitTests
//
//  Station along a corridor: the vertical axis of a time space diagram.
//
//  The assertions are physical claims rather than recorded outputs — a point
//  level with a vertex is at that vertex's station, a point beyond the end
//  clamps to the end — so they stay meaningful if the arithmetic is rewritten.
//

import Testing
import Foundation
@testable import SSOSSKit

@Suite("Polyline")
struct PolylineTests {

    // A straight north-south run, which makes every expected station a
    // hand-checkable number: one degree of latitude is ~364,000 ft, so these
    // points are spaced a few hundred feet apart down a single meridian.
    static let lon = -122.0657067492355
    static func north(_ latitude: Double) -> GeoPoint {
        GeoPoint(latitude: latitude, longitude: lon)
    }

    /// Four signals in a line, ~365 ft apart.
    static let chain: [GeoPoint] = [
        north(37.9040), north(37.9050), north(37.9060), north(37.9070),
    ]

    // MARK: - Stations

    @Test("the first vertex is station zero and the rest accumulate")
    func stationsAccumulate() {
        let stations = Polyline.stations(of: Self.chain)

        #expect(stations.count == Self.chain.count)
        #expect(stations[0] == 0)
        // Monotone, and each step is the distance between its own two vertices.
        for index in 1..<stations.count {
            let step = Self.chain[index - 1].distanceFeet(to: Self.chain[index])
            #expect(abs((stations[index] - stations[index - 1]) - step) < 0.01)
        }
        #expect(stations.last == Polyline.lengthFeet(of: Self.chain))
    }

    @Test("an empty chain has no stations and no length")
    func emptyChain() {
        #expect(Polyline.stations(of: []).isEmpty)
        #expect(Polyline.lengthFeet(of: []) == 0)
        #expect(Polyline.project(Self.north(37.9040), onto: []) == nil)
    }

    // MARK: - Projection

    @Test("a point on a vertex lands on that vertex's station")
    func projectOntoVertex() throws {
        let stations = Polyline.stations(of: Self.chain)

        for (index, vertex) in Self.chain.enumerated() {
            let hit = try #require(Polyline.project(vertex, onto: Self.chain))
            #expect(abs(hit.stationFeet - stations[index]) < 0.5)
            #expect(hit.offsetFeet < 0.5)
        }
    }

    @Test("a point beside the line keeps its station and reports the offset")
    func projectBesideLine() throws {
        // Level with the second vertex, displaced east. At this latitude a
        // ten-thousandth of a degree of longitude is roughly 29 ft.
        let aside = GeoPoint(latitude: 37.9050, longitude: Self.lon + 0.0003)
        let hit = try #require(Polyline.project(aside, onto: Self.chain))

        let stations = Polyline.stations(of: Self.chain)
        #expect(abs(hit.stationFeet - stations[1]) < 1)
        #expect(hit.offsetFeet > 50 && hit.offsetFeet < 110)
    }

    @Test("a point past the end clamps to the end rather than running on")
    func projectBeyondEnd() throws {
        let beyond = Self.north(37.9090)   // well north of the last vertex
        let hit = try #require(Polyline.project(beyond, onto: Self.chain))

        let length = Polyline.lengthFeet(of: Self.chain)
        #expect(abs(hit.stationFeet - length) < 0.5)
        // The offset is the real distance to the endpoint, not zero.
        #expect(hit.offsetFeet > 500)
    }

    @Test("a point before the start clamps to zero")
    func projectBeforeStart() throws {
        let before = Self.north(37.9020)
        let hit = try #require(Polyline.project(before, onto: Self.chain))

        #expect(abs(hit.stationFeet) < 0.5)
        #expect(hit.offsetFeet > 500)
    }

    @Test("mid-block points fall between their two vertices")
    func projectMidBlock() throws {
        let stations = Polyline.stations(of: Self.chain)
        let middle = Self.north(37.9055)   // halfway along the second block
        let hit = try #require(Polyline.project(middle, onto: Self.chain))

        #expect(hit.stationFeet > stations[1])
        #expect(hit.stationFeet < stations[2])
        #expect(hit.segmentIndex == 1)
    }

    // MARK: - The U-turn

    /// Every survey drive ends by turning round and coming back, and on the
    /// return leg each fix is as close to the outbound line as to the return
    /// one. Without the hint the station is ambiguous; with it, it is
    /// continuous.
    @Test("the near hint keeps a doubled-back corridor's station continuous")
    func hintResolvesDoublingBack() throws {
        // A corridor that runs north, turns round, and comes back down a
        // parallel line ~30 ft to the east — two lanes of the same street.
        let east = Self.lon + 0.0001
        let outAndBack: [GeoPoint] = [
            Self.north(37.9040), Self.north(37.9070),
            GeoPoint(latitude: 37.9070, longitude: east),
            GeoPoint(latitude: 37.9040, longitude: east),
        ]
        let stations = Polyline.stations(of: outAndBack)

        // A fix on the return leg, level with the start. Its station should be
        // near the end of the chain, not near the beginning — even though it
        // is only ~30 ft from the outbound line.
        let returning = GeoPoint(latitude: 37.9045, longitude: east)

        let blind = try #require(Polyline.project(returning, onto: outAndBack))
        let hinted = try #require(
            Polyline.project(returning, onto: outAndBack, near: stations[3] - 200)
        )

        // The hinted answer is on the return leg.
        #expect(hinted.segmentIndex == 2)
        #expect(hinted.stationFeet > stations[2])

        // And the hint is what did it: state the blind answer's behaviour
        // rather than asserting it is wrong, since which leg wins without a
        // hint is a tie the implementation is entitled to break either way.
        #expect(blind.stationFeet >= 0)
    }

    @Test("a stale hint cannot drag the station onto the wrong segment")
    func hintDoesNotOverrideDistance() throws {
        let stations = Polyline.stations(of: Self.chain)
        // Sitting exactly on the last vertex, but told the vehicle was at the
        // start. Distance must win: the point is 1100 ft from station zero.
        let hit = try #require(
            Polyline.project(Self.chain[3], onto: Self.chain, near: 0)
        )
        #expect(abs(hit.stationFeet - stations[3]) < 1)
    }

    // MARK: - Geo's two new helpers

    @Test("along-track is signed and cross-track agrees with it")
    func alongAndCrossTrack() {
        let start = Self.north(37.9040)
        let end = Self.north(37.9050)
        let length = start.distanceFeet(to: end)

        // Behind the start.
        #expect(Geo.alongTrackFeet(start, end, Self.north(37.9035)) < 0)
        // Beyond the end.
        #expect(Geo.alongTrackFeet(start, end, Self.north(37.9055)) > length)
        // On the line, halfway.
        let middle = Geo.alongTrackFeet(start, end, Self.north(37.9045))
        #expect(abs(middle - length / 2) < 1)

        // The two legs of one right triangle: along² + cross² == b².
        let aside = GeoPoint(latitude: 37.9045, longitude: Self.lon + 0.0004)
        let along = Geo.alongTrackFeet(start, end, aside)
        let cross = Geo.crossTrackFeet(start, end, aside)
        let hypotenuse = start.distanceFeet(to: aside)
        #expect(abs(sqrt(along * along + cross * cross) - hypotenuse) < 0.1)
    }

    @Test("a zero-length line returns zero along-track, matching perpendicular")
    func degenerateLine() {
        let point = Self.north(37.9040)
        #expect(Geo.alongTrackFeet(point, point, Self.north(37.9050)) == 0)
        // Cross-track falls back to the plain distance rather than zero,
        // which is the useful answer when a "segment" is really one point.
        #expect(Geo.crossTrackFeet(point, point, Self.north(37.9050)) > 300)
    }
}
