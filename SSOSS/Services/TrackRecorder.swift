//
//  TrackRecorder.swift
//  SSOSS
//

import CoreLocation
import Foundation
import SSOSSKit

/// The GPS half of a recording.
///
/// Collects `TrackPoint`s at roughly 1 Hz while a recording runs, and exposes
/// enough live state for the Record screen to show the driver whether the fix
/// is good enough to be worth driving on.
@MainActor
final class TrackRecorder: NSObject, ObservableObject, CLLocationManagerDelegate {

    @Published private(set) var isRecording = false

    /// Whether the drive in progress is keeping its track.
    ///
    /// Separate from `isRecording`, because location updates do a second job
    /// that has nothing to do with the GPX: starting them is what asks for
    /// Always authorization and arms background updates, and that is the only
    /// thing keeping the app alive once the screen locks. A drive recording
    /// video and no track still needs to survive a locked screen, so the
    /// recorder runs either way and this decides whether the fixes are kept.
    @Published private(set) var isKeepingTrack = true
    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined
    @Published private(set) var points: [TrackPoint] = []

    /// The last few minutes of fixes, kept whether or not a drive is being
    /// recorded.
    ///
    /// `points` is the track that gets written to a file, so it deliberately
    /// starts when Record does. The live time space diagram needs something
    /// else: you want to see whether you are riding the band on the approach
    /// to a corridor, which is before anyone has pressed anything. Bounded by
    /// time, so an app left open on a desk cannot grow without limit.
    @Published private(set) var recentPoints: [TrackPoint] = []

    /// Twenty minutes, which is longer than the widest span the diagram will
    /// show and short enough to stay trivial — at roughly 1 Hz that is about
    /// 1,200 points.
    private static let recentWindowSeconds: TimeInterval = 1200

    /// Live readouts for the Record screen.
    @Published private(set) var currentSpeedMph: Double?
    @Published private(set) var horizontalAccuracyFeet: Double?
    @Published private(set) var currentLocation: GeoPoint?

    /// Direction of travel, degrees clockwise from north, or nil when it cannot
    /// be told yet.
    ///
    /// Not the compass heading: which way the vehicle is *going*, which is the
    /// only one that says which signals are still ahead of it.
    @Published private(set) var currentCourseDegrees: Double?
    @Published private(set) var distanceFeet: Double = 0

    private let manager = CLLocationManager()
    private var lastPoint: GeoPoint?
    /// The fix the current course was measured from. Kept whether or not a
    /// recording is running: the driver needs to know which way they are going
    /// before they press record, not after.
    private var lastCourseFix: GeoPoint?

