//
//  CoordinationFileTests.swift
//  SSOSSKitTests
//
//  Reading the coordination files, and deciding which pattern is running.
//
//  The file layout these exercise is provisional — the real one is still being
//  settled — so these tests are written against the reader's behaviour (a bad
//  row is skipped and reported, an optional file may be absent, either
//  extension works) rather than against any particular column spelling.
//

import Testing
import Foundation
@testable import SSOSSKit

@Suite("Coordination files")
struct CoordinationFileTests {

    /// A minimal feed with coordination attached. `signals.txt` and
    /// `approaches.txt` are present because the loader requires them.
    static func load(
        patterns: String? = nil,
        offsets: String? = nil,
        splits: String? = nil,
        schedule: String? = nil,
        patternsName: String = "coord_patterns.txt",
        offsetsName: String = "coord_offsets.txt"
    ) -> GTSSFeed {
        GTSSReader.load { name in
            switch name {
            case "signals.txt":
                "signal_id,latitude,longitude\n2,37.9050,-122.0657\n46,37.9080,-122.0657\n"
            case "approaches.txt":
                "approach_id,signal_id,street_name,compass_bearing,posted_speed\n"
                    + "2-1,2,Main St,0,35\n"
            case patternsName: patterns
            case offsetsName: offsets
            case "splits.txt": splits
            case "coord_schedule.txt": schedule
            default: nil
            }
        }
    }

    // MARK: - Absence

    @Test("a feed with no coordination files loads exactly as before")
    func noCoordinationFiles() {
        let feed = Self.load()

        #expect(feed.coordPatterns.isEmpty)
        #expect(feed.coordOffsets.isEmpty)
        #expect(feed.splits.isEmpty)
        #expect(feed.coordSchedule.isEmpty)
        #expect(!feed.hasCoordination)
        #expect(feed.isOK)
        #expect(feed.warningCount == 0)
    }

    @Test("the real Walnut Creek export still loads clean")
    func realFeedUnaffected() throws {
        let feed = try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip"))

        #expect(feed.signals.count == 100)
        #expect(feed.isOK)
        #expect(feed.warningCount == 0)
        #expect(!feed.hasCoordination)
    }

    // MARK: - Reading

    @Test("patterns, offsets and splits are read")
    func readsCoordination() throws {
        let feed = Self.load(
            patterns: "pattern_id,pattern_name,cycle_length,offset_reference\n"
                + "1,AM Peak,120,begin_green\n",
            offsets: "pattern_id,signal_id,offset,cycle_length\n"
                + "1,2,34,\n1,46,61,60\n",
            splits: "pattern_id,signal_id,phase,split,ring\n1,2,2,45,1\n"
        )

        #expect(feed.hasCoordination)
        #expect(feed.isOK)

        let pattern = try #require(feed.coordPatterns.first)
        #expect(pattern.patternID == "1")
        #expect(pattern.name == "AM Peak")
        #expect(pattern.cycleLengthSeconds == 120)
        #expect(pattern.offsetReference == .beginGreen)

        #expect(feed.coordOffsets.count == 2)
        let half = try #require(feed.coordOffsets.first { $0.signalID == "46" })
        #expect(half.offsetSeconds == 61)
        #expect(half.cycleLengthSeconds == 60)

        let split = try #require(feed.splits.first)
        #expect(split.phase == 2)
        #expect(split.splitSeconds == 45)
        #expect(split.ring == 1)
    }

    @Test("a .csv is read as readily as a .txt")
    func acceptsCSVExtension() {
        let feed = Self.load(
            patterns: "pattern_id,cycle_length\n1,120\n",
            offsets: "pattern_id,signal_id,offset\n1,2,34\n",
            patternsName: "coord_patterns.csv",
            offsetsName: "coord_offsets.csv"
        )

        #expect(feed.coordPatterns.count == 1)
        #expect(feed.coordOffsets.count == 1)
    }

