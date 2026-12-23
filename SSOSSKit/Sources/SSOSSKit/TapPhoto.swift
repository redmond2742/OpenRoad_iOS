//
//  TapPhoto.swift
//  SSOSSKit
//

import Foundation

/// Turning a Photo-Tap mark straight into a photograph of the drive it was
/// made on.
///
/// A tap records where the vehicle was when the driver saw something — beside
/// it, or about to pass it. The frame from that instant shows the thing at
/// its closest, often half out of shot; a frame from a little way back along
/// the route shows it ahead, whole. How far back is a setting, the same way a
/// sight-distance photo is taken a set distance short of the stop bar.
///
/// The photo is described with an ordinary `Sighting`, so it is stored, listed,
/// tagged and exported by the same code as every other photo. It is told apart
/// by `objectType`.
public enum TapPhoto {

    /// The `Sighting.objectType` a tap photo carries.
    public static let objectType = "tap"

    /// Tap photos take their object ids from a block no data source reaches,
    /// so a tap can never be mistaken for a row of an imported asset list.
    /// Sources are numbered from block 0 upwards, a million ids apiece.
    public static let objectIDBase = 900_000_000

    public static func isTap(_ sighting: Sighting) -> Bool {
        sighting.objectType == objectType
    }

    /// The tap's number on its drive, counting from 1.
    public static func tapNumber(of sighting: Sighting) -> Int {
        sighting.objectID - objectIDBase
    }

    /// When the vehicle was `distanceBackFeet` short of the tap, measured
    /// along the route it actually drove.
    ///
    /// Walks the track backwards from the tap, so a bend or a turn just
    /// before it is followed rather than cut across. Returns the distance
    /// actually covered alongside the time: a tap made less than that far
    /// into the drive is photographed from the first point recorded, and its
    /// caption should say how far back that really was.
    public static func captureTime(
        for mark: TapMark,
        track: [TrackPoint],
        distanceBackFeet: Double
    ) -> (timestamp: TimeInterval, distanceFeet: Double) {
        guard distanceBackFeet > 0 else { return (mark.timestamp, 0) }

        let earlier = track
            .filter { $0.timestamp < mark.timestamp }
            .sorted { $0.timestamp > $1.timestamp }

        var position = mark.point
        var time = mark.timestamp
        var covered = 0.0

        for point in earlier {
            let step = Geo.haversineFeet(
                position.latitude, position.longitude,
                point.point.latitude, point.point.longitude
            )
            if step > 0, covered + step >= distanceBackFeet {
                let fraction = (distanceBackFeet - covered) / step
                return (time - fraction * (time - point.timestamp), distanceBackFeet)
            }
            covered += step
            position = point.point
            time = point.timestamp
        }
        return (time, covered)
    }

    /// The sighting a tap is photographed and filed under.
    public static func sighting(
        for mark: TapMark,
        track: [TrackPoint],
        distanceBackFeet: Double
    ) -> Sighting {
        let capture = captureTime(for: mark, track: track, distanceBackFeet: distanceBackFeet)
        let feet = capture.distanceFeet.rounded()
        let leg = mark.courseDegrees.map { LegIndex.nearest(to: $0) }
        return Sighting(
            objectID: objectIDBase + mark.index,
            objectType: objectType,
            timestamp: capture.timestamp,
            sightDistanceFeet: feet,
            // The file name. The tap's own instant, not the frame's, keeps it
            // unique on the drive however far back the frame is taken from.
            descriptionText: "Tap-\(mark.index)-\(Int(feet))ft-"
                + String(format: "%.3f", mark.timestamp),
            leg: leg?.rawValue,
            legName: leg?.name,
            streetNames: ["Tap \(mark.index)", ""]
        )
    }

    /// "At the tap", or "150 ft before the tap".
    public static func distancePhrase(feet: Double) -> String {
        feet < 1 ? "At the tap" : "\(Int(feet.rounded())) ft before the tap"
    }
}
