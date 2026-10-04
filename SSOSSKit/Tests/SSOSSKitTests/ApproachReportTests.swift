//
//  ApproachReportTests.swift
//  SSOSSKitTests
//
//  Telling somebody, as a fact kept apart from what was seen.
//

import Testing
import Foundation
@testable import SSOSSKit

@Suite("Reporting an approach")
struct ApproachReportTests {

    static func walnutCreek() throws -> [IntersectionSpec] {
        let feed = try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip"))
        return GTSSAdapter.intersections(from: feed)
    }

    static func approach() throws -> (spec: IntersectionSpec, key: ApproachKey) {
        let intersections = try walnutCreek()
        let spec = try #require(intersections.first { $0.idNum == 2 })
        return (spec, spec.key(leg: .northbound))
    }

    static func verdict(_ status: TagID, at date: Date, key: ApproachKey) -> Observation {
        Observation(
            approach: key, status: status, observedAt: date,
            recordingID: UUID(), imageFileName: "frame.jpg"
        )
    }

    // MARK: - It is not a verdict

    /// The one thing that must never happen: emailing a PDF about a blocked
    /// approach cannot make it stop reading as blocked.
    @Test("reporting does not change what the approach is called")
    func reportingIsNotAVerdict() throws {
        let (spec, key) = try Self.approach()
        let seen = Date(timeIntervalSince1970: 1_700_000_000)

        let summaries = ApproachInventory.summaries(
            intersections: [spec],
            observations: [Self.verdict(.obstructed, at: seen, key: key)],
            reports: [
                ApproachReport(approach: key, reportedAt: seen.addingTimeInterval(86_400))
            ],
            now: seen.addingTimeInterval(172_800)
        )

        let northbound = try #require(summaries.first { $0.key.matches(key) })
        #expect(northbound.latestStatus == .obstructed)
        #expect(northbound.observationCount == 1, "a report is not a check")
        #expect(northbound.obstructedCount == 1)
        #expect(northbound.isReported)
    }

    // MARK: - The backlog

    /// Both halves are necessary. A clear approach needs no letter, and one
    /// already sent does not need another.
    @Test("the backlog is problems nobody has been told about")
    func backlogIsUnreportedProblems() throws {
        let intersections = try Self.walnutCreek()
        let spec = try #require(intersections.first { $0.idNum == 2 })
        let seen = Date(timeIntervalSince1970: 1_700_000_000)

        let blocked = spec.key(leg: .northbound)
        let alsoBlocked = spec.key(leg: .southbound)
        let fine = spec.key(leg: .eastbound)

        let summaries = ApproachInventory.summaries(
            intersections: [spec],
            observations: [
                Self.verdict(.obstructed, at: seen, key: blocked),
                Self.verdict(.obstructed, at: seen, key: alsoBlocked),
                Self.verdict(.clear, at: seen, key: fine),
            ],
            reports: [ApproachReport(approach: alsoBlocked, reportedAt: seen)],
            now: seen
        )

        func summary(_ key: ApproachKey) throws -> ApproachSummary {
            try #require(summaries.first { $0.key.matches(key) })
        }

        #expect(try summary(blocked).needsReporting, "blocked, never sent")
        #expect(try !summary(alsoBlocked).needsReporting, "already sent")
        #expect(try !summary(fine).needsReporting, "nothing to report")
        // An approach nobody has judged is not a backlog item either.
        let unjudged = spec.key(leg: .westbound)
        #expect(try !summary(unjudged).needsReporting)
    }

    @Test("an unreported approach has no report date")
    func unreportedHasNoDate() throws {
        let (spec, key) = try Self.approach()
        let summaries = ApproachInventory.summaries(
            intersections: [spec], observations: [], reports: []
        )
        let northbound = try #require(summaries.first { $0.key.matches(key) })

        #expect(northbound.lastReportedAt == nil)
        #expect(northbound.reportCount == 0)
        #expect(!northbound.isReported)
    }

    @Test("the latest of several reports is the one shown")
    func latestReportWins() throws {
        let (spec, key) = try Self.approach()
        let first = Date(timeIntervalSince1970: 1_700_000_000)
        let second = first.addingTimeInterval(86_400 * 30)

        let summaries = ApproachInventory.summaries(
            intersections: [spec],
            observations: [],
            reports: [
                ApproachReport(approach: key, reportedAt: first),
                ApproachReport(approach: key, reportedAt: second),
            ]
        )

        let northbound = try #require(summaries.first { $0.key.matches(key) })
        #expect(northbound.lastReportedAt == second)
        #expect(northbound.reportCount == 2)
    }

    /// A report written against an agency approach id has to meet a summary
    /// built from a feed that only knows signal and leg — the same filing
    /// problem observations have, and it has to be solved the same way.
    @Test("a report filed under an approach id still finds its leg")
    func reportMatchesByApproachID() throws {
        let (spec, key) = try Self.approach()
        let bare = ApproachKey(signalID: key.signalID, leg: key.leg)
        #expect(key.approachID != nil, "the fixture gives this leg an agency id")

        let summaries = ApproachInventory.summaries(
            intersections: [spec],
            observations: [],
            reports: [ApproachReport(approach: bare, reportedAt: Date())]
        )

        let northbound = try #require(summaries.first { $0.key.matches(key) })
        #expect(northbound.isReported)
    }

    // MARK: - What the document said

    /// The status is copied onto the report so the log says what was sent, even
    /// after somebody re-tags the approach.
    @Test("a report remembers what it reported")
    func reportKeepsItsStatus() throws {
        let (_, key) = try Self.approach()
        let report = ApproachReport(
            approach: key,
            reportedAt: Date(timeIntervalSince1970: 1_700_000_000),
            status: .obstructed,
            documentName: "openroad-photos-2026-09-17.pdf"
        )

        let data = try SSOSSCoding.makeEncoder().encode([report])
        let decoded = try SSOSSCoding.makeDecoder().decode([ApproachReport].self, from: data)

        #expect(decoded == [report])
        #expect(decoded.first?.status == .obstructed)
        #expect(decoded.first?.documentName == "openroad-photos-2026-09-17.pdf")
    }

    @Test("a report written before the optional fields existed still decodes")
    func oldReportsDecode() throws {
        let json = """
        [{
          "id": "6B29FC40-CA47-1067-B31D-00DD010662DA",
          "approach": { "signalID": "2", "leg": 0 },
          "reportedAt": "2026-01-02T03:04:05.000Z"
        }]
        """

        let report = try #require(
            try SSOSSCoding.makeDecoder()
                .decode([ApproachReport].self, from: Data(json.utf8)).first
        )
        #expect(report.status == nil)
        #expect(report.documentName == nil)
        #expect(report.approach.signalID == "2")
    }
}