    @Test("a cycle length written as a clock time is understood")
    func clockTimeSeconds() throws {
        let feed = Self.load(patterns: "pattern_id,cycle_length\n1,02:30\n")
        #expect(try #require(feed.coordPatterns.first).cycleLengthSeconds == 150)
    }

    @Test("coordinated phases parse from any of the usual separators", arguments: [
        "2;6", "2 6", "\"2,6\"",
    ])
    func coordPhaseSeparators(_ raw: String) throws {
        let feed = Self.load(
            patterns: "pattern_id,cycle_length\n1,120\n",
            offsets: "pattern_id,signal_id,offset,coord_phases\n1,2,34,\(raw)\n"
        )
        #expect(try #require(feed.coordOffsets.first).coordPhases == [2, 6])
    }

    // MARK: - Bad input is reported, not fatal

    @Test("a row missing its essentials is skipped and reported")
    func badRowSkipped() {
        let feed = Self.load(
            patterns: "pattern_id,cycle_length\n1,120\n,90\n2,\n3,0\n"
        )

        // The good row and the zero-cycle one. A cycle of zero is not a
        // malformed row: it is how a timing sheet writes free operation, and
        // the schedule points at it by name like any other pattern.
        #expect(feed.coordPatterns.count == 2)
        #expect(feed.warningCount == 2)                // no id, and no cycle
        #expect(feed.isOK)                             // warnings, not errors
    }

    @Test("a pattern with no cycle is free operation, not a broken row")
    func zeroCycleIsFree() throws {
        let feed = Self.load(patterns: "pattern_id,cycle_length\n1,120\nCAL-FREE,0\n")

        let free = try #require(feed.coordPatterns.first { $0.patternID == "CAL-FREE" })
        #expect(free.isFree)
        #expect(!(try #require(feed.coordPatterns.first { $0.patternID == "1" }).isFree))
    }

    @Test("an unrecognised offset reference warns and falls back")
    func unknownOffsetReference() throws {
        let feed = Self.load(
            patterns: "pattern_id,cycle_length,offset_reference\n1,120,end_green\n",
            offsets: "pattern_id,signal_id,offset,offset_reference\n1,2,34,halfway_ish\n"
        )

        let offset = try #require(feed.coordOffsets.first)
        #expect(offset.offsetReference == nil)         // falls back to the pattern's
        #expect(feed.issues.contains { $0.message.contains("halfway_ish") })
        #expect(feed.isOK)
    }

    @Test(
        "a controller's own spelling of the reference point is understood",
        arguments: [
            ("BegGreen", OffsetReference.beginGreen),
            ("BEG GRN", OffsetReference.beginGreen),
            ("begin_green", OffsetReference.beginGreen),
            ("EndGreen", OffsetReference.endGreen),
            // The yield point is the end of coordinated green, written from a
            // different column of the same sheet.
            ("BegYellow", OffsetReference.endGreen),
            ("EndYellow", OffsetReference.endYellow),
        ]
    )
    func referenceSpellings(_ raw: String, _ expected: OffsetReference) throws {
        let feed = Self.load(patterns: "pattern_id,cycle_length,reference_point\n1,120,\(raw)\n")
        #expect(try #require(feed.coordPatterns.first).offsetReference == expected)
    }

    @Test("an offset naming a pattern that is not loaded is called out")
    func danglingPattern() {
        let feed = Self.load(
            patterns: "pattern_id,cycle_length\n1,120\n",
            offsets: "pattern_id,signal_id,offset\n1,2,34\n7,2,50\n"
        )

        #expect(feed.issues.contains { $0.message.contains("unknown pattern_id") })
        #expect(feed.issues.contains { $0.message.contains("7") })
    }

    @Test("a file missing a required column reports it and reads nothing")
    func missingRequiredColumn() {
        let feed = Self.load(patterns: "pattern_id,name\n1,AM\n")

        #expect(feed.coordPatterns.isEmpty)
        #expect(feed.issues.contains { $0.message.contains("cycle_length") })
    }

    // MARK: - Time of day

