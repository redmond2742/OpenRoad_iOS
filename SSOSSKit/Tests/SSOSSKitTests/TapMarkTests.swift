//
//  TapMarkTests.swift
//  SSOSSKitTests
//
//  Pointing at something out of the window, and the row it leaves behind.
//

import Testing
import Foundation
@testable import SSOSSKit

@Suite("Tap marks")
struct TapMarkTests {

    static let here = GeoPoint(latitude: 37.9012345, longitude: -122.0654321)

    static let drive = UUID(uuidString: "6B29FC40-CA47-1067-B31D-00DD010662DA")!

    static func mark(
        index: Int = 1,
        at timestamp: TimeInterval = 1_700_000_000,
        point: GeoPoint = TapMarkTests.here,
        course: Double? = 342.5,
        videoOffset: TimeInterval? = 42.25
    ) -> TapMark {
        TapMark(
            index: index, timestamp: timestamp, point: point, courseDegrees: course,
            videoOffset: videoOffset, recordingID: drive
        )
    }

    // MARK: - The identity

    /// Same tap, same id — every time the file is rewritten, on any device.
    @Test("the id is derived, not allocated")
    func idIsDeterministic() {
        let a = TapMark.identifier(timestamp: 1_700_000_000, point: Self.here)
        let b = TapMark.identifier(timestamp: 1_700_000_000, point: Self.here)
        #expect(a == b)
    }

    @Test("a different moment or a different place is a different mark")
    func idSeparatesMarks() {
        let base = TapMark.identifier(timestamp: 1_700_000_000, point: Self.here)
        let later = TapMark.identifier(timestamp: 1_700_000_001, point: Self.here)
        let elsewhere = TapMark.identifier(
            timestamp: 1_700_000_000,
            point: GeoPoint(latitude: Self.here.latitude + 0.0001, longitude: Self.here.longitude)
        )

        #expect(base != later)
        #expect(base != elsewhere)
        #expect(later != elsewhere)
    }

    /// A spreadsheet keeps fifteen significant figures. A longer id silently
    /// loses its tail in Excel and stops matching, which for a join key is worse
    /// than a shorter one.
    @Test("an id fits in the fifteen digits a spreadsheet keeps exactly")
    func idIsSpreadsheetSafe() {
        for second in 0..<400 {
            let id = TapMark.identifier(
                timestamp: 1_700_000_000 + Double(second) * 7.3,
                point: GeoPoint(
                    latitude: Self.here.latitude + Double(second) * 0.0007,
                    longitude: Self.here.longitude
                )
            )
            #expect(id < 1_000_000_000_000_000, "\(id) is over fifteen digits")
        }
    }

    @Test("ids across a drive do not collide")
    func idsDoNotCollide() {
        var seen = Set<UInt64>()
        for second in 0..<500 {
            let id = TapMark.identifier(
                timestamp: 1_700_000_000 + Double(second),
                point: GeoPoint(
                    latitude: Self.here.latitude + Double(second) * 0.00012,
                    longitude: Self.here.longitude - Double(second) * 0.00008
                )
            )
            #expect(seen.insert(id).inserted, "\(id) repeated at second \(second)")
        }
    }

    // MARK: - The wire format

