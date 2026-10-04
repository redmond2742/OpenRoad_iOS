//
//  ApproachTests.swift
//  SSOSSKitTests
//

import Testing
import Foundation
@testable import SSOSSKit

@Suite("Approach identity")
struct ApproachKeyTests {

    static func walnutCreek() throws -> [IntersectionSpec] {
        let feed = try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip"))
        return GTSSAdapter.intersections(from: feed)
    }

    /// The trap this whole design is shaped around. Approach `SIG_077-1` belongs
    /// to signal 28 — the prefix is not a signal id. Anything that split the
    /// string to find the signal would file this approach under signal 77.
    @Test("an approach id is never parsed to infer its signal")
    func approachIDIsOpaque() throws {
        let intersections = try Self.walnutCreek()

        let owner = try #require(
            intersections.first { $0.approachIDs.contains("SIG_077-1") },
            "the fixture should contain approach SIG_077-1"
        )
        #expect(owner.idNum == 28, "SIG_077-1 belongs to signal 28, not 77")

        let leg = try #require(owner.approachIDs.firstIndex(of: "SIG_077-1"))
        let key = owner.key(leg: try #require(LegIndex(rawValue: leg)))
        #expect(key.signalID == "28")
        #expect(key.approachID == "SIG_077-1")
    }

    @Test("every claimed leg carries the agency's approach id")
    func legsCarryApproachIDs() throws {
        let intersections = try Self.walnutCreek()
        let signal2 = try #require(intersections.first { $0.idNum == 2 })

        #expect(signal2.approachIDs == ["2-1", "2-2", "2-3", "2-4"])
        #expect(signal2.key(leg: .northbound).approachID == "2-1")
    }

    @Test("an unclaimed leg has no approach id and no key")
    func unclaimedLegHasNoID() throws {
        let intersections = try Self.walnutCreek()
        // Signal 41 is a T; its northbound leg does not exist.
        let signal41 = try #require(intersections.first { $0.idNum == 41 })

        #expect(signal41.approachIDs[LegIndex.northbound.rawValue] == nil)
        #expect(!signal41.approachKeys.contains { $0.leg == LegIndex.northbound.rawValue })
        #expect(signal41.approachKeys.count == 3)
    }

    /// A blank posted speed means the approach cannot be analysed, not that it
    /// does not exist. Signal 77's two Newell Ave legs are real corners an
    /// inspector may still be sent to.
    @Test("an approach with no posted speed still exists in the inventory")
    func approachWithoutSpeedStillExists() throws {
        let intersections = try Self.walnutCreek()
        let signal77 = try #require(intersections.first { $0.idNum == 77 })

        let eastbound = LegIndex.eastbound
        #expect(signal77.approachIDs[eastbound.rawValue] == "77-2")
        #expect(signal77.postedSpeed(leg: eastbound) == nil, "the feed leaves it blank")
        #expect(!signal77.hasLeg(eastbound), "so it can never produce a sighting")
        #expect(signal77.hasApproach(eastbound), "but the corner is real")
        #expect(signal77.approachKeys.count == 4)
    }

    @Test("the inventory covers every approach in the feed")
    func inventoryCoversEveryApproach() throws {
        let feed = try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip"))
        let summaries = ApproachInventory.summaries(
            intersections: GTSSAdapter.intersections(from: feed), observations: []
        )
        // Every approach the feed lists, including the three with no speed.
        #expect(summaries.count == feed.approaches.count)
        #expect(summaries.count == 375)
    }

    @Test("keys match on the agency id when both have one")
    func matchesOnAgencyID() {
        let a = ApproachKey(signalID: "28", leg: 0, approachID: "SIG_077-1")
        // Same approach after a re-import that reassigned it to another leg.
        let b = ApproachKey(signalID: "28", leg: 2, approachID: "SIG_077-1")
        #expect(a.matches(b))
    }

    @Test("keys fall back to signal and leg without an agency id")
    func matchesOnSignalAndLeg() {
        let a = ApproachKey(signalID: "7", leg: 1)
        let b = ApproachKey(signalID: "7", leg: 1)
        let c = ApproachKey(signalID: "7", leg: 2)
        #expect(a.matches(b))
        #expect(!a.matches(c))
    }

    @Test("index keys agree with matching")
    func indexKeysAgreeWithMatching() {
        let withID = ApproachKey(signalID: "28", leg: 0, approachID: "SIG_077-1")
        let reassigned = ApproachKey(signalID: "28", leg: 3, approachID: "SIG_077-1")
        let withoutID = ApproachKey(signalID: "7", leg: 1)

        #expect(ApproachInventory.indexKey(withID) == ApproachInventory.indexKey(reassigned))
        #expect(ApproachInventory.indexKey(withID) != ApproachInventory.indexKey(withoutID))
    }

