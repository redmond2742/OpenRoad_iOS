//
//  TaggingTests.swift
//  SSOSSKitTests
//

import Testing
import Foundation
@testable import SSOSSKit

/// `Testing` exports its own `Tag` (the one behind `@Test(.tags(…))`), so a bare
/// `Tag` is ambiguous in any test file. Pin it to ours for this file.
private typealias Tag = SSOSSKit.Tag

@Suite("Tag defaults reproduce the old statuses")
struct TagDefaultsTests {

    /// The whole compatibility argument in one test. If any of these drift, an
    /// existing user's history stops resolving or their reviewer changes shape
    /// under them on upgrade.
    @Test("the sight-distance scheme is the old ApproachStatus, exactly")
    func sightDistanceMatchesLegacy() {
        let scheme = TagSchemes.defaultSightDistance

        // Ids are the old raw values — this is what makes migration a no-op.
        #expect(scheme.tags.map(\.id) == [.clear, .obstructed, .unknown])
        #expect(scheme.tags.map(\.id.rawValue) == ["clear", "obstructed", "unknown"])

        // Labels and symbols copied from the enum that used to own them.
        #expect(scheme.tags.map(\.label) == ["Clear", "Obstructed", "Unknown"])
        #expect(scheme.tags.map(\.symbolName) == [
            "checkmark.circle.fill", "eye.slash.fill", "questionmark.circle.fill"
        ])

        #expect(scheme.tags.map(\.role) == [.ok, .problem, .indeterminate])

        // Right is clear, left is obstructed, nothing vertical — as shipped.
        #expect(scheme.swipeRight == .clear)
        #expect(scheme.swipeLeft == .obstructed)
        #expect(scheme.swipeUp == nil)
        #expect(scheme.swipeDown == nil)

        // The reviewer's button order, which is not the tag order.
        #expect(scheme.buttonTagIDs == [.obstructed, .unknown, .clear])
    }

    @Test("every default scheme is valid and can commit")
    func defaultsAreValid() {
        for scheme in TagSchemes.default.all {
            #expect(scheme.validate().isEmpty, "\(scheme.kind) should have no issues")
            #expect(scheme.canCommit)
        }
    }

    @Test("pavement and asset schemes name a problem tag")
    func problemLabels() {
        #expect(TagSchemes.defaultAsset.problemLabel == "Damaged")
        #expect(TagSchemes.defaultPavement.problemLabel == "Confirmed rough")
        #expect(TagSchemes.defaultSightDistance.problemLabel == "Obstructed")
    }

    @Test("the subscript reaches the same scheme it sets")
    func subscriptRoundTrips() {
        var schemes = TagSchemes.default
        for kind in PhotoKind.allCases {
            #expect(schemes[kind].kind == kind)
        }

        schemes[.pavement].isEnabled = false
        #expect(schemes.pavement.isEnabled == false)
        #expect(schemes[.pavement].isEnabled == false)
        #expect(schemes.sightDistance.isEnabled == true)
    }
}

@Suite("Tag lookup and roles")
struct TagLookupTests {

    /// Retiring a tag must not move any score. The role has to keep resolving,
    /// which is why retirement is a flag and not a deletion.
    @Test("a retired tag still resolves, and keeps its role")
    func retiredTagStillResolves() {
        var scheme = TagSchemes.defaultSightDistance
        scheme.swipeLeft = nil                       // unbind first, or it is an error
        scheme.buttonTagIDs = [.unknown, .clear]
        scheme.tags[1].isRetired = true              // obstructed

        #expect(scheme.tag(for: .obstructed)?.label == "Obstructed")
        #expect(scheme.role(of: .obstructed) == .problem)

        // But it is gone from anywhere a person could pick it.
        #expect(!scheme.activeTags.contains { $0.id == .obstructed })
        #expect(!scheme.buttonTags.contains { $0.id == .obstructed })

        // Nothing is broken — but retiring the only problem tag means no *future*
        // observation can raise a priority, which is worth saying out loud.
        #expect(scheme.isValid)
        #expect(scheme.validate().contains {
            $0.severity == .warning && $0.message.contains("problem")
        })
    }

    @Test("an unknown tag id counts neither way")
    func unknownIDIsIndeterminate() {
        let scheme = TagSchemes.defaultSightDistance
        #expect(scheme.role(of: "no-such-tag") == .indeterminate)
        #expect(scheme.role(of: nil) == .indeterminate)
        #expect(scheme.tag(for: "no-such-tag") == nil)
    }

    @Test("buttonTags skips ids that no longer resolve")
    func buttonTagsSkipsMissing() {
        var scheme = TagSchemes.defaultSightDistance
        scheme.buttonTagIDs = [.clear, "deleted-tag", .unknown]
        #expect(scheme.buttonTags.map(\.id) == [.clear, .unknown])
    }
}

