//
//  SignalWatchService.swift
//  SSOSS
//

import AVFoundation
import AudioToolbox
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import SSOSSKit

/// Watches the signal ahead and writes down what it showed.
///
/// The reverse of a controller log. A controller records what it commanded; this
/// records what the street displayed, keyed on the same phase numbers and the
/// same clock, so the two can be laid side by side. A disagreement is either a
/// detection error or a controller doing something other than it reported, and
/// the second is the reason to build it.
///
/// **A measurement instrument, not a driving aid.** The readout says what the
/// camera believes it can see, for the record. Nobody should drive on it.
@MainActor
final class SignalWatchService: ObservableObject {

    /// The disclaimer, in one place.
    ///
    /// It appears on the About screen, as the gate on switching the readout
    /// on, and in the Settings footer. Three copies of a safety sentence are
    /// three chances for them to drift apart and for the weakest one to be the
    /// one somebody reads.
    static let notADrivingAid =
        "OpenRoad is a measurement instrument, not a driving aid. What it shows "
        + "\u{2014} including the signal colour it reads from the camera \u{2014} is a "
        + "record of what the camera believes it saw, for checking afterwards. "
        + "It must not be relied on to drive."

    /// What is on the head right now, or nil when nothing is being watched.
    @Published private(set) var reading: SignalReading?
    /// The approach whose head is being watched.
    @Published private(set) var watching: PhaseAssignment?
    @Published private(set) var watchedSignalName: String?
    @Published private(set) var isRunning = false

    /// Ten a second, as asked. Fast enough to put a phase change within a
    /// tenth of a second, slow enough to leave the camera and the encoder alone.
    nonisolated static let sampleRate: Double = 10
    private var sampleInterval: TimeInterval { 1 / Self.sampleRate }

    private let store: SignalLogStore

    /// Read on the frame queue. Swapped only before a session starts, which is
    /// why an unguarded reference is safe rather than merely convenient.
    private nonisolated(unsafe) var detector: SignalStateDetector = ColourBlobDetector()

    /// Touched only on the frame queue, which is serial.
    private nonisolated(unsafe) var lastSampleAt: TimeInterval = 0

    private var recordingID: UUID?
    private var lastAnnounced: SignalState?

    /// Read once per tick on the main actor and handed to the frame queue, so
    /// the delegate never reaches back into published state.
    private struct Aim: Sendable {
        var region: NormalisedRect
        var orientation: CGImagePropertyOrientation
        var signalID: String
        var approachID: String?
        var leg: Int
        var phase: Int?
        var movement: String?
        var distanceFeet: Double
        var offAxisDegrees: Double
    }

    private nonisolated(unsafe) var aim: Aim?

    init(store: SignalLogStore) {
        self.store = store
    }

    /// Swap in a different way of naming the colour — a Core ML model, when
    /// there is one. Nothing else changes.
    ///
    /// Call before `start`: the frame queue reads this without a lock.
    func use(_ detector: SignalStateDetector) {
        precondition(!isRunning, "swap the detector before the session starts")
        self.detector = detector
    }

    // MARK: - Control

    func start(recordingID: UUID, capture: CaptureService) {
        guard !isRunning else { return }
        self.recordingID = recordingID
        lastAnnounced = nil
        store.beginSession()
        isRunning = true

        capture.onFrame = { [weak self] buffer in
            self?.ingest(buffer)
        }
    }

    func stop(capture: CaptureService) {
        capture.onFrame = nil
        aim = nil
        isRunning = false
        recordingID = nil
        reading = nil
        watching = nil
        watchedSignalName = nil
        store.closeAll()
    }

