//
//  PavementAnalyzer.swift
//  SSOSSKit
//

import Foundation

/// One acceleration reading, in g, at a wall-clock instant.
///
/// "Vertical" is the projection of the device's gravity-removed acceleration
/// onto its live gravity vector, so the value means the same thing however the
/// phone is mounted. That projection happens at capture time; by the time a
/// sample reaches here it is already orientation-independent.
///
/// `northG` and `eastG` are the same acceleration resolved into the horizontal
/// plane of a world frame, which is what makes braking and acceleration
/// recoverable: projecting them onto the vehicle's course gives the fore/aft
/// component, and the phone's own orientation has already been rotated out.
/// They are optional because drives recorded before the app captured them have
/// only the vertical scalar, and those files still have to decode.
public struct MotionSample: Codable, Hashable, Sendable {
    public var timestamp: TimeInterval
    public var verticalG: Double
    /// Acceleration toward true north, in g. Nil on drives recorded before the
    /// horizontal channels existed, or on a device with no usable compass.
    public var northG: Double?
    /// Acceleration toward true east, in g.
    public var eastG: Double?

    public init(
        timestamp: TimeInterval,
        verticalG: Double,
        northG: Double? = nil,
        eastG: Double? = nil
    ) {
        self.timestamp = timestamp
        self.verticalG = verticalG
        self.northG = northG
        self.eastG = eastG
    }

    /// The horizontal pair, when the drive carried one.
    public var horizontalG: (north: Double, east: Double)? {
        guard let northG, let eastG else { return nil }
        return (northG, eastG)
    }

    // MARK: - CSV

    /// One line of `motion.csv`, without its newline.
    ///
    /// Six decimals on the timestamp is microseconds, four on a reading is far
    /// finer than the sensor. A CSV rather than JSON because at 50 Hz the key
    /// names would be most of the file.
    ///
    /// A sample with no horizontal channels writes two fields rather than four
    /// empty ones, so a drive recorded on a phone with no usable compass costs
    /// nothing extra on disk and reads back exactly as it was written.
    public var csvLine: String {
        guard let northG, let eastG else {
            return String(format: "%.6f,%.4f", timestamp, verticalG)
        }
        return String(format: "%.6f,%.4f,%.4f,%.4f", timestamp, verticalG, northG, eastG)
    }

    /// Parse one line of `motion.csv`.
    ///
    /// Accepts both widths. Two fields is a drive recorded before the
    /// horizontal channels existed; four is one recorded after. Anything else
    /// is a torn write at the end of an interrupted journal and is dropped.
    public init?(csvLine: some StringProtocol) {
        let fields = csvLine.split(separator: ",")
        guard fields.count == 2 || fields.count == 4,
              let timestamp = TimeInterval(fields[0]),
              let verticalG = Double(fields[1])
        else { return nil }

        if fields.count == 4 {
            guard let northG = Double(fields[2]), let eastG = Double(fields[3])
            else { return nil }
            self.init(
                timestamp: timestamp, verticalG: verticalG, northG: northG, eastG: eastG
            )
        } else {
            self.init(timestamp: timestamp, verticalG: verticalG)
        }
    }
}

/// How bad a stretch of road is, in three buckets an inspector can act on.
public enum PavementSeverity: String, Codable, CaseIterable, Sendable {
    case mild, moderate, severe

    public var title: String {
        switch self {
        case .mild: "Mild"
        case .moderate: "Moderate"
        case .severe: "Severe"
        }
    }

    /// Ordered worst-first, which is the order the gallery shows them in.
    public var rank: Int {
        switch self {
        case .severe: 0
        case .moderate: 1
        case .mild: 2
        }
    }
}

/// A continuous stretch of road that shook the car.
public struct RoughSegment: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var startTime: TimeInterval
    public var endTime: TimeInterval
    /// The worst instant inside the segment — the one that gets photographed.
    public var peakTime: TimeInterval
    public var peakVerticalG: Double
    /// Speed-normalised roughness score. Comparable between a 25 mph street and
    /// a 50 mph arterial; see `Tuning.referenceSpeedMph`.
    public var roughness: Double
    public var severity: PavementSeverity
    public var startPoint: GeoPoint
    public var endPoint: GeoPoint
    public var peakPoint: GeoPoint
    public var lengthFeet: Double
    public var speedMphAtPeak: Double

    public init(
        id: String,
        startTime: TimeInterval,
        endTime: TimeInterval,
        peakTime: TimeInterval,
        peakVerticalG: Double,
        roughness: Double,
        severity: PavementSeverity,
        startPoint: GeoPoint,
        endPoint: GeoPoint,
        peakPoint: GeoPoint,
        lengthFeet: Double,
        speedMphAtPeak: Double
    ) {
        self.id = id
        self.startTime = startTime
        self.endTime = endTime
        self.peakTime = peakTime
        self.peakVerticalG = peakVerticalG
        self.roughness = roughness
        self.severity = severity
        self.startPoint = startPoint
        self.endPoint = endPoint
        self.peakPoint = peakPoint
        self.lengthFeet = lengthFeet
        self.speedMphAtPeak = speedMphAtPeak
    }

    public var durationSeconds: TimeInterval { endTime - startTime }
}

