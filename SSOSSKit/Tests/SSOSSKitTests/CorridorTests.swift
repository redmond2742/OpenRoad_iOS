//
//  CorridorTests.swift
//  SSOSSKitTests
//
//  Building a corridor, and mapping it onto a plot.
//

import Testing
import Foundation
@testable import SSOSSKit

@Suite("Corridor")
struct CorridorTests {

    // Four signals in a line running north, ~365 ft apart, so every station is
    // a hand-checkable multiple.
    static let lon = -122.0657067492355

    static func spec(_ id: String, latitude: Double) -> IntersectionSpec {
        IntersectionSpec(
            idNum: Int(id) ?? 0,
            streetNames: ["Main St", "\(id) Ave"],
            center: GeoPoint(latitude: latitude, longitude: lon),
            speeds: [35, 35, 35, 35],
            bearings: [0, 90, 180, 270],
            stopBars: [nil, nil, nil, nil],
            approachIDs: ["\(id)-NB", "\(id)-EB", "\(id)-SB", "\(id)-WB"],
            source: "GTSS",
            sourceID: id,
            captureDistancesFeet: [nil, nil, nil, nil],
            kind: .signal
        )
    }

    static let specs: [IntersectionSpec] = [
        spec("1", latitude: 37.9040),
        spec("2", latitude: 37.9050),
        spec("3", latitude: 37.9060),
        spec("4", latitude: 37.9070),
    ]