@Suite("Tag scheme validation")
struct TagSchemeValidationTests {

    private func errors(_ scheme: TagScheme) -> [String] {
        scheme.validate().filter { $0.severity == .error }.map(\.message)
    }

    private func warnings(_ scheme: TagScheme) -> [String] {
        scheme.validate().filter { $0.severity == .warning }.map(\.message)
    }

    /// The rule the feature request implies: a gesture may be bound to nothing,
    /// but not *everything* may be bound to nothing.
    @Test("a scheme with no gesture and no button is rejected")
    func uncommittableIsAnError() {
        var scheme = TagSchemes.defaultSightDistance
        scheme.swipeLeft = nil
        scheme.swipeRight = nil
        scheme.swipeUp = nil
        scheme.swipeDown = nil
        scheme.buttonTagIDs = []

        #expect(!scheme.canCommit)
        #expect(!scheme.isValid)
        #expect(errors(scheme).contains { $0.contains("Nothing can be tagged") })
    }

    @Test("one bound gesture is enough")
    func oneGestureSuffices() {
        var scheme = TagSchemes.defaultSightDistance
        scheme.swipeLeft = nil
        scheme.buttonTagIDs = []

        #expect(scheme.canCommit)
        #expect(scheme.isValid)
    }

    @Test("one button with no gestures at all is enough")
    func oneButtonSuffices() {
        var scheme = TagSchemes.defaultSightDistance
        scheme.swipeLeft = nil
        scheme.swipeRight = nil
        scheme.buttonTagIDs = [.unknown]

        #expect(scheme.canCommit)
        #expect(scheme.isValid)
    }

    @Test("binding a gesture to a tag that does not exist is an error")
    func danglingGestureBinding() {
        var scheme = TagSchemes.defaultSightDistance
        scheme.swipeUp = "ghost"
        #expect(errors(scheme).contains { $0.contains("Swipe up") })
    }

    /// Bound-but-retired is the nastiest case: it looks configured in the editor
    /// and does nothing in the reviewer.
    @Test("binding a gesture to a retired tag is an error")
    func retiredGestureBinding() {
        var scheme = TagSchemes.defaultSightDistance
        scheme.tags[0].isRetired = true       // clear, still on swipeRight
        #expect(errors(scheme).contains { $0.contains("retired") })
    }

    @Test("a retired tag left on a button is an error")
    func retiredButtonBinding() {
        var scheme = TagSchemes.defaultSightDistance
        scheme.swipeRight = nil
        scheme.tags[0].isRetired = true       // clear, still in buttonTagIDs
        #expect(errors(scheme).contains { $0.contains("cannot be a button") })
    }

    @Test("duplicate ids are an error")
    func duplicateIDs() {
        var scheme = TagSchemes.defaultSightDistance
        scheme.tags.append(
            Tag(id: .clear, label: "Clear again", symbolName: "circle", color: .blue, role: .ok)
        )
        #expect(errors(scheme).contains { $0.contains("share the id") })
    }

    @Test("an empty tag list is an error")
    func emptyTagsRejected() {
        let scheme = TagScheme(kind: .asset, tags: [])
        #expect(errors(scheme).contains { $0.contains("at least one tag") })
    }

    @Test("a blank label is an error")
    func blankLabelRejected() {
        var scheme = TagSchemes.defaultSightDistance
        scheme.tags[0].label = "   "
        #expect(errors(scheme).contains { $0.contains("no name") })
    }

    @Test("an id with unusable characters is an error")
    func malformedIDRejected() {
        let scheme = TagScheme(
            kind: .asset,
            tags: [Tag(id: "has spaces/slashes", label: "Bad", symbolName: "circle",
                       color: .grey, role: .ok)],
            buttonTagIDs: ["has spaces/slashes"]
        )
        #expect(errors(scheme).contains { $0.contains("not a usable tag id") })
    }

