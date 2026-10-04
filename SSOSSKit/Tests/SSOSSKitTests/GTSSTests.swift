//
//  GTSSTests.swift
//  SSOSSKitTests
//
//  Checked against the real Walnut Creek export, and against the numbers the
//  Python implementation produces for it.
//

import Testing
import Foundation
@testable import SSOSSKit

@Suite("GTSS reader")
struct GTSSReaderTests {

    static func walnutCreek() throws -> GTSSFeed {
        try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip"))
    }

    @Test("loads the real export with no errors")
    func loadsTheRealExport() throws {
        let feed = try Self.walnutCreek()

        // The same counts the Python reports for this file.
        #expect(feed.signals.count == 100)
        #expect(feed.approaches.count == 375)
        #expect(feed.isOK)
        #expect(feed.errorCount == 0)
        #expect(feed.warningCount == 0)
    }

    @Test("reads the agency name")
    func readsAgencyName() throws {
        #expect(try Self.walnutCreek().agencyName == "Walnut Creek")
    }

    @Test("signal 2 is read exactly")
    func signalTwoIsExact() throws {
        let feed = try Self.walnutCreek()
        let signal = try #require(feed.signals.first { $0.signalID == "2" })

        #expect(signal.latitude == 37.90498527081952)
        #expect(signal.longitude == -122.0657067492355)
        #expect(signal.agencyID == "WC-CA")
    }

