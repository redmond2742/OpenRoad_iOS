//
//  ProcessingService.swift
//  SSOSS
//

import AVFoundation
import CoreLocation
import Foundation
import ImageIO
import SSOSSKit
import UIKit
import UniformTypeIdentifiers

/// Turns a recording into sight-distance images.
///
/// Runs the analysis over the track, converts each sighting into a time in the
/// movie, pulls that frame, labels it and writes it out. The conversion is the
/// easy part here because the recording knows when its first frame happened.
@MainActor
final class ProcessingService: ObservableObject {

    @Published private(set) var activeRecordingID: UUID?
    @Published private(set) var progress: Double = 0
    @Published private(set) var statusText: String = ""
    @Published var lastError: String?

    /// Called when one drive's pass is over, however it ended.
    ///
    /// Anything derived from what processing writes has to wait for it. Coverage
    /// is the case in point: half of it is read out of `sightings.json`, and a
    /// re-run rewrites that file — so working it out beforehand records the
    /// previous run's answer.
    var onFinished: ((UUID) -> Void)?

    /// Drives waiting their turn, oldest first.
    ///
    /// One at a time on purpose: a pass decodes video frames and holds them in
    /// memory, so running several concurrently on a phone is a way to be killed
    /// by the system rather than a way to go faster.
    @Published private(set) var queue: [UUID] = []

    /// How far through a batch, for the progress line: `(done, total)`.
    @Published private(set) var batch: (done: Int, total: Int)?

    private let store: RecordingStore
    private var task: Task<Void, Never>?
    /// Held so a queued drive is processed against the same sources and
    /// settings the batch started with.
    private var queuedContext: (
        intersections: [IntersectionSpec], feedName: String?, settings: AppSettings
    )?

    init(store: RecordingStore) {
        self.store = store
    }

    var isProcessing: Bool { activeRecordingID != nil }

    func isProcessing(_ id: UUID) -> Bool { activeRecordingID == id }

    func cancel() {
        task?.cancel()
        task = nil
        if let id = activeRecordingID {
            store.updateStatus(.notProcessed, for: id)
        }
        activeRecordingID = nil
        statusText = ""
        progress = 0
        // Cancel means the batch too. Stopping one drive only to have the next
        // start on its own is not what the button says.
        queue.removeAll()
        queuedContext = nil
        batch = nil
    }

    // MARK: - Batches

    /// Re-run every given drive against the sources loaded right now.
    ///
    /// The reason this exists: sources arrive after the driving. A feed gets
    /// refreshed, an asset list is corrected, a transit feed is added weeks
    /// later — and until now the only way to apply any of that to footage
    /// already on the phone was to open each drive and press Process again.
    ///
    /// Existing photos for each drive are cleared first, so this replaces rather
    /// than accumulates. Tags already made survive: an observation keeps its own
    /// copy of what it judged, and sight-distance and asset file names are
    /// derived from the feed and track, so they line up again after the re-run.
    func processAll(
        _ recordings: [Recording],
        intersections: [IntersectionSpec],
        feedName: String?,
        settings: AppSettings
    ) {
        guard !isProcessing, !recordings.isEmpty else { return }

        let ordered = recordings.sorted { $0.startedAt < $1.startedAt }
        queuedContext = (intersections, feedName, settings)
        queue = Array(ordered.dropFirst().map(\.id))
        batch = (done: 0, total: ordered.count)

        process(
            ordered[0], intersections: intersections, feedName: feedName, settings: settings
        )
    }

    /// Start the next queued drive, if any.
    private func advance() {
        guard let next = queue.first, let context = queuedContext else {
            queuedContext = nil
            batch = nil
            return
        }
        queue.removeFirst()
        guard let recording = store.recordings.first(where: { $0.id == next }) else {
            advance()
            return
        }
        process(
            recording,
            intersections: context.intersections,
            feedName: context.feedName,
            settings: context.settings
        )
    }