    static func corridor() throws -> Corridor {
        try #require(
            CorridorBuilder.build(
                name: "Main St NB", signalIDs: ["1", "2", "3", "4"], specs: specs
            )
        )
    }

    // MARK: - Building

    @Test("stations run from zero and increase down the chain")
    func stationsIncrease() throws {
        let corridor = try Self.corridor()

        #expect(corridor.signals.count == 4)
        #expect(corridor.signals[0].stationFeet == 0)
        for (a, b) in zip(corridor.signals, corridor.signals.dropFirst()) {
            #expect(b.stationFeet > a.stationFeet)
        }
        #expect(corridor.lengthFeet == corridor.signals.last?.stationFeet)
    }

    @Test("a northbound chain gets northbound legs at every signal")
    func legsSeeded() throws {
        let corridor = try Self.corridor()
        #expect(corridor.signals.allSatisfy { $0.legIndex == .northbound })
        #expect(corridor.direction == .northbound)
    }

    /// The reason legs are per-signal rather than one for the corridor: an
    /// arterial that turns a corner is driven north at one end and east at the
    /// other, and imposing one direction would name the cross street's phase.
    @Test("a corridor that bends gets the right leg at each end")
    func bentCorridor() throws {
        let bent: [IntersectionSpec] = [
            Self.spec("1", latitude: 37.9040),
            Self.spec("2", latitude: 37.9050),
            // Then east, same latitude.
            IntersectionSpec(
                idNum: 3, streetNames: ["Main St", "Third Ave"],
                center: GeoPoint(latitude: 37.9050, longitude: Self.lon + 0.002),
                speeds: [35, 35, 35, 35], bearings: [0, 90, 180, 270],
                stopBars: [nil, nil, nil, nil],
                approachIDs: ["3-NB", "3-EB", "3-SB", "3-WB"],
                source: "GTSS", sourceID: "3",
                captureDistancesFeet: [nil, nil, nil, nil], kind: .signal
            ),
        ]
        let corridor = try #require(
            CorridorBuilder.build(name: "Bend", signalIDs: ["1", "2", "3"], specs: bent)
        )

        #expect(corridor.signals[0].legIndex == .northbound)
        #expect(corridor.signals[1].legIndex == .northbound)
        #expect(corridor.signals[2].legIndex == .eastbound)
    }

    @Test("fewer than two resolvable signals is not a corridor")
    func tooFewSignals() {
        #expect(CorridorBuilder.build(name: "x", signalIDs: ["1"], specs: Self.specs) == nil)
        #expect(CorridorBuilder.build(name: "x", signalIDs: [], specs: Self.specs) == nil)
        // Ids that match nothing in the inventory.
        #expect(
            CorridorBuilder.build(name: "x", signalIDs: ["97", "98"], specs: Self.specs) == nil
        )
    }

    @Test("unknown ids are dropped, and the rest still build")
    func unknownIDsDropped() throws {
        let corridor = try #require(
            CorridorBuilder.build(
                name: "x", signalIDs: ["1", "99", "3"], specs: Self.specs
            )
        )
        #expect(corridor.signals.map(\.signalID) == ["1", "3"])
    }

    // MARK: - Reversing

    @Test("reversing flips the order, the legs and the stations")
    func reversing() throws {
        let corridor = try Self.corridor()
        let back = corridor.reversed()
        let length = corridor.lengthFeet

        #expect(back.signals.map(\.signalID) == ["4", "3", "2", "1"])
        #expect(back.signals.allSatisfy { $0.legIndex == .southbound })
        #expect(back.signals[0].stationFeet == 0)
        #expect(abs(back.lengthFeet - length) < 0.01)

        // Station measures from the new start, so a signal's two stations sum
        // to the corridor's length.
        for signal in corridor.signals {
            let mirrored = try #require(back.signal(id: signal.signalID))
            #expect(abs(signal.stationFeet + mirrored.stationFeet - length) < 0.01)
        }
    }

    @Test("reversing names the new direction instead of stacking suffixes")
    func reversedNaming() throws {
        #expect(try Self.corridor().reversed().name == "Main St SB")
        // A name with no direction on it just gains one.
        #expect(Corridor.reversedName("Ygnacio Valley", direction: .eastbound)
            == "Ygnacio Valley WB")
    }

    @Test("reversing twice returns the original order and legs")
    func reversingTwice() throws {
        let corridor = try Self.corridor()
        let round = corridor.reversed().reversed()

        #expect(round.signals.map(\.signalID) == corridor.signals.map(\.signalID))
        #expect(round.signals.map(\.leg) == corridor.signals.map(\.leg))
        for (a, b) in zip(round.signals, corridor.signals) {
            #expect(abs(a.stationFeet - b.stationFeet) < 0.01)
        }
    }

    // MARK: - Restationing

    @Test("restationing keeps leg overrides unless asked to reseed")
    func restationKeepsOverrides() throws {
        var corridor = try Self.corridor()
        corridor.signals[1].leg = LegIndex.westbound.rawValue

        let kept = CorridorBuilder.restation(corridor, specs: Self.specs)
        #expect(kept.signals[1].legIndex == .westbound)

        let reseeded = CorridorBuilder.restation(
            corridor, specs: Self.specs, reseedLegs: true
        )
        #expect(reseeded.signals[1].legIndex == .northbound)
    }

    @Test("a signal that has left the feed keeps its last known position")
    func missingSpecKeepsCentre() throws {
        let corridor = try Self.corridor()
        let shortened = Array(Self.specs.prefix(2))

        let restationed = CorridorBuilder.restation(corridor, specs: shortened)
        #expect(restationed.signals.count == 4)
        #expect(restationed.signals[3].center == corridor.signals[3].center)
    }

    // MARK: - The phase join

    @Test("the corridor's direction picks the approach, which picks the phase")
    func phaseJoin() throws {
        let corridor = try Self.corridor()
        let phaseMap = SignalPhaseMap(
            phases: [
                GTSSPhase(phase: 2, signalID: "2", movementType: "T", approachID: "2-NB"),
                GTSSPhase(phase: 4, signalID: "2", movementType: "T", approachID: "2-EB"),
            ]
        )

        let northbound = try #require(
            corridor.phase(at: "2", specs: Self.specs, phaseMap: phaseMap)
        )
        #expect(northbound.phase == 2)

        // Driven the other way, the same signal serves a different phase —
        // and here the southbound approach has none, which is the honest
        // answer rather than a guess.
        let back = corridor.reversed()
        #expect(back.phase(at: "2", specs: Self.specs, phaseMap: phaseMap) == nil)
    }

    // MARK: - Codable

    @Test("a corridor survives a round trip, and an old file still decodes")
    func codableRoundTrip() throws {
        let corridor = try Self.corridor()
        let data = try SSOSSCoding.makeEncoder().encode(corridor)
        let decoded = try SSOSSCoding.makeDecoder().decode(Corridor.self, from: data)

        #expect(decoded.id == corridor.id)
        #expect(decoded.signals.map(\.signalID) == corridor.signals.map(\.signalID))
        #expect(decoded.signals.map(\.stationFeet) == corridor.signals.map(\.stationFeet))

        // A file written before stationFeet existed decodes to zero rather
        // than failing and taking the user's other corridors with it.
        let old = """
            {"id":"\(UUID().uuidString)","name":"Old","createdAt":"2026-01-01T00:00:00.000Z",
             "signals":[{"signalID":"1","leg":0,"center":{"latitude":37.9,"longitude":-122.0}}]}
            """
        let legacy = try SSOSSCoding.makeDecoder().decode(
            Corridor.self, from: Data(old.utf8)
        )
        #expect(legacy.signals.first?.stationFeet == 0)
        #expect(legacy.notes == nil)
    }
}