    /// A weekday table: free overnight, AM peak from 06:00, midday from 09:00.
    static let schedule = """
        pattern_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_time
        free,1,1,1,1,1,1,1,00:00:00
        1,1,1,1,1,1,0,0,06:00:00
        2,1,1,1,1,1,0,0,09:00:00
        """

    static func plan(_ schedule: String) -> CoordinationPlan {
        Self.load(
            patterns: "pattern_id,cycle_length\n1,120\n2,100\n",
            offsets: "pattern_id,signal_id,offset\n1,2,34\n2,2,20\n",
            schedule: schedule
        ).coordinationPlan
    }

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }

    static func monday(hour: Int, minute: Int = 0) -> Date {
        var components = DateComponents()
        components.year = 2026
        components.month = 6
        components.day = 15        // a Monday
        components.hour = hour
        components.minute = minute
        return calendar.date(from: components)!
    }

    @Test("the running pattern is whichever step started most recently")
    func patternAtTime() {
        let plan = Self.plan(Self.schedule)

        #expect(plan.patternID(at: Self.monday(hour: 7), calendar: Self.calendar) == "1")
        #expect(plan.patternID(at: Self.monday(hour: 12), calendar: Self.calendar) == "2")
        #expect(plan.patternID(at: Self.monday(hour: 23), calendar: Self.calendar) == "2")
    }

    @Test("a free or flash step means no pattern at all")
    func freeStep() {
        let plan = Self.plan(Self.schedule)
        #expect(plan.patternID(at: Self.monday(hour: 3), calendar: Self.calendar) == nil)
    }

    @Test("before the day's first step, yesterday's last one is still running")
    func carriesOverMidnight() {
        // A table with nothing before 06:00 on a Monday: at 02:00 what is
        // running is Sunday's last step.
        let schedule = """
            pattern_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_time
            1,1,1,1,1,1,0,0,06:00:00
            2,0,0,0,0,0,1,1,08:00:00
            """
        let plan = Self.plan(schedule)

        #expect(plan.patternID(at: Self.monday(hour: 2), calendar: Self.calendar) == "2")
    }

    @Test("an explicit end time means nothing runs after it")
    func explicitEndTime() {
        let schedule = """
            pattern_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_time,end_time
            1,1,1,1,1,1,0,0,06:00:00,09:00:00
            """
        let plan = Self.plan(schedule)

        #expect(plan.patternID(at: Self.monday(hour: 7), calendar: Self.calendar) == "1")
        #expect(plan.patternID(at: Self.monday(hour: 10), calendar: Self.calendar) == nil)
    }

    @Test("no schedule at all means no automatic answer, never a wrong one")
    func noSchedule() {
        let plan = Self.plan("")
        #expect(!plan.hasSchedule)
        #expect(plan.patternID(at: Self.monday(hour: 7), calendar: Self.calendar) == nil)
    }

    @Test("a row with no days set is skipped")
    func noDaysSet() {
        let feed = Self.load(
            patterns: "pattern_id,cycle_length\n1,120\n",
            schedule: "pattern_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_time\n"
                + "1,0,0,0,0,0,0,0,06:00:00\n"
        )
        #expect(feed.coordSchedule.isEmpty)
        #expect(feed.issues.contains { $0.message.contains("no days") })
    }

    @Test("two systems keep their own schedules")
    func separateSystems() {
        let schedule = """
            pattern_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_time,system_id
            1,1,1,1,1,1,0,0,06:00:00,NORTH
            2,1,1,1,1,1,0,0,06:00:00,SOUTH
            """
        let plan = Self.plan(schedule)

        #expect(
            plan.patternID(at: Self.monday(hour: 7), systemID: "NORTH", calendar: Self.calendar)
                == "1"
        )
        #expect(
            plan.patternID(at: Self.monday(hour: 7), systemID: "SOUTH", calendar: Self.calendar)
                == "2"
        )
    }

    // MARK: - The joined plan

    @Test("the plan indexes what the files carried")
    func planIndexes() throws {
        let plan = Self.load(
            patterns: "pattern_id,cycle_length\n1,120\n2,100\n",
            offsets: "pattern_id,signal_id,offset\n1,2,34\n",
            splits: "pattern_id,signal_id,phase,split\n1,2,2,45\n"
        ).coordinationPlan

        #expect(!plan.isEmpty)
        #expect(plan.patterns.count == 2)
        #expect(try #require(plan.pattern(id: "1")).cycleLengthSeconds == 120)
        #expect(try #require(plan.offset(patternID: "1", signalID: "2")).offsetSeconds == 34)
        #expect(plan.split(patternID: "1", signalID: "2", phase: 2)?.splitSeconds == 45)
        #expect(plan.split(patternID: "1", signalID: "2", phase: 6) == nil)

        // Only pattern 1 says anything about this signal.
        #expect(plan.patterns(coveringSignalID: "2").map(\.patternID) == ["1"])
        #expect(plan.patterns(coveringSignalID: "46").isEmpty)
    }
}

