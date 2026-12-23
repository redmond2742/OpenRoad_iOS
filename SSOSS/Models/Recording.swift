//
//  Recording.swift
//  SSOSS
//

import Foundation
import SSOSSKit

/// One drive: a video, the GPS track taken alongside it, and whatever the
/// processor has made of the pair.
///
/// Everything lives in a single directory named for the recording's id, so a
/// session can be copied off the phone whole.
struct Recording: Identifiable, Codable, Hashable {
    let id: UUID
    var startedAt: Date
    var duration: TimeInterval

    /// The wall-clock instant of the video's first frame.
    ///
    /// This is what makes the app's sync automatic: a sighting at time *t* sits
    /// at `t - videoStartWallClock` seconds into the movie. On the desktop this
    /// had to be established by hand, frame by frame.
    var videoStartWallClock: Date

    var pointCount: Int
    var distanceFeet: Double
    var status: Status
    /// Feed the sightings were computed against, for the Library to show.
    var feedName: String?

    /// False while a drive is still being recorded.
    ///
    /// The manifest is written the moment recording starts, so a drive cut short
    /// by a flat battery or the system killing the app leaves something behind
    /// that says what it was. Anything still false on launch was interrupted and
    /// gets repaired from its journal.
    ///
    /// Defaults to true so every `recording.json` written before this existed —
    /// all of which were written at the end of a completed drive — reads as
    /// complete.
    var isComplete: Bool = true

    /// Whether this drive filmed anything.
    ///
    /// False for a GPS-only drive, where the camera was never started. It is
    /// not the same question as `RecordingStore.hasVideo`, which asks the
    /// filesystem — a drive whose footage was deleted to free space answers
    /// true here and false there, and the two cases deserve different words:
    /// one lost something, the other never had it.
    ///
    /// Defaults to true, so every `recording.json` written before this existed
    /// — all of which filmed — reads correctly.
    var recordedVideo: Bool = true

    /// Whether this drive kept its GPS track.
    ///
    /// False for a video-only drive. As with `recordedVideo`, this is what
    /// the drive was asked to do, not what is on disk — a track that was
    /// wanted and never arrived, because location was refused, is a different
    /// story and deserves different words.
    var recordedTrack: Bool = true

    /// A timestamp pass still to run on this drive's video, or nil.
    ///
    /// Written when the pass is asked for — in the manifest at the start of a
    /// drive, or when "Add timestamp" is tapped — and cleared only once the
    /// stamped file is in place. Anything still set at launch was interrupted,
    /// or was waiting for space, and is run again.
    var pendingTimestamp: VideoTimestampJob?

    /// True once the drive's own `video.mov` carries the stamp.
    ///
    /// A stamped copy beside the original is a filesystem question instead
    /// (`RecordingStore.hasTimestampedVideo`), the same way `hasVideo` is.
    var videoHasTimestamp: Bool = false

    /// Footage filmed after the screen was locked and unlocked, still to be
    /// joined onto `video.mov`.
    ///
    /// iOS takes the camera from every app while the screen is locked, so a
    /// drive that went through the power button is filmed in pieces. Each new
    /// piece is written here as it starts — in the manifest, so a drive cut
    /// short keeps the list — and the list is emptied once the pieces are one
    /// file. Anything left at launch is joined then.
    var pendingVideoParts: [VideoPart] = []

    /// One initialiser, with `id` defaulted.
    ///
    /// There were two, identical but for `isComplete` and a default on `id`,
    /// which meant overload resolution decided which one a call site got —
    /// and that a field added to one of them was silently missing from half
    /// the app's recordings.
    init(
        id: UUID = UUID(),
        startedAt: Date,
        duration: TimeInterval,
        videoStartWallClock: Date,
        pointCount: Int,
        distanceFeet: Double,
        status: Status = .notProcessed,
        feedName: String? = nil,
        isComplete: Bool = true,
        recordedVideo: Bool = true,
        recordedTrack: Bool = true,
        pendingTimestamp: VideoTimestampJob? = nil,
        videoHasTimestamp: Bool = false,
        pendingVideoParts: [VideoPart] = []
    ) {
        self.id = id
        self.startedAt = startedAt
        self.duration = duration
        self.videoStartWallClock = videoStartWallClock
        self.pointCount = pointCount
        self.distanceFeet = distanceFeet
        self.status = status
        self.feedName = feedName
        self.isComplete = isComplete
        self.recordedVideo = recordedVideo
        self.recordedTrack = recordedTrack
        self.pendingTimestamp = pendingTimestamp
        self.videoHasTimestamp = videoHasTimestamp
        self.pendingVideoParts = pendingVideoParts
    }

