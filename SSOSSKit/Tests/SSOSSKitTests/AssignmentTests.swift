//
//  AssignmentTests.swift
//  SSOSSKitTests
//

import Testing
import Foundation
@testable import SSOSSKit

@Suite("Assignments")
struct AssignmentTests {

    static func walnutCreek() throws -> [ApproachSummary] {
        let feed = try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip"))
        return ApproachInventory.summaries(
            intersections: GTSSAdapter.intersections(from: feed), observations: []
        )
    }

    @Test("a proposal takes the top of the ranking")
    func proposalTakesTheTop() throws {
        let summaries = try Self.walnutCreek()
        let proposed = AssignmentGenerator.propose(from: summaries, count: 10)

        #expect(proposed.count == 10)
        let ranked = summaries.sorted(by: .priority).prefix(10).map(\.key)
        #expect(proposed.map(\.key) == Array(ranked))
    }

    @Test("a proposal can skip approaches already assigned")
    func proposalSkipsClaimed() throws {
        let summaries = try Self.walnutCreek()
        let first = AssignmentGenerator.propose(from: summaries, count: 5)
        let claimed = Set(first.map { ApproachInventory.indexKey($0.key) })

        let second = AssignmentGenerator.propose(
            from: summaries, count: 5, excluding: claimed
        )
        #expect(second.count == 5)
        #expect(Set(second.map(\.key)).isDisjoint(with: Set(first.map(\.key))))
    }

    @Test("asking for more than exists returns what there is")
    func proposalIsBounded() throws {
        let summaries = try Self.walnutCreek()
        #expect(AssignmentGenerator.propose(from: summaries, count: 100_000).count
            == summaries.count)
        #expect(AssignmentGenerator.propose(from: summaries, count: 0).isEmpty)
        #expect(AssignmentGenerator.propose(from: summaries, count: -5).isEmpty)
    }

    @Test("progress tracks completion")
    func progressTracksCompletion() {
        let keys = (0..<4).map { ApproachKey(signalID: "1", leg: $0) }
        var assignment = Assignment(title: "Test", approaches: keys)

        #expect(assignment.progress == 0)
        #expect(!assignment.isComplete)
        #expect(assignment.remaining.count == 4)

        assignment.markComplete(keys[0])
        assignment.markComplete(keys[1])
        #expect(assignment.progress == 0.5)
        #expect(assignment.remaining.count == 2)

        assignment.markComplete(keys[2])
        assignment.markComplete(keys[3])
        #expect(assignment.isComplete)
    }

    /// A re-imported feed can move an approach to a different leg. Completion is
    /// matched on the agency id, so the assignment still closes out.
    @Test("completion matches on the agency id across a leg change")
    func completionSurvivesLegReassignment() {
        let original = ApproachKey(signalID: "28", leg: 0, approachID: "SIG_077-1")
        var assignment = Assignment(title: "Test", approaches: [original])

        let reassigned = ApproachKey(signalID: "28", leg: 2, approachID: "SIG_077-1")
        assignment.markComplete(reassigned)

        #expect(assignment.isComplete)
    }

    @Test("completing something not in the assignment does nothing")
    func unrelatedCompletionIsIgnored() {
        var assignment = Assignment(
            title: "Test", approaches: [ApproachKey(signalID: "1", leg: 0)]
        )
        assignment.markComplete(ApproachKey(signalID: "99", leg: 3))

        #expect(assignment.completedApproaches.isEmpty)
        #expect(!assignment.isComplete)
    }

    @Test("an assignment round-trips through JSON")
    func roundTripsThroughJSON() throws {
        let assignment = Assignment(
            title: "Corridor sweep",
            // Whole milliseconds, which is the precision the store keeps and
            // the precision sighting timestamps actually carry.
            createdAt: Date(timeIntervalSince1970: 1_786_460_419.291),
            dueDate: Date(timeIntervalSince1970: 1_800_000_000),
            approaches: [ApproachKey(signalID: "28", leg: 0, approachID: "SIG_077-1")],
            completedApproaches: [ApproachKey(signalID: "28", leg: 0, approachID: "SIG_077-1")],
            notes: "Check the oak"
        )

        let encoder = SSOSSCoding.makeEncoder()
        let decoder = SSOSSCoding.makeDecoder()

        let decoded = try decoder.decode(
            Assignment.self, from: try encoder.encode(assignment)
        )
        #expect(decoded == assignment)
    }
}