    /// Process a recording against the loaded feed.
    func process(
        _ recording: Recording,
        intersections: [IntersectionSpec],
        feedName: String?,
        settings: AppSettings
    ) {
        guard !isProcessing else { return }
        // Pavement condition is just the road, so a drive with no feed loaded
        // is still worth processing. Only refuse when there is nothing at all
        // to look for.
        let hasMotion = !store.motion(for: recording.id).isEmpty
        guard !intersections.isEmpty || hasMotion else {
            lastError = "Load a GTSS feed in Settings before processing."
            return
        }

        // Every pass — sight distance, pavement and driving events alike —
        // cuts its frames out of the movie, so a drive without one has
        // nothing to process. Checked before the clearing below rather than
        // left to fail in `run`, because failing there would delete the
        // drive's existing photos on the way to an error.
        guard store.hasVideo(for: recording.id) else {
            lastError = "This drive has no video, so there are no frames to process."
            // Still the batch's turn to move on. A drive that cannot be
            // processed must not be able to stall the queue behind it.
            if batch != nil {
                batch?.done += 1
                advance()
            }
            return
        }

        // Every frame this pass cuts is placed by the track: where the
        // vehicle was, how fast, and therefore which sighting happened when.
        // Footage on its own is just footage.
        guard store.hasTrack(for: recording.id) else {
            lastError = "This drive has no GPS track, so there is nothing to place "
                + "its frames against."
            if batch != nil {
                batch?.done += 1
                advance()
            }
            return
        }

        // Replace rather than accumulate: a re-run against changed sources must
        // not leave last run's photos beside this run's.
        if !intersections.isEmpty { store.clearSightingImages(for: recording.id) }
        store.clearPavement(for: recording.id)
        store.clearDrivingEvents(for: recording.id)
        store.clearTapPhotos(for: recording.id)

        activeRecordingID = recording.id
        progress = 0
        statusText = "Reading track…"
        store.updateStatus(.processing, for: recording.id)

        task = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.run(
                    recording, intersections: intersections, settings: settings
                )
                guard !Task.isCancelled else { return }

                var updated = recording
                updated.status = .processed(
                    sightingCount: result.sightings,
                    imageCount: result.images,
                    pavementCount: result.pavement,
                    eventCount: result.events
                )
                updated.feedName = feedName
                try self.store.saveMetadata(updated)
                self.store.reload()

                self.statusText = Self.summary(result)
            } catch is CancellationError {
                // cancel() has already reset the status.
            } catch {
                self.store.updateStatus(
                    .failed(reason: error.localizedDescription), for: recording.id
                )
                self.lastError = "Processing failed: \(error.localizedDescription)"
                self.store.reload()
            }
            self.activeRecordingID = nil
            self.progress = 0
            self.onFinished?(recording.id)

