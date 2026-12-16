//
//  CaptureService.swift
//  SSOSS
//

import AVFoundation
import CoreMedia
import Foundation
import SSOSSKit
import UIKit

/// The camera, and the one number that makes this app work: the wall-clock
/// instant of the video's first frame.
///
/// On the desktop, lining a video up with a GPS track means finding a frame,
/// reading a timestamp off it, and typing both into the CLI. Here both streams
/// are recorded by the same device off the same clock, so the offset is known
/// rather than estimated.
@MainActor
final class CaptureService: NSObject, ObservableObject {

    /// Whether a movie file is being written right now.
    @Published private(set) var isRecording = false

    /// Whether a drive wants footage, whether or not the camera is giving it
    /// any at this moment.
    ///
    /// Not the same as `isRecording`. Pressing the power button takes the
    /// camera away and ends the file, but the drive is still filming: when the
    /// phone is unlocked a new piece starts by itself. This stays true across
    /// that whole stretch and goes false only when the drive is stopped.
    @Published private(set) var isFilmingDrive = false
    @Published private(set) var isSessionRunning = false
    @Published private(set) var permission: Permission = .unknown
    @Published var lastError: String?

    enum Permission {
        case unknown, granted, denied
    }

    /// Why the camera has stopped delivering frames, while it has.
    ///
    /// The one that matters is iPad multitasking: iPadOS gives the camera to
    /// an app only while it has the screen to itself, so dragging OpenRoad
    /// into Split View or Slide Over stops the camera without stopping the
    /// app. Without this the preview simply froze, which looks like a crash,
    /// and the GPS track carrying on underneath it was invisible.
    enum Interruption: Equatable {
        /// Split View, Slide Over, or a Stage Manager window sharing the screen.
        case multitasking
        /// Another app — a video call, the Camera app — has the lens.
        case otherApp
        /// The device is too hot, or otherwise under pressure, to film.
        case systemPressure
        /// The screen is locked, or OpenRoad is no longer the app on screen.
        /// iOS lends the camera to no app at all in the background.
        case background
        case other

        init(reason: AVCaptureSession.InterruptionReason?) {
            switch reason {
            case .videoDeviceNotAvailableInBackground: self = .background
            case .videoDeviceNotAvailableWithMultipleForegroundApps: self = .multitasking
            case .videoDeviceInUseByAnotherClient, .audioDeviceInUseByAnotherClient:
                self = .otherApp
            case .videoDeviceNotAvailableDueToSystemPressure: self = .systemPressure
            default: self = .other
            }
        }
    }

    @Published private(set) var interruption: Interruption?
    private var interruptionObservers: [NSObjectProtocol] = []

    /// The camera graph. Configured, started and stopped only on `sessionQueue`,
    /// as AVFoundation asks, and read on the main actor only by the preview
    /// layer — so it is exempt from main-actor isolation by hand.
    nonisolated(unsafe) let session = AVCaptureSession()

    /// The angle that keeps the horizon level on screen, and the angle the next
    /// recording will be written at.
    ///
    /// Without these the connection keeps its default 90°, so the file comes out
    /// portrait however the phone is held — a windscreen mount is landscape, and
    /// a landscape frame sees far more of the intersection at the distance the
    /// sight-distance image is cut from.
    @Published private(set) var previewRotationAngle: CGFloat = 90
    @Published private(set) var captureRotationAngle: CGFloat = 90

    /// True when the next recording will be widescreen. Frozen while recording,
    /// because the file's dimensions are fixed at its first frame.
    var recordsLandscape: Bool {
        captureRotationAngle == 0 || captureRotationAngle == 180
    }

    /// Touched only on `sessionQueue`, like `session`.
    nonisolated(unsafe) private let output = AVCaptureMovieFileOutput()
    private let sessionQueue = DispatchQueue(label: "SSOSS.capture")
    private var isConfigured = false