@Suite("Date encoding")
struct CodingTests {

    /// Sighting timestamps carry milliseconds — the image filenames are built
    /// from them — so persistence has to keep that. Plain `.iso8601` writes
    /// whole seconds and would silently round every observation on the way to
    /// disk, which can reorder two made within the same second.
    @Test("milliseconds survive a round trip")
    func millisecondsSurvive() throws {
        let original = Date(timeIntervalSince1970: 1_786_460_419.291)

        let data = try SSOSSCoding.makeEncoder().encode([original])
        let decoded = try SSOSSCoding.makeDecoder().decode([Date].self, from: data)

        #expect(decoded[0] == original)
        #expect(String(data: data, encoding: .utf8)?.contains(".291") == true)
    }

    /// Anything written before milliseconds were kept must still read.
    @Test("whole-second timestamps still decode")
    func wholeSecondsStillDecode() throws {
        let json = Data(#"["2026-08-11T15:00:19Z"]"#.utf8)
        let decoded = try SSOSSCoding.makeDecoder().decode([Date].self, from: json)
        #expect(decoded[0] == Date(timeIntervalSince1970: 1_786_460_419))
    }

    @Test("a nonsense date is an error, not a silent zero")
    func nonsenseDateThrows() {
        let json = Data(#"["not a date"]"#.utf8)
        #expect(throws: DecodingError.self) {
            _ = try SSOSSCoding.makeDecoder().decode([Date].self, from: json)
        }
    }

    /// Sub-millisecond precision is deliberately not kept. Recording it would
    /// imply a precision neither the GPS nor the video has.
    @Test("precision is milliseconds, and no finer")
    func precisionIsMilliseconds() throws {
        let original = Date(timeIntervalSince1970: 1_786_460_419.2914567)

        let data = try SSOSSCoding.makeEncoder().encode([original])
        let decoded = try SSOSSCoding.makeDecoder().decode([Date].self, from: data)

        #expect(decoded[0] != original)
        #expect(abs(decoded[0].timeIntervalSince(original)) < 0.001)
    }
}

@Suite("Observation durability")
struct ObservationDurabilityTests {

    /// The point of the whole feature: the finding outlives its evidence.
    @Test("an observation survives its photo and its recording")
    func observationOutlivesEvidence() throws {
        let feed = try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip"))
        let intersections = GTSSAdapter.intersections(from: feed)
        let spec = try #require(intersections.first { $0.idNum == 2 })
        let key = spec.key(leg: .northbound)

        let observation = Observation(
            approach: key,
            status: .obstructed,
            observedAt: Date(timeIntervalSince1970: 1_786_460_419),
            recordingID: UUID(),
            imageFileName: "2.0-California Blvd-Ygnacio Valley Road-325-1786460419.291.jpg",
            streetNames: spec.streetNames,
            legName: LegIndex.northbound.name,
            signalNumber: spec.idNum,
            sightDistanceFeet: 325,
            postedSpeedMph: 35
        )

        // Everything the record needs is carried on it, so a summary built with
        // no feed and no file still reads correctly.
        let orphaned = ApproachInventory.summaries(
            intersections: intersections,
            observations: [observation],
            imageExists: { _ in false }
        )
        let summary = try #require(orphaned.first { $0.key.matches(key) })

        #expect(summary.latestStatus == .obstructed)
        #expect(summary.lastObservedAt == observation.observedAt)
        #expect(!summary.hasImage)
        #expect(summary.obstructedCount == 1)

        // And the record itself still describes what was seen.
        #expect(observation.streetsDescription == "California Blvd & Ygnacio Valley Road")
        #expect(observation.legName == "NB")
        #expect(observation.sightDistanceFeet == 325)
    }

