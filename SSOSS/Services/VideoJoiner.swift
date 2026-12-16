//
//  VideoJoiner.swift
//  SSOSS
//
//  Puts a drive's footage back into one movie after the screen was locked.
//
//  iOS lends the camera to no app while the screen is locked, so pressing the
//  power button mid-drive ends the movie being written. The GPS track carries
//  on, and when the phone is unlocked filming starts again in a new file.
//  Everything else in the app — processing, playback, the timestamp, export —
//  expects one `video.mov` per drive, so once the drive stops the pieces are
//  joined into it.
//
//  The locked stretch stays in the joined movie as a gap rather than being
//  closed up. A frame filmed *t* seconds after the first frame is still *t*
//  seconds into the movie, which is the one thing every sighting depends on.
//
//  Joining copies the compressed frames as they are, so nothing is
//  re-encoded and the footage is exactly what the camera wrote. The original
//  `video.mov` is only replaced once the joined file exists and has been
//  checked, and the pieces are only removed after that.
//

import AVFoundation
import SSOSSKit
import UIKit

@MainActor
final class VideoJoiner: ObservableObject {

    struct Progress: Equatable {
        let id: UUID
        var fraction: Double
    }

    /// The join running now, for the Library to show.
    @Published private(set) var active: Progress?

    /// Drives waiting their turn, in order.
    @Published private(set) var queued: [UUID] = []

    @Published var lastError: String?

    private let store: RecordingStore
    private var worker: Task<Void, Never>?
    private var completions: [UUID: [(Bool) -> Void]] = [:]
    private var session: AVAssetExportSession?
    private var abandoned: Set<UUID> = []
    private var expired = false

    private let fileManager = FileManager.default

    init(store: RecordingStore) {
        self.store = store
    }

    // MARK: - Queue

    /// Join a drive's pieces when its turn comes. `completion` runs once it
    /// is over, either way.
    func enqueue(_ id: UUID, completion: ((Bool) -> Void)? = nil) {
        if let completion { completions[id, default: []].append(completion) }
        guard active?.id != id, !queued.contains(id) else { return }
        queued.append(id)
        startWorker()
    }

    /// Every finished drive that still has pieces to join: cut short by a
    /// suspended app, or put off for want of space.
    func resumePending(then completion: @escaping (UUID) -> Void) {
        for recording in store.recordings
        where !recording.pendingVideoParts.isEmpty && recording.isComplete {
            let id = recording.id
            enqueue(id) { _ in completion(id) }
        }
    }

    /// The drive is being deleted: stop, and forget it.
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

    // MARK: - One join

    private struct Clip {
        let url: URL
        /// Held for as long as the clip is: a track does not keep its asset
        /// alive, and an export reading from a track whose asset has gone
        /// fails with nothing more useful than "could not be completed".
        let asset: AVURLAsset
        let start: Date
        let track: AVAssetTrack
        let range: CMTimeRange
        let transform: CGAffineTransform
        let isFirst: Bool
    }

