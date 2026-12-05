//
//  CorridorTrace.swift
//  SSOSSKit
//
//  A GPS track reduced to the one line a time space diagram draws: when the
//  vehicle was where, along a corridor.
//

import Foundation

public struct TracePoint: Hashable, Sendable {
    /// Epoch seconds, the same clock the bands are on.
    public var time: TimeInterval
    public var stationFeet: Double
    /// How far off the corridor this fix was. Kept so a view can fade a point
    /// that strayed rather than pretending it was on the line.
    public var offsetFeet: Double
    public var speedFtps: Double

    public init(
        time: TimeInterval, stationFeet: Double, offsetFeet: Double, speedFtps: Double
    ) {
        self.time = time
        self.stationFeet = stationFeet
        self.offsetFeet = offsetFeet
        self.speedFtps = speedFtps
    }
}

/// One continuous pass along the corridor.
///
/// A drive is split into runs rather than returned as one list, because a
/// survey drive goes down, turns round and comes back: joining those with a
/// straight line would draw a trajectory through every signal at once.
public struct CorridorRun: Hashable, Sendable {
    public var points: [TracePoint]

    public init(points: [TracePoint]) { self.points = points }

    public var start: TimeInterval { points.first?.time ?? 0 }
    public var end: TimeInterval { points.last?.time ?? 0 }
    /// True when station is increasing: the direction this corridor is drawn
    /// for. A decreasing run is the return leg, driven the other way.
    public var isForward: Bool {
        guard let first = points.first, let last = points.last else { return true }
        return last.stationFeet >= first.stationFeet
    }
}

public enum CorridorTrace {

    /// How far off the chain a fix may be and still count as on the corridor.
    ///
    /// Generous: the chain is chorded between signal centres, so a fix
    /// mid-block on a curving street is legitimately off the line by more than
    /// a lane width.
    public static let defaultToleranceFeet = 150.0

    /// Build the runs a track makes along a corridor.
    ///
    /// - Parameters:
    ///   - gapSeconds: a break longer than this starts a new run, so a drive
    ///     that left the corridor and came back is not joined across the gap.
    ///   - reversalFeet: how far station must retreat **from the furthest
    ///     point the run has reached** before it counts as having turned
    ///     round. Measured against the extreme rather than the previous fix,
    ///     because at 1 Hz a single step is shorter than any sensible
    ///     threshold and a car stopped at a bar jitters back and forth by a
    ///     few feet all by itself.
    public static func runs(
        from track: [TrackPoint],
        along corridor: Corridor,
        toleranceFeet: Double = defaultToleranceFeet,
        gapSeconds: Double = 20,
        reversalFeet: Double = 120
    ) -> [CorridorRun] {
        let chain = corridor.chain
        guard chain.count >= 2, !track.isEmpty else { return [] }

        var runs: [CorridorRun] = []
        var current: [TracePoint] = []
        var hint: Double?
        var direction = 0          // -1 back, +1 forward, 0 not yet known
        var extreme: Double?       // furthest station this run has reached

        func closeRun(startingFrom pivot: TracePoint? = nil) {
            // A single point is not a trajectory; two make a line.
            if current.count >= 2 { runs.append(CorridorRun(points: current)) }
            current = pivot.map { [$0] } ?? []
            direction = 0
            extreme = pivot?.stationFeet
        }

        for fix in track.sorted(by: { $0.timestamp < $1.timestamp }) {
            guard let hit = Polyline.project(fix.point, onto: chain, near: hint) else {
                continue
            }

            guard hit.offsetFeet <= toleranceFeet else {
                // Off the corridor: end the run, and drop the hint so
                // rejoining elsewhere is not dragged towards where we left.
                closeRun()
                hint = nil
                continue
            }

            if let last = current.last {
                if fix.timestamp - last.time > gapSeconds {
                    closeRun()
                } else if direction == 0 {
                    // Still deciding. Which way the run goes is settled once
                    // it has travelled far enough from where it began for the
                    // answer not to be noise.
                    let travelled = hit.stationFeet - (current.first?.stationFeet ?? 0)
                    if abs(travelled) > reversalFeet {
                        direction = travelled > 0 ? 1 : -1
                        extreme = hit.stationFeet
                    }
                } else {
                    let furthest = extreme ?? hit.stationFeet
                    let progress = (hit.stationFeet - furthest) * Double(direction)
                    if progress > 0 {
                        extreme = hit.stationFeet
                    } else if progress < -reversalFeet {
                        // Turned round. The new run starts at the point they
                        // turned at, so the two meet rather than leaving a
                        // hole at the end of the corridor.
                        closeRun(startingFrom: current.last)
                    }
                }
            }

            current.append(
                TracePoint(
                    time: fix.timestamp,
                    stationFeet: hit.stationFeet,
                    offsetFeet: hit.offsetFeet,
                    speedFtps: fix.speedFtps
                )
            )
            hint = hit.stationFeet
        }

        closeRun()
        return runs
    }

    /// The corridor the vehicle is on, oriented for the way it is being
    /// driven.
    ///
    /// Two jobs in one, because they cannot be separated: of the corridors
    /// near this position, the closest wins — and if the vehicle is heading
    /// *against* the way that corridor was built, the reversed one is returned
    /// instead.
    ///
    /// The reversal is not cosmetic. A corridor's per-signal leg is what
    /// derives the phase, so showing a northbound corridor to a driver heading
    /// south would draw the northbound phase's bands against a southbound
    /// trace — a diagram that looks entirely reasonable and is about a
    /// different set of traffic signals.
    ///
    /// Nil when nothing is within `toleranceFeet`, which is the honest answer
    /// when the drive has left every corridor it knows about.
    public static func nearest(
        to position: GeoPoint,
        courseDegrees: Double?,
        among corridors: [Corridor],
        toleranceFeet: Double = defaultToleranceFeet
    ) -> Corridor? {
        let candidates = corridors.compactMap { corridor -> (Corridor, Double)? in
            guard corridor.signals.count >= 2,
                  let hit = Polyline.project(position, onto: corridor.chain),
                  hit.offsetFeet <= toleranceFeet
            else { return nil }
            return (corridor, hit.offsetFeet)
        }

        guard let (closest, _) = candidates.min(by: { $0.1 < $1.1 }) else { return nil }
        guard let courseDegrees else { return closest }

        // Compare the heading against the corridor's own direction. Over 90
        // degrees apart means it is being driven the other way.
        let along = Geo.bearingDifference(
            courseDegrees, closest.direction.cardinalBearing
        )
        return along <= 90 ? closest : closest.reversed()
    }

    /// When the vehicle crossed each signal, for checking a band against the
    /// drive without reading the diagram by eye.
    ///
    /// Interpolated between the two fixes either side of the signal's station,
    /// which at 1 Hz and 40 mph means the answer carries roughly half a second
    /// of combined interpolation and GPS error. Good enough to see which band
    /// you were in; not good enough to argue about a yellow.
    public static func crossings(
        of corridor: Corridor, in run: CorridorRun
    ) -> [String: TimeInterval] {
        var result: [String: TimeInterval] = [:]
        guard run.points.count >= 2 else { return result }

        for signal in corridor.signals {
            let station = signal.stationFeet
            for (a, b) in zip(run.points, run.points.dropFirst()) {
                let low = min(a.stationFeet, b.stationFeet)
                let high = max(a.stationFeet, b.stationFeet)
                guard station >= low, station <= high, high > low else { continue }

                let ratio = (station - a.stationFeet) / (b.stationFeet - a.stationFeet)
                result[signal.signalID] = a.time + (b.time - a.time) * ratio
                break
            }
        }
        return result
    }
}