@Suite("TSD transform")
struct TSDTransformTests {

    static let transform = TSDTransform(
        timeStart: 1000, timeSpan: 600,
        stationStart: 0, stationSpan: 5000,
        width: 300, height: 400
    )

    @Test("time maps left to right across the width")
    func timeAxis() {
        #expect(Self.transform.x(ofTime: 1000) == 0)
        #expect(Self.transform.x(ofTime: 1600) == 300)
        #expect(Self.transform.x(ofTime: 1300) == 150)
    }

    /// The convention that makes a trace read as speed: distance up the page,
    /// so a vehicle moving forward draws a line rising to the right.
    @Test("station maps bottom to top, inverted against screen coordinates")
    func stationAxis() {
        #expect(Self.transform.y(ofStation: 0) == 400)        // bottom
        #expect(Self.transform.y(ofStation: 5000) == 0)       // top
        #expect(Self.transform.y(ofStation: 2500) == 200)
    }

    @Test("mapping back inverts mapping forward")
    func roundTrip() {
        for time in stride(from: 1000.0, through: 1600, by: 137) {
            #expect(abs(Self.transform.time(atX: Self.transform.x(ofTime: time)) - time) < 1e-9)
        }
        for station in stride(from: 0.0, through: 5000, by: 611) {
            let y = Self.transform.y(ofStation: station)
            #expect(abs(Self.transform.station(atY: y) - station) < 1e-9)
        }
    }

    @Test("reading back from outside the plot clamps to its edges")
    func reverseClamps() {
        #expect(Self.transform.time(atX: -50) == 1000)
        #expect(Self.transform.time(atX: 9999) == 1600)
        #expect(Self.transform.station(atY: -50) == 5000)
        #expect(Self.transform.station(atY: 9999) == 0)
    }

    @Test("the forward mapping does not clamp unless asked")
    func forwardDoesNotClamp() {
        #expect(Self.transform.x(ofTime: 400) < 0)
        #expect(Self.transform.clampedX(ofTime: 400) == 0)
        #expect(Self.transform.clampedY(ofStation: 99_999) == 0)
    }

    @Test("a band straddling an edge still counts as visible")
    func intersection() {
        #expect(Self.transform.intersects(from: 900, to: 1100))
        #expect(Self.transform.intersects(from: 1550, to: 1700))
        #expect(!Self.transform.intersects(from: 100, to: 200))
        #expect(!Self.transform.isVisible(time: 900))
    }

