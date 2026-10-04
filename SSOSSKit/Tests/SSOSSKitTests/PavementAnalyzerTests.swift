//
//  PavementAnalyzerTests.swift
//  SSOSSKitTests
//

import Foundation
import Testing
@testable import SSOSSKit

@Suite("Pavement roughness")
struct PavementAnalyzerTests {

    /// A straight run north at a constant speed, one GPS point a second.
    static func track(
        seconds: Int, speedMph: Double, start: TimeInterval = 1_000
    ) -> [TrackPoint] {
        let speedMps = speedMph / Geo.msToMph
        var points: [TrackPoint] = []
        var location = GeoPoint(latitude: 37.9, longitude: -122.06)

        for index in 0..<seconds {
            points.append(
                TrackPoint(
                    index: index,
                    timestamp: start + Double(index),
                    point: location,
                    speedMps: speedMps
                )
            )
            location = Geo.destination(from: location, bearingDegrees: 0, meters: speedMps)
        }
        return points
    }

    /// Vertical acceleration at 50 Hz. `rough` names the seconds that shake.
    static func motion(
        seconds: Int,
        start: TimeInterval = 1_000,
        smoothG: Double = 0.01,
        roughG: Double = 0.30,
        rough: Range<Int> = 0..<0
    ) -> [MotionSample] {
        var samples: [MotionSample] = []
        let rate = 50.0

        for tick in 0..<(seconds * Int(rate)) {
            let time = start + Double(tick) / rate
            let second = tick / Int(rate)
            let amplitude = rough.contains(second) ? roughG : smoothG
            // Alternating sign, so the mean is zero and only the RMS carries
            // the shaking — which is what the analyzer reads.
            samples.append(
                MotionSample(
                    timestamp: time, verticalG: tick.isMultiple(of: 2) ? amplitude : -amplitude
                )
            )
        }
        return samples
    }

    @Test("a smooth road produces nothing")
    func smoothRoadIsQuiet() {
        let segments = PavementAnalyzer.segments(
            motion: Self.motion(seconds: 30),
            track: Self.track(seconds: 30, speedMph: 35)
        )
        #expect(segments.isEmpty)
    }

    @Test("a rough patch produces one segment, peaking inside it")
    func roughPatchIsFound() {
        let start: TimeInterval = 1_000
        let segments = PavementAnalyzer.segments(
            motion: Self.motion(seconds: 30, start: start, rough: 10..<15),
            track: Self.track(seconds: 30, speedMph: 35, start: start)
        )

        #expect(segments.count == 1)
        let segment = try! #require(segments.first)

        // The peak has to land in the patch, not merely near it — that is what
        // decides which frame gets pulled.
        #expect(segment.peakTime >= start + 10)
        #expect(segment.peakTime < start + 15)
        #expect(segment.severity == .severe)
        #expect(segment.lengthFeet > 0)
    }

    @Test("the same road reads the same at 25 and 50 mph")
    func speedIsNormalisedAway() {
        let start: TimeInterval = 1_000
        let reference = 35.0

        // Driving the *same* surface faster shakes the car harder, so a fixed
        // amplitude at both speeds would be two different roads. The analyzer
        // models that response as linear in speed (see `fold`), so the honest
        // way to test the normalisation is to feed it data that follows the
        // model and check the speed falls back out.
        func roughness(at speedMph: Double) -> Double {
            let segments = PavementAnalyzer.segments(
                motion: Self.motion(
                    seconds: 30, start: start,
                    smoothG: 0.01 * speedMph / reference,
                    roughG: 0.30 * speedMph / reference,
                    rough: 10..<15
                ),
                track: Self.track(seconds: 30, speedMph: speedMph, start: start)
            )
            return segments.first?.roughness ?? 0
        }

        // Drop the speed term from `fold` and these differ by the speed ratio.
        let slow = roughness(at: 25)
        let fast = roughness(at: 50)
        #expect(slow > 0 && fast > 0, "premise: both speeds find the patch")
        #expect(abs(slow - fast) / slow < 0.05)
    }

