//
//  TapMark.swift
//  SSOSSKit
//
//  Pointing at something out of the window.
//
//  The processing pass finds what a feed already knows about — signals, stops,
//  assets from a CSV. Everything else on the roadside is invisible to it: a sign
//  nobody has inventoried, a leaning light pole, a faded crosswalk. Those are
//  found by a person looking out of the window, and the only thing that person
//  can do at 30 mph is tap the screen.
//
//  A mark is therefore the smallest useful record: an identity, a place, and
//  which way the vehicle was pointing. What the thing *is* gets decided later,
//  at a desk, against the footage.
//
//  The file it writes is deliberately **a valid asset list**. `CSVTargetReader`
//  needs a name, a latitude, a longitude and a bearing, so the columns are
//  spelled its way — which means a drive's `taps.csv` can be imported straight
//  back as a source and driven past on a later run, without anybody editing it
//  in a spreadsheet first.
//

import Foundation

/// One tap: an identity, a place and a heading.
public struct TapMark: Identifiable, Hashable, Codable, Sendable {

    /// Stable, unique, and derived rather than allocated.
    ///
    /// Computed from the instant of the tap and the coordinates it was made at,
    /// so two phones tapping different things can never collide and re-writing
    /// the same file always produces the same ids — which is what lets a mark be
    /// joined back to a record somebody exported last month.
    public var uniqueID: UInt64

    /// Which tap this was on this drive, from 1. What a person counts.
    public var index: Int

    /// Where the vehicle was, not where the thing is. A sign photographed from
    /// the road is metres away and on a side this cannot know.
    public var point: GeoPoint

    /// Direction of travel, which is roughly where the camera was pointing.
    ///
    /// Optional because a stationary GPS reports no course. `TrackRecorder`
    /// holds the last good heading for exactly this reason, so in practice it is
    /// set even at a standstill — but a drive that never moved has none.
    public var courseDegrees: Double?

    /// How far short of the mark a later pass should photograph from.
    ///
    /// Zero, always, and written out rather than left blank: a tap says where
    /// something is, not how far back it wants to be shot from. The asset reader
    /// reads zero as "no preference" and applies its own default, which is the
    /// honest treatment of a number nobody supplied.
    public var distanceFeet: Double

    // MARK: - Finding the frame
    //
    // The three below are what let a mark be turned back into a photograph.
    // They are not needed to drive past it again — the coordinates and the
    // bearing do that on their own — but they are what a tool needs to open the
    // footage this tap was made during and cut the frame from the moment it
    // happened, rather than inferring it from where the vehicle later was.

    /// Seconds since the epoch: the clock the track, the motion trace and the
    /// sightings are all keyed to, and the only field that can line a mark up
    /// against a drive it was not recorded on.
    public var timestamp: TimeInterval

    /// Seconds from the first video frame — a seek position, nothing more.
    ///
    /// Nil where the camera had not yet reported a first frame, which is a
    /// fraction of a second at the top of a drive. Left empty rather than
    /// written as zero, because zero is a real offset meaning the opening frame
    /// and "we do not know" is not that.
    public var videoOffset: TimeInterval?

    /// Which drive's footage the offset is an offset into.
    ///
    /// Redundant while the file sits in that drive's own folder, and the whole
    /// answer once somebody merges a season of them into one spreadsheet.
    public var recordingID: UUID?

    public var id: UInt64 { uniqueID }

    /// The identity a row carries, and the name it is filed under once the file
    /// comes back in as an asset list.
    public var name: String { String(uniqueID) }

    public init(
        uniqueID: UInt64,
        index: Int,
        point: GeoPoint,
        courseDegrees: Double? = nil,
        distanceFeet: Double = 0,
        timestamp: TimeInterval = 0,
        videoOffset: TimeInterval? = nil,
        recordingID: UUID? = nil
    ) {
        self.uniqueID = uniqueID
        self.index = index
        self.point = point
        self.courseDegrees = courseDegrees
        self.distanceFeet = distanceFeet
        self.timestamp = timestamp
        self.videoOffset = videoOffset
        self.recordingID = recordingID
    }

