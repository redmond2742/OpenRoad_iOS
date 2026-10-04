//
//  DrivingEventAnalyzer.swift
//  SSOSSKit
//

import Foundation

/// What the car did.
public enum DrivingEventKind: String, Codable, CaseIterable, Sendable {
    case harshBraking, harshAcceleration

    /// The word a severity goes in front of: "Severe braking".
    ///
    /// Not "harsh braking" — the case is named for the category the industry
    /// uses, but a `moderate` one of them is not harsh, and saying so produced
    /// "Harsh harsh braking" on screen.
    public var noun: String {
        switch self {
        case .harshBraking: "braking"
        case .harshAcceleration: "acceleration"
        }
    }

    /// The sign the longitudinal channel takes for this kind: braking is
    /// deceleration, so it reads negative along the direction of travel.
    public var sign: Double {
        switch self {
        case .harshBraking: -1
        case .harshAcceleration: 1
        }
    }
}

/// How hard, in three buckets, on the same three-step shape as `PavementSeverity`.
public enum DrivingEventSeverity: String, Codable, CaseIterable, Sendable {
    case moderate, harsh, severe

    public var title: String {
        switch self {
        case .moderate: "Moderate"
        case .harsh: "Harsh"
        case .severe: "Severe"
        }
    }

    /// Ordered worst-first, which is the order the list shows them in.
    public var rank: Int {
        switch self {
        case .severe: 0
        case .harsh: 1
        case .moderate: 2
        }
    }
}

/// One moment the car was braked or accelerated hard.
public struct DrivingEvent: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var kind: DrivingEventKind
    public var severity: DrivingEventSeverity
    public var startTime: TimeInterval
    public var endTime: TimeInterval
    /// The hardest instant inside the event — what the clip is centred on.
    public var peakTime: TimeInterval
    /// Signed fore/aft acceleration in g at the peak. Negative when braking.
    public var peakLongitudinalG: Double
    public var speedMphAtStart: Double
    public var speedMphAtEnd: Double
    public var point: GeoPoint
    public var headingDegrees: Double
    /// The clip cut out of the drive footage, if the camera was running. Nil
    /// when the event happened with the app backgrounded, which is exactly when
    /// iOS has suspended capture — the pin is still worth having.
    public var clipFileName: String?

    public init(
        id: String,
        kind: DrivingEventKind,
        severity: DrivingEventSeverity,
        startTime: TimeInterval,
        endTime: TimeInterval,
        peakTime: TimeInterval,
        peakLongitudinalG: Double,
        speedMphAtStart: Double,
        speedMphAtEnd: Double,
        point: GeoPoint,
        headingDegrees: Double,
        clipFileName: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.severity = severity
        self.startTime = startTime
        self.endTime = endTime
        self.peakTime = peakTime
        self.peakLongitudinalG = peakLongitudinalG
        self.speedMphAtStart = speedMphAtStart
        self.speedMphAtEnd = speedMphAtEnd
        self.point = point
        self.headingDegrees = headingDegrees
        self.clipFileName = clipFileName
    }

    public var durationSeconds: TimeInterval { endTime - startTime }

    /// Unsigned magnitude, which is what a reader wants to see.
    public var peakG: Double { abs(peakLongitudinalG) }

    /// How much speed the event actually shed or gained, per GPS.
    public var speedChangeMph: Double { speedMphAtEnd - speedMphAtStart }
}

/// Finds harsh braking and harsh acceleration from a drive's motion and GPS.
///
/// **This is a driving-behaviour proxy, not a crash detector.** It says "the car
/// was slowed or sped up hard here, and here is fifteen seconds of what that
/// looked like". The thresholds are the published telematics conventions, not a
/// calibration against this vehicle or this mount.
///
/// Two things keep it honest, and both matter more than the threshold itself:
/// the accelerometer has to agree with the GPS that speed genuinely changed,
/// and the fore/aft component has to dominate the lateral one. Without the
/// first, a phone shifting in its cradle reads as an emergency stop; without
/// the second, every brisk corner does.
public enum DrivingEventAnalyzer {

