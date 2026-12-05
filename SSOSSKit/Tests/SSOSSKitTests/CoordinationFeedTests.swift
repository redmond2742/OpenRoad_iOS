//
//  CoordinationFeedTests.swift
//  SSOSSKitTests
//
//  The real coordination export, read as it is actually written.
//
//  `california-coordination.zip` is `timing2gtss` output for California Blvd
//  southbound in Walnut Creek: eight signals, four patterns, a weekday /
//  Saturday / Sunday schedule and three floating holidays. Every number
//  asserted below was read off that file, so a change to either the format or
//  the reader shows up here rather than as an empty diagram on a windscreen.
//

import Testing
import Foundation
@testable import SSOSSKit

@Suite("The coordination export")
struct CoordinationFeedTests {

    static func feed() throws -> GTSSFeed {
        try GTSSReader.loadCoordination(zipData: try fixtureData("california-coordination.zip"))
    }

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }

    static func date(
        _ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0
    ) -> Date {
        var parts = DateComponents()
        parts.year = year
        parts.month = month
        parts.day = day
        parts.hour = hour
        parts.minute = minute
        return calendar.date(from: parts)!
    }

    // MARK: - Loading

    @Test("a zip of timing alone loads without an inventory")
    func timingOnly() throws {
        let data = try fixtureData("california-coordination.zip")

        // It is not a feed — it has no signals.txt — but it is recognised
        // rather than refused.
        #expect(!GTSSReader.looksLikeFeed(zipData: data))
        #expect(GTSSReader.looksLikeCoordination(zipData: data))
        #expect(FeedDetector.detect(data) == .gtssTiming)

        let feed = try Self.feed()
        #expect(feed.signals.isEmpty)
        #expect(feed.isTimingOnly)
        #expect(feed.hasCoordination)
        // Only the extractor's own warnings; nothing the reader could not read.
        #expect(feed.errorCount == 0)
    }

    @Test("the patterns are read, free among them")
    func patterns() throws {
        let feed = try Self.feed()
        #expect(feed.coordPatterns.count == 4)

        let am = try #require(feed.coordPatterns.first { $0.patternID == "CAL-SB-P01" })
        #expect(am.cycleLengthSeconds == 114)
        #expect(am.offsetReference == .beginGreen)
        #expect(am.systemID == "CAL-SB")
        #expect(am.patternNumber == 1)
        #expect(!am.isFree)
        // The description carries the whole schedule; the label is the front
        // of it.
        #expect(am.displayName == "Pattern 1")

        let free = try #require(feed.coordPatterns.first { $0.patternID == "CAL-SB-FREE" })
        #expect(free.isFree)
        #expect(free.cycleLengthSeconds == 0)
    }

    @Test("offsets carry the coordinated phase the sheet states")
    func offsets() throws {
        let feed = try Self.feed()
        #expect(feed.coordOffsets.count == 24)

        let reference = try #require(
            feed.coordOffsets.first { $0.patternID == "CAL-SB-P01" && $0.signalID == "SIG-022" }
        )
        #expect(reference.offsetSeconds == 76)
        #expect(reference.coordinatedPhase == 4)
        #expect(reference.referenceSignalID == "SIG-022")
        #expect(!reference.runsFree)

        // A signal left out of an otherwise coordinated pattern: the column is
        // there and empty, which is a statement, not a gap.
        let sitsOut = try #require(
            feed.coordOffsets.first { $0.patternID == "CAL-SB-P01" && $0.signalID == "SIG-028" }
        )
        #expect(sitsOut.declaresPhase)
        #expect(sitsOut.coordinatedPhase == nil)
        #expect(sitsOut.runsFree)
    }

    @Test("the coordinated phase changes with the pattern")
    func phaseVariesByPattern() throws {
        let plan = try Self.feed().coordinationPlan

        // The same intersection, coordinating on 4 in the morning plan and 8
        // in the afternoon one. No amount of deriving from the direction of
        // travel could produce a number that moves with the time of day.
        #expect(plan.coordinatedPhase(patternID: "CAL-SB-P01", signalID: "SIG-023") == 4)
        #expect(plan.coordinatedPhase(patternID: "CAL-SB-P03", signalID: "SIG-023") == 8)
    }

    @Test("splits are read per phase")
    func splits() throws {
        let plan = try Self.feed().coordinationPlan
        let split = try #require(
            plan.split(patternID: "CAL-SB-P01", signalID: "SIG-022", phase: 4)
        )
        #expect(split.splitSeconds == 35)
    }

    @Test("the corridor and its order come out of the files")
    func corridor() throws {
        let feed = try Self.feed()
        let corridor = try #require(feed.feedCorridors.first)

        #expect(corridor.corridorID == "CAL-SB")
        #expect(corridor.name == "California Blvd Southbound")
        #expect(corridor.timeZoneIdentifier == "America/Los_Angeles")
        #expect(corridor.signals.count == 8)
        #expect(corridor.signals.map(\.signalID).first == "SIG-022")
        #expect(corridor.signals.map(\.signalID).last == "SIG-059")
        #expect(corridor.signals.allSatisfy { $0.leg == .southbound })
    }

    @Test("the ring-barrier sequence is carried even though nothing draws it")
    func phaseSequence() throws {
        let plan = try Self.feed().coordinationPlan
        let sequence = plan.sequence(forSignalID: "SIG-022")

        // Two sequences of twelve: this controller has more than one ring
        // order on file, and which pattern uses which is in the audit table
        // rather than here. Carried whole rather than guessed at.
        #expect(sequence.count == 24)
        #expect(Set(sequence.map(\.sequenceID)) == ["SEQ-01", "SEQ-11"])
        #expect(sequence.first?.ring == 1)
        #expect(sequence.first?.phase == 1)
        #expect(sequence.contains { $0.barrier == "B" })
    }

    @Test("the extractor's own warnings reach the app")
    func warnings() throws {
        let feed = try Self.feed()

        // These are the ones worth a human's attention — a subordinate signal
        // whose cycle does not match the reference is not coordinated with it,
        // whatever the pattern says.
        #expect(feed.issues.contains { $0.message.contains("cycle 120 differs") })
        #expect(feed.issues.contains { $0.message.contains("runs free in pattern 1") })
        #expect(feed.warningCount >= 29)
    }

    // MARK: - The schedule

    @Test("the weekday table puts the right plan on at the right time")
    func weekdaySchedule() throws {
        let plan = try Self.feed().coordinationPlan
        let calendar = Self.calendar

        func state(_ hour: Int, _ minute: Int = 0) -> ScheduleState {
            plan.state(
                at: Self.date(2026, 6, 15, hour, minute),   // a Monday
                systemID: "CAL-SB", calendar: calendar
            )
        }

        #expect(state(8).patternID == "CAL-SB-P01")
        #expect(state(8).isFree == false)
        #expect(state(10).isFree)                           // the midday gap
        #expect(state(13).patternID == "CAL-SB-P01")
        #expect(state(17).patternID == "CAL-SB-P03")
        #expect(state(20).isFree)
        #expect(state(3).isFree)                            // overnight, from 18:30
    }

    @Test("a step says when it ends, which is what makes it live")
    func changeover() throws {
        let plan = try Self.feed().coordinationPlan
        let state = plan.state(
            at: Self.date(2026, 6, 15, 8), systemID: "CAL-SB", calendar: Self.calendar
        )

        #expect(state.since == Self.date(2026, 6, 15, 7, 15))
        #expect(state.until == Self.date(2026, 6, 15, 9))
        #expect(state.dayLabel == "WEEKDAY")
    }

    @Test("the overnight window carries past midnight")
    func overnight() throws {
        let plan = try Self.feed().coordinationPlan

        // Written 18:30 → 07:15, so at three in the morning the step that is
        // running started the evening before.
        let state = plan.state(
            at: Self.date(2026, 6, 16, 3), systemID: "CAL-SB", calendar: Self.calendar
        )
        #expect(state.isFree)
        #expect(state.until == Self.date(2026, 6, 16, 7, 15))
    }

    @Test("Saturday and Sunday run their own tables")
    func weekend() throws {
        let plan = try Self.feed().coordinationPlan

        #expect(
            plan.state(
                at: Self.date(2026, 6, 13, 13), systemID: "CAL-SB", calendar: Self.calendar
            ).patternID == "CAL-SB-P05"
        )
        #expect(
            plan.state(
                at: Self.date(2026, 6, 14, 13), systemID: "CAL-SB", calendar: Self.calendar
            ).isFree
        )
    }

    @Test("a floating holiday beats the weekday it falls on")
    func holiday() throws {
        let plan = try Self.feed().coordinationPlan
        let calendar = Self.calendar

        // Memorial Day 2026 is Monday 25 May. The weekday table would have
        // Pattern 1 running at nine in the morning; the holiday row, at
        // priority 20, takes the corridor out of coordination for the day.
        let holiday = plan.state(
            at: Self.date(2026, 5, 25, 8), systemID: "CAL-SB", calendar: calendar
        )
        #expect(holiday.isFree)
        #expect(holiday.dayLabel == "SPECIAL_MONDAY_MAY_D25-31")

        // The Monday before is an ordinary one.
        #expect(
            plan.state(
                at: Self.date(2026, 5, 18, 8), systemID: "CAL-SB", calendar: calendar
            ).patternID == "CAL-SB-P01"
        )

        // Thanksgiving: the Thursday between 22 and 28 November.
        #expect(
            plan.state(
                at: Self.date(2026, 11, 26, 8), systemID: "CAL-SB", calendar: calendar
            ).isFree
        )
    }

    @Test("no bands are generated while the corridor is running free")
    func freeDrawsNothing() throws {
        let plan = try Self.feed().coordinationPlan

        let resolution = SignalBands.resolve(
            plan: plan, patternID: "CAL-SB-FREE", signalID: "SIG-022",
            phase: 4, timing: GTSSTiming(phase: 4, signalID: "SIG-022",
                                         yellowSeconds: 3.5, allRedSeconds: 1.5),
            at: Self.date(2026, 6, 15, 20), calendar: Self.calendar
        )

        #expect(resolution.isFree)
        #expect(resolution.inputs == nil)
        // Free is a state, not a fault: nothing here should read as a problem
        // with the data.
        #expect(resolution.warnings.isEmpty)

        let (bands, _) = SignalBands.bands(
            plan: plan, patternID: "CAL-SB-FREE", signalID: "SIG-022", phase: 4,
            timing: nil, from: 0, to: 3_600
        )
        #expect(bands.isEmpty)
    }

    @Test("a signal that sits out a pattern draws nothing while the rest do")
    func signalRunsFree() throws {
        let plan = try Self.feed().coordinationPlan
        #expect(plan.runsFree(patternID: "CAL-SB-P01", signalID: "SIG-028"))
        #expect(!plan.runsFree(patternID: "CAL-SB-P01", signalID: "SIG-022"))
    }

    @Test("the declared corridor is built against a real inventory")
    func buildsAgainstInventory() throws {
        let timing = try Self.feed()
        let inventory = try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip"))
        let specs = GTSSAdapter.intersections(from: inventory)

        let declared = try #require(timing.feedCorridors.first)
        let (found, missing) = CorridorBuilder.resolvable(declared, specs: specs)
        // The timing says SIG-022; the inventory says 22.
        #expect(found.count == 8)
        #expect(missing.isEmpty)

        let corridor = try #require(CorridorBuilder.build(declared, specs: specs))
        #expect(corridor.systemID == "CAL-SB")
        #expect(corridor.signals.count == 8)
        // Ids are the inventory's, so the phase join and the map both work.
        #expect(corridor.signals.first?.signalID == "22")
        // Direction comes from the file, not from the local heading.
        #expect(corridor.signals.allSatisfy { $0.legIndex == .southbound })
        #expect(corridor.lengthFeet > 4_000)
    }

    @Test("a corridor listed out of geographic order is called out")
    func backtracking() throws {
        let timing = try Self.feed()
        let inventory = try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip"))
        let specs = GTSSAdapter.intersections(from: inventory)
        let declared = try #require(timing.feedCorridors.first)
        let corridor = try #require(CorridorBuilder.build(declared, specs: specs))

        // Signal 59 is north of 28 on the ground, but the corridor file lists
        // it after — which is exactly what the config's own description asks
        // somebody to verify. The distance axis cannot be right for both.
        #expect(CorridorBuilder.backtracking(corridor.signals) == ["59"])

        // The same signals in their geographic order raise nothing.
        var reordered = corridor.signals
        reordered.swapAt(6, 7)
        #expect(CorridorBuilder.backtracking(reordered).isEmpty)
    }

    // MARK: - Joining to an inventory

    @Test("SIG-022 and 22 are the same signal")
    func signalIDMatching() throws {
        #expect(SignalID.canonical("SIG-022") == "22")
        #expect(SignalID.canonical("22") == "22")
        #expect(SignalID.canonical("sig_22") == "22")
        #expect(SignalID.canonical("SIG-059") == "59")
        // Nothing numeric to reduce: left as its letters.
        #expect(SignalID.canonical("Main-Oak") == "mainoak")

        // Which is what lets timing written against SIG-022 answer for a
        // corridor built from an inventory that calls it 22.
        let plan = try Self.feed().coordinationPlan
        #expect(plan.offset(patternID: "CAL-SB-P01", signalID: "22")?.offsetSeconds == 76)
        #expect(plan.coordinatedPhase(patternID: "CAL-SB-P01", signalID: "22") == 4)
    }
}
