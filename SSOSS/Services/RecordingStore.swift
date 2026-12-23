//
//  RecordingStore.swift
//  SSOSS
//

import Foundation
import SSOSSKit

/// Where recordings live on disk.
///
/// One directory per recording:
///
///     Recordings/<uuid>/video.mov
///                      /track.gpx
///                      /motion.csv
///                      /recording.json
///                      /sightings.json
///                      /pavement.json
///                      /events.json
///                      /coverage.json
///                      /images/2.0-California Blvd-....jpg
///                      /pavement/rough-....jpg
///                      /assets/sign-....jpg
///                      /events/event-harshBraking-....mov
///
/// Keeping a session self-contained means it can be copied off the phone whole
/// and fed straight to the desktop tool.
@MainActor
final class RecordingStore: ObservableObject {

    @Published private(set) var recordings: [Recording] = []

    private let root: URL
    private let fileManager = FileManager.default

    /// What `allPhotos` last found, per drive.
    ///
    /// That call is two JSON decodes and four directory scans, and the galleries,
    /// the review queues and the pending badge all ask for it — several times per
    /// render between them. Nothing on disk changes without going through this
    /// class or a reload, so the answer is worth keeping until one of those
    /// happens.
    private var photoCache: [UUID: RecordingPhotos] = [:]

    /// Everything one drive produced, sorted by the pass that produced it.
    struct RecordingPhotos {
        var sight: [SightingImage] = []
        var signals: [SightingImage] = []
        var assets: [SightingImage] = []
        var pavement: [PavementImage] = []
    }

    /// Forget what was read for one drive, or for all of them.
    func invalidatePhotoCache(for id: UUID? = nil) {
        if let id { photoCache[id] = nil } else { photoCache.removeAll() }
    }

    init(root: URL? = nil) {
        self.root = root ?? Self.defaultRoot
        try? fileManager.createDirectory(at: self.root, withIntermediateDirectories: true)
        reload()
    }

