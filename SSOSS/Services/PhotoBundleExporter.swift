//
//  PhotoBundleExporter.swift
//  SSOSS
//

import ImageIO
import UIKit
import UniformTypeIdentifiers
import SSOSSKit

/// Packs the selected photographs and everything known about them into one zip.
///
/// Split in two on purpose. `AppState` knows what a photo is — its tag, its
/// scheme, where its subject stands — and all of that is read on the main actor
/// where it lives, producing a plain `Item` per photo. The writing, which is
/// hundreds of megabytes of file copying and possibly a JPEG re-encode each,
/// then happens off the main actor against nothing but those values.
enum PhotoBundleExporter {

    /// One photo, resolved: where its bytes are, and what the manifest will say
    /// about it.
    struct Item: Sendable {
        var sourceURL: URL
        var entry: PhotoBundleEntry
        /// The drive's GPX, read by the writer to say where the vehicle was.
        /// Main-actor code deliberately does not parse it: a long drive is
        /// thousands of points and this runs for every export.
        var trackURL: URL?
        /// When the frame was taken, as the track measures time.
        var trackTimestamp: TimeInterval
        /// Shapes to draw onto the exported copy. Empty for almost every photo.
        var annotations: [MarkupAnnotation] = []
    }

    /// One drive the photos came from, and where its track is on the phone.
    struct Drive: Sendable {
        var info: PhotoBundleDrive
        var trackURL: URL
    }

    struct Result: Sendable {
        var url: URL
        var photoCount: Int
        var byteCount: Int
    }

    /// The long edge of a resized copy, in pixels.
    ///
    /// Enough to see whether a signal head is aimed or a sign is bent, about a
    /// tenth the bytes of the 4K frame it came from. The originals stay on the
    /// phone either way — this is a copy made to travel.
    static let resizedMaxPixel: Double = 1600

    /// Write the bundle. Call off the main actor.
    ///
    /// - Parameter progress: called after each photo with how many are done, so
    ///   a screen can show it. Runs on whatever thread the writing is on.
    static func write(
        items: [Item],
        schemes: TagSchemes,
        application: String,
        resizePhotos: Bool,
        layout: PhotoBundle.Layout = .byDrive,
        drives: [Drive] = [],
        includeTracks: Bool = true,
        to url: URL,
        progress: @Sendable (Int, Int) -> Void = { _, _ in }
    ) throws -> Result {
        let manager = FileManager.default
        try manager.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )

        let writer = try MiniZipWriter(creating: url)
        var entries: [PhotoBundleEntry] = []

        // Worked out over the whole set before a byte is written, because a
        // descriptive name is only unique against every other one — see
        // `PhotoBundle.flatPaths`. Nil leaves each entry the path it arrived
        // with, which is the grouped-by-drive one.
        let flatPaths: [String]? = layout == .flat
            ? PhotoBundle.flatPaths(for: items.map(\.entry))
            : nil

        // One track parsed per drive, not per photo: a drive contributes dozens
        // of photos and its GPX does not change between them.
        var tracksByURL: [URL: [TrackPoint]] = [:]

