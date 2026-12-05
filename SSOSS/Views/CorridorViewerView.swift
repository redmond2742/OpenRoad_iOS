//
//  CorridorViewerView.swift
//  SSOSS
//
//  A corridor's time space diagram, over a recorded drive or live.
//
//  The screen the whole feature is for: programmed bands on one axis pair, the
//  trace you actually drove on the same one. Where they disagree is where the
//  timing sheet and the street disagree.
//

import SwiftUI
import AVFoundation
import AVKit
import MapKit
import SSOSSKit

struct CorridorViewerView: View {
    @EnvironmentObject var app: AppState

    let corridor: Corridor

    // What is being looked at.
    @State private var recording: Recording?
    @State private var isPickingDrive = false
    @State private var track: [TrackPoint] = []
    @State private var runs: [CorridorRun] = []

    // Timing.
    /// Nil means "whatever the schedule says"; a value is a deliberate
    /// override, which is the common case — the question is usually "they told
    /// me plan 3 is running, is it?"
    @State private var chosenPattern: String?
    /// Seconds added to the diagram's clock. Controller clocks drift, and the
    /// amount you have to dial in to make the bands line up is the diagnosis.
    @State private var nudgeSeconds: Double = 0

    // Panels.
    @State private var showsVideo = true
    @State private var showsMap = false

    // Playback.
    @State private var player: AVPlayer?
    @State private var currentTime: Double = 0
    @State private var isPlaying = false
    @State private var videoDuration: Double = 0
    @State private var videoAspect: CGFloat = 16 / 9
    @State private var timeObserver: Any?
    @State private var playbackObservation: NSKeyValueObservation?

    @State private var inspecting: InspectedSignal?
    /// When this screen was opened, so the pattern label has a date to ask
    /// about before a drive has been chosen.
    ///
    /// Fixed for the life of the screen rather than read per render: a window
    /// that moved every frame would make the label flicker across a plan
    /// changeover, and the question it answers — what is running — does not
    /// need the answer recomputed sixty times a second.
    @State private var openedAt = Date()