    private func run(_ id: UUID) async -> Bool {
        guard let recording = store.recording(id: id) else { return false }
        guard !recording.pendingVideoParts.isEmpty else { return true }

        let destination = store.videoURL(for: id)
        let temporary = store.directory(for: id).appendingPathComponent("video.joining.mov")
        // A leftover from a join that was cut off. Always this class's own
        // file, never the footage.
        try? fileManager.removeItem(at: temporary)

        // The pieces as they stand on disk. One the camera never managed to
        // put a frame in is left out rather than failing the whole drive.
        var candidates: [(url: URL, start: Date, isFirst: Bool)] = []
        if fileManager.fileExists(atPath: destination.path) {
            candidates.append((destination, recording.videoStartWallClock, true))
        }
        for part in recording.pendingVideoParts {
            let url = store.videoPartURL(part, for: id)
            if fileManager.fileExists(atPath: url.path) {
                candidates.append((url, part.startedAt, false))
            }
        }
        var clips: [Clip] = []
        for candidate in candidates {
            let asset = AVURLAsset(url: candidate.url)
            guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                  let range = try? await track.load(.timeRange),
                  range.duration.seconds > 0,
                  let transform = try? await track.load(.preferredTransform)
            else { continue }
            clips.append(Clip(
                url: candidate.url, asset: asset, start: candidate.start, track: track,
                range: range, transform: transform, isFirst: candidate.isFirst
            ))
        }

        // Nothing to join onto: one usable piece is already the whole video,
        // as long as it is `video.mov` itself.
        if clips.count < 2, clips.first?.isFirst ?? true {
            clearPending(id)
            return true
        }

        // The joined file is about the size of all the pieces, and they exist
        // side by side until the swap. Short of that, leave it for a later
        // launch.
        let bytes = clips.reduce(Int64(0)) { total, clip in
            total + Int64((try? clip.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        if let free = store.deviceCapacity?.free, Double(free) < Double(bytes) * 1.1 {
            return false
        }

        active = Progress(id: id, fraction: 0)
        expired = false
        defer {
            active = nil
            session = nil
            abandoned.remove(id)
        }

        // Somebody who has just parked will lock the phone. Ask for the time
        // to finish; if iOS takes it away, the join runs again next launch.
        let backgroundTask = UIApplication.shared.beginBackgroundTask(
            withName: "Join video"
        ) { [weak self] in
            MainActor.assumeIsolated {
                self?.expired = true
                self?.session?.cancelExport()
            }
        }
        defer { UIApplication.shared.endBackgroundTask(backgroundTask) }

        do {
            let expected = try await export(
                clips, timelineStart: recording.videoStartWallClock, to: temporary, id: id
            )
            try await Self.verify(temporary, duration: expected)
            guard !abandoned.contains(id) else {
                try? fileManager.removeItem(at: temporary)
                return false
            }

            if fileManager.fileExists(atPath: destination.path) {
                _ = try fileManager.replaceItemAt(destination, withItemAt: temporary)
            } else {
                try fileManager.moveItem(at: temporary, to: destination)
            }
            // Only now is every frame of each piece in `video.mov`.
            for clip in clips where !clip.isFirst {
                try? fileManager.removeItem(at: clip.url)
            }
            clearPending(id)
            store.objectWillChange.send()
            return true
        } catch {
            try? fileManager.removeItem(at: temporary)
            if abandoned.contains(id) || expired { return false }

            // Anything else would fail the same way every launch. The pieces
            // stay in the drive's folder, untouched, and still count — and are
            // freed — with the drive's video.
            clearPending(id)
            let reason = error.localizedDescription
                .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            lastError = "Could not join the video filmed after the screen was locked: "
                + "\(reason). The separate pieces are kept in the drive's folder."
            return false
        }
    }

    private func clearPending(_ id: UUID) {
        guard var latest = store.recording(id: id) else { return }
        latest.pendingVideoParts = []
        try? store.saveMetadata(latest)
    }

    /// Write the joined movie; returns its expected length in seconds.
    private func export(
        _ clips: [Clip], timelineStart: Date, to destination: URL, id: UUID
    ) async throws -> Double {
        let offsets = VideoJoin.offsets(
            starts: clips.map(\.start),
            durations: clips.map(\.range.duration.seconds),
            timelineStart: timelineStart
        )

        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid
        ) else { throw JoinError.cannotJoin }

        for (clip, offset) in zip(clips, offsets) {
            let at = CMTime(seconds: offset, preferredTimescale: 600)
            // The locked stretch, kept as nothing rather than closed up.
            if composition.duration < at {
                track.insertEmptyTimeRange(CMTimeRange(start: composition.duration, end: at))
            }
            try track.insertTimeRange(clip.range, of: clip.track, at: at)
        }
        // Every piece was filmed at the drive's frozen angle, so the first
        // one's rotation is everyone's.
        track.preferredTransform = clips[0].transform

        guard let session = AVAssetExportSession(
            asset: composition, presetName: AVAssetExportPresetPassthrough
        ) else { throw JoinError.cannotJoin }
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
        case .completed: return composition.duration.seconds
        case .cancelled: throw CancellationError()
        default: throw session.error ?? JoinError.cannotJoin
        }
    }

    private static func verify(_ candidate: URL, duration expected: Double) async throws {
        let joined = AVURLAsset(url: candidate)
        guard try await !joined.loadTracks(withMediaType: .video).isEmpty else {
            throw JoinError.badOutput
        }
        let duration = try await joined.load(.duration).seconds
        guard abs(duration - expected) <= 0.5 else { throw JoinError.badOutput }
    }

    enum JoinError: LocalizedError {
        case cannotJoin, badOutput

        var errorDescription: String? {
            switch self {
            case .cannotJoin: "the pieces could not be combined."
            case .badOutput: "the joined video did not match the pieces."
            }
        }
    }
}