    @Test("tick spacing grows with the span instead of crowding")
    func tickSpacing() {
        let tight = TSDTransform(
            timeStart: 0, timeSpan: 60, stationStart: 0, stationSpan: 1000,
            width: 300, height: 400
        )
        let wide = TSDTransform(
            timeStart: 0, timeSpan: 7200, stationStart: 0, stationSpan: 1000,
            width: 300, height: 400
        )

        #expect(tight.timeTickSeconds < wide.timeTickSeconds)
        #expect(tight.timeTicks().count < 20)
        #expect(wide.timeTicks().count < 20)
        #expect(tight.timeTicks().allSatisfy { $0 >= 0 && $0 <= 60 })
    }

    @Test("a zero-sized plot answers rather than dividing by zero")
    func degenerate() {
        let empty = TSDTransform(
            timeStart: 100, timeSpan: 0, stationStart: 0, stationSpan: 0,
            width: 0, height: 0
        )
        #expect(empty.x(ofTime: 500) == 0)
        #expect(empty.y(ofStation: 500) == 0)
        #expect(empty.time(atX: 10) == 100)
        #expect(empty.station(atY: 10) == 0)
        #expect(empty.timeTicks().isEmpty)
    }
}

@Suite("Corridor trace")
struct CorridorTraceTests {

    static let lon = -122.0657067492355

    static func corridor() throws -> Corridor {
        try #require(
            CorridorBuilder.build(
                name: "Main St NB", signalIDs: ["1", "2", "3", "4"],
                specs: CorridorTests.specs
            )
        )
    }

    /// A drive north up the corridor at a steady speed, one fix a second.
    static func northbound(
        from start: TimeInterval = 1000, latitudes: [Double]
    ) -> [TrackPoint] {
        latitudes.enumerated().map { offset, latitude in
            TrackPoint(
                index: offset,
                timestamp: start + Double(offset),
                point: GeoPoint(latitude: latitude, longitude: lon),
                speedMps: 15.6
            )
        }
    }

    @Test("a straight run up the corridor is one forward run")
    func singleRun() throws {
        let corridor = try Self.corridor()
        let track = Self.northbound(
            latitudes: stride(from: 37.9040, through: 37.9070, by: 0.0002).map { $0 }
        )

        let runs = CorridorTrace.runs(from: track, along: corridor)
        let run = try #require(runs.first)

        #expect(runs.count == 1)
        #expect(run.isForward)
        // Station only ever increases.
        for (a, b) in zip(run.points, run.points.dropFirst()) {
            #expect(b.stationFeet >= a.stationFeet)
        }
        #expect(run.points.first?.stationFeet == 0)
    }

    @Test("a drive that turns round becomes two runs, not one zigzag")
    func outAndBack() throws {
        let corridor = try Self.corridor()
        let up = stride(from: 37.9040, through: 37.9070, by: 0.0002).map { $0 }
        let track = Self.northbound(latitudes: up + up.reversed())

        let runs = CorridorTrace.runs(from: track, along: corridor)
        try #require(runs.count == 2)

        #expect(runs[0].isForward)
        #expect(!runs[1].isForward)
        // The two meet rather than leaving a hole at the turn.
        #expect(abs(runs[0].end - runs[1].start) < 2)
    }

    @Test("fixes well off the corridor are left out")
    func offCorridorDropped() throws {
        let corridor = try Self.corridor()
        // A mile east of the chain.
        let away = (0..<10).map { offset in
            TrackPoint(
                index: offset, timestamp: 1000 + Double(offset),
                point: GeoPoint(latitude: 37.9050, longitude: Self.lon + 0.02),
                speedMps: 15.6
            )
        }

        #expect(CorridorTrace.runs(from: away, along: corridor).isEmpty)
    }

    @Test("a long gap splits the run")
    func gapSplits() throws {
        let corridor = try Self.corridor()
        var track = Self.northbound(latitudes: [37.9040, 37.9042, 37.9044])
        track += Self.northbound(
            from: 2000, latitudes: [37.9060, 37.9062, 37.9064]
        )

        #expect(CorridorTrace.runs(from: track, along: corridor).count == 2)
    }

    @Test("a single fix is not a trajectory")
    func singlePoint() throws {
        let corridor = try Self.corridor()
        let one = Self.northbound(latitudes: [37.9050])
        #expect(CorridorTrace.runs(from: one, along: corridor).isEmpty)
    }

    @Test("crossing times land between the fixes either side of each signal")
    func crossings() throws {
        let corridor = try Self.corridor()
        // Past the last signal, not up to it: a drive that stops exactly on a
        // stop bar genuinely has not crossed it.
        let track = Self.northbound(
            latitudes: stride(from: 37.9038, through: 37.9074, by: 0.0002).map { $0 }
        )
        let run = try #require(CorridorTrace.runs(from: track, along: corridor).first)

        let crossings = CorridorTrace.crossings(of: corridor, in: run)

        #expect(crossings.count == 4)
        let first = try #require(crossings["1"])
        let last = try #require(crossings["4"])
        #expect(first < last)
        // Every crossing falls inside the run's own span.
        for time in crossings.values {
            #expect(time >= run.start && time <= run.end)
        }
    }
}

