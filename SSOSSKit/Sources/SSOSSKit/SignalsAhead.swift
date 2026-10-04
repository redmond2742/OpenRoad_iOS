//
//  SignalsAhead.swift
//  SSOSSKit
//
//  How much work is left in front of the vehicle.
//
//  A survey drive is only productive while there are signals ahead to
//  photograph. Driving out of the study area looks exactly like driving through
//  the middle of it — same road, same camera running — and the mistake is only
//  visible afterwards, when the drive turns out to have collected nothing. This
//  is the arithmetic behind telling the driver in time to turn.
//

import Foundation

public enum SignalsAhead {

    /// How far off the direction of travel a signal can be and still count as
    /// being ahead, in degrees.
    ///
    /// Wider than the camera's own angle, because this is not about what is in
    /// frame: a signal 50 degrees off the bonnet at a quarter of a mile is one
    /// the road will very likely bend towards and reach. Wide enough to include
    /// what a driver would call "up ahead", narrow enough to exclude the ones
    /// already passed and the ones on the parallel street behind.
    public static let forwardConeDegrees: Double = 60

    /// Signals in front of the vehicle and within reach.
    ///
    /// - Parameters:
    ///   - position: where the vehicle is.
    ///   - headingDegrees: the direction of travel. Without one — a stationary
    ///     vehicle, a fix too poor to give a course — there is no "ahead" to
    ///     count, which is why the caller must resolve it before asking.
    ///   - radiusFeet: how far ahead to look.
    public static func count(
        from position: GeoPoint,
        headingDegrees: Double,
        radiusFeet: Double,
        signals: [IntersectionSpec]
    ) -> Int {
        signals.count { spec in
            let distance = Geo.haversineFeet(
                position.latitude, position.longitude,
                spec.center.latitude, spec.center.longitude
            )
            guard distance <= radiusFeet else { return false }

            let bearing = Geo.courseDegrees(
                position.latitude, position.longitude,
                spec.center.latitude, spec.center.longitude
            )
            return Geo.bearingDifference(headingDegrees, bearing) <= forwardConeDegrees
        }
    }

    /// What is left to photograph on this heading.
    public enum Supply: String, Sendable, CaseIterable {
        /// Enough ahead not to think about it.
        case plenty
        /// Two or three left: worth deciding on the next turn now, while there
        /// is still time to take it.
        case low
        /// One or none. The study area is about to be behind the vehicle, and a
        /// drive that continues collects nothing.
        case ending
    }

    /// Two and three are the warning, because at 35 mph a signal every few
    /// hundred yards is under a minute of notice — enough to choose a turn, and
    /// not so early that the warning is on for most of a drive.
    public static func supply(ahead count: Int) -> Supply {
        switch count {
        case ...1: .ending
        case 2...3: .low
        default: .plenty
        }
    }

    /// The whole question in one call, for a caller that has a fix and a course.
    public static func supply(
        from position: GeoPoint,
        headingDegrees: Double,
        radiusFeet: Double,
        signals: [IntersectionSpec]
    ) -> Supply {
        supply(
            ahead: count(
                from: position, headingDegrees: headingDegrees,
                radiusFeet: radiusFeet, signals: signals
            )
        )
    }
}
