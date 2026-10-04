//
//  SightingEngine.swift
//  SSOSSKit
//
//  Ported from ProcessRoadObjects.intersection_checks() and the GPXPoint
//  neighbour graph in ssoss/motion_road_object.py.
//
//  The Python links every track point to its neighbours as objects. Those links
//  only ever reach one point either side, so here the track is a plain array and
//  the neighbours are index arithmetic.
//
//  This is the piece the parity fixtures check: given the same GPX and the same
//  GTSS feed, it must produce the sightings the Python produces.
//

import Foundation

public struct SightingEngine: Sendable {

    public let intersections: [IntersectionSpec]
    private let byID: [Int: IntersectionSpec]
    private let targets: [SearchTarget]

    public init(intersections: [IntersectionSpec]) {
        self.intersections = intersections

        // Lookup is by id, never by array position: signal ids come from the
        // agency and need not be contiguous.
        var index: [Int: IntersectionSpec] = [:]
        for spec in intersections { index[spec.idNum] = spec }
        self.byID = index

        // The objects do not move, so the search targets are built once for the
        // whole track rather than per point.
        self.targets = intersections.map { spec in
            SearchTarget(
                objectID: spec.idNum,
                latitude: spec.center.latitude,
                longitude: spec.center.longitude,
                radiusFeet: SightDistance.maxSearchDistanceFeet,
                bearings: spec.bearings
            )
        }
    }

    public func intersection(id: Int) -> IntersectionSpec? { byID[id] }

    // MARK: - The analysis

    /// Walk a track and return every approach sighting, oldest first.
    ///
    /// A sighting is recorded when two conditions hold at a point: the required
    /// sight distance falls between this point and the next (so the vehicle
    /// crosses it on this step), and the vehicle is still closing. The reported
    /// time is then adjusted for the vehicle's acceleration across the step.
    /// - Parameter extraSignalDistancesFeet: additional distances, in feet, at
    ///   which to grab a second frame of each *signal* approach.
    ///
    ///   The sight-distance frame answers "could a driver see this in time",
    ///   which is a photo taken hundreds of feet back — so the signal head is a
    ///   handful of pixels and anything about its condition is unreadable. A
    ///   closer frame of the same approach on the same pass answers the other
    ///   question: what does the head actually look like.
    ///
    ///   These are chosen by `closeUpFrames`, which picks the one spot on each
    ///   pass nearest the distance asked for *while the signal was in front of
    ///   the camera* — not by the threshold crossing the sight-distance frame
    ///   uses. See that method for why.
    ///
    ///   Empty by default, so the parity fixtures see exactly what they always
    ///   did. Assets and transit stops are untouched: their distance is already
    ///   an explicit survey decision.
    public func sightings(
        for track: [TrackPoint],
        extraSignalDistancesFeet: [Double] = []
    ) -> [Sighting] {
        guard track.count > 1 else { return [] }

        // Each detection, with how far the vehicle actually was at that moment.
        // The distance is kept only to resolve duplicates, so it does not reach
        // the caller.
        var found: [(sighting: Sighting, actualDistance: Double)] = []

        // Where the vehicle was seen driving each signal approach, for the
        // close-up pass to work over afterwards. A close-up cannot be decided
        // one point at a time: which point is nearest a given distance is only
        // known once the whole approach has been walked.
        var approaches: [ApproachKey: [Int]] = [:]

        for index in track.indices {
            let point = track[index]
            let previous = index > 0 ? track[index - 1] : nil
            let next = index + 1 < track.count ? track[index + 1] : nil

            let candidates = Approach.findCandidates(
                current: point.point,
                previous: previous?.point,
                targets: targets
            )

            let heading = previous.map {
                Geo.courseDegrees(
                    $0.point.latitude, $0.point.longitude,
                    point.point.latitude, point.point.longitude
                )
            }

            for candidate in candidates {
                guard let legRaw = candidate.leg,
                      let leg = LegIndex(rawValue: legRaw),
                      let spec = byID[candidate.objectID],
                      let previous
                else { continue }

                let sightDistance = Double(spec.sightDistanceFeet(leg: leg))
                let centre = spec.center

                let d0 = previous.point.distanceFeet(to: centre)
                let d1 = point.point.distanceFeet(to: centre)
                let d2 = next?.point.distanceFeet(to: centre)

                let acceleration = Approach.accelerationFtps2(
                    speedFtps: point.speedFtps,
                    nextSpeedFtps: next?.speedFtps ?? point.speedFtps,
                    seconds: next.map { $0.timestamp - point.timestamp } ?? 0
                )

                // The sight-distance frame: the vehicle crosses the required
                // distance on this step and is still closing. Unchanged, and
                // deliberately so — this is the frame the parity fixtures
                // compare against, down to its timestamp.
                //
                // Note that a leg with no posted speed has a sight distance of
                // 0, and no positive distance can ever be `<= 0`, so such a leg
                // never produces a frame here. That is the contract the speed
                // table's `noApproachSpeed` sentinel relies on.
                let stillClosing = d2.map { $0 <= d1 } ?? false
                if Approach.threePointCrossing(d0, d1, d2, threshold: sightDistance),
                   stillClosing {
                    let timestamp = point.timestamp + Approach.timeToCloseDistance(
                        distanceFeet: d1 - sightDistance,
                        speedFtps: point.speedFtps,
                        acceleration: acceleration
                    )
                    found.append(
                        (
                            Sighting(
                                objectID: spec.idNum,
                                objectType: "intersection",
                                timestamp: timestamp,
                                sightDistanceFeet: sightDistance,
                                descriptionText: Self.frameDescription(
                                    spec: spec, leg: leg, timestamp: timestamp,
                                    distanceFeet: sightDistance
                                ),
                                leg: leg.rawValue,
                                legName: leg.name,
                                streetNames: spec.streetNames,
                                approachID: spec.approachIDs[leg.rawValue]
                            ),
                            d1
                        )
                    )
                }

                // Note the sample for the close-up pass. Only signals: an
                // asset's capture distance is already an explicit decision.
                //
                // `findCandidates` picks the *nearest* leg to the heading and,
                // for a four-legged intersection, picks one however far off that
                // heading is. Fine for the sight-distance frame, which needs a
                // leg to look a distance up in — but a close-up filed under a
                // leg the vehicle never drove is a photograph of the wrong road.
                // So the heading has to agree with the leg's own bearing before
                // the approach counts as being driven.
                if !extraSignalDistancesFeet.isEmpty, spec.kind == .signal, let heading,
                   Geo.bearingDifference(heading, spec.bearings[leg.rawValue])
                    <= Approach.directionalToleranceDegrees {
                    approaches[
                        ApproachKey(objectID: spec.idNum, leg: leg.rawValue), default: []
                    ].append(index)
                }
            }
        }

        let closeUps = closeUpFrames(
            track: track, approaches: approaches, distances: extraSignalDistancesFeet
        )
        return (Self.onePerPass(found) + closeUps).sorted { $0.timestamp < $1.timestamp }
    }

