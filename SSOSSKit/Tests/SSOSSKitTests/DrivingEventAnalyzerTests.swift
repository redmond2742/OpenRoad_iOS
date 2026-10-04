//
//  DrivingEventAnalyzerTests.swift
//  SSOSSKitTests
//

import Foundation
import Testing
@testable import SSOSSKit

@Suite("Driving events")
struct DrivingEventAnalyzerTests {

    static let gravity = 9.80665

    /// Fore/aft acceleration at 50 Hz, rotated into the world frame the capture
    /// side writes.
    ///
    /// This is the inverse of `DrivingEventAnalyzer.vehicleFrame`, so a test
    /// states what the *car* did and the analyzer has to recover it through the
    /// rotation — which is the part that would break if the frame convention
    /// were wrong.
    static func motion(
        seconds: Double,
        start: TimeInterval = 1_000,
        bearing: Double = 0,
        withHorizontal: Bool = true,
        longitudinal: (Double) -> Double,
        lateral: (Double) -> Double = { _ in 0 }
    ) -> [MotionSample] {
        let rate = 50.0
        let radians = bearing * .pi / 180
        var samples: [MotionSample] = []

        for tick in 0..<Int(seconds * rate) {
            let offset = Double(tick) / rate
            let fore = longitudinal(offset)
            let side = lateral(offset)
            let north = fore * cos(radians) - side * sin(radians)
            let east = fore * sin(radians) + side * cos(radians)
            samples.append(
                MotionSample(
                    timestamp: start + offset,
                    verticalG: 0.01,
                    northG: withHorizontal ? north : nil,
                    eastG: withHorizontal ? east : nil
                )
            )
        }
        return samples
    }

    /// The speed the accelerometer implies, one figure a second.
    ///
    /// Integrating the same function the motion is built from is what makes the
    /// GPS agree with the accelerometer by construction — so a test that wants
    /// them to *dis*agree has to say so explicitly, rather than getting it by
    /// accident.
    static func speedsMph(
        seconds: Double, initialMph: Double, longitudinal: (Double) -> Double
    ) -> [Double] {
        let rate = 50.0
        var speedMps = initialMph / Geo.msToMph
        var perSecond: [Double] = [initialMph]

        for tick in 1..<Int(seconds * rate) {
            speedMps = max(0, speedMps + longitudinal(Double(tick) / rate) * gravity / rate)
            if tick % Int(rate) == 0 { perSecond.append(speedMps * Geo.msToMph) }
        }
        return perSecond
    }

    /// A straight run on `bearing`, one GPS point a second.
    static func track(
        speedsMph: [Double], start: TimeInterval = 1_000, bearing: Double = 0
    ) -> [TrackPoint] {
        var points: [TrackPoint] = []
        var location = GeoPoint(latitude: 37.9, longitude: -122.06)

        for (index, mph) in speedsMph.enumerated() {
            let speedMps = mph / Geo.msToMph
            points.append(
                TrackPoint(
                    index: index,
                    timestamp: start + Double(index),
                    point: location,
                    speedMps: speedMps
                )
            )
            // Always move a little, even stopped: a pair of identical fixes has
            // no course, and the test is not about that edge.
            location = Geo.destination(
                from: location, bearingDegrees: bearing, meters: max(speedMps, 0.5)
            )
        }
        return points
    }

    /// Motion and track that tell the same story.
    static func drive(
        seconds: Double,
        initialMph: Double = 35,
        bearing: Double = 0,
        start: TimeInterval = 1_000,
        withHorizontal: Bool = true,
        longitudinal: (Double) -> Double,
        lateral: (Double) -> Double = { _ in 0 }
    ) -> (motion: [MotionSample], track: [TrackPoint]) {
        (
            motion: motion(
                seconds: seconds, start: start, bearing: bearing,
                withHorizontal: withHorizontal,
                longitudinal: longitudinal, lateral: lateral
            ),
            track: track(
                speedsMph: speedsMph(
                    seconds: seconds, initialMph: initialMph, longitudinal: longitudinal
                ),
                start: start,
                bearing: bearing
            )
        )
    }

    /// A pulse of `g` between two offsets.
    static func pulse(_ g: Double, _ range: Range<Double>) -> (Double) -> Double {
        { range.contains($0) ? g : 0 }
    }

    // MARK: - The frame

    @Test("a heading of zero leaves north as forward")
    func northboundIsIdentity() {
        let frame = DrivingEventAnalyzer.vehicleFrame(
            northG: -0.5, eastG: 0.1, courseDegrees: 0
        )
        #expect(abs(frame.longitudinal - -0.5) < 1e-9)
        #expect(abs(frame.lateral - 0.1) < 1e-9)
    }

    @Test("driving east, braking shows up as westward acceleration")
    func eastboundRotates() {
        // Heading 90°: slowing down pushes the car back toward the west, so the
        // east component is negative and the fore/aft one has to come out
        // negative too.
        let frame = DrivingEventAnalyzer.vehicleFrame(
            northG: 0, eastG: -0.5, courseDegrees: 90
        )
        #expect(abs(frame.longitudinal - -0.5) < 1e-9)
        #expect(abs(frame.lateral) < 1e-9)
    }