    /// The index has to agree with `matches`, which falls back to signal and
    /// leg whenever either side lacks an agency id. Filing under only the
    /// preferred form loses exactly those pairs.
    @Test("a key is filed under every form it can be found by")
    func keysAreFiledUnderEveryForm() {
        let full = ApproachKey(signalID: "23", leg: 0, approachID: "23-1")
        let partial = ApproachKey(signalID: "23", leg: 0)

        #expect(full.matches(partial), "these are the same approach")

        let fullForms = Set(ApproachInventory.indexKeys(full))
        let partialForms = Set(ApproachInventory.indexKeys(partial))
        #expect(!fullForms.isDisjoint(with: partialForms), "so their forms must overlap")
    }

    @Test("a sighting resolves to its approach")
    func sightingResolvesToApproach() throws {
        let feed = try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip"))
        let engine = SightingEngine(intersections: GTSSAdapter.intersections(from: feed))
        let track = try GPXTrack.read(data: try fixtureData("drive.gpx"))

        let sighting = try #require(engine.sightings(for: track).first { $0.objectID == 2 })
        #expect(sighting.approachID == "2-1", "NB leg of signal 2")

        let key = try #require(sighting.approachKey(signalID: "2"))
        #expect(key.leg == LegIndex.northbound.rawValue)
    }
}

@Suite("Priority model")
struct PriorityModelTests {

    let model = PriorityModel()
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func score(
        speedFeet: Double = 325, observed: Int = 0, obstructed: Int = 0,
        daysAgo: Double? = nil, drivenDaysAgo: Double? = nil
    ) -> PriorityScore {
        model.score(
            sightDistanceFeet: speedFeet,
            observationCount: observed,
            obstructedCount: obstructed,
            lastObservedAt: daysAgo.map { now.addingTimeInterval(-$0 * 86_400) },
            lastDrivenAt: drivenDaysAgo.map { now.addingTimeInterval(-$0 * 86_400) },
            now: now
        )
    }

    // The tests assert relations rather than magic numbers: the weights are
    // meant to be tunable, and pinning the arithmetic would make tuning
    // look like a regression.

    @Test("a faster approach outranks an otherwise identical slower one")
    func fasterOutranksSlower() {
        let fast = score(speedFeet: 460, observed: 2, obstructed: 0, daysAgo: 30)  // 45 mph
        let slow = score(speedFeet: 215, observed: 2, obstructed: 0, daysAgo: 30)  // 25 mph
        #expect(fast.total > slow.total)
        #expect(fast.consequence > slow.consequence)
    }

    @Test("a repeatedly obstructed approach outranks a once-obstructed one")
    func repeatedObstructionOutranksSingle() {
        let repeated = score(observed: 10, obstructed: 8, daysAgo: 30)
        let once = score(observed: 1, obstructed: 1, daysAgo: 30)
        #expect(repeated.total > once.total, "smoothing should stop 1-of-1 winning")
    }

    @Test("an obstructed approach outranks a clear one")
    func obstructedOutranksClear() {
        #expect(score(observed: 4, obstructed: 3, daysAgo: 10).total
            > score(observed: 4, obstructed: 0, daysAgo: 10).total)
    }

    @Test("a never-checked approach outranks one checked yesterday")
    func neverCheckedOutranksRecent() {
        let never = score(observed: 0, obstructed: 0, daysAgo: nil)
        let yesterday = score(observed: 1, obstructed: 0, daysAgo: 1)
        #expect(never.total > yesterday.total)
        #expect(never.staleness == 1)
    }

    @Test("staleness grows with time and then stops")
    func stalenessSaturates() {
        let fresh = score(observed: 1, daysAgo: 1)
        let old = score(observed: 1, daysAgo: 200)
        let ancient = score(observed: 1, daysAgo: 2000)

        #expect(fresh.staleness < old.staleness)
        #expect(old.staleness < ancient.staleness)
        #expect(ancient.staleness == 1, "clamped at the horizon")
    }

    @Test("every component stays within range")
    func componentsAreNormalised() {
        for speed in [0.0, 175, 325, 715, 5000] {
            for observed in [0, 1, 50] {
                let s = score(speedFeet: speed, observed: observed, obstructed: observed)
                #expect((0...1).contains(s.total))
                #expect((0...1).contains(s.consequence))
                #expect((0...1).contains(s.history))
                #expect((0...1).contains(s.staleness))
            }
        }
    }

    @Test("a drive counts as a visit even before anyone judges it")
    func coverageCountsAsAVisit() {
        // An approach photographed yesterday and still in the review queue used
        // to rank exactly as urgently as one nobody had ever been to, which
        // sent the next drive straight back to it.
        let untouched = score(observed: 0)
        let drivenYesterday = score(observed: 0, drivenDaysAgo: 1)

        #expect(untouched.staleness == 1)
        #expect(drivenYesterday.staleness < untouched.staleness)
        #expect(drivenYesterday.total < untouched.total)

        // The answer is still outstanding, though — only the drive is done.
        #expect(drivenYesterday.history == untouched.history)
    }

    @Test("a score explains itself")
    func scoreExplainsItself() {
        // Two different jobs behind what used to be one message: this one needs
        // a drive, the next one needs somebody to look at what a drive brought
        // back.
        #expect(score(observed: 0).reasons.contains { $0.contains("Never driven") })
        #expect(
            score(observed: 0, drivenDaysAgo: 1).reasons
                .contains { $0.contains("Driven, not yet checked") }
        )
        #expect(
            score(observed: 10, obstructed: 8, daysAgo: 5).reasons
                .contains { $0.contains("8 of 10") }
        )
        #expect(
            score(speedFeet: 715, observed: 1, daysAgo: 5).reasons
                .contains { $0.contains("Long sight distance") }
        )
    }

    @Test("bands follow the total")
    func bandsFollowTotal() {
        #expect(score(speedFeet: 175, observed: 6, obstructed: 0, daysAgo: 0).band == .low)
        #expect(score(speedFeet: 715, observed: 0).band == .high)
    }
}