    @Test("signal 2's four approaches are read exactly")
    func signalTwoApproaches() throws {
        let feed = try Self.walnutCreek()
        let approaches = feed.approachesBySignal()["2"] ?? []

        #expect(approaches.count == 4)
        #expect(approaches.map(\.compassBearing) == [342, 70, 159, 238])
        #expect(approaches.map(\.postedSpeed) == [35, 30, 35, 30])
        #expect(approaches.map(\.streetName) == [
            "California Blvd", "Ygnacio Valley Road", "California Blvd", "Ygnacio Valley Road",
        ])
    }

    @Test("a deflated archive reads identically to a stored one")
    func deflatedReadsTheSame() throws {
        let stored = try Self.walnutCreek()
        let deflated = try GTSSReader.load(zipData: try fixtureData("walnut-creek-deflated.zip"))

        #expect(stored.signals == deflated.signals)
        #expect(stored.approaches == deflated.approaches)
    }

    @Test("a feed nested in a folder reads identically")
    func nestedReadsTheSame() throws {
        let flat = try Self.walnutCreek()
        let nested = try GTSSReader.load(zipData: try fixtureData("walnut-creek-nested.zip"))

        #expect(flat.signals == nested.signals)
        #expect(flat.approaches == nested.approaches)
    }

    @Test("a byte order mark does not corrupt the first column")
    func byteOrderMarkIsStripped() throws {
        let feed = try GTSSReader.load(zipData: try fixtureData("bom.zip"))
        #expect(feed.signals.count == 1)
        #expect(feed.signals.first?.signalID == "1")
    }

    @Test("recognises a GTSS zip, and rejects other zips")
    func recognisesFeeds() throws {
        #expect(GTSSReader.looksLikeFeed(zipData: try fixtureData("walnut-creek.zip")))
        #expect(GTSSReader.looksLikeFeed(zipData: try fixtureData("walnut-creek-nested.zip")))
        #expect(!GTSSReader.looksLikeFeed(zipData: Data("not a zip".utf8)))
    }

    @Test("a non-archive is an error, not a crash")
    func rejectsNonArchive() {
        #expect(throws: GTSSLoadError.self) {
            _ = try GTSSReader.load(zipData: Data("signal_id,latitude\n1,37.9\n".utf8))
        }
    }

    // MARK: Forgiving parsing

    /// The reader takes text, so these drive it directly rather than building
    /// an archive for every case.
    static func feed(signals: String, approaches: String) -> GTSSFeed {
        GTSSReader.load { name in
            switch name {
            case GTSSFeed.signalsFile: signals
            case GTSSFeed.approachesFile: approaches
            default: nil
            }
        }
    }

    static let goodSignals = """
        signal_id,agency_id,latitude,longitude
        1,WC-CA,37.90451804666147,-122.06805707444177
        2,WC-CA,37.90498527081952,-122.0657067492355
        """

    static let goodApproaches = """
        approach_id,signal_id,street_name,compass_bearing,posted_speed,free_right
        1-1,1,Oakland Blvd,23,30,
        2-1,2,California Blvd,342,35,FR-P
        """

    @Test("a bad row is skipped and the rest still load")
    func badRowIsSkipped() {
        let feed = Self.feed(
            signals: Self.goodSignals + "\n3,WC-CA,not-a-latitude,-122.0",
            approaches: Self.goodApproaches
        )

        #expect(feed.signals.count == 2, "the two good signals still load")
        #expect(!feed.isOK)
        #expect(feed.issues.contains { $0.message.contains("non-numeric coordinate") })
        #expect(feed.issues.first { $0.severity == .error }?.line == 4)
    }

    @Test("an out-of-range coordinate is rejected")
    func outOfRangeCoordinate() {
        let feed = Self.feed(
            signals: Self.goodSignals.replacingOccurrences(of: "37.90498527081952", with: "137.9"),
            approaches: Self.goodApproaches
        )
        #expect(feed.signals.count == 1)
        #expect(feed.issues.contains { $0.message.contains("out of range") })
    }

    @Test("a blank posted speed is unknown, not an error")
    func blankPostedSpeed() {
        let feed = Self.feed(
            signals: Self.goodSignals,
            approaches: """
                approach_id,signal_id,street_name,compass_bearing,posted_speed,free_right
                2-1,2,California Blvd,342,,FR-P
                """
        )
        #expect(feed.isOK)
        #expect(feed.approaches.first?.postedSpeed == nil)
    }

    @Test("a missing required file is an error")
    func missingRequiredFile() {
        let feed = GTSSReader.load { name in
            name == GTSSFeed.signalsFile ? Self.goodSignals : nil
        }
        #expect(!feed.isOK)
        #expect(feed.issues.contains { $0.file == GTSSFeed.approachesFile })
    }

    @Test("a missing required column is an error")
    func missingRequiredColumn() {
        let feed = Self.feed(
            signals: "signal_id,agency_id\n1,WC-CA", approaches: Self.goodApproaches
        )
        #expect(!feed.isOK)
        #expect(feed.issues.contains { $0.message.contains("missing required column") })
    }

    @Test("an approach for an unknown signal warns but does not fail")
    func orphanApproachWarns() {
        let feed = Self.feed(
            signals: Self.goodSignals,
            approaches: Self.goodApproaches + "\n99-1,99,Nowhere Ave,10,25,"
        )
        #expect(feed.isOK, "an orphan approach is a warning, not an error")
        #expect(feed.issues.contains { $0.message.contains("unknown signal_id") })
    }

    @Test("a duplicate signal keeps the first")
    func duplicateSignalKeepsFirst() {
        let feed = Self.feed(
            signals: Self.goodSignals + "\n2,WC-CA,0.0,0.0", approaches: Self.goodApproaches
        )
        #expect(feed.signals.count == 2)
        #expect(feed.signals.last?.latitude == 37.90498527081952)
        #expect(feed.issues.contains { $0.message.contains("duplicate signal_id") })
    }

    @Test("quoted fields with commas survive")
    func quotedFields() {
        let feed = Self.feed(
            signals: Self.goodSignals,
            approaches: """
                approach_id,signal_id,street_name,compass_bearing,posted_speed,free_right
                2-1,2,"Main St, North",342,35,
                """
        )
        #expect(feed.approaches.first?.streetName == "Main St, North")
    }

    @Test("CRLF line endings parse the same as LF")
    func crlfLineEndings() {
        let lf = Self.feed(signals: Self.goodSignals, approaches: Self.goodApproaches)
        let crlf = Self.feed(
            signals: Self.goodSignals.replacingOccurrences(of: "\n", with: "\r\n"),
            approaches: Self.goodApproaches.replacingOccurrences(of: "\n", with: "\r\n")
        )
        #expect(lf.signals == crlf.signals)
        #expect(lf.approaches == crlf.approaches)
    }
}