        // Scratch for resized copies, cleared as it goes so a big export does
        // not need twice the disk.
        let scratch = url.deletingLastPathComponent()
            .appendingPathComponent("scratch", isDirectory: true)
        try? manager.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: scratch) }

        for (index, item) in items.enumerated() {
            try Task.checkCancellation()

            var entry = item.entry
            if let flatPaths { entry.file = flatPaths[index] }

            if let trackURL = item.trackURL {
                let track: [TrackPoint]
                if let cached = tracksByURL[trackURL] {
                    track = cached
                } else {
                    track = (try? GPXTrack.read(contentsOf: trackURL)) ?? []
                    tracksByURL[trackURL] = track
                }
                entry.cameraLocation = SightingEngine.location(
                    at: item.trackTimestamp, in: track
                )
            }

            entry.isMarkedUp = !item.annotations.isEmpty

            if resizePhotos || !item.annotations.isEmpty {
                let copy = scratch.appendingPathComponent(entry.fileName)
                // The camera's position, not the subject's: EXIF GPS means where
                // the photograph was taken from, and that is what the processing
                // pass stamps into the full-size frames. A resized copy that
                // said something else would make the same photo mean two
                // different things depending on an export switch.
                let location = entry.cameraLocation ?? entry.subjectLocation
                // Downsample first when both are asked for: the shapes are in
                // normalised coordinates, so they land identically either way,
                // and drawing on the smaller frame avoids holding a 4K bitmap
                // per photo across a export of hundreds.
                let maxPixel = resizePhotos ? resizedMaxPixel : 0

                if rewrite(
                    item.sourceURL, to: copy,
                    annotations: item.annotations, maxPixel: maxPixel, location: location
                ) {
                    try writer.add(fileAt: copy, as: entry.file)
                    try? manager.removeItem(at: copy)
                } else {
                    // A frame that will not re-encode is still evidence; it goes
                    // in whole rather than being dropped from the bundle. It is
                    // then genuinely unmarked, and the manifest has to say so.
                    entry.isMarkedUp = false
                    try writer.add(fileAt: item.sourceURL, as: entry.file)
                }
            } else {
                // A byte copy, so whatever EXIF the processing pass wrote —
                // including the GPS position, when that setting is on — arrives
                // exactly as it left.
                try writer.add(fileAt: item.sourceURL, as: entry.file)
            }

            entries.append(entry)
            progress(index + 1, items.count)
        }

        // Each drive's GPX as the phone recorded it, so any mapping tool can
        // open it, and a thinned copy for the web viewer to draw.
        var driveInfos: [PhotoBundleDrive] = []
        var viewerTracks: [UUID: [TrackPoint]] = [:]
        for drive in drives {
            try Task.checkCancellation()
            var info = drive.info
            if includeTracks, manager.fileExists(atPath: drive.trackURL.path) {
                let path = PhotoBundle.trackPath(recordingID: info.recordingID)
                try writer.add(fileAt: drive.trackURL, as: path, compress: true)
                info.track = path
                viewerTracks[info.recordingID] = tracksByURL[drive.trackURL]
                    ?? (try? GPXTrack.read(contentsOf: drive.trackURL)) ?? []
            }
            driveInfos.append(info)
        }

        let encoder = SSOSSCoding.makeEncoder()
        let manifest = PhotoBundleManifest(
            exportedAt: Date(),
            application: application,
            photosAreResized: resizePhotos,
            layout: layout,
            photos: entries,
            drives: driveInfos
        )
        try writer.add(try encoder.encode(manifest), as: PhotoBundle.manifestPath)
        try writer.add(try encoder.encode(schemes), as: PhotoBundle.schemesPath)

        // The page that shows all of it in a browser. Missing only from a
        // build that forgot to bundle it, which should not stop an export.
        if let viewer = Bundle.main.url(forResource: "bundle-viewer", withExtension: "html") {
            try writer.add(fileAt: viewer, as: PhotoBundle.viewerPath, compress: true)
            try writer.add(
                Data(
                    try PhotoBundle.viewerScript(
                        manifest: manifest, schemes: schemes, tracks: viewerTracks
                    ).utf8
                ),
                as: PhotoBundle.viewerDataPath
            )
        }
        try writer.add(
            Data(
                PhotoBundle.readme(
                    photoCount: entries.count, resized: resizePhotos, layout: layout
                ).utf8
            ),
            as: PhotoBundle.readmePath
        )
        try writer.finish()

        let size = (try? manager.attributesOfItem(atPath: url.path)[.size])
            .flatMap { ($0 as? NSNumber)?.intValue } ?? 0
        return Result(url: url, photoCount: entries.count, byteCount: size)
    }

    // MARK: - Resizing

    /// A re-encoded copy of one frame: smaller, marked up, or both.
    ///
    /// Decoded straight to the size wanted rather than loaded and scaled, the
    /// same way the gallery's thumbnails are — a 4K frame decoded in full costs
    /// about 50 MB of memory, and an export walks hundreds of them.
    ///
    /// The location is re-stamped because re-encoding drops EXIF: a copy with no
    /// GPS would quietly lose the very thing the bundle is for. It is the
    /// vehicle's position, matching what `ProcessingService` writes into the
    /// frames in the first place.
    ///
    /// Always writes somewhere new. The frame on the phone is the evidence and
    /// nothing in an export path may touch it.
    private static func rewrite(
        _ source: URL, to destination: URL,
        annotations: [MarkupAnnotation], maxPixel: Double, location: GeoPoint?
    ) -> Bool {
        guard var image = MarkupRenderer.decode(source, maxPixel: maxPixel) else {
            return false
        }
        if !annotations.isEmpty {
            image = MarkupRenderer.draw(annotations, on: image)
        }
        return ProcessingService.writeJPEG(image, to: destination, location: location)
    }
}

