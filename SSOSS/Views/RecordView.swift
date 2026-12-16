//
//  RecordView.swift
//  SSOSS
//

import AVFoundation
import MapKit
import SwiftUI
import SSOSSKit

struct RecordView: View {
    @EnvironmentObject var app: AppState
    @State private var recordingID: UUID?
    /// Held for the life of a recording so the track and motion streams keep a
    /// file handle open rather than reopening per sample.
    @State private var journal: RecordingJournal?
    @Environment(\.scenePhase) private var scenePhase
    @State private var startedAt: Date?
    @State private var elapsed: TimeInterval = 0
    @State private var isFinishing = false
    @State private var showsGuidance = true
    /// Battery charge, as whole percent. Nil where the device will not say —
    /// the simulator reports -1 rather than a level.
    @State private var batteryPercent: Int?
    @State private var isCharging = false
    /// Fades out after each tap. The whole screen is the button, so the whole
    /// screen is the confirmation — a small badge somewhere would be missed by
    /// somebody whose eyes are on the road.
    @State private var isFlashing = false
    /// Drives the live diagram's sliding window. Kept here so the whole screen
    /// runs on the one 4 Hz ticker rather than each panel starting its own.
    @State private var tickNow = Date()

    /// What the drive in progress is keeping, decided when Record was
    /// pressed.
    ///
    /// Read rather than the settings everywhere a running drive is
    /// concerned: what a recording contains is settled when it starts, so a
    /// switch flipped mid-drive must not change what the finished recording
    /// claims about itself.
    @State private var isFilming = false
    @State private var isTracking = true
    /// The timestamp pass this drive was started with, frozen at the kerb so
    /// a settings change mid-drive cannot change what it gets.
    @State private var timestampJob: VideoTimestampJob?

    /// Measured, not inferred from the size class.
    ///
    /// It used to ask whether the height was compact, which is true of every
    /// sideways iPhone and of no iPad at all — a full-screen iPad is regular
    /// in both directions, so turning one sideways kept the portrait chrome
    /// and the telemetry rail never appeared.
    @Environment(\.screenLayout) private var layout
    private var isLandscape: Bool { layout.isLandscape }

    /// How much larger than a phone to draw this screen's chrome. Exactly 1
    /// on every iPhone, so nothing there has moved.
    private var s: CGFloat { layout.scale }

    /// The portrait chrome's real heights, measured once drawn.
    ///
    /// The diagram is inset to clear them. These used to be constants matched
    /// by eye to a phone; on an iPad the text is a size larger and the
    /// constants were simply wrong. Seeded with the old values so the first
    /// frame, before anything is measured, looks exactly as it did.
    @State private var telemetryHeight: CGFloat = 62
    @State private var bottomChromeHeight: CGFloat = 136

    private let ticker = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            primarySurface

            // Under the chrome on purpose: the record button, the switches and
            // the overlays all sit above this and take their own taps first, so
            // reaching for Stop can never log a mark instead.
            if isTapping {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(perform: markHere)
                    .ignoresSafeArea()
            }