@Suite("GTSS leg assignment")
struct GTSSAdapterTests {

    static func approaches(_ bearings: Double..., speed: Int? = 30) -> [GTSSApproach] {
        bearings.enumerated().map { index, bearing in
            GTSSApproach(
                approachID: "a\(index)", signalID: "1", streetName: "Street \(index)",
                compassBearing: bearing, postedSpeed: speed
            )
        }
    }

    @Test("a square intersection keeps each approach on its own cardinal")
    func squareIntersection() {
        let (legs, issues) = GTSSAdapter.assignLegs(Self.approaches(342, 70, 159, 238))
        #expect(legs.map { $0?.compassBearing } == [342, 70, 159, 238])
        #expect(issues.isEmpty)
    }

    /// Signal 9 of the Walnut Creek export: a diamond turned 45 degrees.
    /// Assigning each approach to its own nearest cardinal would collide and
    /// strand one leg on the opposite side of the intersection.
    @Test("a rotated intersection keeps relative order")
    func rotatedIntersection() {
        let (legs, issues) = GTSSAdapter.assignLegs(Self.approaches(135, 229, 308, 47))
        #expect(legs.map { $0?.compassBearing } == [47, 135, 229, 308])
        #expect(issues.isEmpty)
    }

    /// Signal 41: Mt. Diablo east/west plus Bonanza from the south.
    @Test("a three-legged T leaves the missing leg empty")
    func threeLeggedT() {
        let (legs, issues) = GTSSAdapter.assignLegs(Self.approaches(270, 90, 192))

        #expect(legs[LegIndex.northbound.rawValue] == nil)
        #expect(legs[LegIndex.eastbound.rawValue]?.compassBearing == 90)
        #expect(legs[LegIndex.southbound.rawValue]?.compassBearing == 192)
        #expect(legs[LegIndex.westbound.rawValue]?.compassBearing == 270)
        #expect(issues.isEmpty)
    }

    @Test("more than four approaches drops the extras with a warning")
    func tooManyApproaches() {
        let (legs, issues) = GTSSAdapter.assignLegs(
            Self.approaches(0, 90, 180, 270, 45), signalID: "77"
        )
        #expect(legs.allSatisfy { $0 != nil })
        #expect(issues.contains { $0.message.contains("did not fit") })
    }

    @Test("two near-parallel approaches are reported as badly skewed")
    func skewIsReported() {
        // Signal 69: Lawrence Way east and west, 6 and 18 degrees apart.
        let (_, issues) = GTSSAdapter.assignLegs(Self.approaches(6, 18, 78), signalID: "69")
        #expect(issues.contains { $0.message.contains("off that direction") })
    }

    @Test("arrangements enumerate without repeats")
    func arrangementsAreCorrect() {
        var count = 0
        var seen = Set<[Int]>()
        GTSSAdapter.forEachArrangement(of: 4, choose: 4) { order in
            count += 1
            seen.insert(order)
            #expect(Set(order).count == 4, "no index used twice")
        }
        #expect(count == 24)
        #expect(seen.count == 24)
    }
}

@Suite("GTSS to intersections")
struct GTSSAdaptFeedTests {

    static func walnutCreek() throws -> AdaptedFeed {
        GTSSAdapter.adapt(try GTSSReader.load(zipData: try fixtureData("walnut-creek.zip")))
    }

