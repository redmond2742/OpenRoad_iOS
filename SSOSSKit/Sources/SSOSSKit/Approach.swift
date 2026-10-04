//
//  Approach.swift
//  SSOSSKit
//
//  Ported from ssoss/core/approach.py.
//
//  Deciding which static objects a vehicle is approaching, and when.
//

import Foundation

/// A static object reduced to what the nearby-object search needs.
///
/// `bearings` holds the four approach bearings for an intersection, or nil for
/// a single-direction object such as a sign. `radiusFeet` is how close the
/// vehicle must be before the object is worth considering.
public struct SearchTarget: Sendable {
    public var objectID: Int
    public var latitude: Double
    public var longitude: Double
    public var radiusFeet: Double
    public var bearings: [Double]?

    public init(
        objectID: Int,
        latitude: Double,
        longitude: Double,
        radiusFeet: Double,
        bearings: [Double]? = nil
    ) {
        self.objectID = objectID
        self.latitude = latitude
        self.longitude = longitude
        self.radiusFeet = radiusFeet
        self.bearings = bearings
    }
}

/// A target near enough to be worth testing, with the leg being approached.
public struct Candidate: Hashable, Sendable {
    public var objectID: Int
    public var distanceFeet: Double
    public var isApproaching: Bool
    public var leg: Int?
}

public enum Approach {

    /// How far a vehicle's course may differ from a one-sided target's own
    /// bearing and still count as approaching it, in degrees.
    ///
    /// Wide enough for a curve, a lane change or an averaged bearing that is a
    /// few degrees off, and nowhere near wide enough to admit the opposite
    /// direction — which is the whole point. Traffic running the other way is
    /// 180 degrees off and lands on the far kerb.
    public static let directionalToleranceDegrees: Double = 75

    /// Targets within range of `current`, nearest first, closing ones first.
    ///
    /// `previous` is the preceding recorded position; it supplies both the
    /// vehicle's heading and the test for whether it is closing on the target.
    /// Without one — at the very first point of a track — nothing counts as
    /// being approached.
    ///
    /// The range test uses the cheap spherical distance: it only has to decide
    /// what to look at more carefully.
    public static func findCandidates(
        current: GeoPoint,
        previous: GeoPoint?,
        targets: [SearchTarget]
    ) -> [Candidate] {
        let heading = previous.map {
            Geo.courseDegrees($0.latitude, $0.longitude, current.latitude, current.longitude)
        }

        var candidates: [Candidate] = []
        for target in targets {
            let distance = Geo.haversineFeet(
                current.latitude, current.longitude, target.latitude, target.longitude
            )
            guard distance <= target.radiusFeet else { continue }

            let leg = target.bearings.map { nearestLeg(heading: heading, bearings: $0) }

            // A target with one recorded bearing is one side of one road — a bus
            // stop, or a sign facing traffic that arrives from a particular
            // direction. `nearestLeg` picks the nearest of the legs that exist,
            // and where only one exists it is always the nearest one, so before
            // this a stop matched a vehicle driving *away* from it just as
            // readily as one driving towards it, and photographed the far kerb
            // from across the street. An intersection with four legs is left
            // alone: choosing between four is already a real choice.
            if let bearings = target.bearings, let leg, isOneSided(bearings),
               Geo.bearingDifference(heading ?? 0, bearings[leg])
                > directionalToleranceDegrees {
                continue
            }

            let targetPoint = GeoPoint(latitude: target.latitude, longitude: target.longitude)
            candidates.append(
                Candidate(
                    objectID: target.objectID,
                    distanceFeet: distance,
                    isApproaching: isApproaching(
                        current: current, previous: previous, target: targetPoint
                    ),
                    leg: leg
                )
            )
        }

        // Nearest first, then closing targets ahead of receding ones. The
        // Python relies on a stable sort for exactly this, so the distance
        // order survives within each group.
        candidates.sort { $0.distanceFeet < $1.distanceFeet }
        let closing = candidates.filter(\.isApproaching)
        return closing
    }

    /// Whether a target stands for one direction of travel rather than for a
    /// junction approachable from several.
    ///
    /// A single finite bearing is the marker: GTSS fills every leg of an
    /// intersection, GBFS fills all four with the cardinal directions because a
    /// docking station reads the same from any of them, and the sources that
    /// mean one direction — a GTFS stop, a CSV asset — leave the other three
    /// `nan`.
    public static func isOneSided(_ bearings: [Double]) -> Bool {
        bearings.filter(\.isFinite).count == 1
    }