@Suite("Approach inventory")
struct ApproachInventoryTests {

    static func walnutCreek() throws -> [IntersectionSpec] {
        let feed = try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip"))
        return GTSSAdapter.intersections(from: feed)
    }

    @Test("every existing leg becomes a summary, observed or not")
    func everyLegIsSummarised() throws {
        let intersections = try Self.walnutCreek()
        let summaries = ApproachInventory.summaries(
            intersections: intersections, observations: []
        )

        let expected = intersections.reduce(0) { $0 + $1.approachKeys.count }
        #expect(summaries.count == expected)
        #expect(summaries.allSatisfy { !$0.isObserved })
        #expect(summaries.allSatisfy { $0.latestStatus == nil })
    }

    @Test("observations roll up onto their approach")
    func observationsRollUp() throws {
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

        let summaries = ApproachInventory.summaries(
            intersections: intersections, observations: observations
        )
        let summary = try #require(summaries.first { $0.key.matches(key) })

        #expect(summary.observationCount == 3)
        #expect(summary.obstructedCount == 2)
        #expect(summary.latestStatus == .obstructed, "newest observation wins")
        #expect(summary.lastObservedAt == Date(timeIntervalSince1970: 1_000_000 + 2 * day))
        #expect(summary.obstructionRate == 2.0 / 3.0)
    }

    /// The migration case, found by running the app: photos processed before
    /// approach ids were carried produce observations keyed on signal and leg
    /// only. Those must still roll up onto summaries built from a feed that
    /// does supply ids, or a review session's work vanishes from the inventory.
    @Test("an observation without an approach id still rolls up")
    func observationWithoutApproachIDRollsUp() throws {
        let intersections = try Self.walnutCreek()
        let spec = try #require(intersections.first { $0.idNum == 23 })
        #expect(spec.approachIDs[LegIndex.northbound.rawValue] != nil, "the feed has an id")

        // Recorded the old way: signal and leg, no agency id.
        let legacy = Observation(
            approach: ApproachKey(signalID: "23", leg: LegIndex.northbound.rawValue),
            status: .obstructed,
            observedAt: Date(timeIntervalSince1970: 1_786_460_409)
        )

        let summaries = ApproachInventory.summaries(
            intersections: intersections, observations: [legacy]
        )
        let summary = try #require(
            summaries.first {
                $0.signalNumber == 23 && $0.legIndex == .northbound
            }
        )