    static var defaultRoot: URL {
        let documents = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask
        )[0]
        return documents.appendingPathComponent("Recordings", isDirectory: true)
    }

    // MARK: - Paths

    func directory(for id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func videoURL(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("video.mov")
    }

    /// A copy of the footage with the date and time drawn on, written beside
    /// the original when a timestamp pass is asked not to overwrite it.
    func timestampedVideoURL(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("video-timestamped.mov")
    }

    /// Footage filmed after a locked screen, not yet joined onto `video.mov`.
    func videoPartURL(_ part: VideoPart, for id: UUID) -> URL {
        directory(for: id).appendingPathComponent(part.fileName)
    }

    /// Every unjoined piece on disk, whatever the manifest says.
    ///
    /// Asked of the filesystem, like `hasVideo`: these are what freeing a
    /// drive's video space has to remove, and a piece the manifest lost track
    /// of takes up just as much room.
    func videoPartURLs(for id: UUID) -> [URL] {
        let contents = (try? fileManager.contentsOfDirectory(
            at: directory(for: id), includingPropertiesForKeys: nil
        )) ?? []
        return contents.filter {
            $0.lastPathComponent.hasPrefix("video-part") && $0.pathExtension == "mov"
        }
    }

    func trackURL(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("track.gpx")
    }

    func sightingsURL(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("sightings.json")
    }

    func imagesDirectory(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("images", isDirectory: true)
    }

    func motionURL(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("motion.csv")
    }

    /// Pavement photos live apart from `images/` on purpose: `allImages()` feeds
    /// the Clear/Obstructed review queue and its badge, and a rough-road photo
    /// is not something anyone classifies as a sight-distance obstruction.
    func pavementDirectory(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("pavement", isDirectory: true)
    }

    /// Photos of fixed assets from a CSV list. Separate from `images/` for the
    /// same reason pavement is: an asset is judged Present or Damaged, not
    /// Clear or Obstructed, so it must not land in that review queue.
    func assetsDirectory(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("assets", isDirectory: true)
    }

    /// Photos cut at Photo-Tap marks, and the sightings that describe them.
    ///
    /// Kept apart from `assets/` and `sightings.json` because they come from
    /// the drive's own `taps.csv`, not from any loaded source: they are cut on a
    /// drive processed with no sources at all, and replaced whenever the tap
    /// distance changes without touching the sight-distance photos.
    func tapsDirectory(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("taps", isDirectory: true)
    }

    func tapSightingsURL(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("tap-sightings.json")
    }

    /// Close-ups of signal heads, taken on the same pass as the sight-distance
    /// frame but from much nearer. Apart from `images/` for the same reason as
    /// the others: they answer a different question and carry different tags.
    func signalsDirectory(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("signals", isDirectory: true)
    }

    func signalImageURL(_ image: SightingImage) -> URL {
        signalsDirectory(for: image.recordingID).appendingPathComponent(image.fileName)
    }

    func segmentsURL(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("pavement.json")
    }

    /// Clips and poster frames for harsh braking and acceleration. Apart from
    /// the photo directories on purpose: an event is a video, nobody tags it,
    /// and it must not turn up in a review queue.
    func eventsDirectory(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("events", isDirectory: true)
    }

    func eventsURL(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("events.json")
    }

    /// Which approaches this drive actually covered.
    func coverageURL(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("coverage.json")
    }

    func eventClipURL(_ record: DrivingEventRecord) -> URL {
        eventsDirectory(for: record.recordingID)
            .appendingPathComponent(record.clipFileName)
    }

    func eventPosterURL(_ record: DrivingEventRecord) -> URL {
        eventsDirectory(for: record.recordingID)
            .appendingPathComponent(record.posterFileName)
    }

    private func metadataURL(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("recording.json")
    }

    // MARK: - Reading

    func reload() {
        photoCache.removeAll()
        let directories = (try? fileManager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil
        )) ?? []

        recordings = directories
            .compactMap { url -> Recording? in
                guard let id = UUID(uuidString: url.lastPathComponent) else { return nil }
                guard var recording = recording(id: id) else { return nil }
                // A drive that never got to write its track was interrupted.
                if !recording.isComplete { recording = recover(recording) }
                return recording
            }
            .sorted { $0.startedAt > $1.startedAt }
    }

    /// Rebuild what an interrupted drive managed to write.
    ///
    /// The journal holds every GPS fix and motion sample that reached disk, and
    /// the video — fragmented while recording — plays up to wherever it was cut.
    /// Converting the journal into the same `track.gpx` and `motion.csv` a clean
    /// stop would have produced means the rest of the app needs to know nothing
    /// about interruption: the drive processes exactly like any other.
    private func recover(_ recording: Recording) -> Recording {
        let directory = directory(for: recording.id)
        let points = RecordingJournal.recoverTrack(from: directory)
        let motion = RecordingJournal.recoverMotion(from: directory)

        var repaired = recording
        repaired.isComplete = true
        repaired.pointCount = points.count

        if let first = points.first, let last = points.last {
            repaired.duration = max(last.timestamp - first.timestamp, 0)
            repaired.distanceFeet = zip(points, points.dropFirst()).reduce(0) {
                $0 + Geo.haversineFeet(
                    $1.0.point.latitude, $1.0.point.longitude,
                    $1.1.point.latitude, $1.1.point.longitude
                )
            }
            // The first fix is the closest thing left to when the video started;
            // the exact first-frame instant died with the app.
            repaired.videoStartWallClock = Date(timeIntervalSince1970: first.timestamp)
        }

        if !points.isEmpty {
            let gpx = GPXTrack.write(points, name: "OpenRoad (recovered)")
            try? gpx.write(to: trackURL(for: recording.id), atomically: true, encoding: .utf8)
        }
        if !motion.isEmpty { try? saveMotion(motion, for: recording.id) }

        try? saveMetadata(repaired)
        RecordingJournal.discard(in: directory)
        return repaired
    }

    func recording(id: UUID) -> Recording? {
        guard let data = try? Data(contentsOf: metadataURL(for: id)) else { return nil }
        return try? JSONDecoder().decode(Recording.self, from: data)
    }

    func track(for id: UUID) throws -> [TrackPoint] {
        try GPXTrack.read(contentsOf: trackURL(for: id))
    }

    /// Raw vertical acceleration, as `timestamp,verticalG` a line.
    ///
    /// Kept rather than discarded after processing so the sensitivity can be
    /// changed and the drive re-analysed, instead of re-driven.
    func motion(for id: UUID) -> [MotionSample] {
        guard let text = try? String(contentsOf: motionURL(for: id), encoding: .utf8)
        else { return [] }

        return text.split(separator: "\n").compactMap(MotionSample.init(csvLine:))
    }

    func segments(for id: UUID) -> [RoughSegment] {
        guard let data = try? Data(contentsOf: segmentsURL(for: id)) else { return [] }
        return (try? JSONDecoder().decode([RoughSegment].self, from: data)) ?? []
    }

    func events(for id: UUID) -> [DrivingEventRecord] {
        guard let data = try? Data(contentsOf: eventsURL(for: id)),
              let events = try? JSONDecoder().decode([DrivingEvent].self, from: data)
        else { return [] }
        return events.map { DrivingEventRecord(recordingID: id, event: $0) }
    }

    /// One drive's coverage, if it was computed against the feed loaded now.
    ///
    /// A file stamped with a different feed comes back empty rather than
    /// wrong: its keys describe approaches from a feed that is no longer
    /// loaded, and quietly folding those in would put pins on the map for
    /// junctions the current feed does not have.
    func coverage(for id: UUID, feedFingerprint: String) -> [ApproachPass] {
        guard let data = try? Data(contentsOf: coverageURL(for: id)),
              let stored = try? JSONDecoder().decode(DriveCoverage.self, from: data),
              stored.feedFingerprint == feedFingerprint
        else { return [] }
        return stored.passes
    }

    func saveCoverage(
        _ passes: [ApproachPass], for id: UUID, feedFingerprint: String
    ) throws {
        _ = try prepareDirectory(for: id)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let stored = DriveCoverage(feedFingerprint: feedFingerprint, passes: passes)
        try encoder.encode(stored).write(to: coverageURL(for: id), options: .atomic)
    }

    func clearCoverage(for id: UUID) {
        try? fileManager.removeItem(at: coverageURL(for: id))
    }

    /// Every driving event across every drive, most recent first.
    func allEvents() -> [DrivingEventRecord] {
        recordings
            .flatMap { events(for: $0.id) }
            .sorted { $0.event.peakTime > $1.event.peakTime }
    }

    func sightings(for id: UUID) -> [Sighting] {
        guard let data = try? Data(contentsOf: sightingsURL(for: id)) else { return [] }
        return (try? JSONDecoder().decode([Sighting].self, from: data)) ?? []
    }

    func tapSightings(for id: UUID) -> [Sighting] {
        guard let data = try? Data(contentsOf: tapSightingsURL(for: id)) else { return [] }
        return (try? JSONDecoder().decode([Sighting].self, from: data)) ?? []
    }

    /// The Photo-Tap marks made on a drive.
    func tapMarks(for id: UUID) -> [TapMark] {
        TapMarkRecorder.marks(in: directory(for: id))
    }

    /// Every processed image across every recording, newest recording first.
    func allImages() -> [SightingImage] {
        recordings.flatMap { images(for: $0.id) }
    }

    /// All three photo kinds for one drive, decoding each file once.
    ///
    /// `images(for:)` and `assetImages(for:)` each decode the *same*
    /// `sightings.json`, so asking for both — which counting a review queue over
    /// every kind does — read and parsed it twice per recording. This does one
    /// sightings decode, one segments decode, and one scan per directory.
    func allPhotos(for id: UUID) -> RecordingPhotos {
        if let cached = photoCache[id] { return cached }

        let sightings = sightings(for: id)
        let segments = segments(for: id)

        func present(_ directory: URL) -> Set<String> {
            Set(
                ((try? fileManager.contentsOfDirectory(
                    at: directory, includingPropertiesForKeys: nil
                )) ?? []).map(\.lastPathComponent)
            )
        }

        let inImages = present(imagesDirectory(for: id))
        let inSignals = present(signalsDirectory(for: id))
        let inAssets = present(assetsDirectory(for: id))
        let inTaps = present(tapsDirectory(for: id))
        let inPavement = present(pavementDirectory(for: id))

        func sightingImages(
            in existing: Set<String>, kind: PhotoKind, from sightings: [Sighting]
        ) -> [SightingImage] {
            sightings.compactMap { sighting in
                let fileName = "\(sighting.descriptionText).jpg"
                guard existing.contains(fileName) else { return nil }
                return SightingImage(
                    recordingID: id, fileName: fileName, sighting: sighting, kind: kind
                )
            }
        }

        let photos = RecordingPhotos(
            sight: sightingImages(in: inImages, kind: .sightDistance, from: sightings),
            signals: sightingImages(in: inSignals, kind: .signal, from: sightings),
            // Tap photos are asset photos — same tags, same review — filed
            // from their own folder and record.
            assets: sightingImages(in: inAssets, kind: .asset, from: sightings)
                + sightingImages(in: inTaps, kind: .asset, from: tapSightings(for: id)),
            pavement: segments.compactMap { segment in
                let fileName = PavementImage.fileName(for: segment)
                guard inPavement.contains(fileName) else { return nil }
                return PavementImage(recordingID: id, fileName: fileName, segment: segment)
            }
        )
        photoCache[id] = photos
        return photos
    }

    /// Asset photos for one drive, newest first.
    func assetImages(for id: UUID) -> [SightingImage] {
        allPhotos(for: id).assets
    }

    func allAssetImages() -> [SightingImage] {
        recordings.flatMap { assetImages(for: $0.id) }
    }

    func assetImageURL(_ image: SightingImage) -> URL {
        let directory = TapPhoto.isTap(image.sighting)
            ? tapsDirectory(for: image.recordingID)
            : assetsDirectory(for: image.recordingID)
        return directory.appendingPathComponent(image.fileName)
    }

    func images(for id: UUID) -> [SightingImage] {
        images(for: id, in: imagesDirectory(for: id))
    }

    private func images(
        for id: UUID, in directory: URL, kind: PhotoKind = .sightDistance
    ) -> [SightingImage] {
        let existing = Set(
            ((try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil))
                ?? []).map(\.lastPathComponent)
        )

        return sightings(for: id).compactMap { sighting in
            let fileName = "\(sighting.descriptionText).jpg"
            guard existing.contains(fileName) else { return nil }
            return SightingImage(
                recordingID: id, fileName: fileName, sighting: sighting, kind: kind
            )
        }
    }

    func imageURL(_ image: SightingImage) -> URL {
        imagesDirectory(for: image.recordingID).appendingPathComponent(image.fileName)
    }

    func pavementImages(for id: UUID) -> [PavementImage] {
        let directory = pavementDirectory(for: id)
        let existing = Set(
            ((try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil))
                ?? []).map(\.lastPathComponent)
        )

        return segments(for: id).compactMap { segment in
            let fileName = PavementImage.fileName(for: segment)
            guard existing.contains(fileName) else { return nil }
            return PavementImage(recordingID: id, fileName: fileName, segment: segment)
        }
    }

    func pavementImageURL(_ image: PavementImage) -> URL {
        pavementDirectory(for: image.recordingID).appendingPathComponent(image.fileName)
    }

    // MARK: - Writing

    /// Create the directory for a new recording and hand back where the video
    /// should be written.
    func prepareDirectory(for id: UUID) throws -> URL {
        let directory = directory(for: id)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    func save(_ recording: Recording, track: [TrackPoint]) throws {
        _ = try prepareDirectory(for: recording.id)

        // No file at all rather than an empty one. An empty `track.gpx` is a
        // claim that a track was taken and holds nothing, which is what a
        // drive whose GPS failed looks like; a drive that was never keeping
        // one should leave nothing to misread.
        if track.isEmpty {
            try? fileManager.removeItem(at: trackURL(for: recording.id))
        } else {
            let gpx = GPXTrack.write(
                track,
                name: "OpenRoad \(recording.startedAt.formatted(date: .abbreviated, time: .shortened))"
            )
            try gpx.write(to: trackURL(for: recording.id), atomically: true, encoding: .utf8)
        }

        try saveMetadata(recording)
        reload()
    }

    func saveMetadata(_ recording: Recording) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(recording).write(to: metadataURL(for: recording.id), options: .atomic)

        if let index = recordings.firstIndex(where: { $0.id == recording.id }) {
            recordings[index] = recording
        }
    }

    func saveSightings(_ sightings: [Sighting], for id: UUID) throws {
        photoCache[id] = nil
        try sightings.jsonData().write(to: sightingsURL(for: id), options: .atomic)
    }

    func saveTapSightings(_ sightings: [Sighting], for id: UUID) throws {
        photoCache[id] = nil
        try sightings.jsonData().write(to: tapSightingsURL(for: id), options: .atomic)
    }

    func clearTapPhotos(for id: UUID) {
        photoCache[id] = nil
        try? fileManager.removeItem(at: tapsDirectory(for: id))
        try? fileManager.removeItem(at: tapSightingsURL(for: id))
    }

    func saveMotion(_ samples: [MotionSample], for id: UUID) throws {
        guard !samples.isEmpty else { return }
        // The line format, and the reasoning behind it, live on `MotionSample`
        // so that this and the crash journal cannot drift apart.
        var text = ""
        text.reserveCapacity(samples.count * 42)
        for sample in samples {
            text += sample.csvLine
            text += "\n"
        }
        try text.write(to: motionURL(for: id), atomically: true, encoding: .utf8)
    }

    func saveSegments(_ segments: [RoughSegment], for id: UUID) throws {
        photoCache[id] = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(segments).write(to: segmentsURL(for: id), options: .atomic)
    }

    func saveEvents(_ events: [DrivingEvent], for id: UUID) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(events).write(to: eventsURL(for: id), options: .atomic)
    }

    /// Make the events directory and hand it back, for the extractor to write
    /// clips into.
    @discardableResult
    func prepareEventsDirectory(for id: UUID) throws -> URL {
        let directory = eventsDirectory(for: id)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    func updateStatus(_ status: Recording.Status, for id: UUID) {
        guard var recording = recording(id: id) else { return }
        recording.status = status
        try? saveMetadata(recording)
    }

    // MARK: - Deleting

    func delete(_ recording: Recording) {
        photoCache[recording.id] = nil
        try? fileManager.removeItem(at: directory(for: recording.id))
        recordings.removeAll { $0.id == recording.id }
    }

    /// Remove previously extracted output, so a re-process starts clean.
    ///
    /// Split in two because the passes are independent. Clearing the
    /// sight-distance images before a pavement-only run — one with no feed
    /// loaded — would delete work that nothing is about to regenerate.
    ///
    /// The motion trace is deliberately kept by both: it is the raw evidence,
    /// and re-processing at a different sensitivity is exactly why it is stored.
    func clearSightingImages(for id: UUID) {
        photoCache[id] = nil
        try? fileManager.removeItem(at: imagesDirectory(for: id))
        // Close-ups come out of the same pass and the same sightings.json, so
        // they are cleared with it — leaving them would strand photos of
        // distances no longer being asked for.
        try? fileManager.removeItem(at: signalsDirectory(for: id))
        try? fileManager.removeItem(at: sightingsURL(for: id))
    }

    func clearPavement(for id: UUID) {
        photoCache[id] = nil
        try? fileManager.removeItem(at: pavementDirectory(for: id))
        try? fileManager.removeItem(at: assetsDirectory(for: id))
        try? fileManager.removeItem(at: segmentsURL(for: id))
    }

    /// Remove one photo from disk.
    ///
    /// Every gallery, queue and count is gated on the file actually being there
    /// — `allPhotos` cross-references the sightings and segments against a
    /// directory listing — so deleting the file is the whole operation. Nothing
    /// has to be unindexed.
    ///
    /// Hands back what it deleted, so it can be put straight back.
    @discardableResult
    func deletePhoto(_ photo: TaggablePhoto) -> Data? {
        let data = try? Data(contentsOf: photo.url)
        try? fileManager.removeItem(at: photo.url)
        photoCache[photo.recordingID] = nil
        return data
    }

    /// Put a deleted photo back exactly where it was.
    func restorePhoto(_ photo: TaggablePhoto, data: Data) {
        try? fileManager.createDirectory(
            at: photo.url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try? data.write(to: photo.url, options: .atomic)
        photoCache[photo.recordingID] = nil
    }

    /// Remove one event: its clip, its poster, and its entry in `events.json`.
    ///
    /// The entry has to go with the files. Leaving it would put a pin back on
    /// the map pointing at a clip that is no longer there, and re-processing is
    /// the only thing that should ever bring an event back.
    func deleteEvent(_ record: DrivingEventRecord) {
        try? fileManager.removeItem(at: eventClipURL(record))
        try? fileManager.removeItem(at: eventPosterURL(record))
        let remaining = events(for: record.recordingID)
            .map(\.event)
            .filter { $0.id != record.event.id }
        try? saveEvents(remaining, for: record.recordingID)
    }

    /// Clips are the largest thing a re-process can strand — a dozen of them is
    /// a sizeable fraction of the drive's own footage — so they go before the
    /// pass that would rewrite them, not after.
    func clearDrivingEvents(for id: UUID) {
        try? fileManager.removeItem(at: eventsDirectory(for: id))
        try? fileManager.removeItem(at: eventsURL(for: id))
    }

    // MARK: - Freeing space

    /// Whether the footage is still on disk.
    ///
    /// Asked of the filesystem rather than tracked on the `Recording`, matching
    /// how `allPhotos` decides which photos exist: the file being there is the
    /// fact, and a flag that could disagree with it is a bug waiting to happen.
    func hasVideo(for id: UUID) -> Bool {
        fileManager.fileExists(atPath: videoURL(for: id).path)
    }

    /// Whether this drive has a GPS track on disk.
    ///
    /// Asked of the filesystem for the same reason `hasVideo` is: the file
    /// being there is the fact. Everything a pass produces is placed by the
    /// track, so this is the harder of the two prerequisites — footage
    /// without it cannot be turned into anything.
    func hasTrack(for id: UUID) -> Bool {
        fileManager.fileExists(atPath: trackURL(for: id).path)
    }

    func hasTimestampedVideo(for id: UUID) -> Bool {
        fileManager.fileExists(atPath: timestampedVideoURL(for: id).path)
    }

    /// The footage on disk, counting a stamped copy if there is one — it is
    /// deleted along with the original, so it belongs in the same figure.
    func videoBytes(for id: UUID) -> Int64 {
        ([videoURL(for: id), timestampedVideoURL(for: id)] + videoPartURLs(for: id))
            .reduce(0) { total, url in
                total + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
    }

    /// Delete one drive's footage and nothing else.
    ///
    /// The video is almost the whole of what a drive costs on disk — hundreds of
    /// megabytes a minute at 4K — while everything derived from it is a rounding
    /// error. So this removes `video.mov` and deliberately leaves the images,
    /// `sightings.json`, the GPX track, the motion trace, pavement, events and
    /// coverage exactly where they are. Every finding, photo and map pin the
    /// drive produced survives.
    ///
    /// What is lost is the ability to re-process: the frames are cut from this
    /// file, so a drive without it can never be run against a newer feed.
    /// Callers must say so before doing it.
    ///
    /// A stamped copy goes too: freeing a drive's video space should free all
    /// of it, and a copy of footage that is gone is not worth more than the
    /// footage was.
    func deleteVideo(for id: UUID) {
        let parts = videoPartURLs(for: id)
        guard hasVideo(for: id) || hasTimestampedVideo(for: id) || !parts.isEmpty else {
            return
        }
        // Published state does not change — the recording is still in the list
        // and its metadata is untouched — so the change has to be announced by
        // hand or the storage figures would go on showing the freed bytes.
        objectWillChange.send()
        try? fileManager.removeItem(at: videoURL(for: id))
        try? fileManager.removeItem(at: timestampedVideoURL(for: id))
        // Pieces still waiting to be joined are footage too.
        for part in parts { try? fileManager.removeItem(at: part) }
        if var recording = recording(id: id), !recording.pendingVideoParts.isEmpty {
            recording.pendingVideoParts = []
            try? saveMetadata(recording)
        }
    }

    var totalBytes: Int64 {
        recordings.reduce(0) { total, recording in
            // Event clips are the only other video on disk, and a drive full of
            // them is not a rounding error against the footage they came from.
            total + videoBytes(for: recording.id) + eventBytes(for: recording.id)
        }
    }

    private func eventBytes(for id: UUID) -> Int64 {
        let contents = (try? fileManager.contentsOfDirectory(
            at: eventsDirectory(for: id), includingPropertiesForKeys: [.fileSizeKey]
        )) ?? []
        return contents.reduce(0) { total, url in
            total + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    /// Road covered across every saved track.
    var totalDistanceFeet: Double {
        recordings.reduce(0) { $0 + $1.distanceFeet }
    }

    /// Free space on the volume the recordings live on.
    ///
    /// `volumeAvailableCapacityForImportantUsage` rather than the raw free
    /// figure: it is what iOS will actually let the app write, after purgeable
    /// caches are reclaimed.
    var deviceCapacity: (free: Int64, total: Int64)? {
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey,
        ]
        guard let values = try? root.resourceValues(forKeys: keys),
              let free = values.volumeAvailableCapacityForImportantUsage,
              let total = values.volumeTotalCapacity, total > 0
        else { return nil }
        return (Int64(free), Int64(total))
    }
}