/// Finds rough stretches of road from vertical acceleration and a GPS track.
///
/// **This is a roughness proxy, not IRI.** It says "the car shook here, and here
/// is a photo of what it was driving over", which is enough to send someone to
/// look. It is not a profilometer and the numbers are not comparable to a
/// surveyed ride-quality index.
public enum PavementAnalyzer {

    public struct Tuning: Hashable, Sendable {
        /// Seconds of samples folded into one roughness figure.
        public var windowSeconds: TimeInterval
        /// Windows slower than this are ignored entirely.
        public var minimumSpeedMph: Double
        /// Normalised RMS above this counts as rough.
        public var threshold: Double
        /// Consecutive rough windows needed before a segment is reported.
        public var minimumWindows: Int
        /// The speed roughness is scaled toward.
        public var referenceSpeedMph: Double
        /// Score at or above which a segment is Severe; half of it is Moderate.
        public var severeRoughness: Double

        public init(
            windowSeconds: TimeInterval = 1.0,
            minimumSpeedMph: Double = 10,
            threshold: Double = 0.08,
            minimumWindows: Int = 2,
            referenceSpeedMph: Double = 35,
            severeRoughness: Double = 0.20
        ) {
            self.windowSeconds = windowSeconds
            self.minimumSpeedMph = minimumSpeedMph
            self.threshold = threshold
            self.minimumWindows = minimumWindows
            self.referenceSpeedMph = referenceSpeedMph
            self.severeRoughness = severeRoughness
        }

        public static let `default` = Tuning()

        /// The Settings sensitivity control, as a multiplier on the threshold.
        /// Lower threshold means more sensitive, so the multiplier is inverted
        /// relative to what "high sensitivity" suggests.
        public func scaled(by multiplier: Double) -> Tuning {
            var copy = self
            copy.threshold *= multiplier
            copy.severeRoughness *= multiplier
            return copy
        }
    }

    /// One window's worth of folded samples.
    private struct Window {
        var start: TimeInterval
        var end: TimeInterval
        var rms: Double
        var peakG: Double
        var peakTime: TimeInterval
        var speedMph: Double
        var normalised: Double
    }

    public static func segments(
        motion: [MotionSample],
        track: [TrackPoint],
        tuning: Tuning = .default
    ) -> [RoughSegment] {
        guard motion.count > 1, track.count > 1 else { return [] }

        let sorted = motion.sorted { $0.timestamp < $1.timestamp }
        let windows = fold(sorted, track: track, tuning: tuning)

        // Merge runs of consecutive rough windows. A window that is rough on its
        // own is far more likely to be a kerb, a driveway lip or the phone being
        // knocked than a stretch of failing pavement, which is why a run has to
        // reach `minimumWindows` before it counts.
        var segments: [RoughSegment] = []
        var run: [Window] = []

        func flush() {
            defer { run = [] }
            guard run.count >= tuning.minimumWindows else { return }
            if let segment = build(run, track: track, tuning: tuning) {
                segments.append(segment)
            }
        }

        for window in windows {
            if window.normalised >= tuning.threshold {
                // A gap in time means the run is not continuous road.
                if let last = run.last, window.start - last.end > tuning.windowSeconds * 1.5 {
                    flush()
                }
                run.append(window)
            } else {
                flush()
            }
        }
        flush()

        return segments.sorted { $0.roughness > $1.roughness }
    }

    // MARK: - Windows