        #expect(summary.observationCount == 1, "the legacy observation must be found")
        #expect(summary.latestStatus == .obstructed)
    }

    @Test("an observation is counted once, not once per key form")
    func observationCountedOnce() throws {
        let intersections = try Self.walnutCreek()
        let spec = try #require(intersections.first { $0.idNum == 23 })

        // Carries both identifiers, so it lands in two index buckets.
        let observation = Observation(
            approach: spec.key(leg: .northbound),
            status: .clear,
            observedAt: Date()
        )

        let summaries = ApproachInventory.summaries(
            intersections: intersections, observations: [observation]
        )
        let summary = try #require(
            summaries.first { $0.signalNumber == 23 && $0.legIndex == .northbound }
        )
        #expect(summary.observationCount == 1, "deduplicated across key forms")
    }

    @Test("an observation still counts after its photo is gone")
    func observationsCountWithoutPhotos() throws {
        let intersections = try Self.walnutCreek()
        let key = try #require(intersections.first { $0.idNum == 2 }).key(leg: .northbound)

        let observation = Observation(
            approach: key, status: .clear, observedAt: Date(), imageFileName: "deleted.jpg"
        )
        let summaries = ApproachInventory.summaries(
            intersections: intersections,
            observations: [observation],
            imageExists: { _ in false }  // the file is gone
        )
        let summary = try #require(summaries.first { $0.key.matches(key) })

        #expect(summary.observationCount == 1)
        #expect(summary.latestStatus == .clear)
        #expect(!summary.hasImage)
    }

    @Test("markers fan out from the signal along each leg's bearing")
    func markersFanOut() throws {
        let intersections = try Self.walnutCreek()
        let summaries = ApproachInventory.summaries(
            intersections: intersections, observations: []
        )
        let signal2 = summaries.filter { $0.signalNumber == 2 }
        #expect(signal2.count == 4)

        // The four markers must be distinct, and each about 25 m out.
        let locations = signal2.map { $0.markerLocation() }
        for (index, location) in locations.enumerated() {
            let distance = signal2[index].center.distanceFeet(to: location)
            #expect(abs(distance - 25 * Geo.metersToFeet) < 1)
        }
        let unique = Set(locations.map { "\($0.latitude),\($0.longitude)" })
        #expect(unique.count == 4, "legs must not stack on one point")
    }

    @Test("a marker sits on the arm the driver is actually on")
    func markersSitBehindTheJunction() throws {
        let intersections = try Self.walnutCreek()
        let summaries = ApproachInventory.summaries(
            intersections: intersections, observations: []
        )
        #expect(summaries.count > 300, "premise: the whole feed is in play")

        // The bearing is the direction of travel, so the leg itself is behind
        // the driver: a northbound approach is the southern arm. Drawing it
        // along the bearing put every pin across the junction from its own
        // tarmac. Checked against the bearing rather than the NB/EB/SB/WB
        // label, because on a skewed intersection the label is the best-fitting
        // slot rather than the literal heading.
        for summary in summaries {
            let marker = summary.markerLocation()
            let courseToMarker = Geo.courseDegrees(
                summary.center.latitude, summary.center.longitude,
                marker.latitude, marker.longitude
            )
            let reciprocal = (summary.bearing + 180).truncatingRemainder(dividingBy: 360)
            #expect(
                Geo.bearingDifference(courseToMarker, reciprocal) < 1,
                "leg \(summary.legIndex.name) at \(summary.bearing) degrees drew its pin toward \(courseToMarker)"
            )
        }
    }

    @Test("a due-north approach is drawn on the southern arm")
    func northboundMarkerIsSouth() {
        let centre = GeoPoint(latitude: 37.9, longitude: -122.06)
        let marker = Geo.destination(from: centre, bearingDegrees: 180, meters: 25)
        // The plain-language version of the rule above, independent of any feed.
        #expect(marker.latitude < centre.latitude)
        #expect(abs(marker.longitude - centre.longitude) < 0.000_01)
    }

    @Test("sorting is deterministic when scores tie")
    func sortingIsDeterministic() throws {
        let intersections = try Self.walnutCreek()
        let summaries = ApproachInventory.summaries(
            intersections: intersections, observations: []
        )

        // Nothing is observed, so a great many scores are identical — exactly
        // the case where an unstable sort would reshuffle between launches.
        let first = summaries.sorted(by: .priority).map(\.key)
        let second = summaries.sorted(by: .priority).map(\.key)
        #expect(first == second)

        let ties = Set(summaries.map(\.priority.total))
        #expect(ties.count < summaries.count, "the tiebreak should be load-bearing here")
    }

    @Test("never-checked approaches sort first by last checked")
    func neverCheckedSortsFirst() throws {
        let intersections = try Self.walnutCreek()
        let key = try #require(intersections.first { $0.idNum == 2 }).key(leg: .northbound)
        let summaries = ApproachInventory.summaries(
            intersections: intersections,
            observations: [
                Observation(approach: key, status: .clear, observedAt: Date())
            ]
        )

        let sorted = summaries.sorted(by: .lastObserved)
        #expect(sorted.first?.lastObservedAt == nil)
        #expect(sorted.last?.key.matches(key) == true, "the only checked one sorts last")
    }
}

@Suite("Signals roll up their approaches")
struct SignalSummaryTests {

    static func walnutCreek() throws -> [IntersectionSpec] {
        let feed = try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip"))
        return GTSSAdapter.intersections(from: feed)
    }

