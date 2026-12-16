//
//  TimestampBurner.swift
//  SSOSS
//
//  Draws the date and time into a drive's video, after the drive is over.
//
//  Not while recording. The camera writes through `AVCaptureMovieFileOutput`,
//  which cannot draw on frames, into a fragmented movie that stays playable
//  if the phone dies mid-drive. Drawing live would mean giving both of those
//  up. So the clean file is written exactly as before, and this re-encodes it
//  with the stamp afterwards — then either swaps the result in for the
//  original or leaves it beside it as a copy, as the job says.
//
//  The original is only touched once the new file exists and has been
//  checked. Anything that goes wrong before that leaves it as it was.
//

import AVFoundation
import CoreImage
import SSOSSKit
import UIKit

@MainActor
final class TimestampBurner: ObservableObject {

    struct Progress: Equatable {
        let id: UUID
        var fraction: Double
        let replacesOriginal: Bool
    }

    /// The pass running now, for the Library to show.
    @Published private(set) var active: Progress?

    /// Drives queued behind the active one.
    @Published private(set) var queued: [UUID] = []

    /// The last failure worth telling someone about. Running short of space
    /// or being suspended is not one: those jobs stay pending and run again.
    @Published var lastError: String?

    private let store: RecordingStore
    private var worker: Task<Void, Never>?
    private var completions: [UUID: [(Bool) -> Void]] = [:]
    private var session: AVAssetExportSession?
    /// Drives deleted while their pass was running, so its end is not
    /// mistaken for a failure.
    private var abandoned: Set<UUID> = []
    /// Set when iOS takes the background time away mid-pass.
    private var expired = false

    private let fileManager = FileManager.default

    init(store: RecordingStore) {
        self.store = store
    }

    // MARK: - Queue

    /// Run the drive's pending job, after whatever is already queued.
    ///
    /// `completion` gets true once the stamped file is in place, false if the
    /// pass did not finish — including when it is only waiting for space.
    func enqueue(_ id: UUID, completion: ((Bool) -> Void)? = nil) {
        if let completion { completions[id, default: []].append(completion) }
        guard active?.id != id, !queued.contains(id) else { return }
        queued.append(id)
        startWorker()
    }

    /// Re-queue every drive whose pass was interrupted or put off.
    func resumePending() {
        for recording in store.recordings
        where recording.pendingTimestamp != nil && recording.isComplete
            && recording.pendingVideoParts.isEmpty
            && store.hasVideo(for: recording.id) {
            enqueue(recording.id)
        }
    }

    /// Stop any pass for this drive — it is being deleted.
    func cancel(id: UUID) {
        queued.removeAll { $0 == id }
        if active?.id == id {
            abandoned.insert(id)
            session?.cancelExport()
        }
        finish(id, succeeded: false)
    }

    func isBusy(_ id: UUID) -> Bool {
        active?.id == id || queued.contains(id)
    }

    /// True while a pass that will overwrite this drive's video is running or
    /// waiting to. Processing cuts frames out of that file, so it must not
    /// run at the same time.
    func blocksProcessing(_ id: UUID) -> Bool {
        isBusy(id) && store.recording(id: id)?.pendingTimestamp?.replacesOriginal == true
    }