            // Either volume button does what a tap on the picture does. Zero
            // sized, and only listening while marking is actually on.
            HardwareShutter(isEnabled: isTapping, onPress: markHere)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)

            if app.settings.recordsVideo, app.capture.permission != .granted {
                permissionWall
            } else if app.settings.recordsTrack, !app.settings.recordsVideo, locationRefused {
                locationWall
            }

            // Below the chrome on purpose: a panel dragged over the record
            // button would otherwise be able to swallow the tap that stops the
            // drive. The chrome's spacers do not take hits, so the panels are
            // still reachable everywhere the controls are not.
            floatingWindows

            if isLandscape { landscapeChrome } else { portraitChrome }

            if isFlashing {
                Color.yellow
                    .opacity(0.55)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        // The screen stays on for the whole drive. Auto-lock turning it off
        // would take the camera away exactly as the power button does, and a
        // phone in a windscreen mount is rarely touched often enough to stop
        // it. Off again the moment the drive stops, so the phone sleeps
        // normally the rest of the time.
        .onChange(of: recordingID) { id in
            UIApplication.shared.isIdleTimerDisabled = id != nil
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active, recordingID != nil {
                UIApplication.shared.isIdleTimerDisabled = true
            }
            // Backgrounding is the most likely moment to be killed, so push
            // whatever is buffered before the system gets the chance.
            if phase != .active {
                journal?.flush()
                // Same reasoning: backgrounding is the most likely moment to be
                // killed, and the phase log is append-only evidence.
                app.signalLogs.flush()
            }
        }
        .task {
            await syncCamera()
            app.track.requestPermission()
            app.track.startUpdates()
            // Off by default on iOS, and `batteryLevel` reports -1 until it is
            // switched on.
            UIDevice.current.isBatteryMonitoringEnabled = true
            readBattery()
        }
        .onDisappear {
            // A drive between pieces — the screen was locked and the camera
            // not back yet — is still filming, and needs the session running
            // to pick up again.
            if !app.capture.isFilmingDrive { app.capture.stopSession() }
        }
        // Switching video off mid-screen has to actually stop the camera, not
        // merely stop drawing it: a running session holds the lens, keeps the
        // orange indicator lit and costs battery, and a person who asked for
        // GPS only has asked for none of that.
        .onChange(of: app.settings.recordsVideo) { _ in
            Task { await syncCamera() }
        }
        .onReceive(ticker) { _ in
            tickNow = Date()
            if let startedAt { elapsed = Date().timeIntervalSince(startedAt) }
            readBattery()
            // Distance-to-stop and arrival come from the same location stream
            // the telemetry uses, so guidance works with or without recording.
            app.updateGuidance()
            app.updateSignalWatch()
            // The X hides the card for the current route only; starting a new
            // one brings it back. The Settings toggle is the lasting switch.
            if !app.guide.isActive { showsGuidance = true }
        }
        .alert("Camera", isPresented: .constant(app.capture.lastError != nil)) {
            Button("OK") { app.capture.lastError = nil }
        } message: {
            Text(app.capture.lastError ?? "")
        }
    }

    // MARK: - Type

    // A text style one step up rather than the same style multiplied: the
    // readouts stay Dynamic Type, so somebody who has set a larger size still
    // gets it, and an iPad gets type sized for being read from further away.
    private var readoutFont: Font {
        .system(layout.isRoomy ? .title : .title3, design: .rounded, weight: .semibold)
    }
    private var labelFont: Font { layout.isRoomy ? .footnote : .caption2 }
    private var captionFont: Font { layout.isRoomy ? .callout : .caption }
    private var switchIconFont: Font { layout.isRoomy ? .title : .title3 }

    /// The landscape rail and control column, scaled together so the record
    /// button keeps the same margin either side of it on any device.
    private var railWidth: CGFloat { 104 * s }
    private var columnWidth: CGFloat { 148 * s }

    // MARK: - Chrome

    /// Telemetry across the top, controls along the bottom.
    private var portraitChrome: some View {
        VStack(spacing: 0) {
            telemetryBar
                .onSizeChange { telemetryHeight = $0.height }
            topOverlays(horizontal: 12 * s, top: 12 * s)
            Spacer()
            VStack(spacing: 0) {
                if let message = cameraInterruptionMessage { banner(message, symbol: "video.slash") }
                if !app.sources.hasAnySource { noFeedBanner }
                controls
            }
            .onSizeChange { bottomChromeHeight = $0.height }
        }
    }

    /// Everything moves to the edges, because the middle is the widescreen frame
    /// being recorded and covering it defeats the point of shooting landscape.
    private var landscapeChrome: some View {
        HStack(spacing: 0) {
            telemetryRail

            VStack(spacing: 0) {
                // Horizontal inset is zero because the enclosing stack already
                // insets by 12; this row only adds the gap above.
                topOverlays(horizontal: 0, top: 10 * s)
                Spacer()
                if let message = cameraInterruptionMessage {
                    banner(message, symbol: "video.slash")
                        .frame(maxWidth: 440 * layout.panelScale)
                }
                if !app.sources.hasAnySource {
                    noFeedBanner
                        .frame(maxWidth: 440 * layout.panelScale)
                }
            }
            .padding(.horizontal, 12 * s)

            controlsColumn
        }
    }

    /// What sits under the telemetry and above the controls, in both
    /// orientations.
    ///
    /// Written once rather than once per layout. It used to be two copies, and
    /// the signal readout was in the portrait one only — so turning the phone
    /// sideways, which is how it is mounted for a drive, made the readout
    /// silently vanish at the moment it was most wanted. Anything added here
    /// now appears in both.
    ///
    /// The map takes the leading edge and guidance the trailing one, so a drive
    /// with both switched on does not stack one over the other. Neither ever
    /// covers the record button.
    private func topOverlays(horizontal: CGFloat, top: CGFloat) -> some View {
        HStack(alignment: .top) {
            if app.settings.showRecordMap, shownSurface != .map {
                SignalMapOverlay()
            }
            // Keyed on the watch actually running, not on the map switch: the
            // readout is a different question from whether a map is wanted.
            if app.signalWatch.isRunning {
                SignalStateIndicator()
                    .padding(.leading, app.settings.showRecordMap ? 8 : 0)
            }
            Spacer()
            if app.settings.showRecordMap {
                GuidanceOverlay(isVisible: $showsGuidance)
            }
        }
        .padding(.horizontal, horizontal)
        .padding(.top, top)
    }

    // MARK: - Telemetry

    private var telemetryBar: some View {
        HStack(spacing: 0) {
            readout(
                title: "Time",
                value: isDriving ? Self.duration(elapsed) : "—"
            )
            divider
            readout(
                title: "Speed",
                value: app.track.currentSpeedMph.map { "\(Int($0.rounded()))" } ?? "—",
                unit: "mph"
            )
            divider
            readout(
                title: "GPS",
                value: app.track.horizontalAccuracyFeet.map { "±\(Int($0.rounded()))" } ?? "—",
                unit: "ft",
                tint: app.track.hasUsableFix ? .ssossAccent : .ssossWarning
            )
            divider
            distanceReadout
            divider
            batteryReadout
        }
        .padding(.vertical, 10 * s)
        .background(.ultraThinMaterial)
    }

    /// Road covered so far, where the point count used to be.
    ///
    /// A fix count answers "is the GPS working", which the accuracy readout
    /// beside it already answers better. How far you have driven is the thing a
    /// person actually wants off this bar — and it is what the label by the
    /// record button used to duplicate.
    private var distanceReadout: some View {
        let parts = Self.distanceParts(app.track.distanceFeet)
        return readout(title: "Distance", value: parts.value, unit: parts.unit)
    }

    private var divider: some View {
        Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1, height: 28 * s)
    }

    private func readout(
        title: String, value: String, unit: String? = nil, tint: Color = .primary
    ) -> some View {
        VStack(spacing: 2 * s) {
            Text(title)
                .font(labelFont)
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 2 * s) {
                Text(value)
                    .font(readoutFont)
                    .foregroundStyle(tint)
                    .contentTransition(.numericText())
                if let unit {
                    Text(unit).font(labelFont).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// The landscape equivalent of the telemetry bar, down the leading edge.
    private var telemetryRail: some View {
        VStack(spacing: 14 * s) {
            readout(
                title: "Time",
                value: isDriving ? Self.duration(elapsed) : "—"
            )
            readout(
                title: "Speed",
                value: app.track.currentSpeedMph.map { "\(Int($0.rounded()))" } ?? "—",
                unit: "mph"
            )
            readout(
                title: "GPS",
                value: app.track.horizontalAccuracyFeet.map { "±\(Int($0.rounded()))" } ?? "—",
                unit: "ft",
                tint: app.track.hasUsableFix ? .ssossAccent : .ssossWarning
            )
            distanceReadout
            // A phone in a windscreen mount shooting video is exactly where a
            // battery runs out mid-drive, and landscape is how it is mounted —
            // so this belongs on the rail as much as on the bar.
            batteryReadout
        }
        .padding(.vertical, 14 * s)
        .frame(width: railWidth)
        .frame(maxHeight: .infinity)
        .background(.ultraThinMaterial)
    }

    /// Charge left, and whether it is going up or down.
    ///
    /// The title carries the charging state rather than a second glyph: one
    /// word changing is readable at a glance from a mount, and it costs the
    /// row no width it does not already have.
    private var batteryReadout: some View {
        readout(
            title: isCharging ? "Charging" : "Battery",
            value: batteryPercent.map(String.init) ?? "—",
            unit: "%",
            tint: batteryTint
        )
    }

    /// Amber under a fifth left, red under a tenth — and never a warning colour
    /// while it is plugged in, where a low number is a fact rather than a risk.
    private var batteryTint: Color {
        guard let batteryPercent else { return .primary }
        if isCharging { return .ssossAccent }
        if batteryPercent <= 10 { return .statusObstructed }
        if batteryPercent <= 20 { return .ssossWarning }
        return .primary
    }

    private func readBattery() {
        let device = UIDevice.current
        let level = device.batteryLevel
        // -1 means the device will not say: the simulator always, and a real
        // phone until monitoring has been switched on.
        batteryPercent = level < 0 ? nil : Int((Double(level) * 100).rounded())
        isCharging = device.batteryState == .charging || device.batteryState == .full
    }

    /// What the next recording will be written as.
    ///
    /// The capture angle follows the phone, so this is the difference between a
    /// widescreen frame and a tall one — worth showing before a drive rather
    /// than discovering afterwards.
    /// What is about to be written, in the file's own terms.
    ///
    /// Shown while recording as well as before it, because the question it
    /// answers — am I capturing what I meant to capture — is the one worth being
    /// able to check without stopping. The settings that decide it are three
    /// taps away in another tab.
    private var formatBadge: some View {
        VStack(spacing: 1) {
            // What is being kept is a bigger difference than any of the
            // settings this badge was built to show, and it is the one a
            // person would be sorriest to discover an hour into a drive — so
            // it is said here, in the place already being glanced at, rather
            // than left to the menu that set it.
            Label(captureHeadline, systemImage: captureSymbol)
                .font(labelFont.weight(.medium))

            Text(captureDetail)
                .font(labelFont.monospacedDigit())
                .foregroundStyle(.white.opacity(0.75))
        }
        .foregroundStyle(.white)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .padding(.horizontal, 10 * s)
        .padding(.vertical, 5 * s)
        .background(.black.opacity(0.45), in: Capsule())
    }

    /// What this drive will produce, named in one phrase.
    private var captureHeadline: String {
        switch (app.settings.recordsVideo, app.settings.recordsTrack) {
        case (true, true):
            app.capture.recordsLandscape ? "Widescreen 16:9" : "Portrait 9:16"
        case (true, false): "Video only"
        case (false, true): "GPS only"
        case (false, false): "Nothing to record"
        }
    }

    private var captureSymbol: String {
        switch (app.settings.recordsVideo, app.settings.recordsTrack) {
        case (true, true):
            app.capture.recordsLandscape ? "rectangle" : "rectangle.portrait"
        case (true, false): "location.slash"
        case (false, true): "video.slash"
        case (false, false): "exclamationmark.triangle"
        }
    }

    /// The second line: the format when there is one, and what is missing
    /// when something is.
    private var captureDetail: String {
        var parts: [String] = []
        if app.settings.recordsVideo {
            parts.append(
                app.settings.captureQuality
                    .dimensionText(landscape: app.capture.recordsLandscape)
                    + "  ·  " + app.settings.frameRate.title
            )
        }
        if app.settings.recordsTrack, !app.settings.recordsVideo {
            parts.append("Track and marks")
        }
        if !app.settings.recordsTrack, app.settings.recordsVideo {
            // Said rather than left out: a drive with no track can never be
            // processed, and that is not obvious from a screen that is
            // otherwise filming normally.
            parts.append("no track  ·  cannot be processed")
        }
        if !app.settings.recordsVideo, app.settings.recordsTrack {
            parts.append("no video")
        }
        return parts.joined(separator: "  ·  ")
    }

    // MARK: - Banners

    /// Why the camera has stopped, in terms of what to do about it.
    ///
    /// Only while the drive wants video: a GPS-only drive never started the
    /// camera, so there is nothing to have been interrupted.
    private var cameraInterruptionMessage: String? {
        guard app.settings.recordsVideo, let interruption = app.capture.interruption else {
            return nil
        }
        let track = isDriving && isTracking ? " The GPS track is still recording." : ""
        switch interruption {
        case .multitasking:
            return "Camera paused. iPadOS lends the camera only to an app that has the "
                + "screen to itself — return OpenRoad to full screen to resume filming."
                + track
        case .otherApp:
            return "Camera paused while another app is using it." + track
        case .systemPressure:
            return "Camera paused because the device is too hot to film. Let it cool, "
                + "out of direct sun." + track
        case .background:
            return "Camera paused while the screen was locked. Filming picks up again "
                + "on its own, and the video keeps a gap for the time it was off." + track
        case .other:
            return "Camera paused." + track
        }
    }

    /// The shared shape of a notice above the controls.
    private func banner(_ message: String, symbol: String) -> some View {
        Label(message, systemImage: symbol)
            .font(layout.isRoomy ? .callout : .footnote)
            .padding(12 * s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            // Edge to edge on a phone, where that is a comfortable line. On an
            // iPad edge to edge is sixteen hundred points: a sentence the eye
            // has to track across the whole screen, and a slab of material
            // over the picture for no reason.
            .frame(maxWidth: layout.isRoomy ? 680 : .infinity)
            .padding(.horizontal, 16 * s)
            .padding(.bottom, 12 * s)
    }

    private var noFeedBanner: some View {
        banner(
            "No GTSS feed loaded. You can still record — add a feed in Settings to process.",
            symbol: "exclamationmark.triangle.fill"
        )
    }

    /// Nothing at all would be recorded, so this is the same kind of stop the
    /// camera wall is.
    ///
    /// Only shown in GPS-only mode. With the camera on, a drive with location
    /// refused still produces footage worth keeping, so a full-screen wall
    /// over the preview would be a lie about what is possible.
    private var locationRefused: Bool {
        app.track.authorization == .denied || app.track.authorization == .restricted
    }

    private var locationWall: some View {
        EmptyStateView(
            symbol: "location.slash",
            title: "Location access needed",
            message: "A GPS-only drive is nothing but the track, so there is nothing "
                + "to record without location. Enable location access in Settings.",
            actionTitle: "Open Settings",
            action: {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
        )
        .background(.regularMaterial)
    }

    private var permissionWall: some View {
        EmptyStateView(
            symbol: "camera.fill",
            title: "Camera access needed",
            message: "OpenRoad records video of the road ahead to find where signals "
                + "become visible. Enable camera access in Settings.",
            actionTitle: "Open Settings",
            action: {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
        )
        .background(.regularMaterial)
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 12 * s) {
            formatBadge
            HStack(spacing: 24 * s) {
                viewMenu
                recordButton
                photoTapButton
            }
            statusCaption
        }
        .padding(.bottom, 28 * s)
    }

    /// The same controls stacked against the trailing edge, where a thumb
    /// reaches them when the phone is held sideways.
    private var controlsColumn: some View {
        VStack(spacing: 10 * s) {
            formatBadge
            recordButton
            statusCaption
            // Under the record button rather than beside it: the column is
            // 148 points wide on a phone and a switch either side of a
            // 76-point button would either overflow it or push the record
            // button off centre. Everything here scales together, so the
            // same holds on an iPad.
            HStack(spacing: 12 * s) {
                viewMenu
                photoTapButton
            }
        }
        .padding(.horizontal, 12 * s)
        .frame(width: columnWidth)
        .frame(maxHeight: .infinity)
        .background(.ultraThinMaterial)
    }

    private var switchSize: CGFloat { 48 * s }

    /// One switch for every map over the preview.
    ///
    /// It governs the signal map and, while an assignment is being driven, the
    /// route card too. They are the same decision — the moment a map is in the
    /// way is the moment both hands are on the wheel and every map is in the
    /// way — so a separate switch for each, in a Settings screen three taps
    /// away, was one switch too many and in the wrong place.
    ///
    /// Now one menu rather than one switch, because there are three things
    /// that can be on screen and any of them can be the main one. It still
    /// costs a single slot in the control row, which is the only budget the
    /// landscape column has.
    private var viewMenu: some View {
        Menu {
            // Buttons rather than a Picker. A Picker inside a Menu renders
            // its options inline and discards any Section header around it,
            // which left two groups of identically-named rows — one choosing
            // the main view, one toggling a window — with nothing to tell
            // them apart.
            Section("Show full screen") {
                ForEach(availableSurfaces) { surface in
                    Button {
                        app.settings.recordSurface = surface
                    } label: {
                        Label(
                            surface.title,
                            systemImage: surface == shownSurface
                                ? "checkmark" : surface.symbolName
                        )
                    }
                }
            }

            Section("Windows") {
                if shownSurface != .map {
                    Toggle("Map", isOn: $app.settings.showRecordMap)
                }
                if shownSurface != .diagram {
                    Toggle("Time-space diagram", isOn: $app.settings.recordShowsDiagram)
                }
                if app.settings.recordsVideo, shownSurface != .camera {
                    Toggle("Camera", isOn: $app.settings.recordShowsCamera)
                }
            }

            // Last, because it is the least often changed and the most
            // consequential: everything above it only decides what is drawn,
            // and this decides what is kept.
            //
            // All of it in one place, on the screen where the decision is
            // made. These were spread between a Settings tab and nowhere at
            // all, which meant the answer to "what is this drive actually
            // recording" could not be read off the screen doing the
            // recording.
            Section("Record") {
                // Each switch is frozen for the duration of a drive. What a
                // recording contains is settled when it starts — a movie's
                // dimensions at its first frame, a track at its first fix —
                // so offering these mid-drive would be offering something
                // that cannot be done.
                Toggle("Video", isOn: $app.settings.recordsVideo)
                    .disabled(isDriving || !canDropVideo)
                Toggle("GPS track", isOn: $app.settings.recordsTrack)
                    .disabled(isDriving || !canDropTrack)
                Toggle("Rough pavement", isOn: $app.settings.recordMotion)
                    .disabled(isDriving)
                if app.settings.recordsVideo {
                    Toggle("Signal state", isOn: $app.settings.watchSignalState)
                        .disabled(isDriving)
                }
            }
        } label: {
            Image(systemName: menuSymbol)
                .font(switchIconFont)
                .foregroundStyle(Color.ssossBlue)
                .frame(width: switchSize, height: switchSize)
                .background(.black.opacity(0.45), in: Circle())
        }
        .accessibilityLabel(
            app.settings.recordsVideo
                ? "Main view: \(shownSurface.title)"
                : "Main view: \(shownSurface.title), recording GPS only"
        )
        .accessibilityHint(
            "Choose what fills the screen, which windows are shown, and whether "
                + "the drive is filmed"
        )
    }

    /// The surface symbol, with the camera struck through when nothing is
    /// being filmed — so the collapsed control row says so too, not only the
    /// badge above it.
    private var menuSymbol: String {
        app.settings.recordsVideo ? shownSurface.symbolName : "video.slash"
    }

    /// A drive has to record something.
    ///
    /// Video and track are the two things a drive is made of, and everything
    /// else is derived from one of them, so the last of the pair cannot be
    /// switched off — the switch is greyed rather than hidden, because the
    /// reason it will not move is worth seeing.
    private var canDropVideo: Bool { app.settings.recordsTrack }
    private var canDropTrack: Bool { app.settings.recordsVideo }

    /// What can fill the screen right now.
    ///
    /// The camera drops out of the list in GPS-only mode rather than showing
    /// a choice that would produce a black rectangle.
    private var availableSurfaces: [RecordSurface] {
        app.settings.recordsVideo
            ? RecordSurface.allCases
            : RecordSurface.allCases.filter { $0 != .camera }
    }

    /// The surface actually drawn.
    ///
    /// Computed rather than written back to settings: switching video off
    /// while the camera is the main view has to show something else, but it
    /// must not forget that the camera is what this person normally watches.
    /// Turning video back on returns them to it.
    private var shownSurface: RecordSurface {
        let stored = app.settings.recordSurface
        guard !app.settings.recordsVideo, stored == .camera else { return stored }
        return .map
    }

    /// Whether a drive is underway.
    ///
    /// The track, not the camera: a GPS-only drive is recording, and so is a
    /// filmed one whose camera has stumbled. `TrackRecorder` is started for
    /// every drive and stopped at the end of every drive, which makes it the
    /// one honest answer.
    private var isDriving: Bool { app.track.isRecording }

    /// Bring the capture session into line with the setting.
    private func syncCamera() async {
        guard app.settings.recordsVideo else {
            app.capture.stopSession()
            return
        }
        await app.capture.configure(
            quality: app.settings.captureQuality, frameRate: app.settings.frameRate
        )
        app.capture.startSession()
    }

    // MARK: - Surfaces

    /// Whatever fills the screen behind the controls.
    ///
    /// Switching this does not touch the capture session: a drive records the
    /// same whether or not its preview is the thing being looked at.
    @ViewBuilder
    private var primarySurface: some View {
        switch shownSurface {
        case .camera:
            CameraPreview(
                session: app.capture.session,
                rotationAngle: app.capture.previewRotationAngle
            )
            .ignoresSafeArea()

        case .diagram:
            // Inset rather than full-bleed. A camera preview behind the
            // telemetry bar loses nothing — it is a photograph of the road,
            // and the interesting part is in the middle. A diagram behind the
            // telemetry bar loses a signal's whole line, which is the one
            // thing it exists to show. The insets clear the chrome that is
            // drawn over this layer.
            LiveTSDView(now: tickNow)
                .padding(chromeInsets)

        case .map:
            // Full-bleed on purpose: a map reads fine with its corners
            // covered, and the extra area is worth more than the corners.
            RecordMapSurface()
                .ignoresSafeArea()
        }
    }

    /// Room for the chrome that the primary surface is drawn beneath.
    ///
    /// The telemetry bar and controls are a layer above this one, so anything
    /// that has to stay legible has to be told where they are. Landscape uses
    /// the rail and column widths, which are exact because this screen sets
    /// them; portrait uses the bar and control heights as measured, because
    /// those depend on text and so cannot be known in advance. Both used to be
    /// constants matched to a phone by eye.
    private var chromeInsets: EdgeInsets {
        isLandscape
            ? EdgeInsets(top: 6 * s, leading: railWidth, bottom: 6 * s, trailing: columnWidth)
            : EdgeInsets(top: telemetryHeight, leading: 0, bottom: bottomChromeHeight, trailing: 0)
    }

    /// The surfaces that are not the main one, as cards you can move, resize
    /// and double-tap to swap into the background.
    private var floatingWindows: some View {
        VStack(alignment: .trailing, spacing: 10) {
            if app.settings.recordShowsDiagram, shownSurface != .diagram {
                FloatingPanel(
                    scale: $app.settings.recordDiagramScale,
                    baseWidth: 215 * s,
                    onFlip: { app.settings.recordSurface = .diagram },
                    onClose: { app.settings.recordShowsDiagram = false }
                ) {
                    LiveTSDView(now: tickNow, isCompact: true)
                        .frame(height: 130 * s)
                }
            }

            // Not merely hidden in GPS-only mode: there is no session running
            // behind it, so the card would be a white rectangle.
            if app.settings.recordsVideo, app.settings.recordShowsCamera,
               shownSurface != .camera {
                FloatingPanel(
                    scale: $app.settings.recordCameraScale,
                    baseWidth: 150 * s,
                    onFlip: { app.settings.recordSurface = .camera },
                    onClose: { app.settings.recordShowsCamera = false }
                ) {
                    CameraPreview(
                        session: app.capture.session,
                        rotationAngle: app.capture.previewRotationAngle
                    )
                    .frame(height: 100 * s)
                    .allowsHitTesting(false)
                }
            }
        }
        // Centred vertically against the trailing edge: the signal map card
        // owns the top-left and the record button owns the bottom-centre, so
        // this is the one part of the screen nothing else claims. Dragging
        // moves them from here.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        .padding(.trailing, 12 * s)
    }

    /// Photo-Tap: turn the whole picture into a marker button.
    ///
    /// Beside the record button rather than in Settings because it is decided
    /// on the road — you switch it on for the stretch with the unlogged signs
    /// and off again afterwards — and because the slot was already there,
    /// holding a spacer that existed only to keep the record button centred.
    private var photoTapButton: some View {
        Button {
            app.settings.photoTap.toggle()
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: app.settings.photoTap ? "hand.tap.fill" : "hand.tap")
                    .font(switchIconFont)
                    .foregroundStyle(
                        app.settings.photoTap ? Color.ssossWarning : .white
                    )
                    .frame(width: switchSize, height: switchSize)
                    .background(.black.opacity(0.45), in: Circle())

                // The count, on the switch itself. While driving there is
                // nowhere else to look, and "did that register" is the only
                // question this feature raises.
                if isTapping, app.taps.count > 0 {
                    Text("\(app.taps.count)")
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.ssossWarning, in: Capsule())
                        .offset(x: 4 * s, y: -2 * s)
                }
            }
        }
        .accessibilityLabel(
            app.settings.photoTap ? "Photo-Tap on" : "Photo-Tap off"
        )
    }

    /// Whether a tap on the picture would actually log anything.
    ///
    /// Keyed on the drive being underway rather than on the camera. A mark is a
    /// position and a heading, and both are live from the moment Record is
    /// pressed — so a camera that stumbles should not silently stop the marks
    /// from being written, when they are the half that still works.
    private var isTapping: Bool { app.settings.photoTap && recordingID != nil }

    /// Log where the vehicle is and which way it is pointing.
    ///
    /// The heading is the live course, which `TrackRecorder` deliberately holds
    /// while stopped — a car halted beside a sign is still pointed at it, and a
    /// mark with no heading would lose which side of the road it was on.
    private func markHere() {
        let mark = app.taps.mark(
            at: app.track.currentLocation,
            courseDegrees: app.track.currentCourseDegrees,
            // Same stale-timestamp trap as in `finish`: with nothing being
            // filmed there is no offset into anything, and a number derived
            // from an older drive's first frame would be worse than none.
            videoStart: isFilming ? app.capture.videoStartWallClock : nil
        )

        guard mark != nil else {
            // No fix, so nothing was written. Saying so is the whole of the
            // handling — a mark that cannot be placed is not worth a row.
            app.capture.lastError =
                "No GPS fix yet, so there was nothing to mark. Try again in a moment."
            return
        }

        // Felt as well as seen: a driver's eyes are on the road and the flash is
        // in their peripheral vision at best.
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()

        isFlashing = true
        withAnimation(.easeOut(duration: 0.45)) { isFlashing = false }
    }

    private var recordButton: some View {
        Button(action: toggle) {
            ZStack {
                // Black rather than white: the picture behind this is a road in
                // daylight more often than not, and a white ring on a pale road
                // left the button with no outer edge at all.
                Circle()
                    .fill(.black.opacity(0.55))
                    .frame(width: 76 * s, height: 76 * s)
                Circle()
                    .strokeBorder(.black, lineWidth: 4 * s)
                    .frame(width: 76 * s, height: 76 * s)
                RoundedRectangle(
                    cornerRadius: (isDriving ? 6 : 30) * s, style: .continuous
                )
                .fill(.red)
                .frame(
                    width: (isDriving ? 30 : 60) * s,
                    height: (isDriving ? 30 : 60) * s
                )
            }
        }
        .disabled(!canRecord || isFinishing)
        .animation(.snappy(duration: 0.2), value: isDriving)
    }

    /// Whether there is anything to record with.
    ///
    /// Each stream asks for the permission it actually needs, and a drive
    /// needs every permission for the streams it is keeping: a filmed drive
    /// needs the camera, and one keeping a track needs location. Location is
    /// required either way in practice — it is what keeps the app running
    /// behind a locked screen — but refusing to start a video-only drive
    /// over it would be refusing something that does work.
    private var canRecord: Bool {
        if isDriving { return true }
        if app.settings.recordsVideo, app.capture.permission != .granted { return false }
        if app.settings.recordsTrack, !app.track.isAuthorized { return false }
        return app.settings.recordsVideo || app.settings.recordsTrack
    }

    // The camera preview behind this is usually dark, but the permission wall
    // is light — a shadow keeps the caption readable either way.
    private var statusCaption: some View {
        Text(caption)
            .font(captionFont)
            .foregroundStyle(.white.opacity(0.9))
            .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    /// What the buttons do right now.
    ///
    /// The volume line is only offered where it is genuinely wired up — the
    /// interaction needs iOS 17.2 — because a caption promising a button that
    /// does nothing is worse than no caption.
    private var caption: String {
        // Marking first, and keyed on the same thing `isTapping` is: a drive
        // whose camera stumbled is still recording a track and still taking
        // marks, and the caption should say what the buttons do rather than
        // what the camera is up to.
        if isTapping {
            return HardwareShutter.isSupported
                ? "Volume or screen to mark"
                : "Tap the picture to mark"
        }
        if isDriving { return "Tap to stop" }
        switch (app.settings.recordsVideo, app.settings.recordsTrack) {
        case (true, true): return "Tap to record"
        case (true, false): return "Tap to record video only"
        case (false, true): return "Tap to record GPS only"
        case (false, false): return "Switch on video or the track first"
        }
    }

    // MARK: - Actions

    private func toggle() {
        if isDriving {
            Task { await finish() }
        } else {
            start()
        }
    }

    private func start() {
        let id = UUID()
        do {
            _ = try app.store.prepareDirectory(for: id)
        } catch {
            app.capture.lastError = "Could not create the recording folder."
            return
        }
        recordingID = id
        let began = Date()
        startedAt = began
        // Frozen for the drive: everything from here to `finish` asks these
        // rather than the settings. Read into locals as well, because the
        // rest of this function needs the values it was just given.
        let filming = app.settings.recordsVideo
        let tracking = app.settings.recordsTrack
        isFilming = filming
        isTracking = tracking
        // Only a filmed drive has anything to stamp.
        let stamp = filming && app.settings.timestampVideo
            ? app.settings.timestampJob(replacingOriginal: app.settings.timestampReplacesOriginal)
            : nil
        timestampJob = stamp

        // A manifest and a journal before the first frame, so an interrupted
        // drive leaves something that says what it was rather than an
        // unexplained folder.
        let journal = RecordingJournal(directory: app.store.directory(for: id))
        self.journal = journal
        app.track.journal = journal
        app.motion.journal = journal
        try? app.store.saveMetadata(
            Recording(
                id: id,
                startedAt: began,
                duration: 0,
                videoStartWallClock: began,
                pointCount: 0,
                distanceFeet: 0,
                isComplete: false,
                recordedVideo: filming,
                recordedTrack: tracking,
                // In the manifest too, so a drive repaired from its journal
                // after a crash still gets its stamp.
                pendingTimestamp: stamp
            )
        )
        elapsed = 0
        // Started either way. Its second job — asking for Always
        // authorization and arming background updates — is what keeps a
        // drive alive behind a locked screen, and a video-only drive needs
        // that every bit as much.
        app.track.startRecording(keepingTrack: tracking)
        app.taps.start(recordingID: id, in: app.store.directory(for: id))
        if app.settings.recordMotion { app.motion.startRecording() }
        guard filming else { return }

        // Both of these read the camera, so neither has anything to do on a
        // GPS-only drive: the watcher classifies frames, and the movie is the
        // frames.
        if app.settings.watchSignalState {
            SignalWatchService.prepareAudio()
            app.signalWatch.start(recordingID: id, capture: app.capture)
        }
        // Each piece filmed after the screen is unlocked goes into the
        // manifest as it starts, so a drive cut short still knows to join it.
        let store = app.store
        app.capture.onPartStarted = { part in
            guard var manifest = store.recording(id: id) else { return }
            manifest.pendingVideoParts.append(part)
            try? store.saveMetadata(manifest)
        }
        app.capture.startRecording(to: app.store.videoURL(for: id))
    }

    private func finish() async {
        guard let id = recordingID else { return }
        isFinishing = true
        defer { isFinishing = false }

        _ = await app.capture.stopRecording()
        app.capture.onPartStarted = nil
        let points = app.track.stopRecording()
        let motion = app.motion.stopRecording()
        app.taps.stop()
        app.signalWatch.stop(capture: app.capture)

        app.track.journal = nil
        app.motion.journal = nil
        journal?.close()
        journal = nil

        // Without a first-frame timestamp there is nothing to align the track
        // to, so the recording is kept but cannot be processed.
        //
        // `videoStartWallClock` is not cleared when a recording stops, so on a
        // GPS-only drive it would still hold the first frame of whichever
        // drive last filmed — hours ago, and wrong by exactly that much. The
        // drive's own start is the time base when there is no first frame.
        let videoStart = isFilming
            ? (app.capture.videoStartWallClock ?? startedAt ?? Date())
            : (startedAt ?? Date())

        let recording = Recording(
            id: id,
            startedAt: startedAt ?? Date(),
            duration: elapsed,
            videoStartWallClock: videoStart,
            pointCount: points.count,
            distanceFeet: app.track.distanceFeet,
            recordedVideo: isFilming,
            recordedTrack: isTracking,
            pendingTimestamp: isFilming ? timestampJob : nil,
            // Pieces filmed after the screen was locked, to be joined on.
            pendingVideoParts: isFilming ? app.capture.parts : []
        )

        do {
            try app.store.save(recording, track: points)
            try app.store.saveMotion(motion, for: id)
            // Only once the real track.gpx and motion.csv exist: until then the
            // journal is the only copy.
            RecordingJournal.discard(in: app.store.directory(for: id))
            app.recordingFinished(recording)
        } catch {
            app.capture.lastError = "Could not save the recording: \(error.localizedDescription)"
        }

        recordingID = nil
        startedAt = nil
        elapsed = 0
        isFilming = false
        isTracking = true
        timestampJob = nil
    }

    // MARK: - Formatting

    /// Elapsed time, rolling into hours.
    ///
    /// A survey run easily passes an hour, and "72:34" reads as a stopwatch
    /// fault rather than as an hour and twelve minutes.
    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(max(seconds, 0))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let remainder = total % 60

        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, remainder)
            : String(format: "%d:%02d", minutes, remainder)
    }

    /// The same figure `miles` produces, split so a telemetry readout can set
    /// the unit smaller than the number the way the others do.
    static func distanceParts(_ feet: Double) -> (value: String, unit: String) {
        let miles = feet / Geo.feetPerMile
        return miles < 0.1
            ? ("\(Int(feet.rounded()))", "ft")
            : (String(format: "%.1f", miles), "mi")
    }

    static func miles(_ feet: Double) -> String {
        let miles = feet / Geo.feetPerMile
        return miles < 0.1
            ? "\(Int(feet.rounded())) ft"
            : String(format: "%.1f mi", miles)
    }
}