    @Test("every approach lands on exactly one signal")
    func approachesGroupBySignal() throws {
        let intersections = try Self.walnutCreek()
        let summaries = ApproachInventory.summaries(
            intersections: intersections, observations: []
        )
        let signals = ApproachInventory.signals(from: summaries)

        #expect(signals.count == Set(summaries.map(\.key.signalID)).count)
        #expect(signals.reduce(0) { $0 + $1.approaches.count } == summaries.count)
        #expect(
            signals.allSatisfy { signal in
                signal.approaches.map(\.legIndex.rawValue)
                    == signal.approaches.map(\.legIndex.rawValue).sorted()
            },
            "legs are in compass order"
        )
        #expect(signals.allSatisfy { !$0.isObserved })
        // Nothing checked means nothing blocked and everything unknown.
        #expect(signals.allSatisfy { $0.problemLegs.isEmpty })
        #expect(signals.allSatisfy { $0.uncheckedLegs.count == $0.approaches.count })
    }

    @Test("blocked and unknown legs are counted separately")
    func problemAndUncheckedLegs() throws {
        let intersections = try Self.walnutCreek()
        let spec = try #require(intersections.first { $0.idNum == 2 })
        let day: TimeInterval = 86_400

        let observations = [
            Observation(approach: spec.key(leg: .northbound), status: .obstructed,
                        observedAt: Date(timeIntervalSince1970: 1_000_000)),
            Observation(approach: spec.key(leg: .southbound), status: .clear,
                        observedAt: Date(timeIntervalSince1970: 1_000_000 + day)),
        ]

        let signals = ApproachInventory.signals(
            from: ApproachInventory.summaries(
                intersections: intersections, observations: observations
            )
        )
        let signal = try #require(signals.first { $0.signalNumber == 2 })

        #expect(signal.problemLegs == [.northbound])
        #expect(!signal.uncheckedLegs.contains(.northbound))
        #expect(!signal.uncheckedLegs.contains(.southbound), "clear is checked, not unknown")
        #expect(signal.observationCount == 2)
        #expect(signal.lastObservedAt == Date(timeIntervalSince1970: 1_000_000 + day))
    }

    /// Which tags mean trouble belongs to the active scheme, so a scheme that
    /// calls its problem tag something else must still colour the same legs.
    @Test("a blocked leg follows the scheme's problem role, not a fixed tag")
    func problemFollowsTheScheme() throws {
        let intersections = try Self.walnutCreek()
        let spec = try #require(intersections.first { $0.idNum == 2 })
        let observations = [
            Observation(approach: spec.key(leg: .northbound), status: .obstructed,
                        observedAt: Date(timeIntervalSince1970: 1_000_000))
        ]

        // A scheme in which the same tag id carries the `.ok` role instead.
        var scheme = TagSchemes.defaultSightDistance
        scheme.tags = scheme.tags.map { tag in
            var tag = tag
            if tag.id == .obstructed { tag.role = .ok }
            return tag
        }

        let summaries = ApproachInventory.summaries(
            intersections: intersections, observations: observations, scheme: scheme
        )
        let signal = try #require(
            ApproachInventory.signals(from: summaries, scheme: scheme)
                .first { $0.signalNumber == 2 }
        )
        #expect(signal.problemLegs.isEmpty, "the tag no longer means trouble")
    }

    @Test("never checked sorts first, and the order is stable")
    func sortingPutsGapsFirst() throws {
        let intersections = try Self.walnutCreek()
        let spec = try #require(intersections.first { $0.idNum == 2 })
        let observations = [
            Observation(approach: spec.key(leg: .northbound), status: .clear,
                        observedAt: Date(timeIntervalSince1970: 1_000_000))
        ]
        let signals = ApproachInventory.signals(
            from: ApproachInventory.summaries(
                intersections: intersections, observations: observations
            )
        )

        let byLastChecked = signals.sorted(by: .lastChecked)
        #expect(byLastChecked.first?.lastObservedAt == nil)
        #expect(byLastChecked.last?.signalNumber == 2, "the only checked one sorts last")

        // Ties fall back to the signal number rather than to dictionary order.
        let numbers = signals.sorted(by: .signalNumber).map(\.signalNumber)
        #expect(numbers == numbers.sorted())
        #expect(signals.sorted(by: .lastChecked).map(\.signalID)
            == signals.sorted(by: .lastChecked).map(\.signalID))
    }
}

@Suite("Extra close-up frames")
struct ExtraDistanceTests {

    static func walnutCreek() throws -> [IntersectionSpec] {
        let feed = try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip"))
        return GTSSAdapter.intersections(from: feed)
    }

    static func track() throws -> [TrackPoint] {
        try GPXTrack.read(data: try fixtureData("drive.gpx"))
    }

    /// The contract the parity fixtures rest on: asking for nothing extra must
    /// produce exactly what it always did.
    @Test("no extra distances changes nothing")
    func defaultIsUnchanged() throws {
        let engine = SightingEngine(intersections: try Self.walnutCreek())
        let track = try Self.track()

        let plain = engine.sightings(for: track)
        let empty = engine.sightings(for: track, extraSignalDistancesFeet: [])

        #expect(plain.map(\.descriptionText) == empty.map(\.descriptionText))
    }

    @Test("each extra distance adds a frame of the same approach")
    func extrasAddFrames() throws {
        let engine = SightingEngine(intersections: try Self.walnutCreek())
        let track = try Self.track()

        let plain = engine.sightings(for: track)
        let withExtras = engine.sightings(for: track, extraSignalDistancesFeet: [75, 150])

        #expect(withExtras.count > plain.count)

        // The originals all survive, unchanged.
        let names = Set(withExtras.map(\.descriptionText))
        for sighting in plain {
            #expect(names.contains(sighting.descriptionText))
        }

        // And the extras report the distance they were actually taken at.
        let extras = withExtras.filter { !plain.map(\.descriptionText).contains($0.descriptionText) }
        #expect(!extras.isEmpty)
        #expect(extras.allSatisfy { $0.sightDistanceFeet == 75 || $0.sightDistanceFeet == 150 })
    }