    @Test("a single rough second is not a segment")
    func oneWindowIsNoise() {
        let segments = PavementAnalyzer.segments(
            motion: Self.motion(seconds: 30, rough: 10..<11),
            track: Self.track(seconds: 30, speedMph: 35)
        )
        // A lone spike is a kerb, a driveway lip or a knock, not failing road.
        #expect(segments.isEmpty)
    }

    @Test("nothing is flagged below the minimum speed")
    func crawlingIsIgnored() {
        let segments = PavementAnalyzer.segments(
            motion: Self.motion(seconds: 30, rough: 5..<25),
            track: Self.track(seconds: 30, speedMph: 4)
        )
        #expect(segments.isEmpty)
    }

    @Test("sensitivity moves the threshold")
    func sensitivityChangesWhatIsFound() {
        let motion = Self.motion(seconds: 30, roughG: 0.10, rough: 10..<15)
        let track = Self.track(seconds: 30, speedMph: 35)

        let strict = PavementAnalyzer.segments(
            motion: motion, track: track, tuning: .default.scaled(by: 2.0)
        )
        let loose = PavementAnalyzer.segments(
            motion: motion, track: track, tuning: .default.scaled(by: 0.5)
        )
        #expect(loose.count >= strict.count)
        #expect(!loose.isEmpty, "premise: the loose setting finds the patch")
    }

    // MARK: - Framing

    @Test("the frame is taken a fixed distance short of the defect")
    func lookAheadIsADistance() {
        let start: TimeInterval = 1_000
        // 50 ft/s is a shade under 35 mph.
        let track = Self.track(seconds: 30, speedMph: 50 * Geo.ftpsToMph, start: start)
        let segments = PavementAnalyzer.segments(
            motion: Self.motion(seconds: 30, start: start, rough: 10..<15), track: track
        )
        let segment = try! #require(segments.first)

        let capture = PavementAnalyzer.captureTime(
            for: segment, in: track, lookAheadFeet: 75
        )
        // 75 ft at 50 ft/s is 1.5 s of lead.
        #expect(abs((segment.peakTime - capture) - 1.5) < 0.05)
    }

    @Test("a faster drive gets a shorter lead for the same distance")
    func leadShrinksWithSpeed() {
        let start: TimeInterval = 1_000

        func lead(atFtps ftps: Double) -> TimeInterval {
            let track = Self.track(seconds: 30, speedMph: ftps * Geo.ftpsToMph, start: start)
            let segments = PavementAnalyzer.segments(
                motion: Self.motion(seconds: 30, start: start, rough: 10..<15), track: track
            )
            guard let segment = segments.first else { return 0 }
            return segment.peakTime
                - PavementAnalyzer.captureTime(for: segment, in: track, lookAheadFeet: 75)
        }

        // The point of a distance rather than a fixed two seconds: the pavement
        // is the same size in the photo either way.
        #expect(lead(atFtps: 40) > lead(atFtps: 80))
    }

    @Test("a stationary vehicle cannot produce an unbounded lead")
    func stoppedIsClamped() {
        let track = Self.track(seconds: 10, speedMph: 0)
        let segment = RoughSegment(
            id: "x", startTime: 1_002, endTime: 1_004, peakTime: 1_003,
            peakVerticalG: 0.4, roughness: 0.3, severity: .severe,
            startPoint: track[0].point, endPoint: track[1].point, peakPoint: track[1].point,
            lengthFeet: 0, speedMphAtPeak: 0
        )
        let capture = PavementAnalyzer.captureTime(
            for: segment, in: track, lookAheadFeet: 75
        )
        // 75 ft divided by nothing is not a time.
        #expect(
            abs((segment.peakTime - capture) - PavementAnalyzer.minimumLeadSeconds) < 0.001
        )
    }
}