    /// Point the detector, from what the app knows about where it is.
    ///
    /// Called on the same ticker the Record screen already runs, not per frame:
    /// the vehicle's position updates about once a second, so recomputing the
    /// aim sixty times a second would be the same answer fifty-nine times over.
    func aim(
        at intersections: [IntersectionSpec],
        phaseMap: SignalPhaseMap,
        position: GeoPoint?,
        courseDegrees: Double?,
        fieldOfView: Double,
        aspect: Double,
        captureAngle: CGFloat
    ) {
        guard isRunning, let position, let courseDegrees, fieldOfView > 0 else {
            clearAim()
            return
        }

        // The nearest signal whose head is actually inside the lens. Narrower
        // than `SignalsAhead`'s cone, which is deliberately wide for route
        // guidance and would include junctions off the edge of the picture.
        var best: (spec: IntersectionSpec, sighting: SignalSighting)?
        for spec in intersections where spec.kind == .signal {
            let sighting = SignalProjection.project(
                from: position, courseDegrees: courseDegrees, to: spec.center,
                horizontalFOVDegrees: fieldOfView, aspect: aspect
            )
            guard sighting.isInView else { continue }
            if best == nil || sighting.distanceFeet < best!.sighting.distanceFeet {
                best = (spec, sighting)
            }
        }

        guard let best else {
            clearAim()
            return
        }

        let leg = LegIndex.nearest(to: courseDegrees)
        let key = best.spec.key(leg: leg)
        let assignment = key.approachID.flatMap { phaseMap.throughPhase(forApproachID: $0) }

        aim = Aim(
            region: best.sighting.region,
            orientation: Self.orientation(forCaptureAngle: captureAngle),
            signalID: key.signalID,
            approachID: key.approachID,
            leg: leg.rawValue,
            phase: assignment?.phase,
            movement: assignment?.movementType,
            distanceFeet: best.sighting.distanceFeet,
            offAxisDegrees: best.sighting.offAxisDegrees
        )

        if watching != assignment { watching = assignment }
        let name = best.spec.name
        if watchedSignalName != name { watchedSignalName = name }
    }

    private func clearAim() {
        aim = nil
        if reading != nil { reading = nil }
        if watching != nil { watching = nil }
        if watchedSignalName != nil { watchedSignalName = nil }
    }

    // MARK: - Frames

    /// Runs on the capture service's frame queue, never on the main actor.
    private nonisolated func ingest(_ sampleBuffer: CMSampleBuffer) {
        guard let aim else { return }

        // Ten a second out of sixty. Throttling here rather than downstream is
        // what keeps five frames in six from costing anything at all.
        let presented = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        guard presented - lastSampleAt >= 1 / Self.sampleRate else { return }
        lastSampleAt = presented

        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let reading = detector.read(
            buffer, region: aim.region, orientation: aim.orientation
        )

        Task { @MainActor [weak self] in
            self?.record(reading, aim: aim, presentedAt: presented)
        }
    }

    private func record(_ reading: SignalReading, aim: Aim, presentedAt: TimeInterval) {
        guard isRunning, let recordingID else { return }

        // Only on change. `AppState` fans every service's changes into one
        // re-render, so publishing ten times a second would redraw the tree ten
        // times a second to say the light is still red.
        if self.reading != reading { self.reading = reading }

        store.append(
            SignalStateSample(
                timestamp: Date().timeIntervalSince1970,
                recordingID: recordingID,
                signalID: aim.signalID,
                approachID: aim.approachID,
                leg: aim.leg,
                phase: aim.phase,
                movement: aim.movement,
                state: reading.state,
                confidence: reading.confidence,
                candidates: reading.candidates,
                distanceFeet: aim.distanceFeet,
                offAxisDegrees: aim.offAxisDegrees
            )
        )

        announce(reading.state)
    }

    // MARK: - Sound

    /// The two changes a driver reacts to, and nothing else.
    ///
    /// Red to green and green to yellow. Yellow to red is the one the driver has
    /// already been told about a moment earlier, and a chime for it would be
    /// noise at the moment attention is most needed elsewhere.
    private func announce(_ state: SignalState) {
        defer { lastAnnounced = state }
        guard soundEnabled, let previous = lastAnnounced, previous != state else { return }
        guard state != .unknown, previous != .unknown else { return }

        let worthSaying = (previous == .red && state == .green)
            || (previous == .green && state == .yellow)
        guard worthSaying else { return }

        AudioServicesPlaySystemSound(Self.chime)
    }

    /// Set by whoever owns the settings; kept here so the announce path does
    /// not reach into `AppState` on every sample.
    var soundEnabled = false

    /// A short system tone. Ducking rather than interrupting is configured once
    /// in `prepareAudio()`.
    private static let chime: SystemSoundID = 1_113

    /// Let a chime duck music rather than stop it.
    ///
    /// Safe alongside recording: the capture session has no audio input, so the
    /// movie has no audio track and a tone cannot end up inside the evidence.
    static func prepareAudio() {
        try? AVAudioSession.sharedInstance().setCategory(
            .ambient, mode: .default, options: [.duckOthers, .mixWithOthers]
        )
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    // MARK: - Orientation

    /// The capture connection is left unrotated — rotating it would force a
    /// buffer copy per frame — so the box is moved instead.
    static func orientation(forCaptureAngle angle: CGFloat) -> CGImagePropertyOrientation {
        switch angle {
        case 0: .up
        case 180: .down
        case 270: .left
        default: .right
        }
    }
}