    // MARK: - Close-up frames

    /// How far off the direction of travel a signal can be and still be in the
    /// photograph, in degrees.
    ///
    /// A 4K frame from a phone's main camera spans roughly 68 degrees across, so
    /// ±34 is what the picture actually contains; 40 allows for a mount that
    /// does not point exactly along the road. Past that the signal is outside
    /// the frame, and a "close-up" taken there is a photograph of the kerb.
    public static let cameraHalfAngleDegrees: Double = 40

    /// How near an intersection's centre a pass must come before its close-ups
    /// mean anything, in feet.
    ///
    /// A vehicle driving through a junction passes within a few tens of feet of
    /// the centre — beside it, never over it. A vehicle going past on a parallel
    /// street has a closest point of approach too, and without this bound every
    /// signal inside the search radius collected an "at the signal" frame taken
    /// a fifth of a mile away, pointing out of the side window.
    public static let throughJunctionFeet: Double = 100

    /// How finely a pass is resampled when looking for the spot nearest a
    /// requested distance, in seconds.
    ///
    /// GPS arrives once a second and a car covers about fifty feet in that
    /// second, so the samples by themselves cannot say where fifty feet from the
    /// signal was. Video runs at 30 fps, so tenths are as fine as this can
    /// usefully be resolved.
    static let profileStepSeconds: TimeInterval = 0.1

    /// One approach of one intersection: the thing a pass is a pass of.
    struct ApproachKey: Hashable {
        var objectID: Int
        var leg: Int
    }

    /// One resampled position on a pass.
    struct ProfilePoint {
        var timestamp: TimeInterval
        var distanceFeet: Double
        /// How far the signal was off the direction of travel there.
        var offAxisDegrees: Double
    }