            if self.batch != nil {
                self.batch?.done += 1
                self.advance()
            }
        }
    }

    // MARK: - The work

    private struct Result {
        var sightings: Int
        var images: Int
        var pavement: Int
        var events: Int
        var taps: Int = 0
    }

    private func run(
        _ recording: Recording,
        intersections: [IntersectionSpec],
        settings: AppSettings
    ) async throws -> Result {
        let track = try store.track(for: recording.id)

        let videoURL = store.videoURL(for: recording.id)
        let asset = AVURLAsset(url: videoURL)
        let duration = try await asset.load(.duration).seconds

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        // The whole point is to land on a specific instant, so no tolerance.
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        let sightingResult = try await extractSightings(
            recording, intersections: intersections, track: track,
            generator: generator, duration: duration, settings: settings
        )

        let taps = try await extractTapPhotos(
            recording, track: track, generator: generator,
            duration: duration, settings: settings
        )

        let pavement = try await extractPavement(
            recording, track: track, generator: generator,
            duration: duration, settings: settings
        )

        let events = try await extractDrivingEvents(
            recording, track: track, asset: asset, generator: generator,
            duration: duration, settings: settings
        )

        progress = 1
        return Result(
            sightings: sightingResult.sightings,
            images: sightingResult.images,
            pavement: pavement,
            events: events,
            taps: taps
        )
    }

    // MARK: - Sight distance

    private func extractSightings(
        _ recording: Recording,
        intersections: [IntersectionSpec],
        track: [TrackPoint],
        generator: AVAssetImageGenerator,
        duration: Double,
        settings: AppSettings
    ) async throws -> (sightings: Int, images: Int) {
        // No feed loaded: this is a pavement-only run. Report the counts already
        // on disk rather than zero, so re-processing for pavement does not make
        // a drive look as though its sight-distance images had vanished — they
        // are still there, untouched.
        guard !intersections.isEmpty else {
            return (recording.sightingCount, recording.imageCount)
        }

        statusText = "Finding approaches…"
        let engine = SightingEngine(intersections: intersections)
        let sightings = engine.sightings(
            for: track,
            extraSignalDistancesFeet: settings.extraSignalDistancesFeet.sorted()
        )
        try store.saveSightings(sightings, for: recording.id)

        guard !sightings.isEmpty else { return (0, 0) }

        let imagesDirectory = store.imagesDirectory(for: recording.id)
        let assetsDirectory = store.assetsDirectory(for: recording.id)
        let signalsDirectory = store.signalsDirectory(for: recording.id)
        try FileManager.default.createDirectory(
            at: signalsDirectory, withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: imagesDirectory, withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: assetsDirectory, withIntermediateDirectories: true
        )

        // Which specs are assets, so each photo goes to the right pile.
        let assetIDs = Set(
            intersections.filter { $0.kind == .asset }.map(\.idNum)
        )

        let videoStart = recording.videoStartWallClock.timeIntervalSince1970
        var written = 0
        var lastRequested: TimeInterval = -1

        for (index, sighting) in sightings.enumerated() {
            try Task.checkCancellation()

            progress = Double(index) / Double(sightings.count)
            statusText = "Extracting \(index + 1) of \(sightings.count)…"

            // Where the sighting falls inside the movie. This is the step the
            // desktop tool needs a manual sync frame for.
            let offset = sighting.timestamp - videoStart
            guard offset > 0, offset <= duration else { continue }
            // Two sightings inside the same frame would give the same picture.
            guard offset - lastRequested > 0.001 else { continue }
            lastRequested = offset

            let time = CMTime(seconds: offset, preferredTimescale: 600)
            guard let cgImage = try? await generator.image(at: time).image else { continue }

            var image = UIImage(cgImage: cgImage)
            if settings.labelImages {
                image = Self.label(
                    image,
                    sighting: sighting,
                    date: Date(timeIntervalSince1970: sighting.timestamp)
                )
            }

            let location = settings.writeGPSExif
                ? SightingEngine.location(at: sighting.timestamp, in: track)
                : nil

            // Three destinations, decided by what the sighting says it is. A
            // close-up carries its own object type from the engine; everything
            // else is an asset or a sight line depending on which feed the
            // target came from.
            let destination: URL
            if sighting.objectType == SightingEngine.signalCloseUpType {
                destination = signalsDirectory
            } else if assetIDs.contains(sighting.objectID) {
                destination = assetsDirectory
            } else {
                destination = imagesDirectory
            }
            let url = destination.appendingPathComponent("\(sighting.descriptionText).jpg")
            if Self.writeJPEG(image, to: url, location: location) { written += 1 }
        }

        return (sightings.count, written)
    }

    // MARK: - Photo-Tap

    /// Photograph every Photo-Tap mark made on the drive.
    ///
    /// Each frame is cut a set distance back along the route from where the
    /// tap was made — `AppSettings.tapPhotoDistanceFeet` — so the thing that
    /// prompted it is ahead of the camera rather than beside it. Needs no
    /// source loaded: the drive's own `taps.csv` is the whole input.
    private func extractTapPhotos(
        _ recording: Recording,
        track: [TrackPoint],
        generator: AVAssetImageGenerator,
        duration: Double,
        settings: AppSettings
    ) async throws -> Int {
        let marks = store.tapMarks(for: recording.id)
        guard !marks.isEmpty else { return 0 }

        statusText = "Photographing taps…"
        let sightings = marks.map {
            TapPhoto.sighting(
                for: $0, track: track, distanceBackFeet: settings.tapPhotoDistanceFeet
            )
        }
        try store.saveTapSightings(sightings, for: recording.id)

        let directory = store.tapsDirectory(for: recording.id)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true
        )

        let videoStart = recording.videoStartWallClock.timeIntervalSince1970
        var written = 0
        for sighting in sightings {
            try Task.checkCancellation()
            let offset = sighting.timestamp - videoStart
            guard offset >= 0, offset <= duration else { continue }

            let time = CMTime(seconds: offset, preferredTimescale: 600)
            guard let cgImage = try? await generator.image(at: time).image else { continue }

            var image = UIImage(cgImage: cgImage)
            if settings.labelImages {
                image = Self.label(image, text: Self.tapLabelText(sighting: sighting))
            }
            let location = settings.writeGPSExif
                ? SightingEngine.location(at: sighting.timestamp, in: track)
                : nil
            let url = directory.appendingPathComponent("\(sighting.descriptionText).jpg")
            if Self.writeJPEG(image, to: url, location: location) { written += 1 }
        }
        return written
    }

    static func tapLabelText(sighting: Sighting) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, yyyy 'at' h:mm:ss a"
        let parts = [
            "Tap \(TapPhoto.tapNumber(of: sighting))",
            TapPhoto.distancePhrase(feet: sighting.sightDistanceFeet).lowercased(),
            sighting.legName.map { "\($0) travel" },
            formatter.string(from: Date(timeIntervalSince1970: sighting.timestamp)),
        ]
        return parts.compactMap { $0 }.joined(separator: " — ")
    }

    // MARK: - Pavement condition

    /// Photograph the roughest stretches the drive covered.
    ///
    /// Independent of the feed: this is the road surface, not the signals, so it
    /// runs on any drive that carries a motion trace.
    private func extractPavement(
        _ recording: Recording,
        track: [TrackPoint],
        generator: AVAssetImageGenerator,
        duration: Double,
        settings: AppSettings
    ) async throws -> Int {
        let motion = store.motion(for: recording.id)
        guard !motion.isEmpty else { return 0 }

        statusText = "Reading pavement…"
        let tuning = PavementAnalyzer.Tuning.default
            .scaled(by: settings.pavementSensitivity.thresholdMultiplier)
        let segments = PavementAnalyzer.segments(
            motion: motion, track: track, tuning: tuning
        )
        try store.saveSegments(segments, for: recording.id)

        guard !segments.isEmpty else { return 0 }

        let directory = store.pavementDirectory(for: recording.id)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true
        )

        let videoStart = recording.videoStartWallClock.timeIntervalSince1970
        var written = 0

        for (index, segment) in segments.enumerated() {
            try Task.checkCancellation()

            progress = Double(index) / Double(segments.count)
            statusText = "Pavement \(index + 1) of \(segments.count)…"

            // Back up from the defect by a fixed distance so the surface is
            // still ahead of the camera rather than under the car.
            let capture = PavementAnalyzer.captureTime(
                for: segment, in: track, lookAheadFeet: settings.pavementLookAheadFeet
            )
            let offset = capture - videoStart
            guard offset > 0, offset <= duration else { continue }

            let time = CMTime(seconds: offset, preferredTimescale: 600)
            guard let cgImage = try? await generator.image(at: time).image else { continue }

            var image = UIImage(cgImage: cgImage)
            if settings.labelImages {
                image = Self.label(image, text: Self.labelText(segment: segment))
            }

            // The vehicle's position at the moment of the shaking, not at the
            // moment of the photo — the EXIF should point at the bad pavement.
            let location = settings.writeGPSExif ? segment.peakPoint : nil

            let url = directory.appendingPathComponent(PavementImage.fileName(for: segment))
            if Self.writeJPEG(image, to: url, location: location) { written += 1 }
        }

        return written
    }

    // MARK: - Driving events

    /// Find the harsh stops and hard launches, and cut fifteen seconds of each.
    ///
    /// Independent of the feed, like pavement: this is about how the car was
    /// driven, not what it drove past.
    ///
    /// The clip is centred on the peak, so it carries the lead-up as well as the
    /// aftermath — for a hard stop the reason is almost always in the seconds
    /// before it. An event whose window falls outside the footage keeps its pin
    /// and loses its clip; that is what a stop detected with the app in the
    /// background looks like, because iOS suspends capture there while the
    /// motion and GPS carry on.
    private func extractDrivingEvents(
        _ recording: Recording,
        track: [TrackPoint],
        asset: AVURLAsset,
        generator: AVAssetImageGenerator,
        duration: Double,
        settings: AppSettings
    ) async throws -> Int {
        guard settings.detectDrivingEvents else { return 0 }

        let motion = store.motion(for: recording.id)
        guard !motion.isEmpty else { return 0 }

        statusText = "Reading driving events…"
        let tuning = DrivingEventAnalyzer.Tuning.default
            .scaled(by: settings.drivingEventSensitivity.thresholdMultiplier)
        var events = DrivingEventAnalyzer.events(
            motion: motion, track: track, tuning: tuning
        )
        guard !events.isEmpty else {
            try store.saveEvents([], for: recording.id)
            return 0
        }

        let directory = try store.prepareEventsDirectory(for: recording.id)
        let videoStart = recording.videoStartWallClock.timeIntervalSince1970
        let lead = DrivingEventAnalyzer.clipLeadSeconds

        for index in events.indices {
            try Task.checkCancellation()

            progress = Double(index) / Double(events.count)
            statusText = "Driving event \(index + 1) of \(events.count)…"

            let event = events[index]
            let centre = event.peakTime - videoStart
            let start = max(0, centre - lead)
            let end = min(duration, centre + lead)

            // Nothing of this moment was filmed. The pin is still worth having.
            guard end - start > 1 else { continue }

            let record = DrivingEventRecord(recordingID: recording.id, event: event)
            let clipURL = directory.appendingPathComponent(record.clipFileName)

            guard await Self.exportClip(
                from: asset, to: clipURL, start: start, end: end
            ) else { continue }

            events[index].clipFileName = record.clipFileName

            // A still of the peak instant, so the list and the map callouts can
            // show something without decoding video.
            let time = CMTime(seconds: centre, preferredTimescale: 600)
            if let cgImage = try? await generator.image(at: time).image {
                var image = UIImage(cgImage: cgImage)
                if settings.labelImages {
                    image = Self.label(image, text: Self.labelText(event: event))
                }
                let location = settings.writeGPSExif ? event.point : nil
                _ = Self.writeJPEG(
                    image,
                    to: directory.appendingPathComponent(record.posterFileName),
                    location: location
                )
            }
        }

        try store.saveEvents(events, for: recording.id)
        return events.count
    }

    /// Cut `start..<end` out of the drive footage.
    ///
    /// `exportAsynchronously` rather than iOS 18's `export(to:as:)` because the
    /// deployment target is 16. Passthrough would be faster but refuses many
    /// arbitrary cut points; the highest-quality preset re-encodes and always
    /// lands where it was asked to.
    private nonisolated static func exportClip(
        from asset: AVURLAsset, to url: URL, start: Double, end: Double
    ) async -> Bool {
        try? FileManager.default.removeItem(at: url)

        guard let session = AVAssetExportSession(
            asset: asset, presetName: AVAssetExportPresetHighestQuality
        ) else { return false }

        session.outputURL = url
        session.outputFileType = .mov
        session.timeRange = CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 600),
            end: CMTime(seconds: end, preferredTimescale: 600)
        )

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { continuation.resume() }
        }

        return session.status == .completed
    }

    /// What to say when it is over.
    private static func summary(_ result: Result) -> String {
        var parts: [String] = []
        if result.images > 0 {
            parts.append("\(result.images) sight-distance image\(result.images == 1 ? "" : "s")")
        }
        if result.taps > 0 {
            parts.append("\(result.taps) tapped photo\(result.taps == 1 ? "" : "s")")
        }
        if result.pavement > 0 {
            parts.append("\(result.pavement) pavement photo\(result.pavement == 1 ? "" : "s")")
        }
        if result.events > 0 {
            parts.append("\(result.events) driving event\(result.events == 1 ? "" : "s")")
        }
        guard !parts.isEmpty else {
            return "Nothing found on this drive."
        }
        return "Saved " + parts.joined(separator: " and ") + "."
    }

    // MARK: - Labelling

    /// Draw the caption bar the desktop tool overlays on each frame.
    /// How many lines the caption may wrap onto before the font shrinks.
    static let maxLabelLines = 3
    /// The caption bar may never eat more than this much of the frame.
    static let maxLabelHeightFraction: CGFloat = 0.22

    static func label(_ image: UIImage, sighting: Sighting, date: Date) -> UIImage {
        label(image, text: labelText(sighting: sighting, date: date))
    }

    /// The caption bar itself. Split out from the sighting-specific text so
    /// pavement photos get the identical bar without duplicating any of the
    /// wrapping and fitting work below.
    static func label(_ image: UIImage, text: String) -> UIImage {
        let size = image.size

        // The bar is sized from the text, not the other way round. Fixing the
        // bar at a fraction of the height and drawing one unwrapped line meant
        // a portrait frame — only 1080 points wide — clipped the caption, and a
        // long street pair clipped it on landscape too.
        let horizontalPadding = max(size.width * 0.025, 12)
        let verticalPadding = max(size.height * 0.012, 8)
        let available = size.width - horizontalPadding * 2

        let (font, textSize) = fittedFont(for: text, within: available, imageSize: size)

        let barHeight = min(
            textSize.height + verticalPadding * 2,
            size.height * maxLabelHeightFraction
        )

        // Render at the frame's own resolution. The default is the screen's
        // scale, which would turn a 1080p frame into a 5760x3240 file for no
        // extra detail, and make a labelled image a different size from an
        // unlabelled one.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true

        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { context in
            image.draw(at: .zero)

            let bar = CGRect(
                x: 0, y: size.height - barHeight, width: size.width, height: barHeight
            )
            context.cgContext.setFillColor(UIColor.black.withAlphaComponent(0.65).cgColor)
            context.cgContext.fill(bar)

            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byWordWrapping

            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: UIColor.white,
                .paragraphStyle: paragraph,
            ]

            // Draw into a rect so the text wraps, rather than at a point where
            // it just runs off the edge.
            let textRect = CGRect(
                x: horizontalPadding,
                y: bar.midY - textSize.height / 2,
                width: available,
                height: textSize.height
            )
            (text as NSString).draw(
                with: textRect,
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attributes,
                context: nil
            )
        }
    }

    static func labelText(segment: RoughSegment) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, yyyy 'at' h:mm:ss a"
        let when = formatter.string(from: Date(timeIntervalSince1970: segment.peakTime))
        return "\(segment.severity.title) pavement over \(Int(segment.lengthFeet)) ft "
            + "at \(Int(segment.speedMphAtPeak)) mph — "
            + String(format: "%.2fg", abs(segment.peakVerticalG)) + " peak — \(when)"
    }

    static func labelText(event: DrivingEvent) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, yyyy 'at' h:mm:ss a"
        let when = formatter.string(from: Date(timeIntervalSince1970: event.peakTime))
        return "\(event.severity.title) \(event.kind.noun) — "
            + String(format: "%.2fg", event.peakG) + " peak — "
            + "\(Int(event.speedMphAtStart.rounded())) to "
            + "\(Int(event.speedMphAtEnd.rounded())) mph — \(when)"
    }

    static func labelText(sighting: Sighting, date: Date) -> String {
        let streets = sighting.streetNames.filter { !$0.isEmpty }.joined(separator: " & ")
        let leg = sighting.legName ?? ""
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, yyyy 'at' h:mm:ss a"
        return "\(leg) approach of \(streets) (#\(sighting.objectID)) "
            + "at ~\(Int(sighting.sightDistanceFeet)) ft — \(formatter.string(from: date))"
    }

    /// The largest readable font whose wrapped text fits in `maxLabelLines`.
    ///
    /// Starts from a size proportional to the frame's *width*, since that is
    /// what the text has to fit across, and steps down until the wrapped height
    /// is within budget. A portrait frame naturally takes more lines than a
    /// landscape one, which is the point.
    static func fittedFont(
        for text: String, within width: CGFloat, imageSize: CGSize
    ) -> (UIFont, CGSize) {
        // Roughly 2.2% of the width reads well at arm's length on a printed or
        // on-screen frame, with a floor so 1080-wide portrait stays legible.
        var pointSize = max(width * 0.022, 14)
        let minimumSize = max(width * 0.013, 11)

        while true {
            let font = UIFont.systemFont(ofSize: pointSize, weight: .medium)
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byWordWrapping

            let bounds = (text as NSString).boundingRect(
                with: CGSize(width: width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font, .paragraphStyle: paragraph],
                context: nil
            )
            let lines = Int((bounds.height / font.lineHeight).rounded())

            if lines <= maxLabelLines || pointSize <= minimumSize {
                return (font, CGSize(width: width, height: ceil(bounds.height)))
            }
            pointSize -= max(pointSize * 0.06, 1)
        }
    }

    // MARK: - Writing

    /// Write a JPEG, optionally stamped with where the vehicle was.
    ///
    /// `nonisolated` because it touches nothing but its arguments and the file
    /// system, and both this class's own extraction pass and the bundle export
    /// call it from off the main actor — where writing hundreds of frames
    /// belongs.
    nonisolated static func writeJPEG(
        _ image: UIImage, to url: URL, location: GeoPoint?
    ) -> Bool {
        guard let cgImage = image.cgImage else { return false }

        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return false }

        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.9]

        if let location {
            properties[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: abs(location.latitude),
                kCGImagePropertyGPSLatitudeRef: location.latitude >= 0 ? "N" : "S",
                kCGImagePropertyGPSLongitude: abs(location.longitude),
                kCGImagePropertyGPSLongitudeRef: location.longitude >= 0 ? "E" : "W",
            ] as [CFString: Any]
        }

        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }
}