    /// Hand-written for the reason `Status` documents just below: the
    /// synthesised decoder demands every key, so adding `isComplete` would have
    /// made every `recording.json` on disk fail to decode — and `reload` drops
    /// what it cannot decode, silently erasing the library.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        duration = try container.decode(TimeInterval.self, forKey: .duration)
        videoStartWallClock = try container.decode(Date.self, forKey: .videoStartWallClock)
        pointCount = try container.decodeIfPresent(Int.self, forKey: .pointCount) ?? 0
        distanceFeet = try container.decodeIfPresent(Double.self, forKey: .distanceFeet) ?? 0
        status = try container.decodeIfPresent(Status.self, forKey: .status) ?? .notProcessed
        feedName = try container.decodeIfPresent(String.self, forKey: .feedName)
        isComplete = try container.decodeIfPresent(Bool.self, forKey: .isComplete) ?? true
        recordedVideo = try container.decodeIfPresent(
            Bool.self, forKey: .recordedVideo) ?? true
        recordedTrack = try container.decodeIfPresent(
            Bool.self, forKey: .recordedTrack) ?? true
        pendingTimestamp = try container.decodeIfPresent(
            VideoTimestampJob.self, forKey: .pendingTimestamp)
        videoHasTimestamp = try container.decodeIfPresent(
            Bool.self, forKey: .videoHasTimestamp) ?? false
        pendingVideoParts = try container.decodeIfPresent(
            [VideoPart].self, forKey: .pendingVideoParts) ?? []
    }

    enum Status: Codable, Hashable {
        case notProcessed
        case processing
        case processed(
            sightingCount: Int, imageCount: Int, pavementCount: Int = 0,
            eventCount: Int = 0
        )
        case failed(reason: String)

        /// Hand-written so `pavementCount` and `eventCount` can be absent.
        ///
        /// A default value on the case does nothing for `Codable` — the
        /// synthesised decoder still demands every key. Adding the third
        /// associated value therefore made every `recording.json` written by an
        /// earlier build fail to decode, which silently erased the whole
        /// recording from the library rather than erroring. The wire format
        /// below is byte-identical to the synthesised one, so a file written
        /// here still reads on an older build.
        private enum CodingKeys: String, CodingKey {
            case notProcessed, processing, processed, failed
        }

        private enum ProcessedKeys: String, CodingKey {
            case sightingCount, imageCount, pavementCount, eventCount
        }

        private enum FailedKeys: String, CodingKey {
            case reason
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)

            if container.contains(.processed) {
                let nested = try container.nestedContainer(
                    keyedBy: ProcessedKeys.self, forKey: .processed
                )
                self = .processed(
                    sightingCount: try nested.decode(Int.self, forKey: .sightingCount),
                    imageCount: try nested.decode(Int.self, forKey: .imageCount),
                    pavementCount: try nested.decodeIfPresent(
                        Int.self, forKey: .pavementCount
                    ) ?? 0,
                    eventCount: try nested.decodeIfPresent(
                        Int.self, forKey: .eventCount
                    ) ?? 0
                )
            } else if container.contains(.failed) {
                let nested = try container.nestedContainer(
                    keyedBy: FailedKeys.self, forKey: .failed
                )
                self = .failed(reason: try nested.decode(String.self, forKey: .reason))
            } else if container.contains(.processing) {
                self = .processing
            } else {
                self = .notProcessed
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)

            switch self {
            case .notProcessed:
                _ = container.nestedContainer(
                    keyedBy: ProcessedKeys.self, forKey: .notProcessed
                )
            case .processing:
                _ = container.nestedContainer(
                    keyedBy: ProcessedKeys.self, forKey: .processing
                )
            case .processed(let sightings, let images, let pavement, let events):
                var nested = container.nestedContainer(
                    keyedBy: ProcessedKeys.self, forKey: .processed
                )
                try nested.encode(sightings, forKey: .sightingCount)
                try nested.encode(images, forKey: .imageCount)
                try nested.encode(pavement, forKey: .pavementCount)
                try nested.encode(events, forKey: .eventCount)
            case .failed(let reason):
                var nested = container.nestedContainer(
                    keyedBy: FailedKeys.self, forKey: .failed
                )
                try nested.encode(reason, forKey: .reason)
            }
        }
    }
}

// MARK: - Presentation

extension Recording {
    var distanceMiles: Double { distanceFeet / Geo.feetPerMile }

