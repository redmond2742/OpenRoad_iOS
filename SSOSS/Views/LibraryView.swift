//
//  LibraryView.swift
//  SSOSS
//

import AVFoundation
import AVKit
import MapKit
import SwiftUI
import SSOSSKit

/// The drives themselves.
///
/// Reached from the Approaches screen rather than being a tab of its own: a
/// recording is how evidence gets collected, but the approach is what the agency
/// actually tracks. Deleting a recording here removes its video, track and
/// photos — and deliberately leaves the observations they produced alone.
struct RecordingsListView: View {
    @EnvironmentObject var app: AppState
    @State private var isConfirmingReprocessAll = false

    var body: some View {
        Group {
            if app.store.recordings.isEmpty {
                EmptyStateView(
                    symbol: "film.stack",
                    title: "No recordings yet",
                    message: "Each drive you record pairs a video with its GPS track. "
                        + "They appear here, ready to process."
                )
            } else {
                List {
                    Section {
                        ForEach(app.store.recordings) { recording in
                            NavigationLink(value: recording) {
                                RecordingRow(recording: recording)
                            }
                        }
                        .onDelete(perform: delete)
                    } footer: {
                        Text(
                            "Deleting a recording removes its video, track and photos. "
                                + "The Clear or Obstructed findings they produced are kept."
                        )
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle("Recordings")
        .navigationBarTitleDisplayMode(.inline)
        // No navigationDestination here on purpose — it is declared on the
        // Results stack root, which is the only place the stack reliably sees it.
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if !app.store.recordings.isEmpty { EditButton() }
            }
            ToolbarItem(placement: .topBarLeading) {
                if !app.store.recordings.isEmpty {
                    Button {
                        isConfirmingReprocessAll = true
                    } label: {
                        Label("Re-process all", systemImage: "arrow.clockwise")
                    }
                    .disabled(app.processing.isProcessing)
                }
            }
        }
        .alert(
            "Timestamp",
            isPresented: Binding(
                get: { app.timestamps.lastError != nil },
                set: { if !$0 { app.timestamps.lastError = nil } }
            )
        ) {
            Button("OK") { app.timestamps.lastError = nil }
        } message: {
            Text(app.timestamps.lastError ?? "")
        }
        .alert(
            "Video",
            isPresented: Binding(
                get: { app.joiner.lastError != nil },
                set: { if !$0 { app.joiner.lastError = nil } }
            )
        ) {
            Button("OK") { app.joiner.lastError = nil }
        } message: {
            Text(app.joiner.lastError ?? "")
        }
        .alert("Re-process every drive?", isPresented: $isConfirmingReprocessAll) {
            Button("Re-process", role: .destructive) { app.processAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "All \(app.store.recordings.count) drives will be run again against the "
                    + "sources switched on in Settings. Photos are rebuilt, so the previous "
                    + "run's are replaced; tags you have already made survive."
            )
        }
        .overlay(alignment: .bottom) { batchProgress }
    }

    /// Only while a batch is running, and only in the list — the per-drive screen
    /// has its own progress for the drive it is showing.
    @ViewBuilder
    private var batchProgress: some View {
        if let batch = app.processing.batch {
            VStack(spacing: 6) {
                Text("Processing drive \(batch.done + 1) of \(batch.total)")
                    .font(.caption.weight(.medium))
                ProgressView(
                    value: Double(batch.done) + app.processing.progress,
                    total: Double(batch.total)
                )
                .tint(.ssossAccent)
                Button("Stop") { app.processing.cancel() }
                    .font(.caption)
            }
            .padding(12)
            .frame(maxWidth: .infinity)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }

    private func delete(at offsets: IndexSet) {
        for index in offsets {
            app.deleteRecording(app.store.recordings[index])
        }
    }
}

// MARK: - Row

struct RecordingRow: View {
    @EnvironmentObject var app: AppState
    let recording: Recording

    var body: some View {
        HStack(spacing: 12) {
            VideoThumbnail(
                url: app.store.videoURL(for: recording.id),
                // A GPS-only drive has no frame to show, and a film reel
                // standing in for one would read as footage that failed to
                // load rather than footage that was never taken.
                placeholder: recording.recordedVideo
                    ? "film"
                    : "point.topleft.down.curvedto.point.bottomright.up"
            )
            .frame(width: 74, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(recording.startedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.subheadline.weight(.medium))

                Text(
                    "\(RecordView.duration(recording.duration))"
                        + " · \(RecordView.miles(recording.distanceFeet))"
                        + " · \(recording.pointCount) pts"
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                StatusChip(status: recording.status, isActive: app.processing.isProcessing(recording.id))
                if let line = TimestampStatus.line(for: recording, in: app) {
                    Label(line, systemImage: "clock.badge")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct StatusChip: View {
    let status: Recording.Status
    var isActive = false

    var body: some View {
        Label {
            Text(isActive ? "Processing…" : status.label)
        } icon: {
            Image(systemName: symbol)
        }
        .font(.caption2.weight(.medium))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(tint.opacity(0.15), in: Capsule())
        .foregroundStyle(tint)
    }

    private var symbol: String {
        if isActive { return "hourglass" }
        switch status {
        case .notProcessed: return "circle.dashed"
        case .processing: return "hourglass"
        case .processed: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private var tint: Color {
        if isActive { return .ssossWarning }
        switch status {
        case .notProcessed: return .secondary
        case .processing: return .ssossWarning
        case .processed(let sightings, _, let pavement, let events):
            return sightings > 0 || pavement > 0 || events > 0 ? .ssossAccent : .secondary
        case .failed: return .red
        }
    }
}

// MARK: - Detail

struct RecordingDetailView: View {
    @EnvironmentObject var app: AppState
    let recording: Recording

    @Environment(\.dismiss) private var dismiss

    @State private var track: [TrackPoint] = []
    @State private var isConfirmingReprocess = false
    @State private var isConfirmingDelete = false
    @State private var isConfirmingTimestamp = false
    @State private var sightings: [Sighting] = []
    /// The frames taken at the distance the CA-MUTCD table demands — the sight
    /// distance check itself.
    @State private var sightDistancePhotos: [TaggablePhoto] = []
    /// The closer frames of the same signals, taken at the extra distances set
    /// in Settings. A different question about a different thing, so a section
    /// of its own rather than fifty percent of the sight-distance list.
    @State private var signalPhotos: [TaggablePhoto] = []
    @State private var assetImages: [SightingImage] = []
    @State private var pavementImages: [PavementImage] = []
    @State private var viewer: ViewerContext?
    /// The drive as GeoJSON, written when the screen loads so the share sheet
    /// is handed a file that exists rather than one promised later.
    @State private var geoJSONURL: URL?

    @State private var player: AVPlayer?
    /// Where playback is, in seconds from the first frame. Drives the timeline
    /// knob and the marker on the map, so the three never disagree.
    @State private var currentTime: Double = 0
    @State private var isPlaying = false
    /// Taken from the file when it loads; the recording's own figure until then.
    @State private var videoDuration: Double = 0
    @State private var playbackObservation: NSKeyValueObservation?
    /// Where the video is now, as a position on the track. The recording knows
    /// the wall clock of its first frame, so player time converts directly.
    @State private var playheadLocation: GeoPoint?
    @State private var timeObserver: Any?
    /// Taken from the file, not assumed — see `setUpPlayer`.
    @State private var videoAspect: CGFloat = 16 / 9

    /// Measured, not inferred from the size class — which reports regular
    /// height in both orientations on an iPad, and so never said landscape.
    @Environment(\.screenLayout) private var layout
    private var isLandscape: Bool { layout.isLandscape }

    /// Bounded so a portrait recording cannot push everything else off a
    /// phone, and scaled so the same bound is not a postage stamp on an iPad.
    private var maxVideoHeight: CGFloat { 360 * layout.scale }

    private var current: Recording {
        app.store.recording(id: recording.id) ?? recording
    }

    var body: some View {
        Group {
            if isLandscape { landscapeBody } else { portraitBody }
        }
        .navigationTitle(recording.startedAt.formatted(date: .abbreviated, time: .shortened))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // Left of Share, both in the trailing group. The far right is where
            // a thumb lands, and that should not be the irreversible one.
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .destructive) {
                    isConfirmingDelete = true
                } label: {
                    Image(systemName: "trash")
                }
                .tint(Color.statusObstructed)
            }
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(items: shareItems) { Image(systemName: "square.and.arrow.up") }
            }
        }
        .confirmationDialog(
            "Delete this drive?",
            isPresented: $isConfirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete drive", role: .destructive) {
                // Stopped first: the player is holding the file that is about to
                // stop existing, and the observers outlive this view otherwise.
                teardownPlayer()
                app.deleteRecording(recording)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deletionMessage)
        }
        .task { load() }
        .onDisappear { teardownPlayer() }
        .onChange(of: app.processing.activeRecordingID) { _ in load() }
        // A replace pass swaps `video.mov` for a new file. The player still
        // holds the old one, so it is rebuilt on the stamped footage.
        .onChange(of: current.videoHasTimestamp) { _ in
            teardownPlayer()
            setUpPlayer()
        }
        .fullScreenCover(item: $viewer) { context in
            ImageViewer(entries: context.entries, startIndex: context.startIndex)
        }
    }

    /// Open one of the drive's photos, in a gallery of all of them so the next
    /// is a swipe away.
    /// Swiping stays inside the section the photo was opened from: a sight
    /// distance and a close-up of the same head answer different questions.
    private func openPhoto(at index: Int, in photos: [TaggablePhoto]) {
        guard photos.indices.contains(index) else { return }
        viewer = ViewerContext(
            entries: photos.map { GalleryEntry($0) }, startIndex: index
        )
    }

    /// Video on the left at whatever shape it was shot, everything else in a
    /// column beside it — a widescreen recording is unreadable squeezed into
    /// half the height of a landscape screen.
    private var landscapeBody: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 12) {
                videoSection
                timelineSection
                TrackMap(track: track, sightings: sightings, playhead: playheadLocation)
                    .frame(maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .frame(maxWidth: .infinity)

            ScrollView {
                VStack(spacing: 16) {
                    statistics
                    if app.processing.isProcessing(recording.id) {
                        processingCard
                    } else {
                        actions
                    }
                    if !sightDistancePhotos.isEmpty { sightDistanceList }
                    if !signalPhotos.isEmpty { signalPhotoList }
                    assetPhotoSection
                    pavementPhotoSection
                    tapMarkSection
                    if hasVideo { timestampCard }
                    exportSection
                }
            }
            .frame(width: 360 * layout.panelScale)
        }
        .padding(16)
    }

    private var portraitBody: some View {
        ScrollView {
            VStack(spacing: 16) {
                videoSection
                timelineSection

                TrackMap(
                    track: track, sightings: sightings, playhead: playheadLocation
                )
                .frame(height: 240 * layout.scale)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                statistics

                if app.processing.isProcessing(recording.id) {
                    processingCard
                } else {
                    actions
                }

                if !sightDistancePhotos.isEmpty { sightDistanceList }
                if !signalPhotos.isEmpty { signalPhotoList }
                assetPhotoSection
                pavementPhotoSection
                tapMarkSection
                if hasVideo { timestampCard }
                exportSection
            }
            .padding(16)
        }
    }

    /// Names what is about to go, and what is not.
    ///
    /// The counts are the point. "Delete this drive?" invites a yes; "23 photos
    /// and 0.5 mi of track" is the same question with the answer's cost in it.
    private var deletionMessage: String {
        let photos = current.imageCount + current.pavementCount
        var going = ["the video"]
        if photos > 0 { going.append("\(photos) photo\(photos == 1 ? "" : "s")") }
        going.append("the track and motion trace")

        var lines = ["This removes " + going.joined(separator: ", ") + "."]

        let findings = app.history.observations.count {
            $0.recordingID == recording.id
        }
        if findings > 0 {
            lines.append(
                "\(findings) finding\(findings == 1 ? "" : "s") already tagged from this "
                    + "drive are kept — they stay in the inventory, on the map and in "
                    + "exports, without their photographs."
            )
        }
        lines.append("This cannot be undone.")
        return lines.joined(separator: "\n\n")
    }

    private var hasVideo: Bool { app.store.hasVideo(for: recording.id) }
    private var hasTrack: Bool { app.store.hasTrack(for: recording.id) }

    @State private var isImportingTaps = false

    private var tapsURL: URL {
        app.store.directory(for: recording.id)
            .appendingPathComponent(TapMarkRecorder.fileName)
    }

    /// Marks made by hand during the drive.
    ///
    /// Counted from the file rather than the recorder, which only holds the
    /// drive currently being recorded — this page is usually opened long
    /// afterwards.
    private var tapMarkCount: Int {
        TapMarkRecorder.marks(in: app.store.directory(for: recording.id)).count
    }

    private var shareItems: [URL] {
        var items: [URL] = []
        if hasVideo { items.append(app.store.videoURL(for: recording.id)) }
        if hasTimestampedCopy { items.append(app.store.timestampedVideoURL(for: recording.id)) }
        if hasTrack { items.append(app.store.trackURL(for: recording.id)) }
        if hasMotion { items.append(app.store.motionURL(for: recording.id)) }
        return items
    }

    /// What the "share everything" row is actually offering.
    ///
    /// It used to promise a video and a track unconditionally, which was
    /// already wrong for a drive whose footage had been freed and is wrong
    /// again for one that never filmed, or never kept a track.
    static func shareAllLabel(video: Bool, track: Bool, motion: Bool) -> String {
        let parts = [
            video ? "video" : nil,
            track ? "track" : nil,
            motion ? "motion" : nil,
        ].compactMap { $0 }

        switch parts.count {
        case 0: return "Nothing to share"
        case 1: return "Share \(parts[0])"
        default:
            return "Share " + parts.dropLast().joined(separator: ", ")
                + " and " + parts[parts.count - 1]
        }
    }

    /// Ids belonging to CSV assets, so the sightings list can show only the
    /// signals and leave the assets to their own section.
    private var assetIDs: Set<Int> {
        Set(app.assetIntersections.map(\.idNum))
    }

    // MARK: - Video

    @ViewBuilder
    private var videoSection: some View {
        if let player {
            VideoPlayer(player: player)
                .aspectRatio(videoAspect, contentMode: .fit)
                // Bounded: a portrait recording is taller than it is wide, and
                // unbounded it eats the whole screen and pushes the statistics
                // and sightings out of reach.
                .frame(maxWidth: .infinity, maxHeight: maxVideoHeight)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.tertiarySystemFill))
                .aspectRatio(videoAspect, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: maxVideoHeight)
                .overlay {
                    Label(
                        recording.recordedVideo
                            ? "Video unavailable"
                            : "Recorded without video",
                        systemImage: "video.slash"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
        }
    }

    /// The video's transport, the drive's photos and the map, tied together.
    @ViewBuilder
    private var timelineSection: some View {
        if player != nil, videoDuration > 0 {
            VStack(alignment: .leading, spacing: 8) {
                DriveTimeline(
                    duration: videoDuration,
                    marks: timelineMarks,
                    currentTime: currentTime,
                    isPlaying: isPlaying,
                    onPlayPause: togglePlayback,
                    // Dragging wants to keep up with the finger; landing on a
                    // frame wants to be exact. Two paths, because one seek
                    // cannot be both.
                    onScrub: { seek(to: $0, precise: false) },
                    onJump: { seek(to: $0, precise: true) }
                )

                Text(
                    "Each tick is a photo this drive produced — green for a sight "
                        + "distance, blue for a signal, amber for pavement. Tap one to jump "
                        + "to the frame it came from; the dot on the map follows the video."
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .card()
        }
    }

    /// Where on the timeline the drive's photos sit, in seconds from the first
    /// frame. Anything outside the video — a photo from a pass the video does
    /// not cover — is left off rather than pinned to an end it did not happen at.
    private var timelineMarks: [DriveTimeline.Mark] {
        let start = recording.videoStartWallClock.timeIntervalSince1970

        func mark(id: String, at timestamp: TimeInterval, color: Color) -> DriveTimeline.Mark? {
            let seconds = timestamp - start
            guard seconds >= 0, seconds <= videoDuration else { return nil }
            return DriveTimeline.Mark(id: id, seconds: seconds, color: color)
        }

        // Coloured by which section the frame is in, so the line reads as the
        // drive's own summary: green where a sight line was checked, blue where
        // a signal head was photographed, amber where the road was rough.
        return sightDistancePhotos.compactMap {
            mark(id: $0.id, at: $0.observedAt.timeIntervalSince1970, color: .ssossAccent)
        } + signalPhotos.compactMap {
            mark(id: $0.id, at: $0.observedAt.timeIntervalSince1970, color: .blue)
        } + assetImages.compactMap {
            mark(id: $0.id, at: $0.sighting.timestamp, color: .ssossAccent)
        } + pavementImages.compactMap {
            mark(id: $0.id, at: $0.segment.peakTime, color: .ssossWarning)
        }
    }

    private func togglePlayback() {
        guard let player else { return }
        if isPlaying { player.pause() } else { player.play() }
    }

    /// Move the video, and the map with it.
    ///
    /// `precise` seeks to the exact frame, which is what jumping to a photo
    /// means — the frame the photo was cut from, not one near it. Scrubbing
    /// takes the tolerance instead, because an exact seek per finger movement
    /// cannot keep up on a long drive.
    private func seek(to seconds: Double, precise: Bool) {
        guard let player else { return }
        let clamped = min(max(seconds, 0), videoDuration)
        currentTime = clamped
        updatePlayhead(at: clamped)

        let time = CMTime(seconds: clamped, preferredTimescale: 600)
        if precise {
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        } else {
            player.seek(to: time)
        }
    }

    /// Put the map marker where the video is.
    private func updatePlayhead(at seconds: Double) {
        let wallClock = recording.videoStartWallClock.timeIntervalSince1970 + seconds
        playheadLocation = SightingEngine.location(at: wallClock, in: track)
    }

    private func setUpPlayer() {
        let url = app.store.videoURL(for: recording.id)
        guard FileManager.default.fileExists(atPath: url.path) else { return }

        let player = AVPlayer(url: url)
        self.player = player
        // The recording's own figure until the file says otherwise, so the
        // timeline has a scale to draw before the asset finishes loading.
        videoDuration = recording.duration

        // The play button reflects the player, not the last button pressed:
        // the video's own controls can start and stop it too.
        playbackObservation = player.observe(
            \.timeControlStatus, options: [.initial, .new]
        ) { player, _ in
            Task { @MainActor in isPlaying = player.timeControlStatus == .playing }
        }

        // Recordings are landscape or portrait depending on how the phone was
        // held, so the player takes its shape from the file rather than
        // assuming 16:9 and letterboxing a tall video into a wide box.
        Task {
            let asset = AVURLAsset(url: url)
            guard let videoTrack = try? await asset.loadTracks(withMediaType: .video).first,
                  let size = try? await videoTrack.load(.naturalSize),
                  let transform = try? await videoTrack.load(.preferredTransform)
            else { return }

            let presented = size.applying(transform)
            let width = abs(presented.width), height = abs(presented.height)
            let duration = try? await asset.load(.duration)
            await MainActor.run {
                if let duration, duration.isNumeric, duration.seconds > 0 {
                    videoDuration = duration.seconds
                }
                guard width > 0, height > 0 else { return }
                videoAspect = width / height
            }
        }

        // Drive the map marker from playback. Four times a second is enough to
        // look continuous without waking the main thread constantly.
        // Ten times a second: the marker crossing the map and the knob crossing
        // the timeline both read as motion at that rate, and neither does at
        // four.
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
            queue: .main
        ) { time in
            currentTime = time.seconds
            let wallClock = recording.videoStartWallClock.timeIntervalSince1970
                + time.seconds
            playheadLocation = SightingEngine.location(at: wallClock, in: track)
        }
    }

    private func teardownPlayer() {
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        playbackObservation?.invalidate()
        playbackObservation = nil
        isPlaying = false
        player?.pause()
        player = nil
    }

    // MARK: - Export

    // MARK: - Tap marks

    /// The spots somebody pointed at from the car, and what can be done with
    /// them.
    ///
    /// Its own section rather than a line in the export block, because the file
    /// is not only an export: it is a valid asset list, and the useful thing to
    /// do with it is put it back in as a source so a later drive photographs
    /// every mark.
    @ViewBuilder
    private var tapMarkSection: some View {
        if tapMarkCount > 0 {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "hand.tap.fill")
                        .foregroundStyle(Color.ssossWarning)
                    Text("Tap marks").font(.headline)
                    Spacer()
                    Text("\(tapMarkCount)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Text(TapMarkRecorder.fileName)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)

                Text(
                    "A position, a heading and an offset into this drive's video for "
                        + "each place somebody tapped. Processing cuts a photo at every "
                        + "mark, listed under Tapped photos on the Process tab; how far "
                        + "back it is taken from is in Settings. The columns are also an "
                        + "asset list, so adding it as a source has later drives "
                        + "photograph every mark too."
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                if isImportingTaps {
                    ProgressView().controlSize(.small)
                } else if tapSourceExists {
                    Label("Added as a source", systemImage: "checkmark.circle.fill")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Color.ssossAccent)
                } else {
                    Button {
                        Task { await addTapMarksAsSource() }
                    } label: {
                        Label("Add as an asset source", systemImage: "plus.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.ssossAccent)
                }

                ShareLink(item: tapsURL) {
                    Label("Share tap marks (.csv)", systemImage: "square.and.arrow.up")
                        .font(.footnote)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
        }
    }

    /// A dated copy, imported.
    ///
    /// Copied rather than imported in place for two reasons: every drive's file
    /// is called `taps.csv`, so importing two of them would produce two sources
    /// with the same name and nothing to tell them apart; and the library keeps
    /// its own copy of a payload, which should not be a live pointer into a
    /// recording folder that deleting the drive would empty.
    private func addTapMarksAsSource() async {
        isImportingTaps = true
        defer { isImportingTaps = false }

        let stamp = recording.startedAt.formatted(.iso8601.year().month().day())
        let staged = FileManager.default.temporaryDirectory
            .appendingPathComponent("tap-marks-\(stamp).csv")
        try? FileManager.default.removeItem(at: staged)

        do {
            try FileManager.default.copyItem(at: tapsURL, to: staged)
        } catch {
            app.sources.lastError = "Could not read the tap marks: \(error.localizedDescription)"
            return
        }

        await app.sources.importFile(from: staged)
        try? FileManager.default.removeItem(at: staged)
    }

    /// Whether this drive's marks are already loaded.
    ///
    /// Matched on the dated file name the import was given, so two drives'
    /// marks are told apart and re-adding the same one is not offered twice.
    private var tapSourceExists: Bool {
        let stamp = recording.startedAt.formatted(.iso8601.year().month().day())
        return app.sources.sources.contains {
            $0.displayName == "tap-marks-\(stamp).csv"
        }
    }

    private var hasTimestampedCopy: Bool { app.store.hasTimestampedVideo(for: recording.id) }

    /// Draw the date and time into this drive's video, now.
    ///
    /// Uses the corner and size in Settings, so there is one place those are
    /// decided whether a drive is stamped as it stops or long afterwards.
    private var timestampCard: some View {
        let style = app.settings.timestampStyle
        // Joining counts: stamping before the pieces filmed after a locked
        // screen are on would leave them unstamped.
        let busy = app.timestamps.isBusy(recording.id)
            || app.joiner.isBusy(recording.id)
            || !current.pendingVideoParts.isEmpty
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Timestamp").font(.headline)
                Spacer()
                if current.videoHasTimestamp {
                    Label("Timestamped", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(Color.ssossAccent)
                }
            }

            if let progress = app.timestamps.active, progress.id == recording.id {
                ProgressView(value: progress.fraction).tint(.ssossAccent)
                Text("Adding timestamp… \(Int((progress.fraction * 100).rounded()))%")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let line = TimestampStatus.line(for: current, in: app) {
                Text(line)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if current.videoHasTimestamp {
                Text("This drive's video already has the date and time drawn on.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(
                    "Draws the date and time in the \(style.corner.title.lowercased()) corner, "
                        + "size \(style.size.title), as set in Settings."
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                Button {
                    isConfirmingTimestamp = true
                } label: {
                    Label("Add timestamp", systemImage: "clock.badge")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.ssossAccent)
                .disabled(busy || app.processing.isProcessing(recording.id))

                NavigationLink {
                    VideoRecordingSettingsView()
                } label: {
                    Text("Change corner and size")
                        .font(.caption)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .confirmationDialog(
            "Add a timestamp to this video?",
            isPresented: $isConfirmingTimestamp,
            titleVisibility: .visible
        ) {
            Button("Replace original video", role: .destructive) {
                app.stampVideo(current, replacingOriginal: true)
            }
            Button(hasTimestampedCopy ? "Replace timestamped copy" : "Save as a copy") {
                app.stampVideo(current, replacingOriginal: false)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(timestampMessage)
        }
    }

    private var timestampMessage: String {
        let style = app.settings.timestampStyle
        let minutes = max(Int((recording.duration / 60 / 4).rounded(.up)), 1)
        return "The date and time go in the \(style.corner.title.lowercased()) corner at "
            + "size \(style.size.title). Re-encoding takes roughly \(minutes) "
            + "minute\(minutes == 1 ? "" : "s"); keep OpenRoad open until it finishes.\n\n"
            + "Replacing the original can't be undone. A copy keeps the original and "
            + "takes about as much space again.\n\n"
            + "Times are shown in this phone's current time zone."
    }

    private var exportSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Export").font(.headline)
            Text(
                "The video and track together are what the desktop SSOSS tool reads, "
                    + "so a drive can be pulled off the phone and re-run there. The "
                    + "motion trace is raw vertical acceleration, one sample per line, "
                    + "for looking at the ride independently. The GeoJSON is the same "
                    + "drive for a GIS: the line the vehicle drove, with a point for "
                    + "every photo taken along it."
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            // A drive that kept neither stream has nothing below this, and a
            // heading over an empty space reads as a view that failed to
            // load rather than one with nothing to offer.
            if shareItems.isEmpty, geoJSONURL == nil {
                Text("This drive kept neither video nor a track, so there is nothing to export.")
                    .font(.caption)
                    .foregroundStyle(Color.ssossWarning)
            }

            if hasVideo {
                ShareLink(item: app.store.videoURL(for: recording.id)) {
                    Label(
                        current.videoHasTimestamp
                            ? "Share timestamped video (.mov)" : "Share video (.mov)",
                        systemImage: "film"
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
            }
            if hasTimestampedCopy {
                ShareLink(item: app.store.timestampedVideoURL(for: recording.id)) {
                    Label("Share timestamped video (.mov)", systemImage: "clock.badge")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
            }
            if hasTrack {
                ShareLink(item: app.store.trackURL(for: recording.id)) {
                    Label(
                        "Share track (.gpx)",
                        systemImage: "point.topleft.down.to.point.bottomright.curvepath"
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if hasMotion {
                Divider()
                ShareLink(item: app.store.motionURL(for: recording.id)) {
                    Label("Share accelerometer (.csv)", systemImage: "waveform.path.ecg")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let geoJSONURL {
                Divider()
                ShareLink(item: geoJSONURL) {
                    Label("Share drive (.geojson)", systemImage: "globe.americas")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if shareItems.count > 1 {
                Divider()
                ShareLink(items: shareItems) {
                    Label(
                        Self.shareAllLabel(
                            video: hasVideo, track: hasTrack, motion: hasMotion
                        ),
                        systemImage: "square.and.arrow.up.on.square"
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    /// Why this drive cannot be processed, in its own terms.
    ///
    /// Four different situations, and telling them apart matters: one lost
    /// something to free space, one was never asked to record it, and what
    /// survives — or whether anything can be done about it — differs each
    /// time.
    private var unprocessableReason: String {
        if !hasVideo, !hasTrack {
            return "This drive has neither video nor a GPS track, so there is nothing "
                + "to process."
        }
        if !hasVideo {
            return recording.recordedVideo
                ? "The video was deleted to free space, so this drive cannot be "
                    + "processed again. Its photos and findings are unaffected."
                : "This drive was recorded as GPS only, so there are no frames to find "
                    + "sight distances in. Its track, marks and coverage are unaffected."
        }
        return recording.recordedTrack
            ? "This drive has no GPS track — location was unavailable while it ran — so "
                + "there is nothing to place its frames against. The video is intact."
            : "This drive was recorded as video only, so there is no track to place its "
                + "frames against. The video is intact and can be shared or watched."
    }

    private var unprocessableSymbol: String {
        if !hasVideo { return "video.slash" }
        return "location.slash"
    }

    private var statistics: some View {
        HStack {
            statistic("Duration", RecordView.duration(recording.duration))
            statistic("Distance", RecordView.miles(recording.distanceFeet))
            statistic(
                "Sightings",
                "\(sightDistancePhotos.count + signalPhotos.count + assetImages.count)"
            )
            statistic("Points", "\(recording.pointCount)")
        }
        .card()
    }

    private func statistic(_ title: String, _ value: String) -> some View {
        VStack(spacing: 3) {
            Text(value).font(.system(.body, design: .rounded, weight: .semibold))
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var processingCard: some View {
        VStack(spacing: 10) {
            ProgressView(value: app.processing.progress)
                .tint(.ssossAccent)
            Text(app.processing.statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Cancel", role: .destructive) { app.processing.cancel() }
                .font(.caption)
        }
        .card()
    }

    /// A drive with a motion trace is worth processing even with no feed
    /// loaded: pavement condition is about the road surface, not the signals.
    private var hasMotion: Bool { !app.store.motion(for: recording.id).isEmpty }

    private var actions: some View {
        VStack(spacing: 10) {
            if !app.sources.hasAnySource {
                Label(
                    hasMotion
                        ? "No GTSS feed loaded, so this will find pavement condition only."
                        : "Load a GTSS feed in Settings to process this recording.",
                    systemImage: "info.circle"
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button {
                if pavementTagsAtRisk > 0 {
                    isConfirmingReprocess = true
                } else {
                    reprocess()
                }
            } label: {
                Label(
                    current.isProcessed
                        ? "Re-process against everything loaded"
                        : "Process",
                    systemImage: current.isProcessed ? "arrow.clockwise" : "wand.and.stars"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.ssossAccent)
            .disabled(
                (!app.sources.hasAnySource && !hasMotion)
                    || app.processing.isProcessing
                    || !hasVideo
                    || !hasTrack
                    || app.videoIsSettling(recording.id)
            )

            if !hasVideo || !hasTrack {
                Label(unprocessableReason, systemImage: unprocessableSymbol)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // What it will actually run against, rather than what it ran against
            // last time. The two differ precisely when re-processing is worth
            // doing — a feed added or refreshed since — and that is the moment
            // the old label was least useful.
            VStack(alignment: .leading, spacing: 3) {
                if currentSources.isEmpty {
                    Text("No sources switched on — only pavement will be found.")
                        .font(.caption2)
                        .foregroundStyle(Color.ssossWarning)
                } else {
                    Text("Will use: \(currentSources)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if let feedName = current.feedName, feedName != currentSources {
                    Text("Last processed against \(feedName)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                if !app.settings.extraSignalDistancesFeet.isEmpty {
                    Text("Signal close-ups \(closeUpDistances)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            pavementTagNote
        }
        .card()
        .alert("Discard pavement tags?", isPresented: $isConfirmingReprocess) {
            Button("Process again", role: .destructive) { reprocess() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(reprocessWarning)
        }
    }

    private var reprocessWarning: String {
        let count = pavementTagsAtRisk
        let them = count == 1 ? "it" : "them"
        return "This drive has \(count) tagged pavement photo\(count == 1 ? "" : "s"). "
            + "A rough stretch is identified by where it starts and how severe it "
            + "measured, so re-detecting at a different sensitivity renames the photos "
            + "and \(them) will no longer match. At the same sensitivity \(them) survive."
            + "\n\nSight-distance and asset tags are unaffected either way."
    }

    @ViewBuilder
    private var pavementTagNote: some View {
        let count = pavementTagsAtRisk
        if count > 0 {
            Label(
                "\(count) pavement tag\(count == 1 ? "" : "s") on this drive. "
                    + "Changing the pavement sensitivity before re-processing "
                    + "discards \(count == 1 ? "it" : "them").",
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(.caption2)
            .foregroundStyle(Color.ssossWarning)
        }
    }

    /// The enabled sources, named, so the button can say what it will use.
    private var currentSources: String {
        let names = app.sources.enabledSources.map(\.displayName)
        return names.isEmpty ? "" : names.joined(separator: ", ")
    }

    private var closeUpDistances: String {
        app.settings.extraSignalDistancesFeet
            .sorted()
            .map { $0 == 0 ? "at the signal" : "at \(Int($0)) ft" }
            .joined(separator: ", ")
    }

    private func reprocess() {
        // Only clear what this run will actually rebuild.
        if app.sources.hasAnySource { app.store.clearSightingImages(for: recording.id) }
        app.store.clearPavement(for: recording.id)
        app.process(recording)
    }

    /// Pavement tags on this drive that a re-detection could leave dangling.
    ///
    /// `RoughSegment.id` is the window's start time and the file name embeds the
    /// severity, so re-detecting at a *different* sensitivity renames the photos
    /// and the tags stop matching. At the same sensitivity the same motion data
    /// yields the same segments and the tags survive — but a `Recording` does not
    /// record which sensitivity produced it, so this cannot tell the two cases
    /// apart. It counts the tags at risk and the wording carries the condition,
    /// which is better than staying silent and losing them.
    ///
    /// Sight-distance and asset file names are deterministic from the feed and
    /// the track, so those tags always survive a re-process.
    private var pavementTagsAtRisk: Int {
        let names = Set(app.store.pavementImages(for: recording.id).map(\.fileName))
        return app.history.observations.count {
            $0.kind == .pavement
                && $0.recordingID == recording.id
                && ($0.imageFileName.map { names.contains($0) } ?? false)
        }
    }

    /// Photos this drive produced from the accelerometer.
    @ViewBuilder
    private var pavementPhotoSection: some View {
        if !pavementImages.isEmpty {
            PhotoStrip(
                title: "Pavement condition",
                subtitle: "\(pavementImages.count) rough stretch"
                    + "\(pavementImages.count == 1 ? "" : "es") found by the accelerometer",
                symbol: "waveform.path.ecg",
                entries: pavementImages.map {
                    GalleryEntry($0, url: app.store.pavementImageURL($0))
                },
                onOpen: { entries, index in
                    viewer = ViewerContext(entries: entries, startIndex: index)
                }
            )
        }
    }

    /// Photos this drive produced from the CSV asset list.
    @ViewBuilder
    private var assetPhotoSection: some View {
        if !assetImages.isEmpty {
            PhotoStrip(
                title: "Assets",
                subtitle: "\(assetImages.count) sign"
                    + "\(assetImages.count == 1 ? "" : "s")"
                    + " and marking\(assetImages.count == 1 ? "" : "s") from your list",
                symbol: "mappin.and.ellipse",
                entries: assetImages.map {
                    GalleryEntry($0, url: app.store.assetImageURL($0))
                },
                onOpen: { entries, index in
                    viewer = ViewerContext(entries: entries, startIndex: index)
                }
            )
        }
    }

    /// The sight-distance check: one frame per approach, taken from the distance
    /// the approach's posted speed demands.
    ///
    /// Only those. A frame taken 50 feet from a signal is a photo of the
    /// hardware, and mixing the two made a list where half the rows answered a
    /// question nobody asked of them.
    private var sightDistanceList: some View {
        photoSection(
            title: "Sight distances",
            symbol: PhotoKind.sightDistance.symbolName,
            photos: sightDistancePhotos
        )
    }

    /// The extra frames taken at the distances set under "Extra photos at
    /// signals" — at the signal, 50, 75, 100 or 150 feet out.
    private var signalPhotoList: some View {
        photoSection(
            title: "Signal asset images",
            symbol: PhotoKind.signal.symbolName,
            photos: signalPhotos
        )
    }

    /// One section of photo rows. The photo is what the row is about, so the row
    /// is the photo — no play button beside it, because playback belongs to the
    /// one timeline under the video.
    private func photoSection(
        title: String, symbol: String, photos: [TaggablePhoto]
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .foregroundStyle(Color.ssossAccent)
                Text(title).font(.headline)
                Spacer()
                Text("\(photos.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ForEach(Array(photos.enumerated()), id: \.element.id) { index, photo in
                Button {
                    openPhoto(at: index, in: photos)
                } label: {
                    HStack(spacing: 10) {
                        DiskImage(url: photo.url, maxPixel: 240)
                            .frame(width: 68, height: 50)
                            .clipped()
                            .clipShape(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )

                        VStack(alignment: .leading, spacing: 2) {
                            Text(photo.caption)
                                .font(.subheadline)
                                .lineLimit(2)
                            Text(photo.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Text(photo.observedAt.formatted(date: .omitted, time: .standard))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func load() {
        track = (try? app.store.track(for: recording.id)) ?? []
        sightings = app.store.sightings(for: recording.id)
        // Sorted the same way the Process tab sorts them, so a frame cannot be a
        // sight distance on one screen and a close-up on the other.
        let galleries = app.galleries(in: recording.id)
        sightDistancePhotos = galleries[.sightDistance] ?? []
        signalPhotos = galleries[.signal] ?? []
        assetImages = app.store.assetImages(for: recording.id)
        pavementImages = app.store.pavementImages(for: recording.id)
        writeGeoJSON()
        if player == nil { setUpPlayer() }
    }

    /// The drive as GeoJSON: the track as a line, and every photo it produced as
    /// a point on that line.
    ///
    /// Written from the track rather than from the observation history, so a
    /// drive can be handed to a GIS before anything on it has been tagged — the
    /// findings export on the Map is the other half of this, and starts where
    /// this one ends.
    private func writeGeoJSON() {
        guard track.count > 1 else {
            geoJSONURL = nil
            return
        }

        let formatter = SSOSSCoding.makeFormatter()
        let trackProperties: [(String, GeoJSONValue)] = [
            ("kind", .string("track")),
            ("recording_id", .string(recording.id.uuidString)),
            ("started_at", .string(formatter.string(from: recording.startedAt))),
            ("duration_s", .number(recording.duration)),
            ("distance_ft", .number(recording.distanceFeet)),
            ("points", .integer(track.count)),
        ]

        // Every photo of the drive, each carrying the section it belongs to — the
        // same split the page shows, so the file and the screen agree. A photo
        // with no point on the track to place it is left out rather than
        // guessed at.
        let photos = sightDistancePhotos + signalPhotos
            + assetImages.map { TaggablePhoto($0, url: app.store.assetImageURL($0)) }

        var features: [GeoJSONFeature] = photos.compactMap { photo in
            guard let sighting = photo.sighting,
                  let point = SightingEngine.location(at: sighting.timestamp, in: track)
            else { return nil }

            var properties: [(String, GeoJSONValue)] = [
                ("kind", .string(photo.kind.rawValue)),
                ("object_id", .integer(sighting.objectID)),
                ("name", .string(photo.caption)),
                ("detail", .string(photo.detail)),
                ("sight_distance_ft", .number(sighting.sightDistanceFeet)),
                ("observed_at", .string(formatter.string(from: photo.observedAt))),
                ("image", .string(photo.fileName)),
            ]
            if let leg = sighting.legName, !leg.isEmpty {
                properties.append(("direction", .string(leg)))
            }
            return GeoJSONFeature(point: point, properties: properties)
        }

        features += pavementImages.compactMap { image in
            guard let point = SightingEngine.location(
                at: image.segment.peakTime, in: track
            ) else { return nil }
            return GeoJSONFeature(
                point: point,
                properties: [
                    ("kind", .string(PhotoKind.pavement.rawValue)),
                    ("name", .string(image.caption)),
                    ("detail", .string(image.detail)),
                    ("observed_at", .string(
                        formatter.string(
                            from: Date(timeIntervalSince1970: image.segment.peakTime)
                        )
                    )),
                    ("image", .string(image.fileName)),
                ]
            )
        }

        let stamp = recording.startedAt.formatted(.iso8601.year().month().day())
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Exports", isDirectory: true)
        let url = directory.appendingPathComponent("openroad-drive-\(stamp).geojson")

        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true
            )
            try GeoJSON.featureCollection(
                track: track.map(\.point),
                trackProperties: trackProperties,
                features: features
            )
            .write(to: url, atomically: true, encoding: .utf8)
            geoJSONURL = url
        } catch {
            geoJSONURL = nil
        }
    }
}

// MARK: - Timeline

/// The video's position, with the drive's photos marked along it.
///
/// The three views of a drive — the video, the map and the photos — were three
/// separate things on one screen. This is the line that ties them: the knob is
/// where the video is, the ticks are where its photos came from, and moving
/// either moves the marker on the map.
struct DriveTimeline: View {

    struct Mark: Identifiable, Equatable {
        let id: String
        /// Seconds from the first frame.
        let seconds: Double
        let color: Color
    }

    let duration: Double
    let marks: [Mark]
    let currentTime: Double
    let isPlaying: Bool
    var onPlayPause: () -> Void
    /// Continuous, while a finger is moving.
    var onScrub: (Double) -> Void
    /// Deliberate: a tap on the line, or on one of its photos.
    var onJump: (Double) -> Void

    /// How near a tap has to land to count as meaning that photo, in points.
    private static let markTolerance: CGFloat = 16

    private static let trackHeight: CGFloat = 34

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geometry in
                line(width: geometry.size.width)
            }
            .frame(height: Self.trackHeight)

            HStack(spacing: 16) {
                Button(action: onPlayPause) {
                    Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(Color.ssossAccent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isPlaying ? "Pause" : "Play")

                // The ticks are small targets on a phone, so the two directions
                // are also a button each.
                Button { step(-1) } label: {
                    Image(systemName: "backward.end.fill").font(.callout)
                }
                .buttonStyle(.plain)
                .disabled(previousMark == nil)
                .accessibilityLabel("Previous photo")

                Button { step(1) } label: {
                    Image(systemName: "forward.end.fill").font(.callout)
                }
                .buttonStyle(.plain)
                .disabled(nextMark == nil)
                .accessibilityLabel("Next photo")

                Spacer()

                Text("\(RecordView.duration(currentTime)) / \(RecordView.duration(duration))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - The line

    private func line(width: CGFloat) -> some View {
        let progress = duration > 0 ? min(max(currentTime / duration, 0), 1) : 0
        let midY = Self.trackHeight / 2

        return ZStack(alignment: .leading) {
            Capsule()
                .fill(Color(.systemFill))
                .frame(height: 6)

            Capsule()
                .fill(Color.ssossAccent.opacity(0.8))
                .frame(width: width * progress, height: 6)

            ForEach(marks) { mark in
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(mark.color)
                    .frame(width: 3, height: 18)
                    .position(x: position(of: mark.seconds, width: width), y: midY)
            }

            Circle()
                .fill(.white)
                .overlay { Circle().strokeBorder(Color.ssossAccent, lineWidth: 4) }
                .frame(width: 18, height: 18)
                .shadow(radius: 1, y: 1)
                .position(x: width * progress, y: midY)
        }
        .frame(height: Self.trackHeight)
        .contentShape(Rectangle())
        .gesture(
            // Zero minimum distance so a tap is a gesture too: the same control
            // scrubs and jumps, and which one it was is decided on release.
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    onScrub(time(at: value.location.x, width: width))
                }
                .onEnded { value in
                    let tapped = time(at: value.location.x, width: width)
                    guard abs(value.translation.width) < 4 else {
                        onJump(tapped)
                        return
                    }
                    // A tap near a photo means that photo, not the fraction of a
                    // second the pixel it landed on stands for.
                    let near = marks.min {
                        abs(position(of: $0.seconds, width: width) - value.location.x)
                            < abs(position(of: $1.seconds, width: width) - value.location.x)
                    }
                    if let near,
                       abs(position(of: near.seconds, width: width) - value.location.x)
                        <= Self.markTolerance {
                        onJump(near.seconds)
                    } else {
                        onJump(tapped)
                    }
                }
        )
    }

    private func position(of seconds: Double, width: CGFloat) -> CGFloat {
        guard duration > 0 else { return 0 }
        return width * CGFloat(min(max(seconds / duration, 0), 1))
    }

    private func time(at x: CGFloat, width: CGFloat) -> Double {
        guard width > 0 else { return 0 }
        return min(max(Double(x / width), 0), 1) * duration
    }

    // MARK: - Stepping between photos

    /// A hair of slack, so "next" from a frame you just jumped to does not find
    /// the same one again.
    private static let stepEpsilon = 0.05

    private var previousMark: Mark? {
        marks.filter { $0.seconds < currentTime - Self.stepEpsilon }
            .max { $0.seconds < $1.seconds }
    }

    private var nextMark: Mark? {
        marks.filter { $0.seconds > currentTime + Self.stepEpsilon }
            .min { $0.seconds < $1.seconds }
    }

    private func step(_ direction: Int) {
        guard let mark = direction < 0 ? previousMark : nextMark else { return }
        onJump(mark.seconds)
    }
}

// MARK: - Map

/// The drive, with a marker where each sighting was recorded.
struct TrackMap: View {
    let track: [TrackPoint]
    let sightings: [Sighting]
    /// Where the video is up to, when a player is driving this map.
    var playhead: GeoPoint?

    /// Where each sighting sits on the track, resolved once so the map builder
    /// works with plain values.
    private struct SightingMarker: Identifiable {
        let id: String
        let title: String
        let coordinate: CLLocationCoordinate2D
    }

    var body: some View {
        MapCanvas(
            pins: pins,
            lines: [
                MapCanvas.Line(
                    id: "track", coordinates: coordinates,
                    color: UIColor(Color.ssossAccent), width: 4
                )
            ],
            showsUserLocation: false,
            region: region
        )
    }

    @MainActor
    private var pins: [MapCanvas.Pin] {
        var result = markers.compactMap { marker in
            MapCanvas.Pin.make(
                id: marker.id, coordinate: marker.coordinate,
                appearance: "sighting", subtitle: marker.title
            ) {
                Image(systemName: "camera.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Color.ssossAccent, in: Circle())
            }
        }

        // Where the video currently is, so the two views of the drive stay
        // tied together.
        if let playhead {
            let coordinate = CLLocationCoordinate2D(
                latitude: playhead.latitude, longitude: playhead.longitude
            )
            let marker = MapCanvas.Pin.make(
                id: "playhead", coordinate: coordinate, appearance: "playhead"
            ) {
                Circle()
                    .fill(.white)
                    .frame(width: 16, height: 16)
                    .overlay {
                        Circle().fill(Color.accentColor).frame(width: 10, height: 10)
                    }
            }
            if let marker { result.append(marker) }
        }
        return result
    }

    private var markers: [SightingMarker] {
        sightings.compactMap { sighting in
            guard let point = SightingEngine.location(at: sighting.timestamp, in: track)
            else { return nil }
            return SightingMarker(
                id: sighting.id,
                title: sighting.legName ?? "Sighting",
                coordinate: CLLocationCoordinate2D(
                    latitude: point.latitude, longitude: point.longitude
                )
            )
        }
    }

    private var coordinates: [CLLocationCoordinate2D] {
        track.map {
            CLLocationCoordinate2D(latitude: $0.point.latitude, longitude: $0.point.longitude)
        }
    }

    private var region: MKCoordinateRegion {
        guard !track.isEmpty else {
            return MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: 37.905, longitude: -122.065),
                span: MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05)
            )
        }
        let latitudes = track.map(\.point.latitude)
        let longitudes = track.map(\.point.longitude)
        let minLat = latitudes.min()!, maxLat = latitudes.max()!
        let minLon = longitudes.min()!, maxLon = longitudes.max()!

        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(
                latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2
            ),
            span: MKCoordinateSpan(
                latitudeDelta: max((maxLat - minLat) * 1.4, 0.004),
                longitudeDelta: max((maxLon - minLon) * 1.4, 0.004)
            )
        )
    }
}

// MARK: - Thumbnail

struct VideoThumbnail: View {
    let url: URL
    /// Shown when there is no frame to show.
    var placeholder: String = "film"
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Rectangle()
                    .fill(Color(.tertiarySystemFill))
                    .overlay {
                        Image(systemName: placeholder).foregroundStyle(.tertiary)
                    }
            }
        }
        .task { await load() }
    }

    private func load() async {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 300, height: 300)

        if let cgImage = try? await generator.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)).image {
            image = UIImage(cgImage: cgImage)
        }
    }
}


/// A horizontal run of photos under a heading, tappable into the viewer.
///
/// Used for the two galleries a drive produces that are not sight-distance
/// checks: the accelerometer's pavement findings and the CSV asset list.
struct PhotoStrip: View {
    let title: String
    let subtitle: String
    let symbol: String
    let entries: [GalleryEntry]
    let onOpen: ([GalleryEntry], Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .foregroundStyle(Color.ssossAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        Button {
                            onOpen(entries, index)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                DiskImage(url: entry.url)
                                    .frame(width: 132, height: 96)
                                    .clipped()
                                    .clipShape(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                                Text(entry.caption)
                                    .font(.caption2.weight(.medium))
                                    .lineLimit(1)
                                Text(entry.detail)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 132)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

/// One line about a drive's timestamp pass, for the Library list and detail.
enum TimestampStatus {
    @MainActor
    static func line(for recording: Recording, in app: AppState) -> String? {
        // Joining comes before stamping, so it is said first.
        if let progress = app.joiner.active, progress.id == recording.id {
            return "Joining video filmed after the screen lock… "
                + "\(Int((progress.fraction * 100).rounded()))%"
        }
        if app.joiner.queued.contains(recording.id) { return "Video waiting to be joined" }
        if !recording.pendingVideoParts.isEmpty {
            return "Video waiting to be joined — runs next time OpenRoad opens"
        }
        if let progress = app.timestamps.active, progress.id == recording.id {
            return "Adding timestamp… \(Int((progress.fraction * 100).rounded()))%"
        }
        if app.timestamps.queued.contains(recording.id) { return "Timestamp queued" }
        // Pending but not queued: put off for want of space, or cut short
        // when iOS suspended the app. Either way it runs again on the next
        // launch.
        if recording.pendingTimestamp != nil {
            return "Timestamp waiting — runs next time OpenRoad opens"
        }
        return nil
    }
}