    @Test("every signal becomes an intersection")
    func everySignalAdapts() throws {
        let adapted = try Self.walnutCreek()
        #expect(adapted.intersections.count == 100)
    }

    /// The whole feed produces exactly three warnings, all of them genuinely
    /// ambiguous geometry. The Python produces the same three.
    @Test("only genuinely ambiguous signals warn")
    func onlyAmbiguousSignalsWarn() throws {
        let adapted = try Self.walnutCreek()
        #expect(adapted.issues.count == 3)
        #expect(adapted.issues.allSatisfy { $0.message.contains("off that direction") })
    }

    /// The cross-format check: this is the same intersection as row 1 of the
    /// desktop tool's csv_templates/intersection_template.csv.
    @Test("signal 2 matches the CSV template row")
    func signalTwoMatchesTemplate() throws {
        let adapted = try Self.walnutCreek()
        let signal2 = try #require(adapted.intersections.first { $0.idNum == 2 })

        #expect(signal2.streetNames == ["California Blvd", "Ygnacio Valley Road"])
        #expect(signal2.speeds == [35, 30, 35, 30])
        #expect(signal2.bearings == [342, 70, 159, 238])
        #expect(abs(signal2.center.latitude - 37.904976) < 1e-4)
        #expect(abs(signal2.center.longitude - (-122.065751)) < 1e-4)
        #expect(signal2.source == "gtss")
        #expect(signal2.sourceID == "2")
    }

    @Test("sight distance follows the posted speed")
    func sightDistanceFollowsSpeed() throws {
        let adapted = try Self.walnutCreek()
        let signal2 = try #require(adapted.intersections.first { $0.idNum == 2 })

        #expect(signal2.sightDistanceFeet(leg: .northbound) == 325)  // 35 mph
        #expect(signal2.sightDistanceFeet(leg: .eastbound) == 270)   // 30 mph
    }

    /// Signal 41 is a T; its northbound leg does not exist.
    @Test("an absent leg can never produce a sighting")
    func absentLegNeverSights() throws {
        let adapted = try Self.walnutCreek()
        let signal41 = try #require(adapted.intersections.first { $0.idNum == 41 })

        #expect(signal41.speeds[LegIndex.northbound.rawValue] == SightDistance.noApproachSpeed)
        #expect(signal41.sightDistanceFeet(leg: .northbound) == 0)
        #expect(!signal41.hasLeg(.northbound))
        #expect(signal41.hasLeg(.eastbound))
    }

    @Test("a signal with no approaches is skipped")
    func signalWithoutApproachesSkipped() {
        let feed = GTSSFeed(
            signals: [GTSSSignal(signalID: "1", latitude: 37.9, longitude: -122.06)],
            approaches: []
        )
        let adapted = GTSSAdapter.adapt(feed)

        #expect(adapted.intersections.isEmpty)
        #expect(adapted.issues.contains { $0.message.contains("no approaches") })
    }

    @Test("non-numeric signal ids get surrogate numbers")
    func surrogateIDs() {
        let feed = GTSSFeed(
            signals: [
                GTSSSignal(signalID: "5", latitude: 37.90, longitude: -122.06),
                GTSSSignal(signalID: "MAIN-01", latitude: 37.91, longitude: -122.07),
            ],
            approaches: [
                GTSSApproach(approachID: "a1", signalID: "5", streetName: "First St",
                             compassBearing: 0, postedSpeed: 30),
                GTSSApproach(approachID: "a2", signalID: "MAIN-01", streetName: "Second St",
                             compassBearing: 90, postedSpeed: 30),
            ]
        )
        let adapted = GTSSAdapter.adapt(feed)
        var bySource: [String: Int] = [:]
        for spec in adapted.intersections { bySource[spec.sourceID] = spec.idNum }

        #expect(bySource["5"] == 5, "a numeric id is kept as-is")
        #expect(bySource["MAIN-01"] == 6, "surrogates start above the numeric range")
    }
}