    /// Different distances of the same approach on the same pass must not
    /// collide, or one photo overwrites the other on disk.
    @Test("close-ups do not collide with the sight-distance frame")
    func fileNamesAreDistinct() throws {
        let engine = SightingEngine(intersections: try Self.walnutCreek())
        let sightings = engine.sightings(
            for: try Self.track(), extraSignalDistancesFeet: [0, 50, 75, 100, 150]
        )
        #expect(Set(sightings.map(\.descriptionText)).count == sightings.count)
    }

    /// How far the signal was off the direction of travel when a frame was
    /// taken — the thing that decides whether it is in the photograph at all.
    static func offAxisDegrees(
        of sighting: Sighting, spec: IntersectionSpec, track: [TrackPoint]
    ) throws -> Double {
        let position = try #require(SightingEngine.location(at: sighting.timestamp, in: track))
        let index = try #require(track.indices.dropFirst().first {
            track[$0].timestamp >= sighting.timestamp
        })
        let heading = Geo.courseDegrees(
            track[index - 1].point.latitude, track[index - 1].point.longitude,
            track[index].point.latitude, track[index].point.longitude
        )
        let toSignal = Geo.courseDegrees(
            position.latitude, position.longitude,
            spec.center.latitude, spec.center.longitude
        )
        return Geo.bearingDifference(heading, toSignal)
    }

    /// How far from the signal the vehicle actually was when a frame was taken.
    static func distanceFeet(
        of sighting: Sighting, spec: IntersectionSpec, track: [TrackPoint]
    ) throws -> Double {
        let position = try #require(SightingEngine.location(at: sighting.timestamp, in: track))
        return position.distanceFeet(to: spec.center)
    }

    /// A vehicle passes beside an intersection's centre, so distance never
    /// reaches zero — 0 ft means the closest spot at which the signal was still
    /// in front of the camera.
    ///
    /// It used to mean the local minimum in distance, which is a photograph
    /// taken as the signal goes out of shot overhead, or — for a signal on a
    /// parallel street — one taken sideways from a fifth of a mile away.
    @Test("zero feet means the closest spot with the signal still in shot")
    func zeroIsClosestSpotInShot() throws {
        let engine = SightingEngine(intersections: try Self.walnutCreek())
        let track = try Self.track()

        let atZero = engine.sightings(for: track, extraSignalDistancesFeet: [0])
            .filter { $0.sightDistanceFeet == 0 }

        #expect(!atZero.isEmpty, "a crossing test at zero would never fire")

        for sighting in atZero {
            let spec = try #require(engine.intersection(id: sighting.objectID))
            let offAxis = try Self.offAxisDegrees(of: sighting, spec: spec, track: track)
            #expect(offAxis <= SightingEngine.cameraHalfAngleDegrees + 1)

            // And it really is the closest such spot: anywhere the drive came
            // nearer than this, the signal was already out of shot — which is
            // the whole reason the frame is not simply taken at the minimum.
            let atFrame = try Self.distanceFeet(of: sighting, spec: spec, track: track)
            for index in track.indices.dropFirst()
            where track[index].point.distanceFeet(to: spec.center) < atFrame - 1 {
                let heading = Geo.courseDegrees(
                    track[index - 1].point.latitude, track[index - 1].point.longitude,
                    track[index].point.latitude, track[index].point.longitude
                )
                let toSignal = Geo.courseDegrees(
                    track[index].point.latitude, track[index].point.longitude,
                    spec.center.latitude, spec.center.longitude
                )
                #expect(
                    Geo.bearingDifference(heading, toSignal)
                        > SightingEngine.cameraHalfAngleDegrees,
                    "a nearer spot on signal \(sighting.objectID) was still in shot"
                )
            }
        }
    }

    /// The bug the user hit: six of the ten "at the signal" frames on the
    /// fixture drive were of signals a quarter of a mile away, photographed out
    /// of the side window as the car went past the end of their street.
    @Test("no close-ups of junctions the drive never went through")
    func closeUpsNeedThePassToReachTheJunction() throws {
        let engine = SightingEngine(intersections: try Self.walnutCreek())
        let track = try Self.track()

        let closeUps = engine.sightings(for: track, extraSignalDistancesFeet: [0, 50, 75, 100])
            .filter { $0.objectType == SightingEngine.signalCloseUpType }
        #expect(!closeUps.isEmpty)

        for sighting in closeUps {
            let spec = try #require(engine.intersection(id: sighting.objectID))
            let closest = track.map { $0.point.distanceFeet(to: spec.center) }.min() ?? .infinity
            #expect(
                closest <= SightingEngine.throughJunctionFeet,
                "signal \(sighting.objectID) was never nearer than \(Int(closest)) ft"
            )
        }
    }

    /// Every close-up has the signal in front of the camera. Without this the
    /// frame is a photograph of the kerb, whatever its file name says.
    @Test("every close-up has the signal in the frame")
    func closeUpsPointAtTheSignal() throws {
        let engine = SightingEngine(intersections: try Self.walnutCreek())
        let track = try Self.track()

        let closeUps = engine.sightings(for: track, extraSignalDistancesFeet: [0, 50, 75, 100, 150])
            .filter { $0.objectType == SightingEngine.signalCloseUpType }

        for sighting in closeUps {
            let spec = try #require(engine.intersection(id: sighting.objectID))
            let offAxis = try Self.offAxisDegrees(of: sighting, spec: spec, track: track)
            #expect(
                offAxis <= SightingEngine.cameraHalfAngleDegrees + 1,
                "\(sighting.descriptionText) was \(Int(offAxis))° off axis"
            )
        }
    }

    /// A frame labelled 50 ft is taken at 50 ft. At 1 Hz the samples straddle
    /// it — 108 feet, then 59, then 23 — so this only holds if the spot is
    /// interpolated between them rather than picked from among them.
    @Test("a close-up is taken at the distance it is labelled with")
    func closeUpLandsOnTheDistanceAsked() throws {
        let engine = SightingEngine(intersections: try Self.walnutCreek())
        let track = try Self.track()

        let closeUps = engine.sightings(for: track, extraSignalDistancesFeet: [50, 75, 100])
            .filter { $0.objectType == SightingEngine.signalCloseUpType }
        #expect(!closeUps.isEmpty)

        for sighting in closeUps {
            let spec = try #require(engine.intersection(id: sighting.objectID))
            let actual = try Self.distanceFeet(of: sighting, spec: spec, track: track)
            // Within a car's length of the distance asked for. The remaining
            // error is the tenth-of-a-second resampling step, which is about
            // five feet at 35 mph.
            #expect(
                abs(actual - sighting.sightDistanceFeet) < 15,
                "\(sighting.descriptionText) was taken at \(Int(actual)) ft"
            )
        }
    }

    /// Assets carry an explicit capture distance that is a survey decision, so
    /// the signal close-ups must not touch them.
    @Test("assets are not given extra frames")
    func assetsUnaffected() throws {
        let asset = CSVTargetReader.read(
            """
            name,latitude,longitude,bearing,distance_ft
            Test sign,37.9034,-122.0645,0,150
            """
        ).targets

        let engine = SightingEngine(intersections: asset)
        let track = try Self.track()

        let plain = engine.sightings(for: track)
        let withExtras = engine.sightings(for: track, extraSignalDistancesFeet: [50, 75])
        #expect(plain.count == withExtras.count)
    }
}