// MARK: - Gathering

@MainActor
extension PhotoBundleExporter {

    /// Resolve everything the manifest needs about each photo.
    ///
    /// On the main actor because that is where the tag history, the schemes and
    /// the loaded feed live. It reads dictionaries and does no file work beyond
    /// asking where a drive's track file sits — the reading of it belongs to the
    /// writer, off this actor.
    static func items(for photos: [TaggablePhoto], in app: AppState) -> [Item] {
        photos.map { photo in
            let observation = app.history.observation(
                recordingID: photo.recordingID, imageFileName: photo.fileName
            )

            var entry = PhotoBundleEntry(
                file: PhotoBundle.path(
                    recordingID: photo.recordingID, kind: photo.kind, fileName: photo.fileName
                ),
                recordingID: photo.recordingID,
                fileName: photo.fileName,
                kind: photo.kind,
                caption: photo.caption,
                detail: photo.detail,
                observedAt: photo.observedAt,
                // The coordinate copied onto the record when it was tagged is
                // preferred: it is what the finding was made against, and it
                // survives the feed being replaced. Otherwise resolve it now.
                subjectLocation: observation?.point ?? app.subjectLocation(of: photo),
                tag: observation.flatMap { tag(for: $0, in: app) }
            )

            if let sighting = photo.sighting {
                switch photo.kind {
                case .sightDistance, .signal:
                    entry.approach = approach(for: sighting, in: app)
                case .asset:
                    entry.asset = PhotoBundleAsset(
                        name: sighting.streetNames.first ?? "Asset",
                        type: sighting.streetNames.count > 1 && !sighting.streetNames[1].isEmpty
                            ? sighting.streetNames[1] : nil
                    )
                case .pavement:
                    break
                }
            }

            if photo.kind == .pavement, let segmentID = photo.subjectID,
               let segment = app.store.segments(for: photo.recordingID)
                .first(where: { $0.id == segmentID }) {
                entry.pavement = PhotoBundlePavement(
                    segmentID: segmentID,
                    severity: segment.severity,
                    peakG: segment.peakVerticalG
                )
            }

            return Item(
                sourceURL: photo.url,
                entry: entry,
                trackURL: app.store.trackURL(for: photo.recordingID),
                trackTimestamp: photo.sighting?.timestamp
                    ?? photo.observedAt.timeIntervalSince1970,
                annotations: app.markup.annotations(for: photo)
            )
        }
    }

    /// The drives these photos came from, oldest first.
    static func drives(for photos: [TaggablePhoto], in app: AppState) -> [Drive] {
        let ids = Set(photos.map(\.recordingID))
        return app.store.recordings
            .filter { ids.contains($0.id) }
            .sorted { $0.startedAt < $1.startedAt }
            .map { recording in
                Drive(
                    info: PhotoBundleDrive(
                        recordingID: recording.id,
                        startedAt: recording.startedAt,
                        duration: recording.duration,
                        distanceFeet: recording.distanceFeet
                    ),
                    trackURL: app.store.trackURL(for: recording.id)
                )
            }
    }

    private static func tag(for observation: Observation, in app: AppState) -> PhotoBundleTag {
        let scheme = app.scheme(for: observation.kind)
        return PhotoBundleTag(
            id: observation.status,
            // A tag deleted from the scheme still labelled a real photo, so its
            // raw id stands in rather than the entry losing its classification.
            label: scheme.tag(for: observation.status)?.label ?? observation.status.rawValue,
            role: scheme.role(of: observation.status),
            reviewedAt: observation.reviewedAt,
            amendedAt: observation.amendedAt,
            note: observation.note
        )
    }

    private static func approach(
        for sighting: Sighting, in app: AppState
    ) -> PhotoBundleApproach? {
        guard let key = app.approachKey(for: sighting) else { return nil }
        let leg = key.legIndex
        let spec = app.signalIntersections.first { $0.idNum == sighting.objectID }

        return PhotoBundleApproach(
            signalID: key.signalID,
            signalNumber: sighting.objectID,
            leg: key.leg,
            legName: sighting.legName ?? leg?.name,
            approachID: key.approachID,
            streetNames: sighting.streetNames,
            sightDistanceFeet: sighting.sightDistanceFeet,
            postedSpeedMph: leg.flatMap { spec?.postedSpeed(leg: $0) }
        )
    }
}