    public struct Tuning: Hashable, Sendable {
        /// Width of the centred moving average over the fore/aft channel.
        public var smoothingSeconds: TimeInterval
        /// Deceleration at or beyond which braking counts, in g.
        public var brakingThresholdG: Double
        /// Acceleration at or beyond which a launch counts, in g. Lower than
        /// the braking figure because no engine pushes as hard as brakes pull.
        public var accelerationThresholdG: Double
        /// Multiple of the threshold at which an event is Severe; halfway
        /// between one and this is Harsh.
        public var severeMultiplier: Double
        /// How long the threshold must be held. A pothole is a fifty
        /// millisecond spike and must not read as a stop.
        public var minimumDurationSeconds: TimeInterval
        /// Below this the car is parking, not driving.
        public var minimumSpeedMph: Double
        /// One event per incident. Also what stops two clips overlapping.
        public var cooldownSeconds: TimeInterval
        /// Reject when lateral acceleration is this fraction of the fore/aft
        /// one or more — that is a corner, whatever the fore/aft channel says.
        public var maximumLateralRatio: Double
        /// GPS has to agree the car changed speed by at least this much.
        public var minimumSpeedChangeMph: Double
        /// How far either side of the event the speed change is measured, to
        /// cover the lag of a 1 Hz fix against a 50 Hz accelerometer.
        public var speedWindowPadSeconds: TimeInterval

        public init(
            smoothingSeconds: TimeInterval = 0.4,
            brakingThresholdG: Double = 0.35,
            accelerationThresholdG: Double = 0.28,
            severeMultiplier: Double = 1.7,
            minimumDurationSeconds: TimeInterval = 0.35,
            minimumSpeedMph: Double = 5,
            cooldownSeconds: TimeInterval = 8,
            maximumLateralRatio: Double = 0.8,
            minimumSpeedChangeMph: Double = 4,
            speedWindowPadSeconds: TimeInterval = 1.0
        ) {
            self.smoothingSeconds = smoothingSeconds
            self.brakingThresholdG = brakingThresholdG
            self.accelerationThresholdG = accelerationThresholdG
            self.severeMultiplier = severeMultiplier
            self.minimumDurationSeconds = minimumDurationSeconds
            self.minimumSpeedMph = minimumSpeedMph
            self.cooldownSeconds = cooldownSeconds
            self.maximumLateralRatio = maximumLateralRatio
            self.minimumSpeedChangeMph = minimumSpeedChangeMph
            self.speedWindowPadSeconds = speedWindowPadSeconds
        }

        public static let `default` = Tuning()

        public func threshold(for kind: DrivingEventKind) -> Double {
            switch kind {
            case .harshBraking: brakingThresholdG
            case .harshAcceleration: accelerationThresholdG
            }
        }

        /// The Settings sensitivity control, as a multiplier on both thresholds.
        /// Lower threshold means more sensitive, so the multiplier is inverted
        /// relative to what "high sensitivity" suggests — the same convention
        /// `PavementAnalyzer.Tuning.scaled(by:)` uses.
        public func scaled(by multiplier: Double) -> Tuning {
            var copy = self
            copy.brakingThresholdG *= multiplier
            copy.accelerationThresholdG *= multiplier
            copy.minimumSpeedChangeMph *= multiplier
            return copy
        }
    }

    /// How long a clip is, and therefore how far either side of the peak the
    /// footage has to reach. The extractor reads these rather than inventing
    /// its own numbers.
    public static let clipSeconds: TimeInterval = 15
    public static var clipLeadSeconds: TimeInterval { clipSeconds / 2 }

    // MARK: - Frames

    /// Resolve a world-frame horizontal acceleration into the vehicle's own axes.
    ///
    /// The phone's orientation is already gone by this point: the capture side
    /// rotated the reading into a north/east world frame, so all that is left is
    /// to turn it by the direction the car was pointing. A course of 0° is due
    /// north, 90° due east, which is the compass convention the GPS track uses.
    ///
    /// `longitudinal` is positive forward, so braking is negative. `lateral` is
    /// positive to the driver's right.
    public static func vehicleFrame(
        northG: Double, eastG: Double, courseDegrees: Double
    ) -> (longitudinal: Double, lateral: Double) {
        let radians = courseDegrees * .pi / 180
        let cosine = cos(radians)
        let sine = sin(radians)
        return (
            longitudinal: northG * cosine + eastG * sine,
            lateral: -northG * sine + eastG * cosine
        )
    }

