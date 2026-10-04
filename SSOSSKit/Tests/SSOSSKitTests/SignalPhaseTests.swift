//
//  SignalPhaseTests.swift
//  SSOSSKitTests
//

import Foundation
import Testing
@testable import SSOSSKit

/// The phase join is what makes an observation comparable to a controller log,
/// so it is checked against the real feed rather than a synthetic one.
@Suite("GTSS phases")
struct GTSSPhaseTests {

    static func feed() throws -> GTSSFeed {
        try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip"))
    }

    @Test("phases and timings load from a real feed")
    func feedCarriesPhases() throws {
        let feed = try Self.feed()
        #expect(!feed.phases.isEmpty)
        #expect(!feed.timings.isEmpty)
        // Reading two more files must not have disturbed what was there.
        #expect(feed.signals.count == 100)
        #expect(feed.approaches.count == 375)
    }

    @Test("a through approach resolves to its phase")
    func throughPhaseResolves() throws {
        let map = try Self.feed().phaseMap
        let assignment = try! #require(map.throughPhase(forApproachID: "1-4"))

        #expect(assignment.phase == 2)
        #expect(assignment.movementType == "T")
        #expect(assignment.signalID == "1")
        #expect(assignment.isExclusiveThrough)
    }

    @Test("an approach with only a shared through-and-left still resolves")
    func sharedThroughResolves() throws {
        let map = try Self.feed().phaseMap
        // 12-1 carries an LT phase and no exact T. Refusing it would drop a
        // third of the feed's approaches.
        let assignment = try! #require(map.throughPhase(forApproachID: "12-1"))
        #expect(!assignment.isExclusiveThrough)
        #expect(GTSSPhase.throughMovements.contains(assignment.movementType.uppercased()))
    }

    @Test("a left-only approach resolves to nothing rather than a guess")
    func turnOnlyApproachHasNoPhase() throws {
        let map = try Self.feed().phaseMap
        // 1-1 is a left movement only. There is no through head to watch, and
        // inventing a phase would put a number in the log that nothing on the
        // street corresponds to.
        #expect(map.phases(forApproachID: "1-1").isEmpty == false, "premise: it has phases")
        #expect(map.throughPhase(forApproachID: "1-1") == nil)
    }

    @Test("an exact through phase beats a shared one on the same approach")
    func exactThroughWins() {
        let map = SignalPhaseMap(phases: [
            GTSSPhase(phase: 5, signalID: "9", movementType: "TL", approachID: "9-1"),
            GTSSPhase(phase: 2, signalID: "9", movementType: "T", approachID: "9-1"),
        ])
        #expect(map.throughPhase(forApproachID: "9-1")?.phase == 2)
    }

    @Test("the feed's programmed yellow rides along with the phase")
    func timingIsAttached() {
        let map = SignalPhaseMap(
            phases: [GTSSPhase(phase: 2, signalID: "9", movementType: "T", approachID: "9-1")],
            timings: [GTSSTiming(phase: 2, signalID: "9", yellowSeconds: 3.5, allRedSeconds: 1)]
        )
        let assignment = try! #require(map.throughPhase(forApproachID: "9-1"))
        #expect(assignment.timing?.yellowSeconds == 3.5)
    }

    @Test("a feed with no phases file still loads")
    func phasesAreOptional() {
        // Every feed predating this, and any agency that ships geometry only.
        let feed = GTSSReader.load { name in
            switch name {
            case GTSSFeed.signalsFile:
                "signal_id,latitude,longitude\n1,37.9,-122.06\n"
            case GTSSFeed.approachesFile:
                "approach_id,signal_id,street_name,compass_bearing\n1-1,1,Main St,0\n"
            default:
                nil
            }
        }
        #expect(feed.isOK)
        #expect(feed.signals.count == 1)
        #expect(feed.phases.isEmpty)
        #expect(feed.phaseMap.isEmpty)
    }

    @Test("a phase with no approach is dropped rather than carried unmatchable")
    func phasesWithoutApproachesAreDropped() {
        let feed = GTSSReader.load { name in
            switch name {
            case GTSSFeed.signalsFile:
                "signal_id,latitude,longitude\n1,37.9,-122.06\n"
            case GTSSFeed.approachesFile:
                "approach_id,signal_id,street_name,compass_bearing\n1-1,1,Main St,0\n"
            case GTSSFeed.phasesFile:
                """
                phase,signal_id,movement_type,approach_id
                2,1,T,1-1
                4,1,PED,
                """
            default:
                nil
            }
        }
        #expect(feed.phases.count == 1)
        #expect(feed.phases.first?.phase == 2)
    }
}