/// The whole chain on a feed that exists as a file: zip in, bands out.
///
/// `test-corridor.zip` is four signals in a line up a synthetic Main St,
/// 1050 ft apart, on a 90 s cycle with offsets stepped 20 s apart — which is
/// the progression a vehicle doing about 35 mph would ride. Authored for this
/// test; see Fixtures/README.md.
@Suite("Coordination end to end")
struct CoordinationEndToEndTests {

    static func feed() throws -> GTSSFeed {
        try GTSSReader.load(zipData: try fixtureData("test-corridor.zip"))
    }

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }

    /// 2026-06-15 08:00 local.
    static var eightAM: TimeInterval {
        var components = DateComponents()
        components.year = 2026
        components.month = 6
        components.day = 15
        components.hour = 8
        return calendar.date(from: components)!.timeIntervalSince1970
    }

    @Test("the fixture loads clean, with its coordination")
    func loadsClean() throws {
        let feed = try Self.feed()

        #expect(feed.signals.count == 4)
        #expect(feed.approaches.count == 16)
        #expect(feed.phases.count == 16)
        #expect(feed.hasCoordination)
        #expect(feed.coordPatterns.count == 1)
        #expect(feed.coordOffsets.count == 4)
        #expect(feed.splits.count == 4)
        #expect(feed.isOK)
        #expect(feed.warningCount == 0, "\(feed.issues)")
    }

    @Test("a corridor built from it has sane geometry")
    func corridorGeometry() throws {
        let specs = GTSSAdapter.intersections(from: try Self.feed())
        let corridor = try #require(
            CorridorBuilder.build(
                name: "Main St NB", signalIDs: ["101", "102", "103", "104"], specs: specs
            )
        )

        #expect(corridor.signals.count == 4)
        #expect(corridor.signals.allSatisfy { $0.legIndex == .northbound })
        // Four signals 0.0029 degrees of latitude apart: ~1055 ft a block.
        #expect(corridor.lengthFeet > 3000 && corridor.lengthFeet < 3300)
        for (a, b) in zip(corridor.signals, corridor.signals.dropFirst()) {
            let block = b.stationFeet - a.stationFeet
            #expect(block > 1000 && block < 1120)
        }
    }

    /// The claim the whole feature rests on: offsets stepped 20 s apart put
    /// each signal's green 20 s later than the last, so a vehicle covering a
    /// block in 20 s stays inside the band the whole way.
    @Test("the green band marches down the corridor with the offsets")
    func greenBandProgresses() throws {
        let feed = try Self.feed()
        let specs = GTSSAdapter.intersections(from: feed)
        let plan = feed.coordinationPlan
        let corridor = try #require(
            CorridorBuilder.build(
                name: "Main St NB", signalIDs: ["101", "102", "103", "104"], specs: specs
            )
        )

        // 08:00 falls exactly on a cycle boundary here, and signal 104's
        // green starts at second 60 and runs 45 — so it wraps past the end of
        // the cycle, and the first green inside any one-cycle window is its
        // clipped tail. Asserting on where greens begin *within the cycle*
        // states the claim without tripping over that.
        var greenStartsInCycle: [Double] = []
        for signal in corridor.signals {
            let assignment = try #require(
                corridor.phase(
                    at: signal.signalID, specs: specs, phaseMap: feed.phaseMap
                )
            )
            // Northbound through is phase 2 in this fixture.
            #expect(assignment.phase == 2)

            let (bands, warnings) = SignalBands.bands(
                plan: plan, patternID: "1", signalID: signal.signalID,
                phase: assignment.phase, timing: assignment.timing,
                from: Self.eightAM, to: Self.eightAM + 180, calendar: Self.calendar
            )
            #expect(warnings.isEmpty, "\(signal.signalID): \(warnings)")

            // A green that begins inside the window, so it is a whole one.
            let green = try #require(
                bands.first { $0.indication == .green && $0.start > Self.eightAM }
            )
            greenStartsInCycle.append(
                SignalBands.mod(green.start - Self.eightAM, 90)
            )
            // 50 s split less 3.5 yellow and 1.5 all-red.
            #expect(abs(green.duration - 45) < 0.01)
        }

        // Each signal's green opens 20 s after the one upstream of it, which
        // is the progression the offsets were cut for.
        #expect(greenStartsInCycle == [0, 20, 40, 60])
    }

    @Test("a drive at the design speed rides the band all the way down")
    func rideTheBand() throws {
        let feed = try Self.feed()
        let specs = GTSSAdapter.intersections(from: feed)
        let plan = feed.coordinationPlan
        let corridor = try #require(
            CorridorBuilder.build(
                name: "Main St NB", signalIDs: ["101", "102", "103", "104"], specs: specs
            )
        )

        // Enter at the first signal just as it turns green, and hold the
        // speed the offsets were cut for: one block every 20 seconds.
        let blockFeet = corridor.signals[1].stationFeet
        let speedFtps = blockFeet / 20
        let track: [TrackPoint] = (0...70).map { second in
            let station = speedFtps * Double(second)
            let ratio = station / corridor.lengthFeet
            let first = corridor.signals[0].center
            let last = corridor.signals[3].center
            return TrackPoint(
                index: second,
                timestamp: Self.eightAM + Double(second),
                point: Geo.interpolate(first, last, ratio: ratio),
                speedMps: speedFtps / Geo.msToFtps
            )
        }

        let run = try #require(
            CorridorTrace.runs(from: track, along: corridor).first
        )
        let crossings = CorridorTrace.crossings(of: corridor, in: run)
        #expect(crossings.count == 4)

        // At every signal, the colour showing when the vehicle got there.
        for signal in corridor.signals {
            let crossed = try #require(crossings[signal.signalID])
            let assignment = try #require(
                corridor.phase(at: signal.signalID, specs: specs, phaseMap: feed.phaseMap)
            )
            let (bands, _) = SignalBands.bands(
                plan: plan, patternID: "1", signalID: signal.signalID,
                phase: assignment.phase, timing: assignment.timing,
                from: crossed - 1, to: crossed + 1, calendar: Self.calendar
            )
            let showing = SignalBands.band(at: crossed, in: bands)
            #expect(
                showing?.indication == .green,
                "signal \(signal.signalID) showed \(showing?.indication.rawValue ?? "nothing")"
            )
        }
    }

    @Test("arriving a half cycle early meets red instead")
    func missTheBand() throws {
        let feed = try Self.feed()
        let specs = GTSSAdapter.intersections(from: feed)
        let plan = feed.coordinationPlan
        let assignment = try #require(
            feed.phaseMap.throughPhase(forApproachID: "104-NB")
        )

        // Signal 104's green starts 60 s into the cycle and runs 45 s. Arrive
        // at 50 s and it is still red.
        let arrival = Self.eightAM + 50
        let (bands, _) = SignalBands.bands(
            plan: plan, patternID: "1", signalID: "104", phase: assignment.phase,
            timing: assignment.timing, from: arrival - 1, to: arrival + 1,
            calendar: Self.calendar
        )
        let showing = try #require(SignalBands.band(at: arrival, in: bands))
        #expect(showing.indication == .red)
    }
}