    /// Warned, not forbidden: a descriptive taxonomy with no "bad" answer is a
    /// legitimate thing to build, it just flattens the priority ranking.
    @Test("no problem tag on sight distance warns but does not block")
    func noProblemTagWarns() {
        var scheme = TagSchemes.defaultSightDistance
        scheme.tags[1].role = .indeterminate        // obstructed → inconclusive

        #expect(scheme.isValid)
        #expect(warnings(scheme).contains { $0.contains("no tag is marked as a problem")
            || $0.contains("No tag is marked as a problem") })
    }

    @Test("the same tag on both swipe directions warns")
    func sameTagBothDirectionsWarns() {
        var scheme = TagSchemes.defaultSightDistance
        scheme.swipeLeft = .clear
        #expect(scheme.isValid)
        #expect(warnings(scheme).contains { $0.contains("same tag") })
    }

    @Test("a tag reachable only from the viewer warns")
    func unreachableTagWarns() {
        var scheme = TagSchemes.defaultSightDistance
        scheme.buttonTagIDs = [.clear, .obstructed]      // unknown now unreachable
        #expect(scheme.isValid)
        #expect(warnings(scheme).contains { $0.contains("Unknown") })
    }
}

@Suite("Tag persistence")
struct TagCodingTests {

    /// A bare string, not an object. This is the property that lets an
    /// `observations.json` written before tags existed decode unchanged.
    @Test("a tag id encodes as a plain string")
    func tagIDIsASingleValue() throws {
        let data = try JSONEncoder().encode(["status": TagID.obstructed])
        let json = String(decoding: data, as: UTF8.self)
        #expect(json == #"{"status":"obstructed"}"#)

        let back = try JSONDecoder().decode([String: TagID].self, from: data)
        #expect(back["status"] == .obstructed)
    }

    @Test("schemes survive a round trip")
    func schemesRoundTrip() throws {
        var original = TagSchemes.default
        original.pavement.isEnabled = false
        original.asset.swipeUp = "missing"
        original.sightDistance.tags[1].label = "Blocked"

        let data = try JSONEncoder().encode(original)
        let back = try JSONDecoder().decode(TagSchemes.self, from: data)

        #expect(back == original)
        #expect(back.pavement.isEnabled == false)
        #expect(back.asset.swipeUp == "missing")
        #expect(back.sightDistance.tags[1].label == "Blocked")
        // The id is untouched by the rename — the point of the whole design.
        #expect(back.sightDistance.tags[1].id == .obstructed)
    }

    /// The `AppSettings` discipline: one missing member must not fail the decode.
    @Test("a payload missing a scheme falls back to that scheme's default")
    func missingSchemeDefaults() throws {
        let json = #"{"sightDistance":{"kind":"sightDistance","tags":[],"buttonTagIDs":[],"isEnabled":true}}"#
        let back = try JSONDecoder().decode(TagSchemes.self, from: Data(json.utf8))

        #expect(back.pavement == TagSchemes.defaultPavement)
        #expect(back.asset == TagSchemes.defaultAsset)
        #expect(back.sightDistance.tags.isEmpty)
    }

    @Test("unknown keys are ignored rather than fatal")
    func unknownKeysTolerated() throws {
        let json = """
        {"kind":"asset","tags":[{"id":"present","label":"Present","symbolName":"circle",
        "color":"green","role":"ok","isRetired":false,"futureField":42}],
        "buttonTagIDs":["present"],"isEnabled":true,"somethingNew":"ignored"}
        """
        let scheme = try JSONDecoder().decode(TagScheme.self, from: Data(json.utf8))
        #expect(scheme.tags.count == 1)
        #expect(scheme.tags[0].id == "present")
        #expect(scheme.isValid)
    }

    @Test("a tag missing its presentation fields still decodes")
    func tagFieldsAreOptional() throws {
        let json = #"{"id":"partial","label":"Partial"}"#
        let tag = try JSONDecoder().decode(Tag.self, from: Data(json.utf8))
        #expect(tag.id == "partial")
        #expect(tag.color == .grey)
        #expect(tag.role == .indeterminate)
        #expect(tag.isRetired == false)
    }
}

@Suite("Tag id slugs")
struct TagSlugTests {

