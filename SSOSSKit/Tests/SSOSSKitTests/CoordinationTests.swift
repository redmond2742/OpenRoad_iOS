//
//  CoordinationTests.swift
//  SSOSSKitTests
//
//  The arithmetic a time space diagram is drawn from.
//
//  Band positions are asserted against hand-computed answers rather than
//  recorded output, because the whole point of this feature is that the numbers
//  are checkable: if a band is in the wrong place the diagram lies plausibly,
//  and a recorded-output test would simply record the lie.
//

import Testing
import Foundation
@testable import SSOSSKit

@Suite("Coordination")
struct CoordinationTests {

    // A fixed instant, so every expected epoch below is arithmetic rather than
    // a recording: 2026-06-15 is a Monday, well clear of any DST boundary in
    // Los Angeles, and midnight local is 07:00 UTC.
    static let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = losAngeles
        return calendar
    }

    static func localMidnight(_ day: Int = 15, month: Int = 6) -> TimeInterval {
        var components = DateComponents()
        components.year = 2026
        components.month = month
        components.day = day
        return calendar.date(from: components)!.timeIntervalSince1970
    }

    /// A 120 s cycle, 45 s split, 3.5 s yellow, 1.5 s all-red → 40 s green.
    static func plan(
        offset: Double = 30,
        reference: OffsetReference = .beginGreen,
        cycle: Double = 120,
        signalCycle: Double? = nil,
        lag: Double? = nil,
        split: Double = 45
    ) -> CoordinationPlan {
        CoordinationPlan(
            patterns: [
                CoordPattern(
                    patternID: "1", cycleLengthSeconds: cycle, name: "AM Peak",
                    offsetReference: reference,
                    timeZoneIdentifier: "America/Los_Angeles"
                )
            ],
            offsets: [
                CoordOffset(
                    patternID: "1", signalID: "2", offsetSeconds: offset,
                    cycleLengthSeconds: signalCycle, coordGreenLagSeconds: lag
                )
            ],
            splits: [
                SplitTime(patternID: "1", signalID: "2", phase: 2, splitSeconds: split)
            ]
        )
    }

    static let timing = GTSSTiming(
        phase: 2, signalID: "2",
        yellowSeconds: 3.5, allRedSeconds: 1.5, minGreenSeconds: 7
    )

    static func resolve(
        _ plan: CoordinationPlan, at seconds: TimeInterval? = nil
    ) -> SignalBands.Resolution {
        SignalBands.resolve(
            plan: plan, patternID: "1", signalID: "2", phase: 2, timing: timing,
            at: Date(timeIntervalSince1970: seconds ?? localMidnight() + 8 * 3600),
            calendar: calendar
        )
    }

    // MARK: - Green is the split minus its clearance

    @Test("green is the split less yellow and all-red")
    func greenFromSplit() throws {
        let inputs = try #require(Self.resolve(Self.plan()).inputs)

        #expect(inputs.greenSeconds == 40)          // 45 − 3.5 − 1.5
        #expect(inputs.yellowSeconds == 3.5)
        #expect(inputs.allRedSeconds == 1.5)
        #expect(inputs.redSeconds == 75)            // 120 − 40 − 3.5 − 1.5
    }

    @Test("a split shorter than its own clearance resolves to nothing, with a reason")
    func splitShorterThanClearance() {
        let resolution = Self.resolve(Self.plan(split: 4))

        #expect(resolution.inputs == nil)
        #expect(resolution.warnings.contains { $0.contains("shorter than its own clearance") })
    }

    @Test("missing clearance intervals are flagged rather than guessed at")
    func missingClearance() throws {
        let resolution = SignalBands.resolve(
            plan: Self.plan(), patternID: "1", signalID: "2", phase: 2,
            timing: nil,
            at: Date(timeIntervalSince1970: Self.localMidnight() + 8 * 3600),
            calendar: Self.calendar
        )
        let inputs = try #require(resolution.inputs)

        #expect(resolution.assumedClearance)
        #expect(inputs.greenSeconds == 45)          // the whole split
        #expect(resolution.warnings.contains { $0.contains("all green") })
    }

    // MARK: - Each offset reference puts green somewhere different

    /// The heart of it. Same offset of 30 s, five conventions, five different
    /// green starts — which is exactly why the reference has to be declared
    /// rather than assumed.
    /// Named rather than written inline: a tuple array holding arithmetic
    /// defeats the type checker inside the @Test macro expansion.
    struct ReferenceCase: Sendable {
        let reference: OffsetReference
        /// Seconds after master zero at which green begins. Offset is 30,
        /// green 40, yellow 3.5, all-red 1.5.
        let greenStart: Double
    }

    static let referenceCases: [ReferenceCase] = [
        ReferenceCase(reference: .beginGreen, greenStart: 30),
        ReferenceCase(reference: .endGreen, greenStart: -10),      // 30 − 40
        ReferenceCase(reference: .endYellow, greenStart: -13.5),   // 30 − 43.5
        ReferenceCase(reference: .endAllRed, greenStart: -15),     // 30 − 45
    ]

    @Test("the offset reference decides where green begins", arguments: referenceCases)
    func offsetReferences(_ test: ReferenceCase) throws {
        let resolution = Self.resolve(Self.plan(reference: test.reference))
        let inputs: SignalBands.Inputs = try #require(resolution.inputs)

        let intoCycle = SignalBands.mod(test.greenStart, 120)
        let expected: Double = Self.localMidnight() + intoCycle
        #expect(inputs.greenStartEpoch == expected)
    }

    @Test("local zero puts green its lag after the offset")
    func localZeroReference() throws {
        let inputs = try #require(
            Self.resolve(Self.plan(reference: .localZero, lag: 12)).inputs
        )
        #expect(inputs.greenStartEpoch == Self.localMidnight() + 42)   // 30 + 12
    }

    @Test("local zero without a lag falls back to start-of-green and says so")
    func localZeroWithoutLag() throws {
        let resolution = Self.resolve(Self.plan(reference: .localZero))
        let inputs = try #require(resolution.inputs)

        #expect(inputs.greenStartEpoch == Self.localMidnight() + 30)
        #expect(resolution.warnings.contains { $0.contains("coord_green_lag") })
    }

    @Test("the reference that produced the band is always reported")
    func referenceIsReported() {
        #expect(Self.resolve(Self.plan(reference: .endGreen)).reference == .endGreen)
    }

    // MARK: - Cycle handling

    @Test("an offset at or beyond the cycle wraps, with a warning")
    func offsetBeyondCycle() throws {
        let resolution = Self.resolve(Self.plan(offset: 150))
        let inputs = try #require(resolution.inputs)

        #expect(inputs.greenStartEpoch == Self.localMidnight() + 30)   // 150 mod 120
        #expect(resolution.warnings.contains { $0.contains("modulo") })
    }

    @Test("a half-cycling signal keeps its own cycle")
    func halfCycle() throws {
        let inputs = try #require(Self.resolve(Self.plan(signalCycle: 60)).inputs)

        #expect(inputs.cycleSeconds == 60)
        #expect(inputs.redSeconds == 15)           // 60 − 40 − 3.5 − 1.5
    }

    @Test("a cycle override that does not divide the pattern's is flagged")
    func awkwardHalfCycle() {
        let resolution = Self.resolve(Self.plan(signalCycle: 50))
        #expect(resolution.warnings.contains { $0.contains("does not divide") })
    }

    // MARK: - Band generation

    @Test("bands run green, yellow, red and repeat on the cycle")
    func bandOrder() {
        let inputs = SignalBands.Inputs(
            cycleSeconds: 120, greenSeconds: 40, yellowSeconds: 3.5,
            allRedSeconds: 1.5, greenStartEpoch: 1000
        )
        let bands = SignalBands.bands(inputs, from: 1000, to: 1240)

        #expect(bands.count == 6)                  // two cycles, three each
        #expect(bands.map(\.indication) == [.green, .yellow, .red, .green, .yellow, .red])
        #expect(bands[0].start == 1000)
        #expect(bands[0].end == 1040)              // 40 s of green
        #expect(bands[1].end == 1043.5)            // 3.5 s of yellow
        #expect(bands[2].end == 1120)              // the rest of the cycle
        #expect(bands[3].start == 1120)            // one cycle on
    }

    @Test("bands are continuous and together fill the window")
    func bandsAreContinuous() {
        let inputs = SignalBands.Inputs(
            cycleSeconds: 90, greenSeconds: 30, yellowSeconds: 4,
            allRedSeconds: 2, greenStartEpoch: 500
        )
        let bands = SignalBands.bands(inputs, from: 617, to: 1103)

        #expect(bands.first?.start == 617)
        #expect(bands.last?.end == 1103)
        for (a, b) in zip(bands, bands.dropFirst()) {
            #expect(a.end == b.start)
        }
    }

    @Test("a window opening mid-band gets that band, trimmed")
    func windowOpensMidBand() {
        let inputs = SignalBands.Inputs(
            cycleSeconds: 120, greenSeconds: 40, yellowSeconds: 3.5,
            allRedSeconds: 1.5, greenStartEpoch: 1000
        )
        // 1020 is twenty seconds into the first green.
        let bands = SignalBands.bands(inputs, from: 1020, to: 1030)

        #expect(bands.count == 1)
        #expect(bands[0].indication == .green)
        #expect(bands[0].start == 1020)
        #expect(bands[0].end == 1030)
    }

    @Test("a window before the nominal green start still gets bands")
    func windowBeforeGreenStart() {
        let inputs = SignalBands.Inputs(
            cycleSeconds: 120, greenSeconds: 40, yellowSeconds: 3.5,
            allRedSeconds: 1.5, greenStartEpoch: 10_000
        )
        let bands = SignalBands.bands(inputs, from: 9_000, to: 9_200)

        #expect(!bands.isEmpty)
        #expect(bands.first?.start == 9_000)
        #expect(bands.last?.end == 9_200)
    }

    @Test("an empty or backwards window draws nothing")
    func emptyWindow() {
        let inputs = SignalBands.Inputs(
            cycleSeconds: 120, greenSeconds: 40, yellowSeconds: 3.5,
            allRedSeconds: 1.5, greenStartEpoch: 1000
        )
        #expect(SignalBands.bands(inputs, from: 1000, to: 1000).isEmpty)
        #expect(SignalBands.bands(inputs, from: 1200, to: 1000).isEmpty)
    }

    @Test("a zero cycle cannot spin forever")
    func zeroCycle() {
        let inputs = SignalBands.Inputs(
            cycleSeconds: 0, greenSeconds: 0, yellowSeconds: 0,
            allRedSeconds: 0, greenStartEpoch: 1000
        )
        #expect(SignalBands.bands(inputs, from: 1000, to: 2000).isEmpty)
    }

    @Test("only green's leading edge is marked uncertain")
    func startFirmness() {
        let inputs = SignalBands.Inputs(
            cycleSeconds: 120, greenSeconds: 40, yellowSeconds: 3.5,
            allRedSeconds: 1.5, greenStartEpoch: 1000
        )
        let bands = SignalBands.bands(inputs, from: 1000, to: 1120)

        #expect(bands.first { $0.indication == .green }?.isStartFirm == false)
        #expect(bands.first { $0.indication == .yellow }?.isStartFirm == true)
        #expect(bands.first { $0.indication == .red }?.isStartFirm == true)
    }

    // MARK: - Crossing midnight and daylight saving

    @Test("a window crossing local midnight re-resolves the master clock")
    func acrossMidnight() {
        let plan = Self.plan()
        let from = Self.localMidnight() + 23 * 3600 + 3540      // 23:59
        let (bands, _) = SignalBands.bands(
            plan: plan, patternID: "1", signalID: "2", phase: 2, timing: Self.timing,
            from: from, to: from + 240, calendar: Self.calendar
        )

        #expect(!bands.isEmpty)
        #expect(bands.first?.start == from)
        #expect(bands.last?.end == from + 240)
        for (a, b) in zip(bands, bands.dropFirst()) {
            #expect(a.end == b.start)
        }
    }

    /// 2026-03-08 is the spring-forward Sunday in Los Angeles: that local day
    /// is 23 hours long. Deriving master zero from `Calendar.startOfDay`
    /// rather than by subtracting 86,400 is what keeps this right.
    @Test("a daylight-saving day still anchors to real local midnight")
    func springForward() throws {
        let plan = Self.plan()
        let midnight = Self.localMidnight(8, month: 3)
        // Midday, well after the clocks went forward.
        let resolution = Self.resolve(plan, at: midnight + 12 * 3600)
        let inputs: SignalBands.Inputs = try #require(resolution.inputs)

        // Green is 30 s after that day's own midnight, not 30 s after some
        // fixed 86,400-second grid.
        #expect(SignalBands.mod(inputs.greenStartEpoch - midnight, 120) == 30)

        // And that day really is 23 hours, so the test is testing something.
        let nextMidnight = Self.localMidnight(9, month: 3)
        #expect(nextMidnight - midnight == 23 * 3600)
    }

    // MARK: - Missing data

    struct MissingCase: Sendable {
        let signalID: String
        let phase: Int
        let what: String
    }

    static let missingCases: [MissingCase] = [
        MissingCase(signalID: "9", phase: 2, what: "no offset"),   // unknown signal
        MissingCase(signalID: "2", phase: 4, what: "no split"),    // unknown phase
    ]

    @Test(
        "every missing piece is named rather than silently drawing nothing",
        arguments: missingCases
    )
    func missingPieces(_ test: MissingCase) {
        let signalID = test.signalID
        let phase = test.phase
        let what = test.what
        let resolution = SignalBands.resolve(
            plan: Self.plan(), patternID: "1", signalID: signalID, phase: phase,
            timing: Self.timing,
            at: Date(timeIntervalSince1970: Self.localMidnight() + 8 * 3600),
            calendar: Self.calendar
        )

        #expect(resolution.inputs == nil, "expected \(what)")
        #expect(!resolution.warnings.isEmpty)
    }

    @Test("an unknown pattern is named too")
    func unknownPattern() {
        let resolution = SignalBands.resolve(
            plan: Self.plan(), patternID: "99", signalID: "2", phase: 2,
            timing: Self.timing, at: Date(), calendar: Self.calendar
        )
        #expect(resolution.inputs == nil)
        #expect(resolution.warnings.contains { $0.contains("99") })
    }
}