    var body: some View {
        VStack(spacing: 0) {
            if recording == nil {
                drivePrompt
            } else {
                plotArea
            }
            freeBanner
            controls
        }
        .navigationTitle(corridor.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isPickingDrive = true
                } label: {
                    Image(systemName: "film")
                }
            }
        }
        .sheet(isPresented: $isPickingDrive) {
            drivePicker
        }
        .sheet(item: $inspecting) { signal in
            CorridorSignalInspector(
                corridor: corridor,
                signalID: signal.id,
                patternID: activePattern,
                at: windowStart
            )
        }
        .onDisappear(perform: teardownPlayer)
    }

    // MARK: - Choosing a drive

    private var drivePrompt: some View {
        EmptyStateView(
            symbol: "film",
            title: "No drive chosen",
            message: app.store.recordings.isEmpty
                ? "Record a drive down this corridor, process it, then open it here."
                : "Pick a drive down this corridor to see its trace against the timing.",
            actionTitle: app.store.recordings.isEmpty ? nil : "Choose a drive",
            action: app.store.recordings.isEmpty ? nil : { isPickingDrive = true }
        )
    }

    private var drivePicker: some View {
        NavigationStack {
            List(app.store.recordings) { candidate in
                Button {
                    load(candidate)
                    isPickingDrive = false
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(candidate.startedAt.formatted(date: .abbreviated, time: .shortened))
                        Text(CorridorListView.miles(candidate.distanceFeet))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
            .navigationTitle("Choose a drive")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { isPickingDrive = false }
                }
            }
        }
    }

    private func load(_ candidate: Recording) {
        teardownPlayer()
        recording = candidate
        track = (try? app.store.track(for: candidate.id)) ?? []
        runs = CorridorTrace.runs(from: track, along: corridor)
        videoDuration = candidate.duration
        currentTime = 0
        setUpPlayer(for: candidate)
    }

    // MARK: - The plot

    private var plotArea: some View {
        ZStack(alignment: .topTrailing) {
            TSDPlot(
                rows: rows,
                runs: runs,
                window: window,
                stationSpan: stationSpan,
                playhead: playheadTime,
                onScrub: { seek(toWallClock: $0, precise: false) },
                onTapRow: { inspecting = InspectedSignal(id: $0) }
            )

            VStack(alignment: .trailing, spacing: 10) {
                if showsVideo, let player {
                    FloatingPanel(scale: $app.settings.corridorVideoScale, baseWidth: 150) {
                        PlayerLayerView(player: player)
                            .aspectRatio(videoAspect, contentMode: .fit)
                    }
                }
                if showsMap {
                    FloatingPanel(scale: $app.settings.corridorMapScale, baseWidth: 150) {
                        corridorMap
                            .frame(height: 100)
                    }
                }
            }
            .padding(12)
        }
    }

    private var corridorMap: some View {
        MapCanvas(
            pins: playheadPin.map { [$0] } ?? [],
            lines: [
                MapCanvas.Line(
                    id: "corridor",
                    coordinates: corridor.chain.map {
                        CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                    },
                    color: UIColor(Color.ssossBlue),
                    width: 3
                )
            ],
            showsUserLocation: false,
            isInteractive: false,
            region: MKCoordinateRegion.framing(
                corridor.chain.map {
                    CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                }
            )
        )
        .allowsHitTesting(false)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var playheadPin: MapCanvas.Pin? {
        guard let wallClock = playheadTime,
              let where_ = SightingEngine.location(at: wallClock, in: track)
        else { return nil }

        return MapCanvas.Pin.make(
            id: "playhead",
            coordinate: CLLocationCoordinate2D(
                latitude: where_.latitude, longitude: where_.longitude
            ),
            appearance: "corridor-playhead"
        ) {
            Circle()
                .fill(.white)
                .frame(width: 14, height: 14)
                .overlay { Circle().fill(Color.ssossBlue).frame(width: 9, height: 9) }
        }
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 8) {
            if recording != nil {
                DriveTimeline(
                    duration: videoDuration,
                    marks: crossingMarks,
                    currentTime: currentTime,
                    isPlaying: isPlaying,
                    onPlayPause: togglePlayback,
                    onScrub: { seek(to: $0, precise: false) },
                    onJump: { seek(to: $0, precise: true) }
                )
            }

            HStack(spacing: 12) {
                Picker("Pattern", selection: $chosenPattern) {
                    Text(automaticLabel).tag(String?.none)
                    ForEach(app.sources.coordinationPlan.patterns) { pattern in
                        Text(pattern.displayName).tag(String?.some(pattern.patternID))
                    }
                }
                .pickerStyle(.menu)
                .disabled(app.sources.coordinationPlan.isEmpty)

                Spacer()

                Toggle(isOn: $showsVideo) {
                    Image(systemName: "film")
                }
                .toggleStyle(.button)
                .disabled(player == nil)

                Toggle(isOn: $showsMap) {
                    Image(systemName: "map")
                }
                .toggleStyle(.button)
            }

            nudge
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var automaticLabel: String {
        guard let scheduled = scheduledPattern else { return "No pattern" }
        return "Automatic (\(scheduled))"
    }

    /// Said once, above the diagram, when the schedule has the corridor
    /// running free for the drive being reviewed.
    ///
    /// Without it the diagram is simply bandless, which looks exactly like
    /// timing that failed to load — and the conclusion somebody draws from
    /// that is that the files are wrong, when the files are right.
    @ViewBuilder
    private var freeBanner: some View {
        if chosenPattern == nil, scheduleState.isFree {
            Label(
                "The schedule has this corridor running free at this time of day, so "
                    + "there are no bands to draw. Pick a pattern above to see what one "
                    + "would have looked like.",
                systemImage: "circle.slash"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.bar)
        }
    }

    /// Always visible, always showing its value. Dialling the bands into line
    /// is a legitimate diagnosis — controller clocks drift and not all are
    /// GPS-synced — but only while the amount dialled in is on screen.
    private var nudge: some View {
        HStack(spacing: 10) {
            Text("Nudge")
                .font(.caption)
                .foregroundStyle(.secondary)
            Slider(value: $nudgeSeconds, in: -60...60, step: 0.5)
            Text(nudgeSeconds == 0 ? "0 s" : String(format: "%+.1f s", nudgeSeconds))
                .font(.caption.monospacedDigit())
                .foregroundStyle(nudgeSeconds == 0 ? .secondary : Color.ssossWarning)
                .frame(width: 54, alignment: .trailing)
        }
    }

    // MARK: - Derived

    private var specs: [IntersectionSpec] { app.sources.intersections }

    /// What the schedule says was running when this drive happened.
    ///
    /// Dated to the start of the window rather than to now: the question a
    /// review asks is what was in force at the time, not what is in force
    /// while somebody looks at it afterwards.
    private var scheduleState: ScheduleState {
        let plan = app.sources.coordinationPlan
        return plan.state(
            at: Date(timeIntervalSince1970: windowStart),
            systemID: corridor.systemID,
            calendar: plan.calendar(forSystemID: corridor.systemID)
        )
    }

    private var scheduledPattern: String? {
        let plan = app.sources.coordinationPlan
        let state = scheduleState
        if state.isFree {
            return state.patternID.flatMap { plan.pattern(id: $0)?.displayName } ?? "Free"
        }
        return state.patternID.flatMap { plan.pattern(id: $0)?.displayName }
    }

    private var activePattern: String? {
        chosenPattern ?? scheduleState.coordinatedPatternID
    }

    /// The window the diagram covers: the span of the drive's runs along this
    /// corridor, or the whole recording if it never joined one.
    private var window: ClosedRange<TimeInterval> {
        if let first = runs.first, let last = runs.last {
            let start = first.start - 15
            let end = max(last.end + 15, start + 60)
            return start...end
        }
        guard let recording else {
            // No drive yet, so the only sensible thing to date the pattern
            // against is now. Epoch zero — the old answer — is a Wednesday
            // afternoon in 1969, and it confidently named the afternoon peak
            // plan on a Sunday.
            let start = openedAt.timeIntervalSince1970
            return start...(start + 600)
        }
        let start = recording.videoStartWallClock.timeIntervalSince1970
        return start...(start + max(recording.duration, 60))
    }

    private var windowStart: TimeInterval { window.lowerBound }

    private var stationSpan: ClosedRange<Double> {
        let length = max(corridor.lengthFeet, 1)
        let margin = length * 0.06
        return (-margin)...(length + margin)
    }

    /// The bands for each signal, resolved against the chosen pattern.
    private var rows: [TSDPlot.Row] {
        let plan = app.sources.coordinationPlan
        let phaseMap = app.sources.phaseMap
        let pattern = activePattern

        return corridor.signals.map { signal in
            let spec = specs.first { CorridorBuilderView.id(of: $0) == signal.signalID }
            // The timing files' own coordinated phase where they state one,
            // which they do per pattern — the derived one is the fallback.
            let assignment = corridor.coordinatedPhase(
                at: signal.signalID, patternID: pattern,
                plan: plan, specs: specs, phaseMap: phaseMap
            )

            var bands: [SignalBands.Band] = []
            if let pattern, let assignment {
                // The nudge shifts the window the bands are generated for, so
                // the bands move under a fixed trace rather than the other way
                // round.
                let (generated, _) = SignalBands.bands(
                    plan: plan,
                    patternID: pattern,
                    signalID: signal.signalID,
                    phase: assignment.phase,
                    timing: assignment.timing,
                    from: window.lowerBound - nudgeSeconds,
                    to: window.upperBound - nudgeSeconds
                )
                bands = generated.map {
                    SignalBands.Band(
                        indication: $0.indication,
                        start: $0.start + nudgeSeconds,
                        end: $0.end + nudgeSeconds
                    )
                }
            }

            return TSDPlot.Row(
                id: signal.signalID,
                label: Self.label(for: spec, leg: signal.legIndex) ?? signal.signalID,
                stationFeet: signal.stationFeet,
                bands: bands,
                hasTiming: !bands.isEmpty,
                isFree: pattern.map {
                    plan.runsFree(patternID: $0, signalID: signal.signalID)
                } ?? scheduleState.isFree
            )
        }
    }

    /// The cross street, falling back to the signal's own id when the feed
    /// does not name one.
    static func label(for spec: IntersectionSpec?, leg: LegIndex) -> String? {
        guard let spec else { return nil }
        let cross = spec.streetName(leg: leg.perpendicular)
        return cross.isEmpty ? nil : cross
    }

    /// A mark on the transport bar wherever the drive crossed a signal.
    private var crossingMarks: [DriveTimeline.Mark] {
        guard let recording else { return [] }
        let videoStart = recording.videoStartWallClock.timeIntervalSince1970

        return runs.flatMap { run in
            CorridorTrace.crossings(of: corridor, in: run).map { signalID, time in
                DriveTimeline.Mark(
                    id: "\(signalID)-\(Int(time))",
                    seconds: time - videoStart,
                    color: .ssossBlue
                )
            }
        }
    }

    private var playheadTime: TimeInterval? {
        guard let recording else { return nil }
        return recording.videoStartWallClock.timeIntervalSince1970 + currentTime
    }

    // MARK: - Playback

    private func setUpPlayer(for recording: Recording) {
        let url = app.store.videoURL(for: recording.id)
        guard FileManager.default.fileExists(atPath: url.path) else { return }

        let player = AVPlayer(url: url)
        self.player = player

        playbackObservation = player.observe(
            \.timeControlStatus, options: [.initial, .new]
        ) { player, _ in
            Task { @MainActor in isPlaying = player.timeControlStatus == .playing }
        }

        Task {
            let asset = player.currentItem?.asset
            if let track = try? await asset?.loadTracks(withMediaType: .video).first,
               let size = try? await track.load(.naturalSize),
               let transform = try? await track.load(.preferredTransform) {
                let shown = size.applying(transform)
                let aspect = abs(shown.width) / max(abs(shown.height), 1)
                await MainActor.run { videoAspect = aspect }
            }
            if let duration = try? await asset?.load(.duration) {
                await MainActor.run { videoDuration = duration.seconds }
            }
        }

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main
        ) { time in
            currentTime = time.seconds
        }
    }

    private func teardownPlayer() {
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        playbackObservation?.invalidate()
        playbackObservation = nil
        player?.pause()
        player = nil
    }

    private func togglePlayback() {
        guard let player else { return }
        if isPlaying { player.pause() } else { player.play() }
    }

    private func seek(to seconds: Double, precise: Bool) {
        guard let player else { return }
        let clamped = min(max(seconds, 0), videoDuration)
        currentTime = clamped

        let time = CMTime(seconds: clamped, preferredTimescale: 600)
        if precise {
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        } else {
            player.seek(to: time)
        }
    }

    private func seek(toWallClock wallClock: TimeInterval, precise: Bool) {
        guard let recording else { return }
        seek(
            to: wallClock - recording.videoStartWallClock.timeIntervalSince1970,
            precise: precise
        )
    }
}

// MARK: - Helpers

extension LegIndex {
    /// The leg at right angles to this one.
    ///
    /// Used to name a station line: a signal on a corridor is identified by
    /// the street it *crosses*, not by the one the corridor runs along — which
    /// is the same for every signal and labels nothing.
    var perpendicular: LegIndex {
        LegIndex(rawValue: (rawValue + 1) % 4) ?? self
    }
}

/// A signal id that can drive `.sheet(item:)`.
///
/// A wrapper rather than conforming `String` to `Identifiable`: that would be
/// a retroactive conformance on a standard library type, visible to the whole
/// module and to anything that ever links against it.
struct InspectedSignal: Identifiable, Hashable {
    let id: String
}