    @Test("labels become usable ids")
    func slugsAreWellFormed() {
        #expect(TagID.slug(from: "Confirmed rough") == "confirmed-rough")
        #expect(TagID.slug(from: "Speed hump / crossing") == "speed-hump-crossing")
        #expect(TagID.slug(from: "Faded") == "faded")
        #expect(TagID.slug(from: "left-turn arrow") == "left-turn-arrow")
        #expect(TagID.slug(from: "  padded  ") == "padded")

        for label in ["Confirmed rough", "Speed hump / crossing", "!!!", "café ☕️"] {
            #expect(TagID.slug(from: label).isWellFormed, "\(label) produced an unusable id")
        }
    }

    @Test("an unusable label still produces an id")
    func slugNeverEmpty() {
        #expect(TagID.slug(from: "///") == "tag")
        #expect(TagID.slug(from: "") == "tag")
    }

    @Test("collisions get a suffix")
    func slugsAvoidCollisions() {
        #expect(TagID.slug(from: "Damaged", avoiding: ["damaged"]) == "damaged-2")
        #expect(TagID.slug(from: "Damaged", avoiding: ["damaged", "damaged-2"]) == "damaged-3")
    }
}

@Suite("Observation compatibility")
struct ObservationTaggingCodingTests {

    static func walnutCreek() throws -> [IntersectionSpec] {
        let feed = try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip"))
        return GTSSAdapter.intersections(from: feed)
    }

    /// The upgrade path. This is a literal `observations.json` record as written
    /// by a build that had no idea tags would ever exist: `status` is a bare
    /// string, `approach` is present, and there is no `kind` or `subjectID`.
    @Test("an observation written before tags existed still decodes")
    func legacyObservationDecodes() throws {
        let json = """
        {
          "id": "6C3D1E52-0F4A-4B77-9E21-2A9C4D5E6F70",
          "approach": { "signalID": "23", "leg": 0, "approachID": "SIG_023-1" },
          "status": "obstructed",
          "observedAt": "2026-08-11T15:00:19.291Z",
          "reviewedAt": "2026-08-11T15:04:02.000Z",
          "streetNames": ["Ygnacio Valley Road", "Civic Drive"],
          "legName": "NB",
          "signalNumber": 23,
          "sightDistanceFeet": 460
        }
        """

        let observation = try SSOSSCoding.makeDecoder()
            .decode(Observation.self, from: Data(json.utf8))

        #expect(observation.status == .obstructed)
        #expect(observation.approach?.signalID == "23")
        #expect(observation.kind == .sightDistance, "absent kind must default")
        #expect(observation.subjectID == nil)
        #expect(observation.signalNumber == 23)
        #expect(observation.postedSpeedMph == nil)
    }

    /// Protects the downgrade path: an older build must still be able to read
    /// what a newer one wrote, which needs `status` to stay a bare string.
    @Test("re-encoding keeps status a plain string")
    func statusStaysAPlainString() throws {
        let observation = Observation(
            approach: ApproachKey(signalID: "23", leg: 0),
            status: .obstructed,
            observedAt: Date(timeIntervalSince1970: 1_786_460_409)
        )

        let data = try SSOSSCoding.makeEncoder(prettyPrinted: false).encode(observation)
        let json = String(decoding: data, as: UTF8.self)

        #expect(json.contains(#""status":"obstructed""#))
        #expect(!json.contains(#""status":{"#), "must not become an object")
    }

    @Test("a pavement observation omits the approach entirely")
    func pavementObservationOmitsApproach() throws {
        let observation = Observation(
            approach: nil,
            status: "confirmed",
            kind: .pavement,
            subjectID: "12.345",
            observedAt: Date(timeIntervalSince1970: 1_786_460_409),
            recordingID: UUID(),
            imageFileName: "rough-severe-12.345.jpg"
        )

        let coder = SSOSSCoding.makeEncoder(prettyPrinted: false)
        let json = String(decoding: try coder.encode(observation), as: UTF8.self)
        #expect(!json.contains("\"approach\""), "no approach key should be written")

        let back = try SSOSSCoding.makeDecoder()
            .decode(Observation.self, from: try coder.encode(observation))
        #expect(back.approach == nil)
        #expect(back.kind == .pavement)
        #expect(back.subjectID == "12.345")
        #expect(back.status == "confirmed")
    }
}

@Suite("Roles drive the ranking")
struct TagRoleRankingTests {

    static func walnutCreek() throws -> [IntersectionSpec] {
        let feed = try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip"))
        return GTSSAdapter.intersections(from: feed)
    }

