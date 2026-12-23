import Foundation
import Testing
@testable import SSOSSKit

@Suite("Tap photos")
struct TapPhotoTests {

    /// A straight northbound drive: one point a second, 10 m apart.
    private func northbound(points: Int = 30) -> [TrackPoint] {
        (0..<points).map { index in
            TrackPoint(
                index: index,
                timestamp: 1_000 + Double(index),
                point: Geo.destination(
                    from: GeoPoint(latitude: 37.9, longitude: -122.06),
                    bearingDegrees: 0,
                    meters: Double(index) * 10
                ),
                speedMps: 10
            )
        }
    }

    private func mark(on track: [TrackPoint], at index: Int, number: Int = 3) -> TapMark {
        TapMark(
            uniqueID: 42,
            index: number,
            point: track[index].point,
            courseDegrees: 2,
            timestamp: track[index].timestamp
        )
    }

    @Test func zeroDistanceIsTheTapItself() {
        let track = northbound()
        let tap = mark(on: track, at: 20)
        let capture = TapPhoto.captureTime(for: tap, track: track, distanceBackFeet: 0)
        #expect(capture.timestamp == tap.timestamp)
        #expect(capture.distanceFeet == 0)
    }

    @Test func walksBackAlongTheRoute() {
        let track = northbound()
        let tap = mark(on: track, at: 20)
        // 10 m a second is 32.8 ft a second, so 100 ft back is about 3.05 s.
        let capture = TapPhoto.captureTime(for: tap, track: track, distanceBackFeet: 100)
        #expect(abs(capture.distanceFeet - 100) < 0.001)
        #expect(abs((tap.timestamp - capture.timestamp) - 100 / 32.808) < 0.02)
    }

    @Test func clampsToTheStartOfTheDrive() {
        let track = northbound()
        let tap = mark(on: track, at: 2)
        let capture = TapPhoto.captureTime(for: tap, track: track, distanceBackFeet: 300)
        #expect(capture.timestamp == track[0].timestamp)
        #expect(abs(capture.distanceFeet - 65.6) < 0.5)
    }

    @Test func standingStillCoversNoDistance() {
        var track = northbound(points: 10)
        // Parked for five seconds at the last point before the tap.
        let parked = track[9]
        for second in 1...5 {
            track.append(TrackPoint(
                index: 9 + second, timestamp: parked.timestamp + Double(second),
                point: parked.point, speedMps: 0
            ))
        }
        let tap = mark(on: track, at: track.count - 1)
        let capture = TapPhoto.captureTime(for: tap, track: track, distanceBackFeet: 50)
        // The frame is from before the car stopped, not from while it sat.
        #expect(capture.timestamp < parked.timestamp)
        #expect(abs(capture.distanceFeet - 50) < 0.001)
    }

    @Test func sightingIsFiledAsATap() {
        let track = northbound()
        let tap = mark(on: track, at: 20, number: 7)
        let sighting = TapPhoto.sighting(for: tap, track: track, distanceBackFeet: 150)
        #expect(TapPhoto.isTap(sighting))
        #expect(TapPhoto.tapNumber(of: sighting) == 7)
        #expect(sighting.sightDistanceFeet == 150)
        #expect(sighting.legName == "NB")
        #expect(sighting.streetNames.first == "Tap 7")
        #expect(sighting.descriptionText.hasPrefix("Tap-7-150ft-"))
    }

    @Test func distancePhrase() {
        #expect(TapPhoto.distancePhrase(feet: 0) == "At the tap")
        #expect(TapPhoto.distancePhrase(feet: 150) == "150 ft before the tap")
    }
}
