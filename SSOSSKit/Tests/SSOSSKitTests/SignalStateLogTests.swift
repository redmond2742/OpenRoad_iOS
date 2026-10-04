//
//  SignalStateLogTests.swift
//  SSOSSKitTests
//

import Foundation
import Testing
@testable import SSOSSKit

@Suite("Signal state log")
struct SignalStateLogTests {

    static let drive = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    static func sample(
        at offset: Double,
        _ state: SignalState,
        phase: Int? = 2,
        confidence: Double = 0.9,
        candidates: Int = 1,
        start: TimeInterval = 1_786_460_400
    ) -> SignalStateSample {
        SignalStateSample(
            timestamp: start + offset,
            recordingID: drive,
            signalID: "23",
            approachID: "23-4",
            leg: LegIndex.northbound.rawValue,
            phase: phase,
            movement: "T",
            state: state,
            confidence: confidence,
            candidates: candidates,
            distanceFeet: 180,
            offAxisDegrees: -2.5
        )
    }

    /// Ten samples a second of one colour.
    static func run(
        _ state: SignalState, from: Double, to: Double, phase: Int? = 2
    ) -> [SignalStateSample] {
        stride(from: from, to: to, by: 0.1).map {
            sample(at: $0, state, phase: phase)
        }
    }

    // MARK: - The row

    @Test("a row round-trips")
    func roundTrip() {
        let original = Self.sample(at: 0.3, .yellow)
        let parsed = try! #require(SignalStateSample(csvLine: original.csvLine))

        #expect(abs(parsed.timestamp - original.timestamp) < 0.001)
        #expect(parsed.recordingID == original.recordingID)
        #expect(parsed.signalID == "23")
        #expect(parsed.approachID == "23-4")
        #expect(parsed.phase == 2)
        #expect(parsed.movement == "T")
        #expect(parsed.state == .yellow)
        #expect(parsed.candidates == 1)
    }

    @Test("an approach with no phase writes an empty column, not a wrong number")
    func missingPhaseRoundTrips() {
        var original = Self.sample(at: 0, .red, phase: nil)
        original.movement = nil
        let line = original.csvLine
        // The empty fields have to survive the split, or every column after
        // them shifts.
        #expect(line.contains(",,"))

        let parsed = try! #require(SignalStateSample(csvLine: line))
        #expect(parsed.phase == nil)
        #expect(parsed.movement == nil)
        #expect(parsed.state == .red)
    }

    @Test("the header is not mistaken for a row")
    func headerIsNotARow() {
        #expect(SignalStateSample(csvLine: SignalStateSample.csvHeader) == nil)
    }

    @Test("a torn final line is dropped")
    func tornLinesAreDropped() {
        let full = Self.sample(at: 0, .green).csvLine
        #expect(SignalStateSample(csvLine: String(full.prefix(20))) == nil)
        #expect(SignalStateSample(csvLine: "") == nil)
        #expect(SignalStateSample(csvLine: "not,a,row") == nil)
    }

    @Test("a comma in a street or movement code cannot shift the columns")
    func commasAreEscaped() {
        var awkward = Self.sample(at: 0, .green)
        awkward.movement = "T,L"
        let parsed = try! #require(SignalStateSample(csvLine: awkward.csvLine))
        // The escaping survives a naive split as a quoted field rather than
        // silently becoming two columns.
        #expect(parsed.state == .green)
        #expect(parsed.distanceFeet == 180)
    }

    @Test("the row carries which drive saw it")
    func rowNamesItsDrive() {
        // The file is per intersection and outlives any one drive, so without
        // this a row could not be traced back.
        let parsed = try! #require(
            SignalStateSample(csvLine: Self.sample(at: 0, .green).csvLine)
        )
        #expect(parsed.recordingID == Self.drive)
    }

    // MARK: - Intervals

    @Test("a clean sequence becomes one interval per colour")
    func cleanSequenceCollapses() {
        let samples = Self.run(.green, from: 0, to: 10)
            + Self.run(.yellow, from: 10, to: 13.5)
            + Self.run(.red, from: 13.5, to: 25)

        let intervals = SignalStateAnalyzer.intervals(from: samples)
        #expect(intervals.count == 3)
        #expect(intervals.map(\.state) == [.green, .yellow, .red])

        let yellow = intervals[1]
        // The interval a timing sheet gets compared against.
        #expect(abs(yellow.durationSeconds - 3.4) < 0.15)
    }

    @Test("a one-frame dropout does not split an interval")
    func flickerIsSmoothedAway() {
        // An LED head flickers at mains frequency and a short exposure catches
        // it dark. That is the shutter, not the street.
        var samples = Self.run(.green, from: 0, to: 6)
        samples[30] = Self.sample(at: 3.0, .unknown, confidence: 0.1)

        let intervals = SignalStateAnalyzer.intervals(from: samples)
        #expect(intervals.count == 1)
        #expect(intervals.first?.state == .green)
    }

    @Test("a real two-sample state is not voted away")
    func shortButRealStatesSurvive() {
        // The filter has to remove a lone tick without erasing anything the
        // street actually did.
        var samples = Self.run(.green, from: 0, to: 6)
        samples[30] = Self.sample(at: 3.0, .yellow)
        samples[31] = Self.sample(at: 3.1, .yellow)

        let intervals = SignalStateAnalyzer.intervals(from: samples)
        #expect(intervals.contains { $0.state == .yellow })
    }

    @Test("leaving the junction and coming back is two intervals, not one")
    func gapsBreakIntervals() {
        let samples = Self.run(.red, from: 0, to: 5)
            + Self.run(.red, from: 300, to: 305)

        let intervals = SignalStateAnalyzer.intervals(from: samples)
        #expect(intervals.count == 2)
        #expect(intervals.allSatisfy { $0.state == .red })
    }

    @Test("a change of phase breaks the interval even at the same colour")
    func phaseChangeBreaksIntervals() {
        // Driving from one junction's approach onto another's: same colour,
        // different signal plan, and merging them would invent a phase that ran
        // across both.
        let samples = Self.run(.green, from: 0, to: 3, phase: 2)
            + Self.run(.green, from: 3, to: 6, phase: 6)

        let intervals = SignalStateAnalyzer.intervals(from: samples)
        #expect(intervals.count == 2)
        #expect(intervals.map(\.phase) == [2, 6])
    }

    @Test("intervals carry how confident the reading was")
    func confidenceIsCarried() {
        let samples = Self.run(.green, from: 0, to: 3)
        let interval = try! #require(SignalStateAnalyzer.intervals(from: samples).first)
        #expect(abs(interval.confidence - 0.9) < 0.01)
        #expect(interval.sampleCount == samples.count)
    }

    @Test("an empty log yields no intervals")
    func emptyIsEmpty() {
        #expect(SignalStateAnalyzer.intervals(from: []).isEmpty)
    }

    @Test("yellow durations come out grouped by phase, for the timing sheet")
    func yellowDurationsAreExtractable() {
        let samples = Self.run(.green, from: 0, to: 5)
            + Self.run(.yellow, from: 5, to: 8.5)
            + Self.run(.red, from: 8.5, to: 12)

        let intervals = SignalStateAnalyzer.intervals(from: samples)
        let yellows = SignalStateAnalyzer.durations(of: .yellow, in: intervals)
        let forPhase2 = try! #require(yellows[2])
        #expect(forPhase2.count == 1)
        // Against a basic_timings.txt yellow of 3.5, this is the comparison.
        #expect(abs(forPhase2[0] - 3.4) < 0.15)
    }
}
