//
//  ClearanceTests.swift
//  SSOSSKitTests
//
//  A crew trims the branch. What the record has to say afterwards.
//

import Testing
import Foundation
@testable import SSOSSKit

@Suite("Clearing an obstruction in the field")
struct ClearanceTests {

    static func walnutCreek() throws -> [IntersectionSpec] {
        let feed = try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip"))
        return GTSSAdapter.intersections(from: feed)
    }

    /// Signal 2's northbound approach, which the fixture gives an agency id.
    static func approach() throws -> (spec: IntersectionSpec, key: ApproachKey) {
        let intersections = try walnutCreek()
        let spec = try #require(intersections.first { $0.idNum == 2 })
        return (spec, spec.key(leg: .northbound))
    }

    static func photoVerdict(
        _ status: TagID, at date: Date, key: ApproachKey
    ) -> Observation {
        Observation(
            approach: key,
            status: status,
            observedAt: date,
            recordingID: UUID(),
            imageFileName: "frame.jpg"
        )
    }

    static func clearance(
        at date: Date, by who: String, key: ApproachKey
    ) -> Observation {
        Observation(
            approach: key,
            status: .clear,
            source: .fieldWork,
            observedAt: date,
            recordedBy: who
        )
    }

    // MARK: - What the fold says afterwards

    @Test("a clearance becomes the approach's current status")
    func clearanceBecomesLatest() throws {
        let (spec, key) = try Self.approach()
        let obstructedOn = Date(timeIntervalSince1970: 1_700_000_000)
        let trimmedOn = obstructedOn.addingTimeInterval(86_400 * 30)

        let summaries = ApproachInventory.summaries(
            intersections: [spec],
            observations: [
                Self.photoVerdict(.obstructed, at: obstructedOn, key: key),
                Self.clearance(at: trimmedOn, by: "Crew", key: key)
            ],
            now: trimmedOn
        )

        let northbound = try #require(summaries.first { $0.key.matches(key) })
        #expect(northbound.latestStatus == .clear)
        #expect(northbound.lastObservedAt == trimmedOn)
    }

    /// The whole reason a clearance is a new record rather than an amendment.
    /// Erasing the obstruction would erase why the crew was ever sent.
    @Test("the obstruction it cleared stays in the history")
    func obstructionSurvives() throws {
        let (spec, key) = try Self.approach()
        let obstructedOn = Date(timeIntervalSince1970: 1_700_000_000)

        let summaries = ApproachInventory.summaries(
            intersections: [spec],
            observations: [
                Self.photoVerdict(.obstructed, at: obstructedOn, key: key),
                Self.clearance(
                    at: obstructedOn.addingTimeInterval(3_600), by: "Crew", key: key
                )
            ],
            now: obstructedOn.addingTimeInterval(7_200)
        )

        let northbound = try #require(summaries.first { $0.key.matches(key) })
        #expect(northbound.observationCount == 2)
        #expect(northbound.obstructedCount == 1, "the obstruction is still counted")
        #expect(northbound.obstructionRate == 0.5)
    }

    /// Backdating is allowed, and must not rewrite what a later photograph
    /// showed. A picture taken after the trim is the better evidence.
    @Test("a backdated clearance does not override a later photo")
    func backdatedClearanceLoses() throws {
        let (spec, key) = try Self.approach()
        let trimmedOn = Date(timeIntervalSince1970: 1_700_000_000)
        let photographedOn = trimmedOn.addingTimeInterval(86_400)

        let summaries = ApproachInventory.summaries(
            intersections: [spec],
            observations: [
                Self.clearance(at: trimmedOn, by: "Crew", key: key),
                Self.photoVerdict(.obstructed, at: photographedOn, key: key)
            ],
            now: photographedOn
        )

        let northbound = try #require(summaries.first { $0.key.matches(key) })
        #expect(northbound.latestStatus == .obstructed)
    }

    /// A crew clears one direction. The other three are untouched, which is why
    /// the button lives in an approach's card rather than the junction header.
    @Test("clearing one approach says nothing about the others")
    func clearanceIsPerApproach() throws {
        let (spec, key) = try Self.approach()
        let when = Date(timeIntervalSince1970: 1_700_000_000)

        let summaries = ApproachInventory.summaries(
            intersections: [spec],
            observations: [Self.clearance(at: when, by: "Crew", key: key)],
            now: when
        )

        let others = summaries.filter { !$0.key.matches(key) }
        #expect(others.count == 3)
        #expect(others.allSatisfy { $0.latestStatus == nil })
    }

