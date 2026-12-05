//
//  Polyline.swift
//  SSOSSKit
//
//  Where a point falls along a chain of points.
//
//  A time space diagram puts distance on one axis, so every GPS fix has to
//  become a single number: how far down the corridor the vehicle was. That is
//  this file. `Geo` knows about one segment at a time; this knows about the
//  chain.
//

import Foundation

/// Where a point landed on a polyline.
public struct PolylineStation: Hashable, Sendable {
    /// Distance in feet from the start of the polyline, measured along it.
    public var stationFeet: Double
    /// How far the point was from the line, in feet. Unsigned.
    public var offsetFeet: Double
    /// Which segment it projected onto, indexed from zero.
    public var segmentIndex: Int

    public init(stationFeet: Double, offsetFeet: Double, segmentIndex: Int) {
        self.stationFeet = stationFeet
        self.offsetFeet = offsetFeet
        self.segmentIndex = segmentIndex
    }
}

public enum Polyline {

    /// Cumulative distance to each vertex. The first is always zero, so the
    /// result has the same count as `points`.
    public static func stations(of points: [GeoPoint]) -> [Double] {
        guard !points.isEmpty else { return [] }

        var result = [0.0]
        result.reserveCapacity(points.count)
        var total = 0.0
        for (previous, next) in zip(points, points.dropFirst()) {
            total += previous.distanceFeet(to: next)
            result.append(total)
        }
        return result
    }

    /// Total length in feet.
    public static func lengthFeet(of points: [GeoPoint]) -> Double {
        stations(of: points).last ?? 0
    }

    /// Project a point onto the chain.
    ///
    /// Segments the point falls *within* are preferred over ones it overshoots,
    /// and among those the one it is closest to wins. When it falls within
    /// none — the point is off the end of the corridor — it clamps to whichever
    /// endpoint is nearer.
    ///
    /// ### Why `near` exists
    ///
    /// A corridor driven for a survey is driven twice: down, a U-turn, and
    /// back. On the return leg every fix is within a few feet of the outbound
    /// line too, so "closest segment" is ambiguous at every single point, and a
    /// trace built without a hint snaps between the two legs and draws
    /// nonsense. Passing the previous fix's station makes the choice continuous
    /// instead: of two equally close candidates, take the one nearer to where
    /// the vehicle just was.
    ///
    /// The bias is a tiebreaker, not an override. A candidate that is genuinely
    /// closer to the line still wins, so a hint that has drifted does not trap
    /// the trace.
    public static func project(
        _ point: GeoPoint, onto points: [GeoPoint], near stationFeet: Double? = nil
    ) -> PolylineStation? {
        guard points.count >= 2 else {
            guard let only = points.first else { return nil }
            return PolylineStation(
                stationFeet: 0, offsetFeet: only.distanceFeet(to: point), segmentIndex: 0
            )
        }

        let vertexStations = stations(of: points)
        var best: PolylineStation?
        var bestScore = Double.infinity
        var bestIsWithin = false

        for index in 0..<(points.count - 1) {
            let start = points[index]
            let end = points[index + 1]
            let length = vertexStations[index + 1] - vertexStations[index]
            guard length > 0 else { continue }

            let along = Geo.alongTrackFeet(start, end, point)
            let within = along >= 0 && along <= length
            let clamped = min(max(along, 0), length)

            // Off the end of a segment, the true distance is to its endpoint,
            // not to the infinite line the segment sits on.
            let offset: Double
            if within {
                offset = Geo.crossTrackFeet(start, end, point)
            } else {
                offset = (along < 0 ? start : end).distanceFeet(to: point)
            }

            let station = vertexStations[index] + clamped
            // A candidate within a segment always beats one that overshot it,
            // however close the overshooting one looks.
            let score = offset + Self.hintPenalty(station: station, near: stationFeet)

            if (within && !bestIsWithin) || (within == bestIsWithin && score < bestScore) {
                best = PolylineStation(
                    stationFeet: station, offsetFeet: offset, segmentIndex: index
                )
                bestScore = score
                bestIsWithin = within
            }
        }

        return best
    }

    /// How much to add to a candidate's distance for being far from where the
    /// vehicle just was.
    ///
    /// Capped, so the hint can break a tie between two legs of a doubled-back
    /// corridor without being able to drag the answer onto a segment that is
    /// plainly wrong.
    private static func hintPenalty(station: Double, near hint: Double?) -> Double {
        guard let hint else { return 0 }
        return min(abs(station - hint) * Self.hintWeight, Self.hintCeilingFeet)
    }

    /// A foot of station drift costs this much apparent cross-track distance.
    /// Small: the hint should settle ambiguity, not create it.
    private static let hintWeight = 0.05
    private static let hintCeilingFeet = 60.0
}