    @Test("a right-hand turn reads as positive lateral")
    func lateralSignIsRightward() {
        // Heading north, thrown toward the east.
        let frame = DrivingEventAnalyzer.vehicleFrame(
            northG: 0, eastG: 0.4, courseDegrees: 0
        )
        #expect(frame.lateral > 0)
    }

    @Test("course comes from the track's own geometry")
    func courseFollowsTheTrack() {
        let eastbound = Self.track(speedsMph: Array(repeating: 35, count: 10), bearing: 90)
        let course = try! #require(DrivingEventAnalyzer.course(at: 1_005, in: eastbound))
        #expect(abs(course - 90) < 1)
    }

    // MARK: - Detection

    @Test("steady cruising produces nothing")
    func cruisingIsQuiet() {
        let drive = Self.drive(seconds: 30) { _ in 0 }
        let events = DrivingEventAnalyzer.events(motion: drive.motion, track: drive.track)
        #expect(events.isEmpty)
    }

    @Test("a hard stop is one braking event, peaking inside it")
    func brakingIsFound() {
        let start: TimeInterval = 1_000
        let drive = Self.drive(
            seconds: 30, start: start, longitudinal: Self.pulse(-0.5, 10.0..<11.5)
        )
        let events = DrivingEventAnalyzer.events(motion: drive.motion, track: drive.track)

        #expect(events.count == 1)
        let event = try! #require(events.first)
        #expect(event.kind == .harshBraking)
        #expect(event.peakTime >= start + 10)
        #expect(event.peakTime < start + 11.5)
        #expect(event.peakLongitudinalG < 0)
        #expect(abs(event.peakG - 0.5) < 0.05)
        // 0.5 g against a 0.35 g floor is 1.43×, inside the Harsh band.
        #expect(event.severity == .harsh)
        // The GPS has to show the speed it actually shed: 0.5 g for 1.5 s.
        #expect(event.speedChangeMph < -14)
    }