    private static func fold(
        _ motion: [MotionSample], track: [TrackPoint], tuning: Tuning
    ) -> [Window] {
        guard let first = motion.first, let last = motion.last else { return [] }

        var windows: [Window] = []
        var start = first.timestamp
        var index = 0

        while start < last.timestamp {
            let end = start + tuning.windowSeconds
            var sumSquares = 0.0
            var count = 0
            var peakG = 0.0
            var peakTime = start

            while index < motion.count, motion[index].timestamp < end {
                let sample = motion[index]
                sumSquares += sample.verticalG * sample.verticalG
                count += 1
                if abs(sample.verticalG) > abs(peakG) {
                    peakG = sample.verticalG
                    peakTime = sample.timestamp
                }
                index += 1
            }

            defer { start = end }
            guard count > 0 else { continue }

            let speedMph = speed(at: start + tuning.windowSeconds / 2, in: track) * Geo.msToMph
            guard speedMph >= tuning.minimumSpeedMph else { continue }

            let rms = (sumSquares / Double(count)).squareRoot()

            // Roughness rises with speed: the same joint at 50 mph throws the
            // car far harder than at 25. Without this, every arterial reads as
            // failing and every residential street reads as fine.
            //
            // The response is modelled as **linear in speed**. That is an
            // assumption, not a measurement. A rigid body over a fixed profile
            // would go as v², but a suspension filters most of that, and the
            // band that reaches a phone in a cradle sits nearer v. The exponent
            // is the first thing to revisit against instrumented drives; until
            // then the scores are comparable to each other and to nothing else.
            let normalised = rms * (tuning.referenceSpeedMph / speedMph)

            windows.append(
                Window(
                    start: start, end: end, rms: rms, peakG: peakG,
                    peakTime: peakTime, speedMph: speedMph, normalised: normalised
                )
            )
        }

        return windows
    }

    private static func build(
        _ run: [Window], track: [TrackPoint], tuning: Tuning
    ) -> RoughSegment? {
        guard let first = run.first, let last = run.last,
              let peak = run.max(by: { $0.normalised < $1.normalised })
        else { return nil }

        guard let startPoint = SightingEngine.location(at: first.start, in: track),
              let endPoint = SightingEngine.location(at: last.end, in: track),
              let peakPoint = SightingEngine.location(at: peak.peakTime, in: track)
        else { return nil }

        // The segment's score is its worst window, not its mean: a short violent
        // stretch matters more than a long mildly uneven one.
        let roughness = peak.normalised
        let severity: PavementSeverity
        if roughness >= tuning.severeRoughness {
            severity = .severe
        } else if roughness >= tuning.severeRoughness / 2 {
            severity = .moderate
        } else {
            severity = .mild
        }

        return RoughSegment(
            id: String(format: "%.3f", first.start),
            startTime: first.start,
            endTime: last.end,
            peakTime: peak.peakTime,
            peakVerticalG: peak.peakG,
            roughness: roughness,
            severity: severity,
            startPoint: startPoint,
            endPoint: endPoint,
            peakPoint: peakPoint,
            lengthFeet: startPoint.distanceFeet(to: endPoint),
            speedMphAtPeak: peak.speedMph
        )
    }

    // MARK: - Track lookups

    /// Interpolated ground speed in m/s at an instant.
    public static func speed(at timestamp: TimeInterval, in track: [TrackPoint]) -> Double {
        guard let first = track.first, let last = track.last else { return 0 }
        if timestamp <= first.timestamp { return first.speedMps }
        if timestamp >= last.timestamp { return last.speedMps }

        for index in 1..<track.count where track[index].timestamp >= timestamp {
            let before = track[index - 1]
            let after = track[index]
            let span = after.timestamp - before.timestamp
            guard span > 0 else { return before.speedMps }
            let ratio = (timestamp - before.timestamp) / span
            return before.speedMps + (after.speedMps - before.speedMps) * ratio
        }
        return last.speedMps
    }

    // MARK: - Framing

    /// Shortest and longest lead the look-ahead may resolve to.
    public static let minimumLeadSeconds: TimeInterval = 0.4
    public static let maximumLeadSeconds: TimeInterval = 4.0

    /// When to grab the frame that *shows* the rough pavement.
    ///
    /// At `peakTime` the defect is under the car and long out of shot, so the
    /// frame has to come from when the car was still short of it. Expressing the
    /// lead as a distance rather than a fixed number of seconds keeps the road
    /// surface at the same scale in every photo whatever the speed — a fixed two
    /// seconds would frame a crawl and a 55 mph run completely differently.
    public static func captureTime(
        for segment: RoughSegment, in track: [TrackPoint], lookAheadFeet: Double
    ) -> TimeInterval {
        let speedFtps = Geo.metersPerSecondToFeetPerSecond(
            speed(at: segment.peakTime, in: track)
        )
        guard speedFtps > 1 else {
            return segment.peakTime - minimumLeadSeconds
        }
        let lead = min(max(lookAheadFeet / speedFtps, minimumLeadSeconds), maximumLeadSeconds)
        return segment.peakTime - lead
    }
}