    /// One close-up per requested distance per pass, taken at the spot nearest
    /// that distance at which the signal was still in front of the camera.
    ///
    /// The sight-distance frame can be decided one point at a time because it
    /// asks a yes/no question — was the required distance crossed on this step.
    /// A close-up cannot: "the spot nearest 50 feet" is only known once the
    /// whole approach has been walked, and at 1 Hz the samples straddle it — 108
    /// feet, then 59, then 23 — so the answer lies between them and has to be
    /// interpolated rather than picked.
    ///
    /// Deciding it per point is what made the old close-ups wrong. The frame at
    /// 0 feet was the local minimum in distance, which is *any* point where the
    /// vehicle stopped getting closer — true of a signal a quarter of a mile
    /// away on a parallel street as you drive past the end of it, and true at
    /// the moment a signal you have just driven under passes behind you. Both
    /// produced a photograph with no signal in it.
    ///
    /// So this asks the two questions the pictures actually depend on: did this
    /// pass go through the junction at all, and was the signal in the frame when
    /// the shutter fell.
    func closeUpFrames(
        track: [TrackPoint],
        approaches: [ApproachKey: [Int]],
        distances: [Double]
    ) -> [Sighting] {
        guard !distances.isEmpty else { return [] }
        var frames: [Sighting] = []

        // Sorted, so the same drive always yields the same file names in the
        // same order however the dictionary happens to be laid out.
        for key in approaches.keys.sorted(by: { ($0.objectID, $0.leg) < ($1.objectID, $1.leg) }) {
            guard let indices = approaches[key],
                  let spec = byID[key.objectID],
                  let leg = LegIndex(rawValue: key.leg)
            else { continue }
            let sightDistance = Double(spec.sightDistanceFeet(leg: leg))

            for pass in Self.passes(of: indices, in: track) {
                let profile = Self.profile(of: pass, in: track, centre: spec.center)
                guard let nearest = profile.map(\.distanceFeet).min(),
                      let farthest = profile.map(\.distanceFeet).max(),
                      nearest <= Self.throughJunctionFeet
                else { continue }

                let inFrame = profile.filter { $0.offAxisDegrees <= Self.cameraHalfAngleDegrees }
                guard !inFrame.isEmpty else { continue }

                for distance in distances where distance != sightDistance {
                    // A pass that never gets as far out as the distance asked
                    // for has nowhere to take that photograph from, and a frame
                    // labelled 150 ft taken at 60 is a mislabelled frame. Zero
                    // is inside every pass by definition, so this only ever
                    // excludes the far end.
                    guard distance <= farthest else { continue }

                    // The whole of the request, in one line: the one spot on
                    // this pass nearest the distance asked for, out of the spots
                    // where the signal was actually in shot. Where the vehicle
                    // reached that distance exactly this is that point; where it
                    // did not — 0 ft, which no vehicle reaches, or 50 ft at a
                    // junction whose geometry keeps you 60 feet out — it is the
                    // closest the drive came to it.
                    guard let spot = inFrame.min(by: {
                        abs($0.distanceFeet - distance) < abs($1.distanceFeet - distance)
                    }) else { continue }

                    frames.append(
                        Sighting(
                            objectID: spec.idNum,
                            objectType: Self.signalCloseUpType,
                            timestamp: spot.timestamp,
                            sightDistanceFeet: distance,
                            descriptionText: Self.frameDescription(
                                spec: spec, leg: leg, timestamp: spot.timestamp,
                                distanceFeet: distance
                            ),
                            leg: leg.rawValue,
                            legName: leg.name,
                            streetNames: spec.streetNames,
                            approachID: spec.approachIDs[leg.rawValue]
                        )
                    )
                }
            }
        }
        return frames
    }