@Suite("One frame per pass")
struct OnePerPassTests {

    static func walnutCreek() throws -> [IntersectionSpec] {
        let feed = try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip"))
        return GTSSAdapter.intersections(from: feed)
    }

    static func track() throws -> [TrackPoint] {
        try GPXTrack.read(data: try fixtureData("drive.gpx"))
    }

    /// The bug this exists for. Waiting at a red light means the distance to the
    /// signal stops falling at *every* sample for the whole phase, so the
    /// closest-approach test fired over and over and produced a burst of nearly
    /// identical photos of one signal.
    @Test("sitting at a light produces one frame, not one per sample")
    func stoppedAtALightCollapses() throws {
        let base: TimeInterval = 1_000_000
        // Twenty samples barely moving, as at a red, then one much later.
        var found: [(sighting: Sighting, actualDistance: Double)] = []
        for step in 0..<20 {
            found.append(
                (
                    Sighting(
                        objectID: 1, objectType: "signal",
                        timestamp: base + Double(step),
                        sightDistanceFeet: 0,
                        descriptionText: "burst-\(step)",
                        leg: 0, legName: "NB", streetNames: ["A", "B"]
                    ),
                    // The genuine closest point is in the middle of the wait.
                    step == 10 ? 4.0 : 12.0
                )
            )
        }
        found.append(
            (
                Sighting(
                    objectID: 1, objectType: "signal",
                    timestamp: base + 600, sightDistanceFeet: 0,
                    descriptionText: "second-pass",
                    leg: 0, legName: "NB", streetNames: ["A", "B"]
                ),
                5.0
            )
        )

        let kept = SightingEngine.onePerPass(found)
        #expect(kept.count == 2, "one for the wait, one for the later pass")
        #expect(kept.contains { $0.descriptionText == "burst-10" }, "the true closest wins")
        #expect(kept.contains { $0.descriptionText == "second-pass" })
    }

    /// A close-up and the sight-distance frame are different questions about the
    /// same approach, so one must never suppress the other.
    @Test("a close-up does not collapse into the sight-distance frame")
    func distancesAreIndependent() throws {
        let base: TimeInterval = 1_000_000
        let found: [(sighting: Sighting, actualDistance: Double)] = [
            (
                Sighting(
                    objectID: 1, objectType: "intersection", timestamp: base,
                    sightDistanceFeet: 325, descriptionText: "sight",
                    leg: 0, legName: "NB", streetNames: ["A", "B"]
                ),
                325
            ),
            (
                Sighting(
                    objectID: 1, objectType: "signal", timestamp: base + 4,
                    sightDistanceFeet: 75, descriptionText: "close",
                    leg: 0, legName: "NB", streetNames: ["A", "B"]
                ),
                75
            ),
        ]

        let kept = SightingEngine.onePerPass(found)
        #expect(kept.count == 2)
        #expect(Set(kept.map(\.descriptionText)) == ["sight", "close"])
    }