    @Test("the file has the six mark columns and the three that find the frame")
    func nineColumns() {
        #expect(
            TapMark.csvHeader
                == "id,latitude,longitude,bearing,tap,distance_ft,"
                    + "video_offset_s,epoch,recording_id"
        )
        #expect(Self.mark().csvLine.split(separator: ",", omittingEmptySubsequences: false)
            .count == 9)
    }

    @Test("a mark round-trips through its CSV row")
    func roundTrips() throws {
        let original = Self.mark(index: 3)
        let read = try #require(TapMark(csvLine: original.csvLine))

        #expect(read.uniqueID == original.uniqueID)
        #expect(read.index == 3)
        // Seven decimal places is about a centimetre, far finer than any fix.
        #expect(abs(read.point.latitude - original.point.latitude) < 1e-7)
        #expect(abs(read.point.longitude - original.point.longitude) < 1e-7)
        #expect(abs((read.courseDegrees ?? 0) - 342.5) < 0.05)
        #expect(read.distanceFeet == 0)
        #expect(abs(read.timestamp - original.timestamp) < 0.001)
        #expect(abs((read.videoOffset ?? 0) - 42.25) < 0.001)
        #expect(read.recordingID == Self.drive)
    }

    // MARK: - Finding the frame

    /// The three added columns exist for one job: open the footage this tap was
    /// made during and cut the frame from the moment it happened.
    @Test("a mark says which video and where in it")
    func markSeeksTheVideo() throws {
        let videoStart = Date(timeIntervalSince1970: 1_700_000_000)
        let tappedAt = videoStart.addingTimeInterval(42.25)

        let mark = TapMark(
            index: 1,
            timestamp: tappedAt.timeIntervalSince1970,
            point: Self.here,
            videoOffset: tappedAt.timeIntervalSince(videoStart),
            recordingID: Self.drive
        )

        #expect(mark.videoOffset == 42.25)
        #expect(mark.recordingID == Self.drive)
        // Reconstructing one clock from the other is what a desktop tool does.
        #expect(
            abs(mark.date.addingTimeInterval(-42.25).timeIntervalSince(videoStart)) < 0.001
        )
    }

    /// Zero is a real offset — the opening frame — so "we do not know" cannot be
    /// written as zero. It is left empty and reads back as nil.
    @Test("an unknown video offset is empty, not zero")
    func unknownOffsetIsEmpty() throws {
        let mark = Self.mark(videoOffset: nil)
        let fields = mark.csvLine.split(separator: ",", omittingEmptySubsequences: false)
        #expect(fields[6].isEmpty)

        let read = try #require(TapMark(csvLine: mark.csvLine))
        #expect(read.videoOffset == nil)
    }

    /// A file written before those columns existed still lists real places
    /// somebody pointed at.
    @Test("a six-column file still reads")
    func shortRowsStillRead() throws {
        let text = "id,latitude,longitude,bearing,tap,distance_ft\n"
            + "764482450271187,37.9015579,-122.0643013,342.1,1,0\n"

        let marks = TapMark.marks(inCSV: text)
        let mark = try #require(marks.first)

        #expect(marks.count == 1)
        #expect(mark.uniqueID == 764_482_450_271_187)
        #expect(mark.index == 1)
        #expect(mark.videoOffset == nil)
        #expect(mark.recordingID == nil)
        #expect(mark.timestamp == 0)
    }

    /// A stationary GPS reports no course. The column is empty rather than zero,
    /// because zero is due north and would put the mark on the wrong side of the
    /// road.
    @Test("a missing heading stays missing")
    func missingHeadingIsNotNorth() throws {
        let read = try #require(TapMark(csvLine: Self.mark(course: nil).csvLine))
        #expect(read.courseDegrees == nil)
    }

    @Test("distance is written, and written as zero")
    func distanceIsZero() {
        let fields = Self.mark().csvLine
            .split(separator: ",", omittingEmptySubsequences: false)
        #expect(fields[5] == "0", "the distance column, not the last one")
    }

    @Test("the tap number counts the drive, not the id")
    func tapNumberIsTheCount() {
        let marks = (1...4).map { Self.mark(index: $0, at: 1_700_000_000 + Double($0)) }
        #expect(marks.map(\.index) == [1, 2, 3, 4])
        #expect(Set(marks.map(\.uniqueID)).count == 4, "ids stay distinct")
    }

    // MARK: - Reading a file back

    @Test("the header is not read as a mark")
    func headerIsSkipped() {
        let text = TapMark.csvHeader + "\n" + Self.mark().csvLine + "\n"
        #expect(TapMark.marks(inCSV: text).count == 1)
    }

    /// The file is appended a line at a time while driving, so the process can
    /// die mid-write. A torn last line is dropped; everything before it stands.
    @Test("a torn final line is dropped, not the whole file")
    func tornLineIsDropped() {
        var text = TapMark.csvHeader + "\n"
        for index in 1...3 {
            text += Self.mark(index: index, at: 1_700_000_000 + Double(index)).csvLine + "\n"
        }
        text += "48392019384710,37.90"

        let marks = TapMark.marks(inCSV: text)
        #expect(marks.count == 3)
        #expect(marks.map(\.index) == [1, 2, 3])
    }

    @Test("an empty file reads as no marks")
    func emptyFile() {
        #expect(TapMark.marks(inCSV: "").isEmpty)
        #expect(TapMark.marks(inCSV: TapMark.csvHeader + "\n").isEmpty)
    }

    // MARK: - Coming back as a source

    /// The point of the whole file: a drive's marks go back in as an asset list
    /// and get driven past again. If the detector stops recognising it, the
    /// round trip silently becomes "import failed".
    @Test("a taps file is recognised as an asset list")
    func detectedAsAssetList() {
        var text = TapMark.csvHeader + "\n"
        for index in 1...3 {
            text += Self.mark(index: index, at: 1_700_000_000 + Double(index)).csvLine + "\n"
        }
        #expect(FeedDetector.detect(Data(text.utf8)) == .csvTargets)
    }

    /// A distance of zero means "nobody said", not "skip this row" — which is
    /// the whole reason every mark can carry the column at all.
    @Test("every mark becomes a target the pipeline can photograph")
    func marksBecomeTargets() {
        var text = TapMark.csvHeader + "\n"
        for index in 1...3 {
            text += Self.mark(index: index, at: 1_700_000_000 + Double(index)).csvLine + "\n"
        }

        let result = CSVTargetReader.read(text, file: "taps.csv")

        #expect(result.targets.count == 3)
        #expect(
            !result.issues.contains { $0.severity == .error },
            "\(result.issues.map(\.message))"
        )
        #expect(!result.issues.contains { $0.message.contains("distance") })
        #expect(!result.issues.contains { $0.message.contains("bearing") })
    }

    @Test("a zero distance falls back to the reader's own default")
    func zeroDistanceUsesDefault() throws {
        let text = TapMark.csvHeader + "\n" + Self.mark().csvLine + "\n"
        let target = try #require(CSVTargetReader.read(text).targets.first)
        let leg = try #require(LegIndex.allCases.first { target.hasApproach($0) })

        #expect(
            target.captureDistancesFeet[leg.rawValue]
                == CSVTargetReader.defaultCaptureDistanceFeet
        )
    }

    /// A negative distance is still nonsense and still costs the row.
    @Test("a negative distance is rejected")
    func negativeDistanceRejected() {
        let text = "id,latitude,longitude,bearing,tap,distance_ft\n"
            + "123,37.9,-122.06,342.5,1,-50\n"
        let result = CSVTargetReader.read(text)
        #expect(result.targets.isEmpty)
        #expect(result.issues.contains { $0.message.contains("negative") })
    }

    /// A mark records which way the vehicle was pointing, and an asset is only
    /// photographed by traffic travelling that way. Losing the heading would
    /// mean a later drive never stops for it.
    @Test("a target keeps the heading the mark was made at")
    func targetKeepsHeading() throws {
        let text = TapMark.csvHeader + "\n" + Self.mark(course: 270).csvLine + "\n"
        let target = try #require(CSVTargetReader.read(text).targets.first)

        let leg = try #require(
            LegIndex.allCases.first { target.hasApproach($0) },
            "a one-sided target should claim exactly the leg it faces"
        )
        #expect(leg == .westbound, "270 degrees is westbound")
    }

    /// The unique id is the column the asset reader treats as a name, so a mark
    /// keeps its identity all the way through a second pass.
    @Test("a target is identified by the mark's unique id")
    func targetKeepsTheID() throws {
        let mark = Self.mark(index: 7)
        let text = TapMark.csvHeader + "\n" + mark.csvLine + "\n"
        let target = try #require(CSVTargetReader.read(text).targets.first)

        #expect(target.kind == .asset)
        #expect(target.sourceID == String(mark.uniqueID))
    }

    /// The position is where the *vehicle* was, not where the sign is — it is
    /// the only thing a tap can know.
    @Test("a target sits where the vehicle was when the tap was made")
    func targetSitsAtTheVehicle() throws {
        let mark = Self.mark()
        let text = TapMark.csvHeader + "\n" + mark.csvLine + "\n"
        let target = try #require(CSVTargetReader.read(text).targets.first)

        #expect(abs(target.center.latitude - mark.point.latitude) < 1e-6)
        #expect(abs(target.center.longitude - mark.point.longitude) < 1e-6)
    }
}