/// Where you are, which signals you are driving towards, and which of their
/// approaches are already covered.
///
/// Still not the Map tab in miniature. Four separate approach pins per junction
/// is a wall of dots at half a mile and answers a question nobody is asking
/// through a windscreen — so a signal is still one dot, and the legs are a ring
/// around it, each segment sitting where that arm of the junction physically is.
///
/// A segment says two things at once, because they are two different questions
/// and a driver has one glance for both. Its *colour* is the verdict — grey for
/// an approach nobody has classified, then whatever the tag says, which for the
/// shipped scheme is green for Clear and red for Obstructed. Its *weight* is
/// coverage: bold once a drive has been down it, faint while it has not.
///
/// So a faint grey arm is the work — never driven, nothing known. A bold grey
/// one has been driven and is waiting on somebody at a desk. Colour means it is
/// answered.
///
/// The ring counts the drive in progress. That is the whole point of it being
/// here rather than only on the Map tab: the approach you covered four minutes
/// ago is exactly the one you are most likely to loop back for, and it will not
/// be in any saved file until this recording stops.
///
/// Drawn over the preview and never into it: the recorded file stays the clean
/// evidence the sight-distance frames are cut from.
struct SignalMapOverlay: View {
    @EnvironmentObject var app: AppState

    /// Where it has been dragged to. A mount puts the phone at an angle no
    /// layout can guess, and the one thing under this card is the road ahead —
    /// so it moves, exactly as the guidance card does.
    @State private var offset: CGSize = .zero
    @State private var accumulated: CGSize = .zero