    private func startWorker() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let self, !self.queued.isEmpty {
                let id = self.queued.removeFirst()
                let succeeded = await self.run(id)
                self.finish(id, succeeded: succeeded)
            }
            self?.worker = nil
        }
    }

    private func finish(_ id: UUID, succeeded: Bool) {
        let waiting = completions.removeValue(forKey: id) ?? []
        for completion in waiting { completion(succeeded) }
    }

    // MARK: - One pass

    private func run(_ id: UUID) async -> Bool {
        guard let recording = store.recording(id: id),
              let job = recording.pendingTimestamp,
              store.hasVideo(for: id),
              // Pieces filmed after a locked screen are not in `video.mov`
              // yet. Stamping now would leave them out; the job stays pending
              // and runs once they are joined.
              recording.pendingVideoParts.isEmpty
        else { return false }

        let source = store.videoURL(for: id)
        let temporary = store.directory(for: id).appendingPathComponent("video.stamping.mov")
        // A leftover from a pass that was cut off. Always this class's own
        // file, never the footage.
        try? fileManager.removeItem(at: temporary)

        // The new file is about the size of the old one, and both exist until
        // the swap. Short of that, leave the job pending for a later launch.
        let sourceBytes = Int64(
            (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        )
        if let free = store.deviceCapacity?.free, Double(free) < Double(sourceBytes) * 1.1 {
            return false
        }

        active = Progress(id: id, fraction: 0, replacesOriginal: job.replacesOriginal)
        expired = false
        defer {
            active = nil
            session = nil
            abandoned.remove(id)
        }

        // A drive's worth of 4K takes minutes, and somebody who has just
        // parked will lock the phone. Ask for the time to finish; if iOS
        // takes it away, the export is cancelled and the job tried again on
        // the next launch.
        let backgroundTask = UIApplication.shared.beginBackgroundTask(
            withName: "Timestamp video"
        ) { [weak self] in
            MainActor.assumeIsolated {
                self?.expired = true
                self?.session?.cancelExport()
            }
        }
        defer { UIApplication.shared.endBackgroundTask(backgroundTask) }

        do {
            try await export(
                source: source, to: temporary,
                start: recording.videoStartWallClock, job: job, id: id
            )
            try await Self.verify(temporary, against: source)
            guard !abandoned.contains(id) else {
                try? fileManager.removeItem(at: temporary)
                return false
            }

            if job.replacesOriginal {
                _ = try fileManager.replaceItemAt(source, withItemAt: temporary)
            } else {
                let copy = store.timestampedVideoURL(for: id)
                if fileManager.fileExists(atPath: copy.path) {
                    _ = try fileManager.replaceItemAt(copy, withItemAt: temporary)
                } else {
                    try fileManager.moveItem(at: temporary, to: copy)
                }
            }

            guard var latest = store.recording(id: id) else { return false }
            latest.pendingTimestamp = nil
            if job.replacesOriginal { latest.videoHasTimestamp = true }
            try store.saveMetadata(latest)
            // The copy changes storage figures without changing the recording
            // list, so say so.
            store.objectWillChange.send()
            return true
        } catch {
            try? fileManager.removeItem(at: temporary)
            // Deleted, or suspended: nothing went wrong with the video.
            if abandoned.contains(id) || expired { return false }

            // Anything else would fail the same way on every launch, so the
            // job is dropped rather than retried forever.
            if var latest = store.recording(id: id) {
                latest.pendingTimestamp = nil
                try? store.saveMetadata(latest)
            }
            lastError = "Could not add the timestamp: \(error.localizedDescription)"
            return false
        }
    }

    private func export(
        source: URL, to destination: URL, start: Date, job: VideoTimestampJob, id: UUID
    ) async throws {
        let asset = AVURLAsset(url: source)
        let overlay = TimestampOverlay(start: start, job: job)

        // Where the screen was locked mid-drive, the joined movie has a gap.
        // Left alone, the export fills it by holding the last frame — a still
        // picture under a clock that keeps ticking, which reads as footage of
        // a moment nobody filmed. So the gap is drawn black, and unstamped.
        let gaps: [(start: Double, end: Double)]
        if let track = try await asset.loadTracks(withMediaType: .video).first {
            gaps = try await track.load(.segments)
                .filter(\.isEmpty)
                .map {
                    let range = $0.timeMapping.target
                    return (range.start.seconds, range.end.seconds)
                }
        } else {
            gaps = []
        }

        let composition = try await AVVideoComposition.videoComposition(
            with: asset,
            applyingCIFiltersWithHandler: { request in
                let seconds = request.compositionTime.seconds
                if gaps.contains(where: { seconds >= $0.start && seconds < $0.end }) {
                    request.finish(
                        with: CIImage(color: .black).cropped(to: request.sourceImage.extent),
                        context: nil
                    )
                    return
                }
                let frame = request.sourceImage
                let stamp = overlay.image(
                    at: request.compositionTime.seconds, in: frame.extent
                )
                request.finish(with: stamp.composited(over: frame), context: nil)
            }
        )

        // HEVC where the source allows it, to keep the file near the size
        // the camera wrote.
        let preset = await AVAssetExportSession.compatibility(
            ofExportPreset: AVAssetExportPresetHEVCHighestQuality,
            with: asset, outputFileType: .mov
        ) ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality

        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw StampError.cannotExport
        }
        session.videoComposition = composition
        session.outputURL = destination
        session.outputFileType = .mov
        session.shouldOptimizeForNetworkUse = false
        self.session = session

        let poll = Task { [weak self] in
            while !Task.isCancelled {
                if let self, self.active?.id == id {
                    self.active?.fraction = Double(session.progress)
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        defer { poll.cancel() }

        await session.export()
        switch session.status {
        case .completed: return
        case .cancelled: throw CancellationError()
        default: throw session.error ?? StampError.cannotExport
        }
    }

    /// The new file must be a movie of the same length as the old one before
    /// it is allowed anywhere near it.
    private static func verify(_ candidate: URL, against original: URL) async throws {
        let stamped = AVURLAsset(url: candidate)
        guard try await !stamped.loadTracks(withMediaType: .video).isEmpty else {
            throw StampError.badOutput
        }
        let new = try await stamped.load(.duration).seconds
        let old = try await AVURLAsset(url: original).load(.duration).seconds
        guard abs(new - old) <= 0.5 else { throw StampError.badOutput }
    }

    enum StampError: LocalizedError {
        case cannotExport, badOutput

        var errorDescription: String? {
            switch self {
            case .cannotExport: "this video cannot be re-encoded."
            case .badOutput: "the stamped video did not match the original."
            }
        }
    }
}

// MARK: - Drawing

/// The stamp for one frame, cached per second.
///
/// Called from Core Image's render thread for every frame — sixty a second
/// at the default setting — while the text only changes once a second, so
/// drawing it each time would be almost all waste.
private final class TimestampOverlay: @unchecked Sendable {
    private let start: Date
    private let job: VideoTimestampJob
    private let lock = NSLock()
    private var cachedSecond: Int?
    private var cachedExtent: CGRect = .null
    private var cachedImage: CIImage?

    init(start: Date, job: VideoTimestampJob) {
        self.start = start
        self.job = job
    }

    func image(at seconds: Double, in extent: CGRect) -> CIImage {
        let date = start.addingTimeInterval(seconds)
        let second = Int(date.timeIntervalSince1970.rounded(.down))

        lock.lock()
        defer { lock.unlock() }
        if let cachedImage, cachedSecond == second, cachedExtent == extent {
            return cachedImage
        }
        let image = draw(VideoTimestamp.text(for: date, timeZone: job.timeZone), in: extent)
        cachedSecond = second
        cachedExtent = extent
        cachedImage = image
        return image
    }

    private func draw(_ text: String, in extent: CGRect) -> CIImage {
        let canvas = extent.size
        let height = VideoTimestamp.textHeight(for: job.style.size, canvas: canvas)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: height, weight: .semibold),
            .foregroundColor: UIColor.white,
        ]
        let textSize = (text as NSString).size(withAttributes: attributes)
        let padX = (height * 0.45).rounded()
        let padY = (height * 0.2).rounded()
        let box = CGSize(
            width: (textSize.width + padX * 2).rounded(.up),
            height: (textSize.height + padY * 2).rounded(.up)
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let rendered = UIGraphicsImageRenderer(size: box, format: format).image { _ in
            UIColor.black.withAlphaComponent(0.55).setFill()
            UIBezierPath(
                roundedRect: CGRect(origin: .zero, size: box), cornerRadius: height * 0.25
            ).fill()
            (text as NSString).draw(at: CGPoint(x: padX, y: padY), withAttributes: attributes)
        }
        guard let cgImage = rendered.cgImage else { return CIImage.empty() }

        // Placement is worked out top-down; Core Image counts from the bottom.
        let placed = VideoTimestamp.placement(
            boxSize: box, canvas: canvas, corner: job.style.corner
        )
        return CIImage(cgImage: cgImage).transformed(
            by: CGAffineTransform(
                translationX: extent.minX + placed.minX,
                y: extent.minY + canvas.height - placed.maxY
            )
        )
    }
}