    /// Make a mark at this moment, deriving its identity.
    public init(
        index: Int,
        timestamp: TimeInterval,
        point: GeoPoint,
        courseDegrees: Double? = nil,
        videoOffset: TimeInterval? = nil,
        recordingID: UUID? = nil
    ) {
        self.init(
            uniqueID: Self.identifier(timestamp: timestamp, point: point),
            index: index,
            point: point,
            courseDegrees: courseDegrees,
            timestamp: timestamp,
            videoOffset: videoOffset,
            recordingID: recordingID
        )
    }

    public var date: Date { Date(timeIntervalSince1970: timestamp) }

    // MARK: - Identity

    /// A number unique to one tap, from when and where it happened.
    ///
    /// FNV-1a, the same hash `DriveCoverage.fingerprint` uses, over a canonical
    /// rendering of the three inputs — canonical because the id has to come out
    /// identical every time the file is rewritten, and `"%.7f"` of a coordinate
    /// does not drift the way its shortest decimal form can.
    ///
    /// Folded to fifteen digits on purpose. A spreadsheet keeps only fifteen
    /// significant figures in a number, so a full 64-bit value pasted into Excel
    /// silently loses its last digits and stops matching — which for an id is
    /// worse than a shorter one. Fifteen digits leaves collisions at around one
    /// in twenty million for a survey of ten thousand marks.
    public static func identifier(timestamp: TimeInterval, point: GeoPoint) -> UInt64 {
        let canonical = String(
            format: "%.3f|%.7f|%.7f", timestamp, point.latitude, point.longitude
        )
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in canonical.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3
        }
        return hash % 1_000_000_000_000_000
    }

    // MARK: - CSV

    /// Written once when the file is created.
    ///
    /// The first six are the mark itself, and every one of their names is an
    /// alias the asset reader recognises except `tap`, which it ignores — `id`
    /// is its word for a target's name, so the unique id becomes the identity of
    /// anything photographed from this file on a later pass.
    ///
    /// The last three are how to find the frame. The reader ignores those too,
    /// which is what lets one file be both a list of places to drive past and a
    /// list of moments to cut out of a video.
    public static let csvHeader =
        "id,latitude,longitude,bearing,tap,distance_ft,video_offset_s,epoch,recording_id"

    /// How many fields a row had before the frame-finding columns were added.
    static let shortWidth = 6

    public var csvLine: String {
        let fields: [String] = [
            "\(uniqueID)",
            String(format: "%.7f", point.latitude),
            String(format: "%.7f", point.longitude),
            courseDegrees.map { String(format: "%.1f", $0) } ?? "",
            "\(index)",
            String(format: "%.0f", distanceFeet),
            videoOffset.map { String(format: "%.3f", $0) } ?? "",
            String(format: "%.3f", timestamp),
            recordingID?.uuidString ?? "",
        ]
        return fields.joined(separator: ",")
    }

    /// Read one row back. Returns nil for the header and for a torn final line.
    ///
    /// Accepts both widths. A file written before the frame-finding columns
    /// existed still lists real places somebody pointed at, and refusing to read
    /// it would throw that away over three absent fields.
    public init?(csvLine: some StringProtocol) {
        let fields = String(csvLine)
            .split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }

        guard fields.count >= Self.shortWidth,
              let uniqueID = UInt64(fields[0]),
              let latitude = Double(fields[1]),
              let longitude = Double(fields[2]),
              let index = Int(fields[4])
        else { return nil }

        func field(_ position: Int) -> String? {
            guard position < fields.count, !fields[position].isEmpty else { return nil }
            return fields[position]
        }

        self.init(
            uniqueID: uniqueID,
            index: index,
            point: GeoPoint(latitude: latitude, longitude: longitude),
            courseDegrees: Double(fields[3]),
            distanceFeet: Double(fields[5]) ?? 0,
            timestamp: field(7).flatMap(TimeInterval.init) ?? 0,
            videoOffset: field(6).flatMap(TimeInterval.init),
            recordingID: field(8).flatMap(UUID.init(uuidString:))
        )
    }

    /// Read a whole file, header and any torn last line dropped.
    public static func marks(inCSV text: String) -> [TapMark] {
        text.split(separator: "\n", omittingEmptySubsequences: true)
            .compactMap { TapMark(csvLine: $0) }
    }
}