    /// Split one approach's samples into passes, each given the track range to
    /// walk.
    ///
    /// The range runs one point past the last closing sample, because the
    /// closest point of approach is the first point that is no longer closing —
    /// leave it out and every pass stops short of the junction it is about.
    static func passes(of indices: [Int], in track: [TrackPoint]) -> [ClosedRange<Int>] {
        let ordered = indices.sorted()
        guard let first = ordered.first, !track.isEmpty else { return [] }

        var ranges: [ClosedRange<Int>] = []
        var start = first
        var last = first

        func close() {
            ranges.append(start...min(last + 1, track.count - 1))
        }

        for index in ordered.dropFirst() {
            // A red light breaks one approach into several runs of closing
            // samples: the vehicle is stationary and GPS jitter decides, sample
            // by sample, whether it counts as getting closer. Only a gap longer
            // than a whole signal phase is a genuine second pass, which is the
            // rule `onePerPass` already uses on the sight-distance frames.
            if track[index].timestamp - track[last].timestamp > passGapSeconds {
                close()
                start = index
            }
            last = index
        }
        close()
        return ranges
    }

    /// Resample a pass into positions a tenth of a second apart, each with its
    /// distance to the signal and how far the signal was off the bonnet.
    ///
    /// The timestamp is not the interpolation fraction scaled: a car that brakes
    /// hard covers the first half of a segment in far less than half the second.
    /// The distance travelled along the segment is turned back into a time with
    /// the same constant-acceleration model the sight-distance frame uses.
    static func profile(
        of range: ClosedRange<Int>, in track: [TrackPoint], centre: GeoPoint
    ) -> [ProfilePoint] {
        func course(_ from: GeoPoint, _ to: GeoPoint) -> Double {
            Geo.courseDegrees(from.latitude, from.longitude, to.latitude, to.longitude)
        }

        // Carried across the walk so a stationary segment, which has no
        // direction of its own, keeps pointing where the vehicle was going.
        var heading = range.lowerBound > 0
            ? course(track[range.lowerBound - 1].point, track[range.lowerBound].point)
            : 0

        func point(at position: GeoPoint, timestamp: TimeInterval) -> ProfilePoint {
            ProfilePoint(
                timestamp: timestamp,
                distanceFeet: position.distanceFeet(to: centre),
                offAxisDegrees: Geo.bearingDifference(heading, course(position, centre))
            )
        }

        var points: [ProfilePoint] = []
        for index in range.lowerBound..<range.upperBound {
            let from = track[index]
            let to = track[index + 1]
            let segmentFeet = from.point.distanceFeet(to: to.point)
            if segmentFeet >= 1 { heading = course(from.point, to.point) }

            let span = to.timestamp - from.timestamp
            let steps = max(1, Int((span / profileStepSeconds).rounded(.up)))
            let acceleration = Approach.accelerationFtps2(
                speedFtps: from.speedFtps, nextSpeedFtps: to.speedFtps, seconds: span
            )

            for step in 0..<steps {
                let ratio = Double(step) / Double(steps)
                let elapsed = Approach.timeToCloseDistance(
                    distanceFeet: ratio * segmentFeet,
                    speedFtps: from.speedFtps,
                    acceleration: acceleration
                )
                points.append(
                    point(
                        at: Geo.interpolate(from.point, to.point, ratio: ratio),
                        // Clamped: the acceleration measured across one sample
                        // is an estimate, and an estimate must not place a frame
                        // outside the second it was taken in.
                        timestamp: min(to.timestamp, from.timestamp + max(0, elapsed))
                    )
                )
            }
        }

        let last = track[range.upperBound]
        points.append(point(at: last.point, timestamp: last.timestamp))
        return points
    }

    /// The object type a close-up frame carries.
    ///
    /// `objectType` has been a discriminator in the persisted JSON since the
    /// Python wrote it, and until now always said `"intersection"`. Using it
    /// costs no change to the wire format.
    public static let signalCloseUpType = "signal"

    /// Longer than any gap inside one approach, shorter than any gap between two
    /// separate passes at the same signal.
    ///
    /// A driver stopped at a red light sits within a few feet of the same
    /// distance for the whole phase; coming back round the block takes minutes.
    public static let passGapSeconds: TimeInterval = 90