    /// Interpolated compass course in degrees at an instant.
    ///
    /// Derived from the track's own geometry rather than a heading field,
    /// because `TrackPoint` carries no heading. A pair of fixes that did not
    /// move has no course, so the last known one is carried forward — standing
    /// at a light does not change which way the car is pointing.
    public static func course(at timestamp: TimeInterval, in track: [TrackPoint]) -> Double? {
        let courses = segmentCourses(of: track)
        guard !courses.isEmpty else { return nil }
        if timestamp <= courses[0].start { return courses[0].course }
        for segment in courses where timestamp <= segment.end { return segment.course }
        return courses[courses.count - 1].course
    }

    private struct Segment {
        var start: TimeInterval
        var end: TimeInterval
        var course: Double
    }

    /// One course per track segment, with the gaps filled in.
    ///
    /// Filled forwards from the last segment that actually moved, then
    /// backwards for a drive that began stationary, so every segment ends up
    /// with a course as long as the car moved at all.
    private static func segmentCourses(of track: [TrackPoint]) -> [Segment] {
        guard track.count > 1 else { return [] }

        var raw: [(start: TimeInterval, end: TimeInterval, course: Double?)] = []
        for index in 1..<track.count {
            let before = track[index - 1]
            let after = track[index]
            // A foot of separation is enough to have a direction; below that the
            // fix noise is larger than the movement.
            let course = before.point.distanceFeet(to: after.point) > 1
                ? Geo.courseDegrees(
                    before.point.latitude, before.point.longitude,
                    after.point.latitude, after.point.longitude
                )
                : nil
            raw.append((before.timestamp, after.timestamp, course))
        }

        var carried: Double?
        for index in raw.indices {
            if let course = raw[index].course {
                carried = course
            } else {
                raw[index].course = carried
            }
        }
        carried = nil
        for index in raw.indices.reversed() {
            if let course = raw[index].course {
                carried = course
            } else {
                raw[index].course = carried
            }
        }

        return raw.compactMap { entry in
            entry.course.map { Segment(start: entry.start, end: entry.end, course: $0) }
        }
    }

    // MARK: - Detection

    /// One sample, turned into the two numbers detection actually reads.
    private struct Resolved {
        var timestamp: TimeInterval
        var longitudinal: Double
        var lateral: Double
        var course: Double
    }

    public static func events(
        motion: [MotionSample],
        track: [TrackPoint],
        tuning: Tuning = .default
    ) -> [DrivingEvent] {
        guard motion.count > 1, track.count > 1 else { return [] }

        let sorted = motion.sorted { $0.timestamp < $1.timestamp }
        let resolved = resolve(sorted, track: track)
        guard resolved.count > 1 else { return [] }

        let smoothed = smooth(resolved, seconds: tuning.smoothingSeconds)

        var events: [DrivingEvent] = []
        var run: [Resolved] = []
        var runKind: DrivingEventKind?
        var lastAcceptedPeak: TimeInterval = -.greatestFiniteMagnitude

        func flush() {
            defer {
                run = []
                runKind = nil
            }
            guard let kind = runKind,
                  let event = build(run, kind: kind, track: track, tuning: tuning)
            else { return }
            // One event per incident. Deliberately shared between the two kinds:
            // braking to a stop and pulling away again is one thing that
            // happened, and two clips of it would be the same fifteen seconds
            // twice over.
            guard event.peakTime - lastAcceptedPeak >= tuning.cooldownSeconds else { return }
            lastAcceptedPeak = event.peakTime
            events.append(event)
        }

        for sample in smoothed {
            let kind: DrivingEventKind?
            if sample.longitudinal <= -tuning.brakingThresholdG {
                kind = .harshBraking
            } else if sample.longitudinal >= tuning.accelerationThresholdG {
                kind = .harshAcceleration
            } else {
                kind = nil
            }

            if let kind {
                // A swing straight from braking into acceleration without
                // passing through the quiet band is two separate events.
                if runKind != nil && runKind != kind { flush() }
                runKind = kind
                run.append(sample)
            } else {
                flush()
            }
        }
        flush()

        return events
    }

    // MARK: - Stages