    /// A second tap on the same camera, for looking at frames rather than
    /// writing them.
    ///
    /// The movie output keeps producing the untouched evidence file; this runs
    /// alongside it purely so something can read the picture live. Late frames
    /// are dropped rather than queued — an analysis that has fallen behind
    /// wants the newest frame, not the backlog.
    nonisolated(unsafe) private let frameOutput = AVCaptureVideoDataOutput()

    /// Its own queue. `sessionQueue` blocks on `startRunning` and `stopRunning`,
    /// and a delegate parked behind either of those would stall the camera.
    private let frameQueue = DispatchQueue(label: "SSOSS.frames", qos: .userInitiated)

    /// Called on `frameQueue` for every frame that arrives, when set.
    ///
    /// A closure rather than a published property on purpose: `AppState` fans
    /// every service's changes into one re-render, so a value published at
    /// frame rate would redraw the whole tree sixty times a second. Whoever
    /// takes this is expected to throttle before it publishes anything.
    nonisolated(unsafe) var onFrame: (@Sendable (CMSampleBuffer) -> Void)?

    /// The lens's real horizontal field of view, in degrees.
    ///
    /// Read from the device rather than assumed, because predicting where a
    /// signal head falls in the frame is only as good as this number.
    @Published private(set) var horizontalFieldOfView: Double = 0

    /// Only consulted when the interface cannot answer, and only on iOS 17+.
    /// Typed as Any so the property itself does not require iOS 17.
    private var rotationCoordinator: Any?
    private var rotationObservers: [NSKeyValueObservation] = []

    /// Set when the drive's first file actually starts, from the capture
    /// clock. Nil until then.
    private(set) var videoStartWallClock: Date?
    private var stopContinuation: CheckedContinuation<URL?, Never>?

    /// One drive's filming, from Record to Stop, however many files it takes.
    private struct Take {
        /// The drive's own `video.mov`.
        let firstURL: URL
        /// Frozen at the start: every piece must have the dimensions of the
        /// first, or they cannot be joined into one movie.
        let angle: CGFloat
        /// Stop was pressed. Nothing more is started.
        var stopRequested = false
        /// Filming hit something a fresh file would hit again — a full disk —
        /// so it is not restarted.
        var halted = false
    }

    private var take: Take?

    /// Pieces this drive filmed after the first, in order.
    private(set) var parts: [VideoPart] = []

    /// Told about each new piece as it starts, so the drive's manifest can
    /// list it before anything else can go wrong.
    var onPartStarted: ((VideoPart) -> Void)?

    /// A file has been asked for and has not started yet.
    private var isStartingFile = false

    /// When the file being written now started, to tell a file the camera
    /// gave up on at once from one that ran until the screen was locked.
    private var fileStartedAt: Date?

    /// Files in a row that failed within moments of starting. A camera that
    /// keeps doing that would otherwise be restarted forever.
    private var quickFailures = 0

    override init() {
        super.init()
        observeInterruptions()
    }