    /// Collapse a run of detections of the same thing into one.
    ///
    /// Needed most by the closest-point-of-approach test, which asks whether the
    /// distance stopped falling — true at *every* sample while a vehicle waits at
    /// the light it is photographing, so a single red produced a burst of nearly
    /// identical frames. Crossings can double up too on a noisy fix.
    ///
    /// Driving the same approach twice in one session is a real thing and still
    /// yields two frames: only detections closer together than `passGapSeconds`
    /// are treated as one pass.
    static func onePerPass(
        _ found: [(sighting: Sighting, actualDistance: Double)]
    ) -> [Sighting] {
        // Keyed by the thing being photographed *and* the distance asked for, so
        // a close-up never suppresses the sight-distance frame of the same
        // approach on the same pass.
        var byTarget: [String: [(sighting: Sighting, actualDistance: Double)]] = [:]
        for entry in found {
            let key = "\(entry.sighting.objectID)"
                + "-\(entry.sighting.leg ?? -1)"
                + "-\(entry.sighting.sightDistanceFeet)"
            byTarget[key, default: []].append(entry)
        }

        var kept: [Sighting] = []
        for entries in byTarget.values {
            let ordered = entries.sorted { $0.sighting.timestamp < $1.sighting.timestamp }
            var run: [(sighting: Sighting, actualDistance: Double)] = []

            func closeRun() {
                guard let best = run.min(by: {
                    // Whichever sample actually landed nearest the distance
                    // asked for. For a crossing they are all but identical; for
                    // a closest approach this is the one that matters.
                    abs($0.actualDistance - $0.sighting.sightDistanceFeet)
                        < abs($1.actualDistance - $1.sighting.sightDistanceFeet)
                }) else { return }
                kept.append(best.sighting)
                run = []
            }

            for entry in ordered {
                if let last = run.last,
                   entry.sighting.timestamp - last.sighting.timestamp > passGapSeconds {
                    closeRun()
                }
                run.append(entry)
            }
            closeRun()
        }
        return kept
    }

    // MARK: - Labels

    /// The filename-safe description, in the shape the desktop tool writes.
    ///
    ///     2.0-California Blvd-Ygnacio Valley Road-325-1786460419.291
    ///
    /// Matching it means an image extracted here and one extracted by the
    /// Python are named identically for the same sighting.
    /// - Parameter distanceFeet: the distance this frame was taken at. Defaults
    ///   to the leg's sight distance, which is what it always was — passing it
    ///   explicitly is what keeps a close-up of the same approach on the same
    ///   pass from colliding with the sight-distance frame's file name.
    public static func frameDescription(
        spec: IntersectionSpec, leg: LegIndex, timestamp: TimeInterval,
        distanceFeet: Double? = nil
    ) -> String {
        // Note-to-self from the original: never put "/" in a filename string.
        let name = spec.name.replacingOccurrences(of: "+", with: "-")
        let sightDistance = distanceFeet.map { Int($0) } ?? spec.sightDistanceFeet(leg: leg)
        return "\(spec.idNum).\(leg.rawValue)-\(name)-\(sightDistance)-\(shortTimestamp(timestamp))"
    }

    /// A timestamp rounded to milliseconds, printed the way Python prints a
    /// rounded float: no trailing zeros, and no exponent.
    static func shortTimestamp(_ timestamp: TimeInterval) -> String {
        let rounded = (timestamp * 1000).rounded() / 1000
        var text = String(format: "%.3f", rounded)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text
    }

    /// A human-readable caption for an extracted image.
    ///
    ///     NB approach of California Blvd and Ygnacio Valley Road (#2) at ~325 ft
    public static func label(
        spec: IntersectionSpec, leg: LegIndex, date: Date, timeZone: TimeZone = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEE, MMM d yyyy 'at' h:mm a"

        let first = spec.streetNames.first ?? ""
        let second = spec.streetNames.count > 1 ? spec.streetNames[1] : ""
        return "\(leg.name) approach of \(first) and \(second) (#\(spec.idNum)) "
            + "at ~\(spec.sightDistanceFeet(leg: leg)) ft on \(formatter.string(from: date))"
    }

    // MARK: - Position lookup

    /// Where the vehicle was at `timestamp`, interpolated between samples.
    ///
    /// Used to stamp an extracted frame with GPS coordinates.
    public static func location(
        at timestamp: TimeInterval, in track: [TrackPoint]
    ) -> GeoPoint? {
        guard let first = track.first, let last = track.last else { return nil }
        if timestamp <= first.timestamp { return first.point }
        if timestamp >= last.timestamp { return last.point }

        for index in 1..<track.count where track[index].timestamp >= timestamp {
            let before = track[index - 1]
            let after = track[index]
            let span = after.timestamp - before.timestamp
            guard span > 0 else { return before.point }
            let ratio = (timestamp - before.timestamp) / span
            return Geo.interpolate(before.point, after.point, ratio: ratio)
        }
        return last.point
    }
}