    /// The pinch in progress, as a multiple of the committed size. The committed
    /// size itself lives in settings, so a card sized once stays that size.
    @State private var pinch: Double = 1

    /// Approaches covered by the drive happening right now, as index keys.
    ///
    /// Worked out from the track so far rather than from anything on disk,
    /// because nothing is on disk until the recording ends.
    @State private var liveKeys: Set<String> = []

    /// The card at 1×, and how far a pinch may take it: small enough to be a
    /// glance in the corner, large enough to read a block ahead at speed.
    ///
    /// The upper bound is what still fits the narrowest phone this runs on —
    /// 1.8× is 342 points against the 375 of an SE, leaving the card its
    /// margins. Beyond that it hangs off both edges of the screen.
    ///
    /// Both base sizes are multiplied by the screen's own scale, so the pinch
    /// range means the same thing everywhere: 1× is a corner glance on a
    /// phone and a corner glance on an iPad, rather than a postage stamp on
    /// the larger screen. The pinch committed in settings is a multiple of
    /// that, so a size chosen on one device carries over sensibly to the
    /// other.
    private static let baseWidth: CGFloat = 190
    private static let baseMapHeight: CGFloat = 108
    private static let scaleRange: ClosedRange<Double> = 0.7...1.8

    @Environment(\.screenLayout) private var layout