    /// End to end on the real drive: each approach yields at most one frame per
    /// distance asked for.
    @Test("a real drive yields one frame per approach per distance")
    func realDriveHasNoDuplicates() throws {
        let engine = SightingEngine(intersections: try Self.walnutCreek())
        let sightings = engine.sightings(
            for: try Self.track(), extraSignalDistancesFeet: [0, 50, 100, 150]
        )

        var counts: [String: Int] = [:]
        for sighting in sightings {
            counts["\(sighting.objectID)-\(sighting.leg ?? -1)-\(sighting.sightDistanceFeet)",
                   default: 0] += 1
        }
        #expect(counts.values.allSatisfy { $0 == 1 }, "duplicates: \(counts.filter { $0.value > 1 })")
    }

    /// Only the extra frames are close-ups; the sight-distance one keeps the
    /// type the parity fixtures compare against.
    @Test("close-ups are marked and sight-distance frames are not")
    func closeUpsAreMarked() throws {
        let engine = SightingEngine(intersections: try Self.walnutCreek())
        let sightings = engine.sightings(
            for: try Self.track(), extraSignalDistancesFeet: [75]
        )

        let closeUps = sightings.filter { $0.objectType == SightingEngine.signalCloseUpType }
        #expect(!closeUps.isEmpty)
        #expect(closeUps.allSatisfy { $0.sightDistanceFeet == 75 })
        #expect(sightings.filter { $0.objectType == "intersection" }
            .allSatisfy { $0.sightDistanceFeet != 75 })
    }
}

@Suite("One-sided targets face their traffic")
struct OneSidedApproachTests {

    /// A bus stop on the north side of a road running east–west, served by
    /// buses heading east.
    private func stop(bearing: Double) -> [SearchTarget] {
        var bearings = [Double](repeating: .nan, count: 4)
        bearings[LegIndex.eastbound.rawValue] = bearing
        return [
            SearchTarget(
                objectID: 1, latitude: 37.9000, longitude: -122.0600,
                radiusFeet: 500, bearings: bearings
            )
        ]
    }

    /// Two points a short hop apart, travelling `course`, ending `feet` short of
    /// the stop along that course.
    private func step(course: Double) -> (previous: GeoPoint, current: GeoPoint) {
        // Approaching from the west when eastbound, from the east when westbound.
        let isEastbound = course < 180
        let start = isEastbound ? -122.0610 : -122.0590
        let end = isEastbound ? -122.0605 : -122.0595
        return (
            GeoPoint(latitude: 37.9000, longitude: start),
            GeoPoint(latitude: 37.9000, longitude: end)
        )
    }

    @Test("driving the way the buses drive finds the stop")
    func sameDirection() {
        let move = step(course: 90)
        let candidates = Approach.findCandidates(
            current: move.current, previous: move.previous, targets: stop(bearing: 90)
        )
        #expect(candidates.count == 1)
        #expect(candidates.first?.leg == LegIndex.eastbound.rawValue)
    }

    /// The bug this exists for: with one leg recorded, the nearest leg is always
    /// that leg, so the far kerb was photographed from across the street.
    @Test("driving the other way finds nothing")
    func oppositeDirection() {
        let move = step(course: 270)
        let candidates = Approach.findCandidates(
            current: move.current, previous: move.previous, targets: stop(bearing: 90)
        )
        #expect(candidates.isEmpty)
    }

    @Test("a curve or an averaged bearing still matches")
    func withinTolerance() {
        let move = step(course: 90)
        // The stop's averaged arrival bearing is 40 degrees off the course
        // measured across this one GPS step.
        let candidates = Approach.findCandidates(
            current: move.current, previous: move.previous, targets: stop(bearing: 50)
        )
        #expect(candidates.count == 1)
    }

    /// A junction is approachable from every leg it has, and always was — the
    /// new rule must not touch it.
    @Test("an intersection with four legs is approached from either direction")
    func fourLeggedIntersectionKeepsEveryApproach() {
        let targets = [
            SearchTarget(
                objectID: 2, latitude: 37.9000, longitude: -122.0600,
                radiusFeet: 500, bearings: [0, 90, 180, 270]
            )
        ]

        let eastbound = step(course: 90)
        let goingEast = Approach.findCandidates(
            current: eastbound.current, previous: eastbound.previous, targets: targets
        )
        #expect(goingEast.first?.leg == LegIndex.eastbound.rawValue)

        let westbound = step(course: 270)
        let goingWest = Approach.findCandidates(
            current: westbound.current, previous: westbound.previous, targets: targets
        )
        #expect(goingWest.first?.leg == LegIndex.westbound.rawValue)
    }
}