    /// GPS fixes below this quality are not worth building sight distances on.
    static let usableAccuracyFeet: Double = 65

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.activityType = .automotiveNavigation
        // A drive with the screen off should still record.
        manager.pausesLocationUpdatesAutomatically = false
        // Set once here rather than beside each `allowsBackgroundLocationUpdates`,
        // because it is a standing preference that only shows while background
        // updates are actually armed. An app tracking a drive from a pocket
        // should say so in the status bar: the phone is in a mount and nobody
        // is reading the screen, so the indicator costs the driver nothing —
        // and hiding it is the tell of an app with something to hide.
        manager.showsBackgroundLocationIndicator = true
        authorization = manager.authorizationStatus
    }

    var hasUsableFix: Bool {
        guard let accuracy = horizontalAccuracyFeet else { return false }
        return accuracy <= Self.usableAccuracyFeet
    }

    var isAuthorized: Bool {
        authorization == .authorizedWhenInUse || authorization == .authorizedAlways
    }

    // MARK: - Control

    func requestPermission() {
        manager.requestWhenInUseAuthorization()
    }

    /// Start feeding the live readouts without recording a track.
    func startUpdates() {
        guard isAuthorized else { return }
        manager.startUpdatingLocation()
    }

    func stopUpdates() {
        guard !isRecording else { return }
        manager.stopUpdatingLocation()
    }

    /// Where each fix is appended as it arrives, so a drive cut short still has
    /// its track. Nil outside a recording.
    var journal: RecordingJournal?

    func startRecording(keepingTrack: Bool = true) {
        points.removeAll()
        distanceFeet = 0
        lastPoint = nil
        isRecording = true
        isKeepingTrack = keepingTrack

        // Ask to be upgraded to Always, once, at the moment it is obviously
        // about to matter — iOS only offers the choice while location is
        // actually in use, and the prompt makes no sense on a screen that is
        // not recording.
        //
        // This is what keeps the app running rather than suspended when the
        // driver switches away or the screen locks, and running is the whole
        // difference: a suspended app gets no GPS and no accelerometer, so the
        // drive simply stops mid-track. Declined, the recording still works
        // exactly as before for as long as it is on screen.
        if authorization == .authorizedWhenInUse {
            manager.requestAlwaysAuthorization()
        }
        if authorization == .authorizedAlways {
            manager.allowsBackgroundLocationUpdates = true
        }
        manager.startUpdatingLocation()
    }

    /// Stop and hand back the finished track.
    @discardableResult
    func stopRecording() -> [TrackPoint] {
        isRecording = false
        isKeepingTrack = true
        manager.allowsBackgroundLocationUpdates = false
        return points
    }

    // MARK: - CLLocationManagerDelegate

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorization = status
            if self.isAuthorized { manager.startUpdatingLocation() }
            // The Always prompt is answered well after `startRecording` asked
            // for it, so arming background updates has to happen here too —
            // otherwise the upgrade only takes effect on the *next* drive.
            if self.isRecording, status == .authorizedAlways {
                manager.allowsBackgroundLocationUpdates = true
            }
        }
    }

    nonisolated func locationManager(
        _ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]
    ) {
        Task { @MainActor in
            for location in locations { self.ingest(location) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // A transient failure is normal in a tunnel or a car park; the accuracy
        // readout going stale is the signal the driver needs, not an alert.
    }

    /// Keep the direction of travel current.
    ///
    /// CoreLocation reports a course only while the device is actually moving
    /// and gives -1 otherwise, so a crawl in traffic — and a simulator playing a
    /// route back — would leave the app with no heading at all. Falling back to
    /// the bearing between fixes covers both. The step has to be far enough to
    /// be real movement rather than the fix wandering while parked.
    ///
    /// A stationary vehicle keeps its last heading rather than losing it: a car
    /// waiting at a red is still pointed at the signals ahead of it.
    private func updateCourse(to point: GeoPoint, reported course: CLLocationDirection) {
        if course >= 0 {
            currentCourseDegrees = course
            lastCourseFix = point
            return
        }

        guard let previous = lastCourseFix else {
            lastCourseFix = point
            return
        }
        guard previous.distanceFeet(to: point) >= Self.courseStepFeet else { return }

        currentCourseDegrees = Geo.courseDegrees(
            previous.latitude, previous.longitude, point.latitude, point.longitude
        )
        lastCourseFix = point
    }

    /// How far the vehicle must move before two fixes are taken to describe a
    /// direction. About a car's length, which is well outside the jitter of a
    /// stationary fix and well inside a second of driving.
    private static let courseStepFeet: Double = 16

    private func ingest(_ location: CLLocation) {
        guard location.horizontalAccuracy >= 0 else { return }  // invalid fix

        let point = GeoPoint(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude
        )
        currentLocation = point
        horizontalAccuracyFeet = location.horizontalAccuracy * Geo.metersToFeet

        let speed = max(location.speed, 0)
        currentSpeedMph = location.speed >= 0 ? speed * Geo.msToMph : nil

        updateCourse(to: point, reported: location.course)

        let fix = TrackPoint(
            index: recentPoints.count,
            timestamp: location.timestamp.timeIntervalSince1970,
            point: point,
            speedMps: max(location.speed, 0)
        )
        recentPoints.append(fix)
        let cutoff = fix.timestamp - Self.recentWindowSeconds
        if let first = recentPoints.first, first.timestamp < cutoff {
            recentPoints.removeAll { $0.timestamp < cutoff }
        }

        guard isRecording else { return }

        // Distance is counted whatever is being kept: it is a readout about
        // the drive, not about the file, and a video-only drive still wants
        // to know how far it has got.
        if let last = lastPoint {
            distanceFeet += last.distanceFeet(to: point)
        }
        lastPoint = point

        guard isKeepingTrack else { return }

        let trackPoint = TrackPoint(
            index: points.count,
            timestamp: location.timestamp.timeIntervalSince1970,
            point: point,
            speedMps: speed
        )
        points.append(trackPoint)
        journal?.append(trackPoint)
    }
}