    /// Watch for the camera being taken away and given back.
    ///
    /// The session resumes by itself when the interruption ends — returning
    /// to full screen, or unlocking the phone, is enough. The file being
    /// written when the camera went away was finalised then, and because it is
    /// fragmented it plays up to that moment. A drive still under way starts a
    /// new piece the moment the camera is back; the pieces are joined into one
    /// movie when the drive stops.
    private func observeInterruptions() {
        let center = NotificationCenter.default
        interruptionObservers = [
            center.addObserver(
                forName: AVCaptureSession.wasInterruptedNotification,
                object: session, queue: .main
            ) { [weak self] notification in
                let raw = notification.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int
                let reason = raw.flatMap(AVCaptureSession.InterruptionReason.init(rawValue:))
                MainActor.assumeIsolated { self?.interruption = Interruption(reason: reason) }
            },
            center.addObserver(
                forName: AVCaptureSession.interruptionEndedNotification,
                object: session, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.interruption = nil
                    self?.resumeFilmingIfNeeded()
                }
            },
            // Belt and braces for the power button: the session's own
            // interruption-ended can arrive before the app is active again,
            // when a new file cannot start yet.
            center.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.resumeFilmingIfNeeded() }
            },
        ]
    }

    // MARK: - Permissions

    func requestPermission() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            permission = .granted
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            permission = granted ? .granted : .denied
        default:
            permission = .denied
        }
    }

    // MARK: - Session

    func configure(quality: CaptureQuality, frameRate: CaptureFrameRate) async {
        await requestPermission()
        guard permission == .granted else { return }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sessionQueue.async { [weak self] in
                guard let self else { return continuation.resume() }
                self.configureSession(quality: quality, frameRate: frameRate)
                continuation.resume()
            }
        }
    }

    private nonisolated func configureSession(
        quality: CaptureQuality, frameRate: CaptureFrameRate
    ) {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        session.sessionPreset = quality == .uhd4k ? .hd4K3840x2160 : .hd1920x1080

        if session.inputs.isEmpty {
            guard let camera = AVCaptureDevice.default(
                .builtInWideAngleCamera, for: .video, position: .back
            ), let input = try? AVCaptureDeviceInput(device: camera) else {
                Task { @MainActor in self.lastError = "No rear camera is available." }
                return
            }
            if session.canAddInput(input) { session.addInput(input) }
            if session.canAddOutput(output) { session.addOutput(output) }

            Task { @MainActor in
                self.startTrackingRotation(of: camera)
                self.horizontalFieldOfView = Double(camera.activeFormat.videoFieldOfView)
            }

            // Steady the frame rate so the movie's timing is predictable.
            try? camera.lockForConfiguration()
            let desired = CMTime(value: 1, timescale: CMTimeScale(frameRate.rawValue))
            if camera.activeFormat.videoSupportedFrameRateRanges.contains(where: {
                $0.maxFrameRate >= Double(frameRate.rawValue)
            }) {
                camera.activeVideoMinFrameDuration = desired
                camera.activeVideoMaxFrameDuration = desired
            }
            if camera.isFocusModeSupported(.continuousAutoFocus) {
                camera.focusMode = .continuousAutoFocus
            }
            camera.unlockForConfiguration()
        }

        // Stabilisation would resample frames; leave the image as shot.
        if let connection = output.connection(with: .video),
           connection.isVideoStabilizationSupported {
            connection.preferredVideoStabilizationMode = .off
        }

        // Outside the `inputs.isEmpty` guard above. That block runs only on the
        // first configure, so anything added inside it is never attached when
        // the session is reconfigured for a different quality — and this was
        // added after the input was, so on an existing install the first
        // configure has already happened.
        if !session.outputs.contains(frameOutput), session.canAddOutput(frameOutput) {
            frameOutput.alwaysDiscardsLateVideoFrames = true
            frameOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String:
                    kCVPixelFormatType_32BGRA
            ]
            session.addOutput(frameOutput)
            frameOutput.setSampleBufferDelegate(self, queue: frameQueue)
        }
    }

    func startSession() {
        sessionQueue.async { [weak self] in
            guard let self, !self.session.isRunning else { return }
            self.session.startRunning()
            Task { @MainActor in self.isSessionRunning = true }
        }
    }

    func stopSession() {
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
            Task { @MainActor in self.isSessionRunning = false }
        }
    }

    // MARK: - Orientation

    /// Follow the interface, because the interface follows the phone.
    ///
    /// `RotationCoordinator`'s horizon-level angles assume a preview layer that
    /// is fixed to the device body. This app's UI rotates — both landscape
    /// orientations are supported — so UIKit has *already* rotated the layer,
    /// and adding the horizon angle on top rotates it twice. That is why one of
    /// the two landscape orientations came out upside down.
    ///
    /// Driving both the preview and the capture connection from the interface
    /// orientation instead makes them agree with each other and with what the
    /// driver sees: mount the phone either way round and the file is upright.
    ///
    /// The coordinator is kept for the case the interface cannot answer.
    private func startTrackingRotation(of device: AVCaptureDevice) {
        if #available(iOS 17.0, *) {
            rotationCoordinator = AVCaptureDevice.RotationCoordinator(
                device: device, previewLayer: nil
            )
        }
        applyInterfaceOrientation()

        // Without this the notification below is never posted at all.
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()

        NotificationCenter.default.addObserver(
            forName: UIDevice.orientationDidChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyInterfaceOrientation() }
        }
    }

    /// Point a connection at `angle`, on either system.
    ///
    /// `videoRotationAngle` arrived in iOS 17; on iOS 16 the equivalent is the
    /// now-deprecated `videoOrientation`, which carries the same four cases
    /// under different names.
    nonisolated static func apply(angle: CGFloat, to connection: AVCaptureConnection) {
        if #available(iOS 17.0, *) {
            guard connection.isVideoRotationAngleSupported(angle),
                  connection.videoRotationAngle != angle
            else { return }
            connection.videoRotationAngle = angle
            return
        }

        let orientation: AVCaptureVideoOrientation
        switch angle {
        case 0: orientation = .landscapeRight
        case 180: orientation = .landscapeLeft
        case 270: orientation = .portraitUpsideDown
        default: orientation = .portrait
        }
        guard connection.isVideoOrientationSupported,
              connection.videoOrientation != orientation
        else { return }
        connection.videoOrientation = orientation
    }

    /// The angle that makes video upright inside a layer the system has already
    /// rotated to match the interface.
    ///
    /// This is the long-standing `AVCaptureVideoOrientation` mapping, expressed
    /// as the rotation angles that replaced it.
    static func rotationAngle(for orientation: UIInterfaceOrientation) -> CGFloat? {
        switch orientation {
        case .portrait: 90
        case .portraitUpsideDown: 270
        case .landscapeLeft: 180
        case .landscapeRight: 0
        default: nil
        }
    }

    /// The horizon-level angle, where the system can tell us.
    private var physicalCaptureAngle: CGFloat? {
        guard #available(iOS 17.0, *),
              let coordinator = rotationCoordinator as? AVCaptureDevice.RotationCoordinator
        else { return nil }
        return coordinator.videoRotationAngleForHorizonLevelCapture
    }

    private func applyInterfaceOrientation() {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first

        let angle = scene.flatMap { Self.rotationAngle(for: $0.interfaceOrientation) }
            // Rotation lock keeps the interface portrait while the phone is
            // sideways in a mount; the physical angle is right in that case.
            ?? physicalCaptureAngle

        guard let angle else { return }
        previewRotationAngle = angle
        updateCaptureAngle(angle)
    }

    /// A movie's dimensions are fixed at its first frame, so the angle is frozen
    /// for the duration of a recording. Turning the phone mid-drive must not
    /// produce a file half of which is sideways.
    private func updateCaptureAngle(_ angle: CGFloat) {
        // The whole drive, not just while a file is open: a piece filmed after
        // the phone was unlocked has to match the first.
        guard take == nil else { return }
        captureRotationAngle = angle
    }

    // MARK: - Recording

    /// Start filming a drive into `url`, its `video.mov`.
    func startRecording(to url: URL) {
        guard take == nil else { return }
        // Cleared so a drive whose first file never starts cannot inherit the
        // first frame of whichever drive filmed last.
        videoStartWallClock = nil
        parts = []
        quickFailures = 0
        take = Take(firstURL: url, angle: captureRotationAngle)
        isFilmingDrive = true
        startFile(url, isFirst: true, attempt: 0)
    }

    /// Open the next piece, if the drive still wants footage and the camera
    /// is there to give it.
    ///
    /// Called when the camera comes back after the screen was locked, when
    /// the app becomes active again, and when a file ends without being asked
    /// to. Each guard below is one of the reasons this would be wrong.
    private func resumeFilmingIfNeeded(attempt: Int = 0) {
        guard let take, !take.stopRequested, !take.halted,
              !isRecording, !isStartingFile, interruption == nil,
              UIApplication.shared.applicationState == .active
        else { return }
        startFile(nextPartURL(after: take.firstURL), isFirst: false, attempt: attempt)
    }

    /// The first part name with no file yet, so nothing filmed is ever
    /// written over.
    private func nextPartURL(after first: URL) -> URL {
        let directory = first.deletingLastPathComponent()
        var index = parts.count
        while true {
            let url = directory.appendingPathComponent(VideoJoin.partFileName(index))
            if !FileManager.default.fileExists(atPath: url.path) { return url }
            index += 1
        }
    }

    private func startFile(_ url: URL, isFirst: Bool, attempt: Int) {
        guard let angle = take?.angle else { return }
        isStartingFile = true
        fileStartedAt = nil
        sessionQueue.async { [weak self] in
            guard let self else { return }

            // `startRecording` throws rather than fails when the output has no
            // live video connection, which takes the whole app down with it.
            // That is every tap of the record button in the simulator, where
            // there is no camera to connect — and on a device it is the same
            // answer as the missing-camera alert, said in time to be useful.
            guard let connection = self.output.connection(with: .video),
                  connection.isActive, connection.isEnabled, self.session.isRunning,
                  !self.output.isRecording
            else {
                Task { @MainActor in
                    self.fileDidNotStart(isFirst: isFirst, attempt: attempt)
                }
                return
            }

            CaptureService.apply(angle: angle, to: connection)

            // Write a movie fragment every few seconds.
            //
            // Without this the file gets its index — the `moov` atom — only when
            // recording stops cleanly. A phone that dies mid-drive therefore
            // leaves a multi-gigabyte file that no player will open, and an
            // hour of driving is gone. Fragmenting writes a playable index as it
            // goes, so an interrupted recording loses at most the last few
            // seconds instead of all of it. It is also what keeps the footage
            // up to the moment the power button was pressed.
            //
            // The cost is a small amount of extra data per fragment, which is
            // nothing against the size of 1080p video.
            self.output.movieFragmentInterval = CMTime(seconds: 4, preferredTimescale: 600)

            self.output.startRecording(to: url, recordingDelegate: self)
        }
    }

    private func fileDidNotStart(isFirst: Bool, attempt: Int) {
        isStartingFile = false
        if let continuation = stopContinuation {
            stopContinuation = nil
            endTake()
            continuation.resume(returning: nil)
            return
        }
        if isFirst {
            lastError = "No camera is available to record from."
            endTake()
            return
        }
        // Just unlocked: the camera can take a moment to be ready again.
        // Try for a few seconds, then wait for the next time it comes back.
        guard attempt < 10 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            MainActor.assumeIsolated { self?.resumeFilmingIfNeeded(attempt: attempt + 1) }
        }
    }

    private func endTake() {
        take = nil
        isFilmingDrive = false
    }

    /// Stop, and resolve once the file is finalised.
    ///
    /// Resolves with the drive's `video.mov` when it was written, or nil. The
    /// pieces filmed after a locked screen are in `parts`.
    func stopRecording() async -> URL? {
        guard take != nil else { return nil }
        take?.stopRequested = true

        // Between pieces — the screen was locked and nothing has started since.
        guard isRecording || isStartingFile else {
            let first = take?.firstURL
            endTake()
            return first.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        }

        return await withCheckedContinuation { continuation in
            stopContinuation = continuation
            // A file still starting is stopped the moment it starts instead.
            if isRecording {
                sessionQueue.async { [weak self] in
                    self?.output.stopRecording()
                }
            }
        }
    }

    /// Whether a file ended for a reason a new file would run straight into.
    private nonisolated static func isTerminal(_ error: Error) -> Bool {
        guard let error = error as? AVError else { return false }
        switch error.code {
        case .diskFull, .maximumFileSizeReached, .maximumDurationReached:
            return true
        default:
            return false
        }
    }
}

// MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

extension CaptureService: AVCaptureVideoDataOutputSampleBufferDelegate {

    /// Nonisolated and deliberately doing nothing itself.
    ///
    /// This runs on `frameQueue` for every frame the camera produces — sixty a
    /// second at the default setting. Hopping to the main actor here would put
    /// sixty hops a second alongside the fifty the accelerometer already makes
    /// during a drive. Whoever set `onFrame` throttles.
    nonisolated func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        onFrame?(sampleBuffer)
    }
}

// MARK: - AVCaptureFileOutputRecordingDelegate

extension CaptureService: AVCaptureFileOutputRecordingDelegate {

    nonisolated func fileOutput(
        _ output: AVCaptureFileOutput,
        didStartRecordingTo fileURL: URL,
        from connections: [AVCaptureConnection]
    ) {
        // This callback fires when the first sample has been written, so the
        // wall clock now is the wall clock of frame zero. CLLocation timestamps
        // come from the same system clock, which is what makes the two streams
        // line up without the user doing anything.
        //
        // The residual error is the delay between the frame being captured and
        // this callback running — well under one frame in practice. At 35 mph a
        // whole frame at 60 fps is about nine inches, against a sight-distance
        // tolerance measured in tens of feet.
        let wallClockNow = Date()

        Task { @MainActor in
            self.isStartingFile = false
            self.isRecording = true
            self.fileStartedAt = wallClockNow
            guard let take = self.take else {
                // The drive ended while this was starting.
                self.sessionQueue.async { self.output.stopRecording() }
                return
            }
            if fileURL == take.firstURL {
                self.videoStartWallClock = wallClockNow
            } else {
                let part = VideoPart(fileName: fileURL.lastPathComponent, startedAt: wallClockNow)
                self.parts.append(part)
                self.onPartStarted?(part)
            }
            if take.stopRequested {
                self.sessionQueue.async { self.output.stopRecording() }
            }
        }
    }