    /// True when the vehicle got closer to `target` on this step.
    public static func isApproaching(
        current: GeoPoint, previous: GeoPoint?, target: GeoPoint
    ) -> Bool {
        guard let previous else { return false }
        return current.distanceFeet(to: target) < previous.distanceFeet(to: target)
    }

    /// Which approach leg a vehicle on `heading` is travelling.
    ///
    /// Matched against the legs' recorded bearings rather than against compass
    /// quadrants, so a rotated intersection resolves correctly. A vehicle with
    /// no heading yet is treated as heading due north, which is what the Python
    /// `GPXPoint.get_bearing` returns there.
    /// A bearing of `nan` marks a leg that does not exist, and is skipped.
    ///
    /// GTSS fills unclaimed legs with their cardinal bearing, which keeps the
    /// Python parity behaviour, so this only affects sources that opt in — a
    /// CSV asset has exactly one real approach and the other three slots must
    /// never win. Filling them with 0 instead made every asset detectable as a
    /// northbound approach, which is how a sign on a road running at 340
    /// degrees ended up reported as eastbound with no capture distance.
    public static func nearestLeg(heading: Double?, bearings: [Double]) -> Int {
        let course = heading ?? 0
        var best = 0
        var bestDifference = Double.infinity
        for (index, bearing) in bearings.enumerated() where bearing.isFinite {
            let difference = Geo.bearingDifference(course, bearing)
            if difference < bestDifference {
                bestDifference = difference
                best = index
            }
        }
        return best
    }

    /// True when a threshold is crossed between the middle and last distance.
    ///
    /// Three consecutive distances to the same object. The sighting belongs to
    /// this point when the previous and current ones are still short of the
    /// required sight distance and the next one has passed it:
    ///
    ///     --d0------d1----[sight distance]----d2------> intersection
    ///
    /// `d2` is nil at the last point of a track, where there is no next
    /// position to measure. That answers false: the crossing has not been
    /// observed, so it cannot be reported.
    ///
    /// nil is not interchangeable with 0 here. Zero is a real distance — the
    /// vehicle standing on the object — and satisfies `d2 <= threshold` for any
    /// threshold, so passing it for a missing point makes this return true for
    /// every object still ahead, however far away. That was a real bug in the
    /// Python, and the Optional is what prevents it recurring here.
    public static func threePointCrossing(
        _ d0: Double, _ d1: Double, _ d2: Double?, threshold: Double
    ) -> Bool {
        guard let d2 else { return false }
        return d0 >= threshold && d1 >= threshold && d2 <= threshold
    }

    /// Average acceleration between two points, ft/s².
    public static func accelerationFtps2(
        speedFtps: Double, nextSpeedFtps: Double, seconds: Double
    ) -> Double {
        guard seconds != 0 else { return 0 }
        return (nextSpeedFtps - speedFtps) / seconds
    }

    /// Seconds until the vehicle closes `distanceFeet`, allowing for acceleration.
    ///
    /// Constant acceleration over the step, so `d = v*t + a*t²/2`. Solving for
    /// t and keeping the root reached first:
    ///
    ///     t = (-v + sqrt(v² + 2*a*d)) / a
    ///
    /// That root is right in both directions: accelerating shortens the time,
    /// decelerating lengthens it. It also handles a distance the vehicle has
    /// already passed — a negative `distanceFeet` gives a negative t, meaning
    /// the sight distance was reached shortly *before* this point, which the
    /// caller applies as an offset.
    ///
    /// Two cases have no such root. With no acceleration it reduces to `d / v`.
    /// With enough deceleration the vehicle stops before covering the distance
    /// (`v² + 2ad` negative) and never arrives; there the constant-speed
    /// estimate is used rather than reporting no sighting at all, since the
    /// acceleration measured across one GPS sample is rarely sustained.
    public static func timeToCloseDistance(
        distanceFeet: Double, speedFtps: Double, acceleration: Double
    ) -> Double {
        if acceleration == 0 {
            return speedFtps > 0 ? distanceFeet / speedFtps : 0
        }

        let discriminant = speedFtps * speedFtps + 2 * acceleration * distanceFeet
        guard discriminant >= 0 else {
            return speedFtps > 0 ? distanceFeet / speedFtps : 0
        }

        return (-speedFtps + discriminant.squareRoot()) / acceleration
    }
}