    private static func resolve(_ motion: [MotionSample], track: [TrackPoint]) -> [Resolved] {
        let courses = segmentCourses(of: track)
        guard !courses.isEmpty else { return [] }

        var resolved: [Resolved] = []
        resolved.reserveCapacity(motion.count)
        var index = 0

        for sample in motion {
            // Drives recorded before the horizontal channels existed carry only
            // the vertical scalar. Skipping them is what makes an old drive
            // produce no events rather than nonsense ones.
            guard let horizontal = sample.horizontalG else { continue }

            while index < courses.count - 1, courses[index].end < sample.timestamp {
                index += 1
            }
            let course = courses[index].course
            let frame = vehicleFrame(
                northG: horizontal.north, eastG: horizontal.east, courseDegrees: course
            )
            resolved.append(
                Resolved(
                    timestamp: sample.timestamp,
                    longitudinal: frame.longitudinal,
                    lateral: frame.lateral,
                    course: course
                )
            )
        }

        return resolved
    }

    /// Centred moving average over the fore/aft channel.
    ///
    /// Only the fore/aft channel is smoothed. The lateral one is used as a
    /// ratio against it and wants the same treatment, so it gets it too; the
    /// course is carried through untouched.
    private static func smooth(_ resolved: [Resolved], seconds: TimeInterval) -> [Resolved] {
        guard seconds > 0, resolved.count > 2 else { return resolved }

        let half = seconds / 2
        var smoothed = resolved
        var low = 0
        var high = 0
        var sumLongitudinal = 0.0
        var sumLateral = 0.0

        for index in resolved.indices {
            let centre = resolved[index].timestamp
            while high < resolved.count, resolved[high].timestamp <= centre + half {
                sumLongitudinal += resolved[high].longitudinal
                sumLateral += resolved[high].lateral
                high += 1
            }
            while low < high, resolved[low].timestamp < centre - half {
                sumLongitudinal -= resolved[low].longitudinal
                sumLateral -= resolved[low].lateral
                low += 1
            }
            let count = Double(high - low)
            guard count > 0 else { continue }
            smoothed[index].longitudinal = sumLongitudinal / count
            smoothed[index].lateral = sumLateral / count
        }

        return smoothed
    }

    private static func build(
        _ run: [Resolved], kind: DrivingEventKind, track: [TrackPoint], tuning: Tuning
    ) -> DrivingEvent? {
        guard let first = run.first, let last = run.last else { return nil }

        let duration = last.timestamp - first.timestamp
        guard duration >= tuning.minimumDurationSeconds else { return nil }

        guard let peak = run.max(by: { abs($0.longitudinal) < abs($1.longitudinal) })
        else { return nil }

        // A corner throws the phone sideways harder than the car is slowing, and
        // the fore/aft channel picks up enough of it to cross the threshold.
        guard abs(peak.lateral) < tuning.maximumLateralRatio * abs(peak.longitudinal)
        else { return nil }

        let pad = tuning.speedWindowPadSeconds
        let speedBefore = PavementAnalyzer.speed(at: first.timestamp - pad, in: track)
            * Geo.msToMph
        let speedAfter = PavementAnalyzer.speed(at: last.timestamp + pad, in: track)
            * Geo.msToMph

        guard max(speedBefore, speedAfter) >= tuning.minimumSpeedMph else { return nil }

        // The check that carries the most weight: the accelerometer says the car
        // was slowed hard, so the GPS had better show it losing speed. This is
        // what a phone knocked in its cradle cannot fake.
        let change = (speedAfter - speedBefore) * kind.sign
        guard change >= tuning.minimumSpeedChangeMph else { return nil }

        guard let point = SightingEngine.location(at: peak.timestamp, in: track)
        else { return nil }

        let ratio = abs(peak.longitudinal) / tuning.threshold(for: kind)
        let severity: DrivingEventSeverity
        if ratio >= tuning.severeMultiplier {
            severity = .severe
        } else if ratio >= (1 + tuning.severeMultiplier) / 2 {
            severity = .harsh
        } else {
            severity = .moderate
        }

        return DrivingEvent(
            id: "\(kind.rawValue)-" + String(format: "%.3f", first.timestamp),
            kind: kind,
            severity: severity,
            startTime: first.timestamp,
            endTime: last.timestamp,
            peakTime: peak.timestamp,
            peakLongitudinalG: peak.longitudinal,
            speedMphAtStart: speedBefore,
            speedMphAtEnd: speedAfter,
            point: point,
            headingDegrees: peak.course
        )
    }
}