    nonisolated func fileOutput(
        _ output: AVCaptureFileOutput,
        didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection],
        error: Error?
    ) {
        // An error is not necessarily a lost file. When the camera is taken
        // away — the power button, above all — the movie is finalised and
        // perfectly playable, and AVFoundation still reports an error, with
        // this key set to say the file is fine.
        let finished = error.map {
            ($0 as NSError).userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? false
        } ?? true
        let terminal = error.map(Self.isTerminal) ?? false

        Task { @MainActor in
            self.isRecording = false
            self.isStartingFile = false

            if let continuation = self.stopContinuation {
                // Stop was pressed.
                self.stopContinuation = nil
                self.endTake()
                if !finished, let error {
                    self.lastError = "Recording failed: \(error.localizedDescription)"
                }
                continuation.resume(returning: finished ? outputFileURL : nil)
                return
            }

            // Not asked for: the camera went away mid-drive. What was filmed
            // is kept, and filming picks up again as soon as it can.
            if terminal {
                self.take?.halted = true
                if let error {
                    let reason = error.localizedDescription
                        .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
                    self.lastError = "Filming stopped: \(reason). "
                        + "The GPS track is still recording."
                }
                return
            }
            let lasted = self.fileStartedAt.map { Date().timeIntervalSince($0) } ?? 0
            self.fileStartedAt = nil
            self.quickFailures = error != nil && lasted < 2 ? self.quickFailures + 1 : 0
            if self.quickFailures >= 3 {
                self.take?.halted = true
                self.lastError = "Filming stopped: the camera kept failing to start. "
                    + "The GPS track is still recording."
                return
            }
            self.resumeFilmingIfNeeded()
        }
    }
}