    var averageSpeedMph: Double {
        guard duration > 0 else { return 0 }
        return (distanceFeet / duration) * Geo.ftpsToMph
    }

    var sightingCount: Int {
        if case .processed(let sightings, _, _, _) = status { return sightings }
        return 0
    }

    var imageCount: Int {
        if case .processed(_, let images, _, _) = status { return images }
        return 0
    }

    var pavementCount: Int {
        if case .processed(_, _, let pavement, _) = status { return pavement }
        return 0
    }

    var drivingEventCount: Int {
        if case .processed(_, _, _, let events) = status { return events }
        return 0
    }

    var isProcessed: Bool {
        if case .processed = status { return true }
        return false
    }
}

extension Recording.Status {
    var label: String {
        switch self {
        case .notProcessed: "Not processed"
        case .processing: "Processing…"
        case .processed(let sightings, _, let pavement, let events):
            [
                sightings == 1 ? "1 sighting" : "\(sightings) sightings",
                pavement > 0 ? "\(pavement) pavement" : nil,
                events > 0 ? "\(events) event\(events == 1 ? "" : "s")" : nil,
            ]
            .compactMap { $0 }
            .joined(separator: " · ")
        case .failed: "Failed"
        }
    }
}

/// A sight-distance image on disk, with the sighting that produced it.
struct SightingImage: Identifiable, Codable, Hashable {
    var id: String { "\(recordingID)/\(fileName)" }

    let recordingID: UUID
    let fileName: String
    let sighting: Sighting
    /// Which pass produced it, and therefore which gallery and tag scheme it
    /// belongs to. Was a bare `isAsset` flag until signal close-ups became a
    /// third thing a `SightingImage` could be.
    var kind: PhotoKind = .sightDistance

    var isAsset: Bool { kind == .asset }

    /// Cut at a Photo-Tap mark rather than at a target from a loaded source.
    var isTap: Bool { TapPhoto.isTap(sighting) }

    /// An asset's own name, or the intersection a signal approach belongs to.
    ///
    /// The CSV's `name` column is the whole point of naming an asset, so it is
    /// the label — not folded into the "NB approach of X & Y" phrasing that
    /// suits an intersection and reads as nonsense for a sign.
    var caption: String {
        if isAsset { return assetName }
        let streets = sighting.streetNames.filter { !$0.isEmpty }.joined(separator: " & ")
        let leg = sighting.legName.map { "\($0) approach" } ?? "Approach"
        return "\(leg) of \(streets)"
    }

    var detail: String {
        if isTap {
            return [TapPhoto.distancePhrase(feet: sighting.sightDistanceFeet),
                    sighting.legName.map { "\($0) travel" }]
                .compactMap { $0 }
                .joined(separator: " · ")
        }
        if isAsset {
            let bits = [assetKind, "\(Int(sighting.sightDistanceFeet)) ft from",
                        sighting.legName.map { "\($0) travel" }]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
            return bits.joined(separator: " · ")
        }
        return "#\(sighting.objectID) · \(Int(sighting.sightDistanceFeet)) ft"
    }

    /// The CSV `name` column.
    var assetName: String {
        sighting.streetNames.first.map { $0.isEmpty ? "Asset" : $0 } ?? "Asset"
    }

    /// The CSV `type` and `notes`, which the reader joins together.
    var assetKind: String {
        sighting.streetNames.count > 1 ? sighting.streetNames[1] : ""
    }
}

/// A pavement-condition photo on disk, with the rough segment that produced it.
struct PavementImage: Identifiable, Codable, Hashable {
    var id: String { "\(recordingID)/\(fileName)" }

    let recordingID: UUID
    let fileName: String
    let segment: RoughSegment

    /// Deterministic, so re-processing overwrites rather than accumulating.
    static func fileName(for segment: RoughSegment) -> String {
        "rough-\(segment.severity.rawValue)-\(segment.id).jpg"
    }

    var caption: String {
        "\(segment.severity.title) pavement"
    }

    var detail: String {
        "\(Int(segment.lengthFeet)) ft · \(Int(segment.speedMphAtPeak)) mph · "
            + String(format: "%.2fg peak", abs(segment.peakVerticalG))
    }

    var recordedAt: Date { Date(timeIntervalSince1970: segment.peakTime) }
}

/// One drive's coverage, as written beside its track.
///
/// Carries the identity of the feed it was computed against, because coverage
/// is a statement about *this* feed's approaches: import a different one and
/// every key in here may name something that no longer exists. A file stamped
/// with the wrong feed is ignored rather than half-believed — re-processing the
/// drive is what brings it back.
struct DriveCoverage: Codable {
    var feedFingerprint: String
    var passes: [ApproachPass]