    @Test("a violent stop is Severe")
    func hardEnoughIsSevere() {
        let drive = Self.drive(seconds: 30, longitudinal: Self.pulse(-0.65, 10.0..<11.5))
        let event = try! #require(
            DrivingEventAnalyzer.events(motion: drive.motion, track: drive.track).first
        )
        #expect(event.severity == .severe)
    }

    @Test("a hard launch is an acceleration event")
    func accelerationIsFound() {
        let drive = Self.drive(
            seconds: 30, initialMph: 10, longitudinal: Self.pulse(0.35, 10.0..<11.2)
        )
        let events = DrivingEventAnalyzer.events(motion: drive.motion, track: drive.track)

        #expect(events.count == 1)
        let event = try! #require(events.first)
        #expect(event.kind == .harshAcceleration)
        #expect(event.peakLongitudinalG > 0)
        #expect(event.speedChangeMph > 4)
    }

    @Test("the same stop is found whichever way the car is pointing")
    func headingDoesNotMatter() {
        func peak(bearing: Double) -> Double {
            let drive = Self.drive(
                seconds: 30, bearing: bearing, longitudinal: Self.pulse(-0.5, 10.0..<11.5)
            )
            let events = DrivingEventAnalyzer.events(motion: drive.motion, track: drive.track)
            return events.first?.peakG ?? 0
        }

        // The whole point of rotating through the world frame: a phone in a
        // cradle on a southbound street reports the same stop as a northbound
        // one.
        for bearing in [0.0, 90.0, 180.0, 270.0, 35.0] {
            #expect(abs(peak(bearing: bearing) - 0.5) < 0.05, "bearing \(bearing)")
        }
    }

    // MARK: - What must not fire

    @Test("hard cornering is not braking")
    func corneringIsRejected() {
        // A brisk corner does slow the car, and it does put a reading on the
        // fore/aft channel. What separates it is that the sideways force is the
        // larger one.
        let drive = Self.drive(
            seconds: 30,
            longitudinal: Self.pulse(-0.4, 10.0..<11.5),
            lateral: Self.pulse(-0.5, 10.0..<11.5)
        )
        let events = DrivingEventAnalyzer.events(motion: drive.motion, track: drive.track)
        #expect(events.isEmpty)
    }

    @Test("a pothole spike is not a stop")
    func spikeIsRejected() {
        let start: TimeInterval = 1_000
        // One sample of 1.2 g — a joint slap, and shorter than any real brake.
        let motion = Self.motion(seconds: 30, start: start) {
            $0 >= 10.0 && $0 < 10.02 ? -1.2 : 0
        }
        let events = DrivingEventAnalyzer.events(
            motion: motion,
            track: Self.track(
                speedsMph: Array(repeating: 35, count: 30), start: start
            )
        )
        #expect(events.isEmpty)
    }

    @Test("the GPS has to agree the car slowed down")
    func gpsMustCorroborate() {
        let start: TimeInterval = 1_000
        // The accelerometer says emergency stop; the track says the car held 35
        // throughout. That is a phone being knocked, not a stop.
        let motion = Self.motion(
            seconds: 30, start: start, longitudinal: Self.pulse(-0.5, 10.0..<11.5)
        )
        let events = DrivingEventAnalyzer.events(
            motion: motion,
            track: Self.track(speedsMph: Array(repeating: 35, count: 30), start: start)
        )
        #expect(events.isEmpty)
    }

    @Test("nothing is flagged below the minimum speed")
    func parkingIsIgnored() {
        let drive = Self.drive(
            seconds: 30, initialMph: 3, longitudinal: Self.pulse(-0.5, 10.0..<11.5)
        )
        let events = DrivingEventAnalyzer.events(motion: drive.motion, track: drive.track)
        #expect(events.isEmpty)
    }

    @Test("a drive with no horizontal channels produces nothing")
    func olderDrivesAreEmpty() {
        // Every recording made before the capture side stored north/east. It has
        // to come back empty rather than throw or invent events.
        let drive = Self.drive(
            seconds: 30, withHorizontal: false, longitudinal: Self.pulse(-0.5, 10.0..<11.5)
        )
        let events = DrivingEventAnalyzer.events(motion: drive.motion, track: drive.track)
        #expect(events.isEmpty)
    }

    // MARK: - Cooldown and sensitivity

    @Test("two stops close together are one incident")
    func cooldownCollapsesABurst() {
        let drive = Self.drive(seconds: 40) {
            (10.0..<11.5).contains($0) || (14.5..<16.0).contains($0) ? -0.5 : 0
        }
        let events = DrivingEventAnalyzer.events(motion: drive.motion, track: drive.track)
        // Peaks about 4.5 s apart, inside the 8 s cooldown — and their clips
        // would have been the same fifteen seconds twice.
        #expect(events.count == 1)
    }

    @Test("two stops far apart are two incidents")
    func separatedStopsBothCount() {
        let drive = Self.drive(seconds: 45, initialMph: 45) {
            if (10.0..<11.2).contains($0) { return -0.45 }
            // Back up to speed gently between them, well under the launch floor.
            if (14.0..<24.0).contains($0) { return 0.12 }
            if (30.0..<31.2).contains($0) { return -0.45 }
            return 0
        }
        let events = DrivingEventAnalyzer.events(motion: drive.motion, track: drive.track)
        #expect(events.count == 2)
        #expect(events.allSatisfy { $0.kind == .harshBraking })
    }

    @Test("sensitivity moves the threshold")
    func sensitivityChangesWhatIsFound() {
        // 0.30 g sits under the 0.35 g default floor and over a loosened one.
        let drive = Self.drive(seconds: 30, longitudinal: Self.pulse(-0.30, 10.0..<11.8))

        let strict = DrivingEventAnalyzer.events(
            motion: drive.motion, track: drive.track, tuning: .default
        )
        let loose = DrivingEventAnalyzer.events(
            motion: drive.motion, track: drive.track, tuning: .default.scaled(by: 0.65)
        )
        #expect(strict.isEmpty)
        #expect(loose.count == 1)
    }
}

@Suite("Motion samples on disk")
struct MotionSampleCSVTests {

    @Test("a full sample round-trips")
    func fourFieldsRoundTrip() {
        let sample = MotionSample(
            timestamp: 1_700_000_000.123456, verticalG: -0.0312, northG: 0.4501, eastG: -0.2
        )
        let parsed = try! #require(MotionSample(csvLine: sample.csvLine))
        #expect(abs(parsed.timestamp - sample.timestamp) < 1e-5)
        #expect(abs(parsed.verticalG - sample.verticalG) < 1e-4)
        #expect(abs((parsed.northG ?? 0) - 0.4501) < 1e-4)
        #expect(abs((parsed.eastG ?? 0) - -0.2) < 1e-4)
    }

    @Test("a sample with no compass writes two fields, not four empty ones")
    func twoFieldsStayTwoFields() {
        let sample = MotionSample(timestamp: 1_000.5, verticalG: 0.02)
        #expect(sample.csvLine == "1000.500000,0.0200")
        let parsed = try! #require(MotionSample(csvLine: sample.csvLine))
        #expect(parsed.northG == nil)
        #expect(parsed.eastG == nil)
    }

    @Test("a line written by an older build still reads")
    func oldFormatIsAccepted() {
        // Every `motion.csv` on a phone right now looks like this.
        let parsed = try! #require(MotionSample(csvLine: "1000.500000,-0.0312"))
        #expect(abs(parsed.verticalG - -0.0312) < 1e-4)
        #expect(parsed.horizontalG == nil)
    }

    @Test("a torn final line is dropped")
    func partialLinesAreDropped() {
        // What a journal left behind by a phone that died mid-write ends with.
        #expect(MotionSample(csvLine: "1000.5000") == nil)
        #expect(MotionSample(csvLine: "1000.500000,0.0200,0.1") == nil)
        #expect(MotionSample(csvLine: "1000.500000,0.0200,0.1,") == nil)
        #expect(MotionSample(csvLine: "") == nil)
    }
}