    /// Same history, two schemes. What counts against an approach is the tag's
    /// role, not its spelling — so relabelling is free and re-roling is not.
    @Test("the problem role decides the obstruction count, not the tag name")
    func roleNotNameDecidesCount() throws {
        let intersections = try Self.walnutCreek()
        let signal2 = try #require(intersections.first { $0.idNum == 2 })
        let key = signal2.key(leg: .northbound)
        let day: TimeInterval = 86_400

        let observations = [
            Observation(approach: key, status: .obstructed,
                        observedAt: Date(timeIntervalSince1970: 1_000_000)),
            Observation(approach: key, status: .clear,
                        observedAt: Date(timeIntervalSince1970: 1_000_000 + day)),
            Observation(approach: key, status: .obstructed,
                        observedAt: Date(timeIntervalSince1970: 1_000_000 + 2 * day)),
        ]

        // Default scheme: reproduces exactly what ApproachTests already asserts.
        let byDefault = try #require(
            ApproachInventory.summaries(intersections: intersections, observations: observations)
                .first { $0.key.matches(key) }
        )
        #expect(byDefault.obstructedCount == 2)
        #expect(byDefault.obstructionRate == 2.0 / 3.0)

        // Same data, but "obstructed" now means nothing in particular.
        var demoted = TagSchemes.defaultSightDistance
        demoted.tags[1].role = .indeterminate

        let byDemoted = try #require(
            ApproachInventory.summaries(
                intersections: intersections, observations: observations, scheme: demoted
            ).first { $0.key.matches(key) }
        )

        #expect(byDemoted.observationCount == 3, "still three looks")
        #expect(byDemoted.obstructedCount == 0)
        #expect(byDemoted.priority.history < byDefault.priority.history)
    }

    /// The bug this filter exists to stop. A CSV asset's key is built from its
    /// name, so an asset named the same as a signal's id produces a key that
    /// matches a real approach. Its judgement must not land there.
    @Test("an asset observation never lands on a signal approach")
    func assetObservationsAreIgnored() throws {
        let intersections = try Self.walnutCreek()
        let signal2 = try #require(intersections.first { $0.idNum == 2 })
        let key = signal2.key(leg: .northbound)

        // Deliberately built with a key that *does* match a real approach.
        let asset = Observation(
            approach: key,
            status: "damaged",
            kind: .asset,
            subjectID: "Stop sign NB at Elm",
            observedAt: Date(timeIntervalSince1970: 1_000_000)
        )

        let summary = try #require(
            ApproachInventory.summaries(intersections: intersections, observations: [asset])
                .first { $0.key.matches(key) }
        )

        #expect(summary.observationCount == 0, "an asset is not a check of this approach")
        #expect(summary.obstructedCount == 0)
        #expect(summary.latestStatus == nil)
    }

    @Test("the scheme's problem tag names the priority reason")
    func problemLabelReachesTheReasons() throws {
        let model = PriorityModel(problemLabel: "Damaged")
        let reasons = model.reasons(
            sightDistanceFeet: 200,
            observationCount: 2,
            obstructedCount: 2,
            lastObservedAt: Date(),
            now: Date()
        )
        #expect(reasons.contains("Damaged every time (2 of 2)"))

        // And the default still reads as it always did.
        let legacy = PriorityModel().reasons(
            sightDistanceFeet: 200, observationCount: 2, obstructedCount: 2,
            lastObservedAt: Date(), now: Date()
        )
        #expect(legacy.contains("Obstructed every time (2 of 2)"))
    }

    /// The scheme supplies the label without the caller having to thread it.
    @Test("summaries pick the problem label up from the scheme")
    func summariesAdoptTheSchemeLabel() throws {
        let intersections = try Self.walnutCreek()
        let signal2 = try #require(intersections.first { $0.idNum == 2 })
        let key = signal2.key(leg: .northbound)

        var renamed = TagSchemes.defaultSightDistance
        renamed.tags[1].label = "Blocked"

        let summary = try #require(
            ApproachInventory.summaries(
                intersections: intersections,
                observations: [
                    Observation(approach: key, status: .obstructed,
                                observedAt: Date(timeIntervalSince1970: 1_000_000))
                ],
                scheme: renamed
            ).first { $0.key.matches(key) }
        )

        #expect(summary.priority.reasons.contains { $0.contains("Blocked") })
        #expect(!summary.priority.reasons.contains { $0.contains("Obstructed") })
    }
}