    /// A stable name for the loaded feed.
    ///
    /// Deliberately not `hashValue`: Swift seeds that per process, so a stored
    /// one would mismatch on the very next launch and every drive would look
    /// stale forever. FNV-1a over the sorted source ids is boring and
    /// reproducible, which is the whole requirement.
    static func fingerprint(of intersections: [IntersectionSpec]) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for id in intersections.map(\.sourceID).sorted() {
            for byte in id.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 0x100_0000_01b3
            }
        }
        return "\(intersections.count)-" + String(hash, radix: 16)
    }
}

/// One driving event as it exists on disk: the analysis, plus the clip and the
/// still frame cut from the drive footage.
///
/// The poster frame is what makes the list and the map callouts cheap — a
/// thumbnail out of `DiskImage` rather than a decoded video — and it is the only
/// thing to show at all when the clip is missing.
struct DrivingEventRecord: Identifiable, Codable, Hashable {
    var id: String { "\(recordingID)/\(event.id)" }

    let recordingID: UUID
    let event: DrivingEvent

    /// Deterministic, so re-processing overwrites rather than accumulating.
    static func clipFileName(for event: DrivingEvent) -> String {
        "event-\(event.id).mov"
    }

    static func posterFileName(for event: DrivingEvent) -> String {
        "event-\(event.id).jpg"
    }

    var clipFileName: String { Self.clipFileName(for: event) }
    var posterFileName: String { Self.posterFileName(for: event) }

    /// Whether the footage for this moment exists.
    ///
    /// False for an event detected with the app in the background: iOS suspends
    /// capture there, so the motion and the GPS carry on while the video stops.
    /// The event is still worth a pin.
    var hasClip: Bool { event.clipFileName != nil }

    var caption: String {
        "\(event.severity.title) \(event.kind.noun)"
    }

    var detail: String {
        String(format: "%.2fg", event.peakG)
            + " · \(Int(event.speedMphAtStart.rounded())) → "
            + "\(Int(event.speedMphAtEnd.rounded())) mph"
    }

    var recordedAt: Date { Date(timeIntervalSince1970: event.peakTime) }
}

// MARK: - Something a person can tag

/// A photo reduced to what tagging needs, whichever pass produced it.
///
/// The three image types describe themselves differently — a sight-distance
/// photo has an approach and a required distance, an asset has a name and a
/// type, a pavement segment has a severity and a length — and none of that
/// matters to the reviewer, which only needs something to show and something to
/// write. Flattening them here is what lets one swipe screen and one tag row
/// serve all three instead of three near-copies.
///
/// A value type with no closures on purpose: it has to be `Hashable` for
/// SwiftUI to diff a queue of them.
struct TaggablePhoto: Identifiable, Hashable {
    let recordingID: UUID
    let fileName: String
    let kind: PhotoKind
    /// When the vehicle passed the thing, not when the photo was reviewed.
    let observedAt: Date
    /// The non-approach subject, for provenance: a `RoughSegment.id` or an
    /// asset's CSV name. Nil for a signal approach, which has a real key.
    let subjectID: String?
    /// Carried only for the two kinds cut from a `Sighting`, because an
    /// observation of an approach denormalises its street names and distance.
    let sighting: Sighting?
    /// What the accelerometer measured, for pavement photos only.
    ///
    /// Not a tag and never overwritten by one: the grid colours the badge from
    /// this, while a person's judgement of it lives in the observation.
    let severity: PavementSeverity?

    let caption: String
    let detail: String
    let url: URL

    var id: String { "\(recordingID)/\(fileName)" }
}

extension TaggablePhoto {
    init(_ image: SightingImage, url: URL) {
        self.init(
            recordingID: image.recordingID,
            fileName: image.fileName,
            kind: image.kind,
            observedAt: Date(timeIntervalSince1970: image.sighting.timestamp),
            subjectID: image.isAsset ? image.assetName : nil,
            sighting: image.sighting,
            severity: nil,
            caption: image.caption,
            detail: image.detail,
            url: url
        )
    }

    init(_ image: PavementImage, url: URL) {
        self.init(
            recordingID: image.recordingID,
            fileName: image.fileName,
            kind: .pavement,
            observedAt: Date(timeIntervalSince1970: image.segment.peakTime),
            subjectID: image.segment.id,
            sighting: nil,
            severity: image.segment.severity,
            caption: image.caption,
            detail: image.detail,
            url: url
        )
    }
}