@Suite("Corridor selection")
struct CorridorSelectionTests {

    static let lon = -122.0657067492355

    static func corridor() throws -> Corridor {
        try #require(
            CorridorBuilder.build(
                name: "Main St NB", signalIDs: ["1", "2", "3", "4"],
                specs: CorridorTests.specs
            )
        )
    }

    static func on(_ latitude: Double) -> GeoPoint {
        GeoPoint(latitude: latitude, longitude: lon)
    }

    @Test("the nearest corridor wins")
    func picksNearest() throws {
        let near = try Self.corridor()
        // A second corridor a long way east.
        var far = near
        far = Corridor(
            name: "Far", signals: near.signals.map { signal in
                var copy = signal
                copy.center = GeoPoint(
                    latitude: signal.center.latitude, longitude: Self.lon + 0.05
                )
                return copy
            }
        )

        let chosen = try #require(
            CorridorTrace.nearest(
                to: Self.on(37.9050), courseDegrees: 0, among: [far, near]
            )
        )
        #expect(chosen.name == "Main St NB")
    }

    @Test("nothing is chosen when the drive is off every corridor")
    func nothingNear() throws {
        let corridor = try Self.corridor()
        let away = GeoPoint(latitude: 37.9050, longitude: Self.lon + 0.05)

        #expect(
            CorridorTrace.nearest(to: away, courseDegrees: 0, among: [corridor]) == nil
        )
    }

    /// The correctness one: driving the other way must not draw the other
    /// direction's phases.
    @Test("driving against the corridor returns it reversed")
    func reversesForOppositeHeading() throws {
        let corridor = try Self.corridor()

        let northbound = try #require(
            CorridorTrace.nearest(
                to: Self.on(37.9050), courseDegrees: 5, among: [corridor]
            )
        )
        #expect(northbound.signals.first?.signalID == "1")
        #expect(northbound.signals.allSatisfy { $0.legIndex == .northbound })

        let southbound = try #require(
            CorridorTrace.nearest(
                to: Self.on(37.9050), courseDegrees: 183, among: [corridor]
            )
        )
        #expect(southbound.signals.first?.signalID == "4")
        #expect(southbound.signals.allSatisfy { $0.legIndex == .southbound })
    }

    @Test("with no heading yet, the corridor is taken as built")
    func noCourse() throws {
        let corridor = try Self.corridor()
        let chosen = try #require(
            CorridorTrace.nearest(
                to: Self.on(37.9050), courseDegrees: nil, among: [corridor]
            )
        )
        #expect(chosen.signals.first?.signalID == "1")
    }

    @Test("a corridor with fewer than two signals is never chosen")
    func degenerateCorridor() {
        let stub = Corridor(
            name: "Stub",
            signals: [
                CorridorSignal(
                    signalID: "1", leg: 0, stationFeet: 0,
                    center: GeoPoint(latitude: 37.9050, longitude: Self.lon)
                )
            ]
        )
        #expect(
            CorridorTrace.nearest(to: Self.on(37.9050), courseDegrees: 0, among: [stub])
                == nil
        )
    }
}