    /// How far around the vehicle to draw. Half a mile is a block or two at
    /// speed — far enough to see one coming, near enough that the dots are not
    /// a wall of them.
    private static let radiusFeet: Double = 2_640
    /// A fixed span, so the scale never changes underneath a glance.
    private static let span = MKCoordinateSpan(latitudeDelta: 0.008, longitudeDelta: 0.008)

    /// How much of the track the live pass looks at: ten minutes at 1 Hz, which
    /// is far more than the seconds a junction actually takes to claim.
    private static let liveTrackWindow = 600

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header

            ZStack {
                MapCanvas(
                    pins: pins,
                    showsUserLocation: true,
                    // Off for the same reason the guidance card turns it off: a
                    // bump on a rough road must not pan the map away from the
                    // vehicle, and nothing here is meant to be tapped.
                    isInteractive: false,
                    region: region
                )
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                // The map itself takes no touches: every drag on this card is
                // a drag of the card, never a pan of the map underneath it.
                .allowsHitTesting(false)
                // Every fifth fix rather than every one. The ring is a glance,
                // five seconds of lag in it is invisible, and this walks the
                // track it has so far against every signal in range.
                .task(id: app.track.points.count / 5) { updateLiveCoverage() }

                if app.track.currentLocation == nil {
                    Text("Waiting for GPS")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(6)
                        .background(.regularMaterial, in: Capsule())
                }
            }
            // The span stays fixed as the card grows, so a bigger card is the
            // same half-mile drawn bigger rather than more ground at the same
            // size. Making it bigger is a request to see it better.
            .frame(height: Self.baseMapHeight * layout.scale * scale)
        }
        .padding(10)
        .frame(width: Self.baseWidth * layout.scale * scale)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            // The whole warning is this border. A driver has no attention to
            // spare for a sentence, and the card is already the thing they
            // glance at — so the card itself changes colour rather than growing
            // a label to read.
            if let warning = warningColour {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(warning, lineWidth: 3)
            }
        }
        .shadow(radius: 6, y: 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityDescription)
        .offset(x: offset.width, y: offset.height)
        .gesture(
            DragGesture()
                .onChanged {
                    // A two-finger pinch also reads as a drag of the first
                    // finger, which would send the card wandering across the
                    // screen while being resized. Resizing wins.
                    guard pinch == 1 else { return }
                    offset = CGSize(
                        width: accumulated.width + $0.translation.width,
                        height: accumulated.height + $0.translation.height
                    )
                }
                .onEnded { _ in accumulated = offset }
        )
        .simultaneousGesture(
            MagnificationGesture()
                .onChanged { pinch = $0 }
                .onEnded { _ in
                    app.settings.recordMapScale = scale
                    pinch = 1
                    // The card grew or shrank about its centre, so where it was
                    // dragged to is still where it is.
                    accumulated = offset
                }
        )
    }

    /// The size to draw at: what was committed, times the pinch in progress,
    /// held inside the range.
    private var scale: Double {
        min(
            max(app.settings.recordMapScale * pinch, Self.scaleRange.lowerBound),
            Self.scaleRange.upperBound
        )
    }

    /// How much of the study area is still in front of the vehicle.
    ///
    /// Nil until there is both a fix and a direction of travel. A parked phone
    /// has no "ahead", and colouring the card red because the car has not moved
    /// yet would be a warning about nothing — the state a driver would learn to
    /// ignore, which is the one thing this must not become.
    private var supply: SignalsAhead.Supply? {
        guard let here = app.track.currentLocation,
              let course = app.track.currentCourseDegrees
        else { return nil }

        let signals = app.signalIntersections
        guard !signals.isEmpty else { return nil }

        return SignalsAhead.supply(
            from: here, headingDegrees: course,
            radiusFeet: Self.radiusFeet, signals: signals
        )
    }

    /// Amber while the signals ahead are running down, red once the study area
    /// is effectively behind the vehicle, and nothing at all while there is
    /// plenty left — a border that is always on says nothing.
    private var warningColour: Color? {
        switch supply {
        case .low: Color.ssossWarning
        case .ending: Color.statusObstructed
        case .plenty, nil: nil
        }
    }

    private var accessibilityDescription: String {
        let nearest = nearest.map { "next signal \(RecordView.miles($0.feet))" }
            ?? "no signals near"
        switch supply {
        case .low: return "Signal map. Two or three signals left ahead, \(nearest)."
        case .ending: return "Signal map. Leaving the study area, \(nearest)."
        case .plenty, nil: return "Signal map, \(nearest)."
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: PhotoKind.signal.symbolName)
                .font(.caption2)
                .foregroundStyle(Color.ssossAccent)
            Text(nearest.map { "Next \(RecordView.miles($0.feet))" } ?? "No signals near")
                .font(.caption2.weight(.medium))
                .lineLimit(1)
            Spacer()
            if !nearby.isEmpty {
                Text("\(nearby.count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// The signals within `radiusFeet`, nearest first.
    ///
    /// Haversine rather than the geodesic distance the sighting pass uses: this
    /// is a "roughly how far" for a caption and a filter, which is exactly what
    /// the cheap one is documented for, and it runs on every location update.
    private var nearby: [(spec: IntersectionSpec, feet: Double)] {
        guard let here = app.track.currentLocation else { return [] }
        return app.sources.intersections
            .filter { $0.kind == .signal }
            .map {
                (
                    $0,
                    Geo.haversineFeet(
                        here.latitude, here.longitude, $0.center.latitude, $0.center.longitude
                    )
                )
            }
            .filter { $0.1 <= Self.radiusFeet }
            .sorted { $0.1 < $1.1 }
    }

    private var nearest: (spec: IntersectionSpec, feet: Double)? { nearby.first }

    @MainActor
    private var pins: [MapCanvas.Pin] {
        nearby.compactMap { signal in
            let legs = state(of: signal.spec)

            return MapCanvas.Pin.make(
                id: "record-signal-\(signal.spec.idNum)",
                coordinate: CLLocationCoordinate2D(
                    latitude: signal.spec.center.latitude,
                    longitude: signal.spec.center.longitude
                ),
                // Keyed on exactly what the artwork is drawn from, so two
                // junctions in the same state share one rendered image and a
                // junction whose state changes gets a new one. Colour rather
                // than tag identity, because two tags of the same colour draw
                // the same ring.
                appearance: "record-signal-" + legs.map(\.appearanceKey).joined(separator: "-")
            ) {
                SignalCoverageDot(legs: legs)
            }
        }
    }

    /// Every leg of one signal, with what is known about it.
    private func state(of spec: IntersectionSpec) -> [SignalCoverageDot.Leg] {
        LegIndex.allCases.filter { spec.hasApproach($0) }.map { leg in
            let key = spec.key(leg: leg)
            // The live pass first: an approach covered on this very drive is
            // not in any saved file yet.
            let driven = ApproachInventory.indexKeys(key).contains(where: liveKeys.contains)
                || app.coverage.coverage(for: key) != nil
            let tag = app.tag(for: app.history.latestStatus(for: key))

            return SignalCoverageDot.Leg(
                leg: leg,
                tag: tag,
                colour: .tag(tag),
                isDriven: driven
            )
        }
    }

    /// Re-read the drive so far for approaches it has covered.
    ///
    /// Only the signals already in range, and only the recent past: an approach
    /// is claimed within seconds of passing the junction, so walking an hour of
    /// track to find out costs a great deal and can change nothing.
    private func updateLiveCoverage() {
        let specs = nearby.map(\.spec)
        let track = Array(app.track.points.suffix(Self.liveTrackWindow))
        guard track.count > 1, !specs.isEmpty else {
            if !liveKeys.isEmpty { liveKeys = [] }
            return
        }

        let passes = CoverageAnalyzer.passes(track: track, intersections: specs)
        let keys = Set(passes.flatMap { ApproachInventory.indexKeys($0.key) })
        // A signal leaving range drops its keys, and the assignment would
        // redraw every pin for nothing.
        if keys != liveKeys { liveKeys = keys }
    }

    /// Centred on the vehicle, so the map follows the drive. Falls back to the
    /// signals themselves before the first fix arrives.
    private var region: MKCoordinateRegion? {
        if let here = app.track.currentLocation {
            return MKCoordinateRegion(
                center: CLLocationCoordinate2D(
                    latitude: here.latitude, longitude: here.longitude
                ),
                span: Self.span
            )
        }
        return .framing(
            app.sources.intersections.filter { $0.kind == .signal }.map {
                CLLocationCoordinate2D(latitude: $0.center.latitude, longitude: $0.center.longitude)
            }
        )
    }
}

/// One signal on the record map: a dot, ringed by a segment per approach.
///
/// The ring is read like a compass. A leg is named for the direction traffic on
/// it travels, and the tarmac itself lies *behind* that — the northbound
/// approach is the southern arm of the junction — so each segment is drawn
/// opposite its leg's bearing and the ring comes out a picture of the junction's
/// arms. The same reasoning puts the Map tab's approach pins where it does.
///
/// Only legs the feed actually has get a segment, so a T-junction looks like a
/// T rather than a crossroads with a leg missing.
struct SignalCoverageDot: View {

    /// One arm: what has been decided about it, and whether anyone has been.
    struct Leg: Identifiable {
        let leg: LegIndex
        let tag: SSOSSKit.Tag?
        /// Already resolved through the active scheme, because resolving needs
        /// the scheme and this is drawn inside a cached image builder.
        let colour: Color
        let isDriven: Bool

        var id: Int { leg.rawValue }
        var isJudged: Bool { tag != nil }

        /// What makes this arm look the way it does, and nothing more.
        ///
        /// Colour rather than tag id: two tags of the same colour draw the same
        /// arm, and keying on identity would render a second identical image.
        var appearanceKey: String {
            "\(leg.rawValue)\(tag?.color.rawValue ?? "none")\(isDriven ? "d" : "u")"
        }
    }

    let legs: [Leg]

    /// Big enough to read at a glance in a mount, small enough that a dozen of
    /// them at half a mile are not a solid mass.
    private static let diameter: CGFloat = 22

    /// Every approach here has an answer, so there is nothing to come back for
    /// — neither a drive nor a decision.
    private var isComplete: Bool { !legs.isEmpty && legs.allSatisfy(\.isJudged) }

    var body: some View {
        ZStack {
            ForEach(legs) { arm in
                LegArc(bearing: arm.leg.cardinalBearing + 180)
                    .stroke(
                        arm.colour,
                        style: StrokeStyle(
                            // Weight carries coverage while colour carries the
                            // verdict, so one arm answers both questions
                            // without needing two rings.
                            lineWidth: arm.isDriven ? 4 : 2,
                            lineCap: .round
                        )
                    )
                    // Grey on a pale map is the one combination that vanishes,
                    // and it is also the state that matters most to see.
                    .shadow(color: .black.opacity(0.35), radius: 1)
            }

            Circle()
                .fill(isComplete ? Color.white.opacity(0.85) : Color.ssossAccent)
                .frame(width: 9, height: 9)
                .overlay(
                    Circle().strokeBorder(
                        isComplete ? Color.ssossAccent : .white, lineWidth: 1.5
                    )
                )
                .shadow(radius: 1)
        }
        .frame(width: Self.diameter, height: Self.diameter)
    }
}

/// One arm of the ring, centred on a compass bearing.
struct LegArc: Shape {
    let bearing: Double
    /// Wide enough to be an arm rather than a tick, narrow enough that four of
    /// them stay four.
    var spanDegrees: Double = 62

    func path(in rect: CGRect) -> Path {
        // Screen angles start at three o'clock and run clockwise; compass
        // bearings start at twelve. Hence the quarter turn.
        let centre = bearing - 90
        var path = Path()
        path.addArc(
            center: CGPoint(x: rect.midX, y: rect.midY),
            radius: min(rect.width, rect.height) / 2 - 2,
            startAngle: .degrees(centre - spanDegrees / 2),
            endAngle: .degrees(centre + spanDegrees / 2),
            clockwise: false
        )
        return path
    }
}

/// What the camera thinks the signal ahead is showing.
///
/// A lamp, not a sentence. The card next door already establishes the rule — a
/// driver has no attention to spare for words — so this is three dots with one
/// of them lit, which is the shape of the thing it is reporting on.
///
/// It is a readout of a measurement, not an instruction. It says what the phase
/// log is recording at this instant so a driver can see the thing is working;
/// nobody should be driving on it, and the Settings footer says so.
struct SignalStateIndicator: View {
    @EnvironmentObject var app: AppState

    private var state: SignalState { app.signalWatch.reading?.state ?? .unknown }

    /// Dim when the reading is weak — two heads in the box, or a lamp barely
    /// clearing the threshold. An uncertain reading should not look certain.
    private var isConfident: Bool { (app.signalWatch.reading?.confidence ?? 0) >= 0.5 }

    var body: some View {
        VStack(spacing: 5) {
            lamp(.red)
            lamp(.yellow)
            lamp(.green)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            if let phase = app.signalWatch.watching?.phase {
                Text("\(phase)")
                    .font(.system(size: 9, weight: .bold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .offset(y: 34)
            }
        }
        .shadow(radius: 4, y: 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(description)
    }

    private func lamp(_ which: SignalState) -> some View {
        Circle()
            .fill(which == state ? Self.colour(which) : Color.primary.opacity(0.12))
            .frame(width: 14, height: 14)
            .opacity(which == state && !isConfident ? 0.45 : 1)
    }

    static func colour(_ state: SignalState) -> Color {
        switch state {
        case .red: .statusObstructed
        case .yellow: .ssossWarning
        case .green: .statusClear
        case .unknown: .secondary
        }
    }

    private var description: String {
        guard let reading = app.signalWatch.reading, reading.state != .unknown else {
            return "Signal state: not readable"
        }
        let phase = app.signalWatch.watching.map { " on phase \($0.phase)" } ?? ""
        return "Signal state: \(reading.state.title)\(phase)"
    }
}

/// The live camera image.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    /// Kept in step with the capture connection, so what you see upright is what
    /// gets written upright.
    var rotationAngle: CGFloat = 90

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.videoPreviewLayer.session = session
        view.videoPreviewLayer.videoGravity = .resizeAspectFill
        apply(rotationAngle, to: view)
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        apply(rotationAngle, to: uiView)
    }

    private func apply(_ angle: CGFloat, to view: PreviewView) {
        guard let connection = view.videoPreviewLayer.connection else { return }
        CaptureService.apply(angle: angle, to: connection)
    }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var videoPreviewLayer: AVCaptureVideoPreviewLayer {
            layer as! AVCaptureVideoPreviewLayer
        }
    }
}
