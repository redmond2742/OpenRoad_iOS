//
//  MotionRecorder.swift
//  SSOSS
//

import CoreMotion
import Foundation
import SSOSSKit

/// The accelerometer half of a recording.
///
/// Runs alongside `TrackRecorder` and collects acceleration at 50 Hz: the
/// vertical component, which the pavement analyzer reads to find stretches of
/// road that shook the car, and the two horizontal ones, which the driving-event
/// analyzer reads to find harsh braking and harsh acceleration.
@MainActor
final class MotionRecorder: NSObject, ObservableObject {

    @Published private(set) var isRecording = false
    @Published private(set) var isAvailable = false
    /// Live readout for the Record screen: the worst jolt in the last second.
    @Published private(set) var recentPeakG: Double = 0

    /// Whether this device can say which way is north.
    ///
    /// The horizontal channels are only meaningful in a frame whose azimuth is
    /// fixed to the world; the arbitrary-Z fallback's X axis points wherever the
    /// phone happened to be looking when updates started, which cannot be
    /// compared against a GPS course. Without a compass the drive still records
    /// pavement roughness exactly as before, and simply produces no driving
    /// events.
    @Published private(set) var hasWorldFrame = false

    private(set) var samples: [MotionSample] = []

    /// Where each sample is appended as it arrives. Nil outside a recording.
    var journal: RecordingJournal?

    private let manager = CMMotionManager()
    private let queue = OperationQueue()

    /// Fast enough to catch a joint slap, slow enough that a long drive stays
    /// a couple of megabytes.
    static let sampleRate: Double = 50

    /// Device motion timestamps are seconds since boot, so this converts one to
    /// the wall clock everything else in the app is keyed to.
    ///
    /// Resolved once when recording starts rather than per sample: reading the
    /// two clocks together repeatedly would let scheduling jitter walk the
    /// offset around, and video/GPS/motion all have to agree.
    private var wallClockAtBoot: TimeInterval = 0

    override init() {
        super.init()
        queue.name = "SSOSS.motion"
        queue.qualityOfService = .userInitiated
        isAvailable = manager.isDeviceMotionAvailable
    }

    // MARK: - Control

    func startRecording() {
        guard manager.isDeviceMotionAvailable, !isRecording else { return }

        samples.removeAll()
        recentPeakG = 0
        wallClockAtBoot = Date().timeIntervalSince1970 - ProcessInfo.processInfo.systemUptime
        isRecording = true

        manager.deviceMotionUpdateInterval = 1 / Self.sampleRate

        let frame = Self.bestAvailableFrame()
        hasWorldFrame = frame != .xArbitraryZVertical
        let wantsHorizontal = hasWorldFrame

        manager.startDeviceMotionUpdates(using: frame, to: queue) { [weak self] motion, _ in
            guard let motion else { return }
            let vertical = Self.verticalG(of: motion)
            let horizontal = wantsHorizontal ? Self.horizontalG(of: motion) : nil
            let timestamp = motion.timestamp

            Task { @MainActor in
                self?.ingest(
                    verticalG: vertical, horizontalG: horizontal, uptime: timestamp
                )
            }
        }
    }

    /// The most useful reference frame this device can actually provide.
    ///
    /// True north is worth the magnetometer because the GPS course it gets
    /// compared against is a true bearing too; magnetic north is close enough
    /// that a few degrees of declination barely moves a projection onto the
    /// direction of travel. The arbitrary frame is the floor — `gravity` stays
    /// meaningful, so pavement analysis is unaffected, but the horizontal pair
    /// is not worth writing.
    nonisolated static func bestAvailableFrame() -> CMAttitudeReferenceFrame {
        let available = CMMotionManager.availableAttitudeReferenceFrames()
        if available.contains(.xTrueNorthZVertical) { return .xTrueNorthZVertical }
        if available.contains(.xMagneticNorthZVertical) { return .xMagneticNorthZVertical }
        return .xArbitraryZVertical
    }

    /// Stop and hand back what was collected.
    @discardableResult
    func stopRecording() -> [MotionSample] {
        guard isRecording else { return samples }
        manager.stopDeviceMotionUpdates()
        isRecording = false
        recentPeakG = 0
        return samples
    }

    // MARK: - Sampling

    /// Acceleration along the *true* vertical, in g.
    ///
    /// `userAcceleration` already has gravity removed but is in the device's own
    /// frame, so which axis points at the sky depends entirely on how the phone
    /// is held. Projecting onto the live gravity vector removes that: a phone
    /// flat in a cradle, upright on a windscreen, or sideways in a landscape
    /// mount all report the same number for the same bump, with no calibration
    /// step and no assumption about how the driver mounted it.
    nonisolated static func verticalG(of motion: CMDeviceMotion) -> Double {
        let g = motion.gravity
        let a = motion.userAcceleration
        let magnitude = (g.x * g.x + g.y * g.y + g.z * g.z).squareRoot()
        guard magnitude > 0 else { return 0 }
        return (a.x * g.x + a.y * g.y + a.z * g.z) / magnitude
    }

    /// Acceleration in the horizontal plane of the world, in g.
    ///
    /// `userAcceleration` is in the device's own frame, so how the phone is
    /// mounted decides which axis is which. The attitude's rotation matrix takes
    /// it into the reference frame, where Z is vertical and X points north —
    /// which is where it stops depending on the phone at all. That is what lets
    /// the analyzer project it onto the direction the car was travelling.
    ///
    /// The reference frame's Y axis is west, so east is its negation.
    nonisolated static func horizontalG(of motion: CMDeviceMotion) -> (north: Double, east: Double) {
        let a = motion.userAcceleration
        let r = motion.attitude.rotationMatrix
        let north = r.m11 * a.x + r.m12 * a.y + r.m13 * a.z
        let west = r.m21 * a.x + r.m22 * a.y + r.m23 * a.z
        return (north: north, east: -west)
    }

    private func ingest(
        verticalG: Double, horizontalG: (north: Double, east: Double)?, uptime: TimeInterval
    ) {
        guard isRecording else { return }
        let sample = MotionSample(
            timestamp: wallClockAtBoot + uptime,
            verticalG: verticalG,
            northG: horizontalG?.north,
            eastG: horizontalG?.east
        )
        samples.append(sample)
        journal?.append(sample)

        // Decays rather than resetting, so the readout is legible while driving
        // instead of flickering on every sample.
        recentPeakG = max(abs(verticalG), recentPeakG * 0.97)
    }
}