    /// Correcting a call must not read as a second look. The obstruction rate
    /// feeds the priority ranking, so a mis-swipe that became "one clear, one
    /// obstructed" would leave the approach permanently at 50%.
    @Test("a correction replaces the call without adding a check")
    func correctionDoesNotAddACheck() throws {
        let feed = try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip"))
        let intersections = GTSSAdapter.intersections(from: feed)
        let key = try #require(intersections.first { $0.idNum == 2 }).key(leg: .northbound)

        let observed = Date(timeIntervalSince1970: 1_786_460_419.291)
        let mistake = Observation(approach: key, status: .clear, observedAt: observed)
        let corrected = mistake.amended(to: .obstructed)

        #expect(corrected.id == mistake.id, "same record")
        #expect(corrected.observedAt == observed, "the drive did not move")
        #expect(corrected.status == .obstructed)
        #expect(corrected.wasAmended)
        #expect(mistake.amendedAt == nil, "the original value is untouched")

        let summaries = ApproachInventory.summaries(
            intersections: intersections, observations: [corrected]
        )
        let summary = try #require(summaries.first { $0.key.matches(key) })

        #expect(summary.observationCount == 1, "one look, not two")
        #expect(summary.obstructedCount == 1)
        #expect(summary.obstructionRate == 1.0, "not 0.5")
    }

    @Test("a correction round-trips through JSON")
    func correctionRoundTrips() throws {
        let original = Observation(
            approach: ApproachKey(signalID: "2", leg: 0),
            status: .clear,
            observedAt: Date(timeIntervalSince1970: 1_786_460_419.291)
        )
        let corrected = original.amended(
            to: .unknown, at: Date(timeIntervalSince1970: 1_786_470_000.5)
        )

        let data = try SSOSSCoding.makeEncoder().encode(corrected)
        let decoded = try SSOSSCoding.makeDecoder().decode(Observation.self, from: data)

        #expect(decoded == corrected)
        #expect(decoded.amendedAt != nil)
    }

    /// Records written before corrections existed have no `amendedAt`.
    @Test("an observation without amendedAt still decodes")
    func legacyObservationDecodes() throws {
        let json = Data("""
        {
          "id": "8E3D1F60-0E4C-4B6E-9F2A-1B0C9D5E7A31",
          "approach": {"signalID": "2", "leg": 0},
          "status": "clear",
          "observedAt": "2026-08-11T15:00:19.291Z",
          "reviewedAt": "2026-08-11T16:00:00.000Z",
          "streetNames": [], "legName": "NB",
          "signalNumber": 2, "sightDistanceFeet": 325
        }
        """.utf8)

        let decoded = try SSOSSCoding.makeDecoder().decode(Observation.self, from: json)
        #expect(decoded.status == .clear)
        #expect(decoded.amendedAt == nil)
        #expect(!decoded.wasAmended)
    }

    @Test("an observation round-trips through JSON")
    func roundTripsThroughJSON() throws {
        let observation = Observation(
            approach: ApproachKey(signalID: "28", leg: 1, approachID: "SIG_077-2"),
            status: .clear,
            observedAt: Date(timeIntervalSince1970: 1_786_460_419),
            reviewedAt: Date(timeIntervalSince1970: 1_786_470_000),
            recordingID: UUID(),
            imageFileName: "photo.jpg",
            assignmentID: UUID(),
            note: "Branch trimmed",
            streetNames: ["California Blvd", "Newell Ave"],
            legName: "EB",
            signalNumber: 28,
            sightDistanceFeet: 270,
            postedSpeedMph: 30
        )

        let encoder = SSOSSCoding.makeEncoder()
        let decoder = SSOSSCoding.makeDecoder()

        let decoded = try decoder.decode(
            Observation.self, from: try encoder.encode(observation)
        )
        #expect(decoded == observation)
    }

    @Test("history is ordered newest first regardless of insertion order")
    func historyIsOrdered() throws {
        let feed = try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip"))
        let intersections = GTSSAdapter.intersections(from: feed)
        let key = try #require(intersections.first { $0.idNum == 2 }).key(leg: .northbound)

        let day: TimeInterval = 86_400
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let observations = [
            Observation(approach: key, status: .clear, observedAt: base + 2 * day),
            Observation(approach: key, status: .obstructed, observedAt: base),
            Observation(approach: key, status: .unknown, observedAt: base + day),
        ]

        let summaries = ApproachInventory.summaries(
            intersections: intersections, observations: observations
        )
        let summary = try #require(summaries.first { $0.key.matches(key) })

        #expect(summary.latestStatus == .clear, "newest wins, not last inserted")
        #expect(summary.observationCount == 3)
    }
}