    // MARK: - The record itself

    @Test("a clearance carries who did it and no photo")
    func clearanceCarriesAttribution() throws {
        let (_, key) = try Self.approach()
        let observation = Self.clearance(
            at: Date(timeIntervalSince1970: 1_700_000_000), by: "Crew 3", key: key
        )

        #expect(observation.isFieldWork)
        #expect(observation.recordedBy == "Crew 3")
        #expect(observation.recordingID == nil)
        #expect(observation.imageFileName == nil)
    }

    @Test("it survives a round trip through the store's encoding")
    func clearanceRoundTrips() throws {
        let (_, key) = try Self.approach()
        var original = Self.clearance(
            at: Date(timeIntervalSince1970: 1_700_000_000), by: "Crew", key: key
        )
        original.note = "Trimmed oak on the SE corner"
        // The wire format keeps milliseconds; `Date()` carries more precision
        // than that, so a default `reviewedAt` would never compare equal.
        original.reviewedAt = original.observedAt

        let data = try SSOSSCoding.makeEncoder().encode([original])
        let decoded = try SSOSSCoding.makeDecoder().decode([Observation].self, from: data)

        #expect(decoded == [original])
        #expect(decoded.first?.source == .fieldWork)
        #expect(decoded.first?.note == "Trimmed oak on the SE corner")
    }

    /// The migration guarantee. An `observations.json` written before field work
    /// existed has no `source` key, and every record in it was a photo verdict.
    @Test("a record written before this existed decodes as a photo verdict")
    func oldRecordsAreStillPhotos() throws {
        let json = """
        [{
          "id": "6B29FC40-CA47-1067-B31D-00DD010662DA",
          "status": "obstructed",
          "observedAt": "2026-01-02T03:04:05.000Z",
          "reviewedAt": "2026-01-02T03:04:05.000Z"
        }]
        """

        let decoded = try SSOSSCoding.makeDecoder()
            .decode([Observation].self, from: Data(json.utf8))

        let observation = try #require(decoded.first)
        #expect(observation.source == .photo)
        #expect(!observation.isFieldWork)
        #expect(observation.recordedBy == nil)
    }

    // MARK: - Which tag it writes

    @Test("the default scheme clears to Clear")
    func defaultSchemeClearsToClear() throws {
        let tag = try #require(TagSchemes.defaultSightDistance.clearedTag)
        #expect(tag.id == .clear)
        #expect(tag.role == .ok)
    }

    /// A renamed taxonomy must still be able to say an obstruction was cleared,
    /// so the fallback is by role rather than by id.
    @Test("a scheme with no Clear tag falls back to its first fine tag")
    func fallsBackByRole() throws {
        var scheme = TagSchemes.defaultSightDistance
        scheme.tags = [
            Tag(id: "blocked", label: "Blocked", symbolName: "eye.slash",
                color: .red, role: .problem),
            Tag(id: "good", label: "Good", symbolName: "eye",
                color: .green, role: .ok)
        ]

        let tag = try #require(scheme.clearedTag)
        #expect(tag.id == "good")
    }

    @Test("a retired Clear tag is not offered")
    func retiredClearIsSkipped() throws {
        var scheme = TagSchemes.defaultSightDistance
        scheme.tags = scheme.tags.map { tag in
            guard tag.id == .clear else { return tag }
            var retired = tag
            retired.isRetired = true
            return retired
        }
        scheme.tags.append(
            Tag(id: "fine", label: "Fine", symbolName: "eye", color: .green, role: .ok)
        )

        #expect(scheme.clearedTag?.id == "fine")
    }

    /// A purely descriptive taxonomy with nothing meaning "fine" is legitimate.
    /// The action simply cannot be offered, which the UI checks for.
    @Test("a scheme with no fine tag offers nothing to clear to")
    func noOkTagMeansNoClearance() throws {
        var scheme = TagSchemes.defaultSightDistance
        scheme.tags = [
            Tag(id: "blocked", label: "Blocked", symbolName: "eye.slash",
                color: .red, role: .problem)
        ]

        #expect(scheme.clearedTag == nil)
    }
}
