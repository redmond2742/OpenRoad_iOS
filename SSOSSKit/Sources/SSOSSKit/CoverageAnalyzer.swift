//
//  CoverageAnalyzer.swift
//  SSOSSKit
//

import Foundation

/// One time a vehicle drove one approach.
///
/// Deliberately not an `Observation`. An observation is a *judgement* — someone
/// looked at a photograph and said what they saw. This is a fact about where the
/// vehicle went, which is true whether or not a photograph came out and whether
/// or not anybody has looked at it yet.
public struct ApproachPass: Codable, Hashable, Sendable {

    /// What the pass was inferred from.
    ///
    /// Kept on the record rather than folded away, because the two are not
    /// equally trustworthy: a `.track` pass had its heading checked against the
    /// leg's own bearing, and a `.sighting` one did not — the sight-distance
    /// pass picks the nearest leg to the heading with no tolerance at all, so it
    /// can file a photograph under a leg the vehicle never drove.
    public enum Source: String, Codable, Sendable {
        case track, sighting
    }

    public var key: ApproachKey
    /// The instant of closest approach — the moment the vehicle was at the
    /// junction, not when it entered the leg.
    public var drivenAt: Date
    public var closestFeet: Double
    /// The vehicle's course at that instant, for checking the result by eye.
    public var headingDegrees: Double
    public var source: Source

    public init(
        key: ApproachKey,
        drivenAt: Date,
        closestFeet: Double,
        headingDegrees: Double,
        source: Source
    ) {
        self.key = key
        self.drivenAt = drivenAt
        self.closestFeet = closestFeet
        self.headingDegrees = headingDegrees
        self.source = source
    }
}

/// Every pass over one approach, folded into what a summary needs.
public struct ApproachCoverage: Hashable, Sendable {
    public var lastDrivenAt: Date
    public var passCount: Int
    public var closestFeet: Double
    /// True when at least one pass came from a track rather than a photograph.
    public var hasTrackPass: Bool

    public init(
        lastDrivenAt: Date, passCount: Int, closestFeet: Double, hasTrackPass: Bool
    ) {
        self.lastDrivenAt = lastDrivenAt
        self.passCount = passCount
        self.closestFeet = closestFeet
        self.hasTrackPass = hasTrackPass
    }
}

/// Works out which approaches a drive actually covered.
///
/// The inventory has always been able to say whether an approach was *judged*,
/// and nothing else — so a leg driven this morning whose photographs are still
/// in the review queue looks exactly like a leg nobody has ever visited, and the
/// next drive goes back to it for no reason.
///
/// The test itself is not new. `SightingEngine` already asks whether the
/// vehicle's heading agreed with a leg's own bearing before filing a close-up
/// under it — "a close-up filed under a leg the vehicle never drove is a
/// photograph of the wrong road". That answer was computed only when close-ups
/// were switched on and then thrown away. This keeps it.
public enum CoverageAnalyzer {

    public struct Tuning: Hashable, Sendable {
        /// How far out to look at all. Beyond this the vehicle is on another
        /// street entirely.
        public var searchRadiusFeet: Double
        /// How far the vehicle's course may differ from the leg's bearing.
        ///
        /// Tighter than `Approach.directionalToleranceDegrees`, and the two are
        /// answering different questions. There, 75° decides which leg a
        /// photograph gets filed under, and being generous costs an extra
        /// photograph. Here it decides whether to tell somebody they have
        /// already driven a road, and being generous costs an approach that
        /// never gets inspected — so the errors are not the same size.
        ///
        /// A real drive found the difference: heading 342° up California Blvd,
        /// 75° was wide enough to also claim the *westbound* approach of a
        /// junction whose WB leg is surveyed at 270°. Legs sit about 90° apart,
        /// so anything under 45° can only ever match one of them, and 40 leaves
        /// room for a curve or an averaged bearing without reaching the next leg.
        public var directionalToleranceDegrees: Double
        /// How close the vehicle has to get before it counts as having reached
        /// the junction rather than merely pointed at it.
        public var arrivalFeet: Double
        /// How far back down the leg the vehicle must have come.
        ///
        /// Without this, pulling out of a driveway fifty feet short of the
        /// junction and turning at it reads as having driven the whole approach
        /// — and the approach is exactly the stretch that was not driven.
        public var minimumRunUpFeet: Double
        /// A gap longer than this is a second visit, not the same one. Matches
        /// the rule the sighting engine uses, so a red light does not split one
        /// approach into several.
        public var passGapSeconds: TimeInterval

        public init(
            searchRadiusFeet: Double = SightDistance.maxSearchDistanceFeet,
            directionalToleranceDegrees: Double = 40,
            arrivalFeet: Double = SightingEngine.throughJunctionFeet,
            minimumRunUpFeet: Double = 200,
            passGapSeconds: TimeInterval = SightingEngine.passGapSeconds
        ) {
            self.searchRadiusFeet = searchRadiusFeet
            self.directionalToleranceDegrees = directionalToleranceDegrees
            self.arrivalFeet = arrivalFeet
            self.minimumRunUpFeet = minimumRunUpFeet
            self.passGapSeconds = passGapSeconds
        }

        public static let `default` = Tuning()
    }

    /// One matched sample: the vehicle was here, pointing down this leg.
    private struct Match {
        var index: Int
        var distanceFeet: Double
        var headingDegrees: Double
        var timestamp: TimeInterval
    }

    // MARK: - From a track

    /// Every approach this drive covered.
    public static func passes(
        track: [TrackPoint],
        intersections: [IntersectionSpec],
        tuning: Tuning = .default
    ) -> [ApproachPass] {
        guard track.count > 1, !intersections.isEmpty else { return [] }

        var matches: [ApproachKey: [Match]] = [:]

        // Carried forward rather than recomputed per point, because a vehicle
        // stopped at a red light has no course of its own — and it is still
        // sitting on the approach it drove in on.
        var heading: Double?

        for index in 1..<track.count {
            let previous = track[index - 1].point
            let current = track[index].point

            if Geo.haversineFeet(
                previous.latitude, previous.longitude,
                current.latitude, current.longitude
            ) > 1 {
                heading = Geo.courseDegrees(
                    previous.latitude, previous.longitude,
                    current.latitude, current.longitude
                )
            }
            guard let heading else { continue }

            for spec in intersections {
                // Cheap spherical distance first; it only has to decide what to
                // look at properly. The exact figure is a Vincenty solve, and
                // running one per intersection per second of every drive is the
                // thing to avoid.
                let rough = Geo.haversineFeet(
                    current.latitude, current.longitude,
                    spec.center.latitude, spec.center.longitude
                )
                guard rough <= tuning.searchRadiusFeet else { continue }

                let distance = current.distanceFeet(to: spec.center)
                guard distance <= tuning.searchRadiusFeet else { continue }

                // Only legs that exist. A GTSS signal fills a missing leg's
                // bearing with the plain cardinal 0/90/180/270, which looks
                // entirely real — so walking all four legs invents approaches
                // and then reports them as driven.
                for leg in LegIndex.allCases where spec.hasApproach(leg) {
                    guard Geo.bearingDifference(heading, spec.bearing(leg: leg))
                        <= tuning.directionalToleranceDegrees
                    else { continue }

                    matches[spec.key(leg: leg), default: []].append(
                        Match(
                            index: index,
                            distanceFeet: distance,
                            headingDegrees: heading,
                            timestamp: track[index].timestamp
                        )
                    )
                }
            }
        }

        var passes: [ApproachPass] = []

        for (key, samples) in matches {
            let ordered = samples.sorted { $0.index < $1.index }
            for range in SightingEngine.passes(of: ordered.map(\.index), in: track) {
                let run = ordered.filter { range.contains($0.index) }
                guard let closest = run.min(by: { $0.distanceFeet < $1.distanceFeet })
                else { continue }

                // Got there.
                guard closest.distanceFeet <= tuning.arrivalFeet else { continue }

                // And came down the leg to get there, rather than joining it at
                // the corner.
                guard run.contains(where: {
                    $0.index < closest.index && $0.distanceFeet > tuning.minimumRunUpFeet
                }) else { continue }

                passes.append(
                    ApproachPass(
                        key: key,
                        drivenAt: Date(timeIntervalSince1970: closest.timestamp),
                        closestFeet: closest.distanceFeet,
                        headingDegrees: closest.headingDegrees,
                        source: .track
                    )
                )
            }
        }

        return passes.sorted { $0.drivenAt < $1.drivenAt }
    }

    // MARK: - From photographs

    /// Coverage implied by the photographs a drive produced.
    ///
    /// The weaker of the two signals, and included because a photograph of an
    /// approach is hard to argue with even when the track is missing or too
    /// coarse to have matched. See `ApproachPass.Source` for why it is kept
    /// distinguishable rather than merged.
    public static func passes(
        sightings: [Sighting], intersections: [IntersectionSpec]
    ) -> [ApproachPass] {
        let byID = Dictionary(
            intersections.map { ($0.idNum, $0) }, uniquingKeysWith: { first, _ in first }
        )

        // One pass per approach, not one per photograph. A drive with extra
        // close-up distances switched on produces three or four frames of the
        // same approach on the same pass, and counting those as three visits
        // would say the road had been driven three times.
        var latest: [ApproachKey: ApproachPass] = [:]

        for sighting in sightings {
            guard let raw = sighting.leg,
                  let leg = LegIndex(rawValue: raw),
                  let spec = byID[sighting.objectID],
                  spec.hasApproach(leg)
            else { continue }

            let key = spec.key(leg: leg)
            let pass = ApproachPass(
                key: key,
                drivenAt: Date(timeIntervalSince1970: sighting.timestamp),
                closestFeet: sighting.sightDistanceFeet,
                headingDegrees: spec.bearing(leg: leg),
                source: .sighting
            )
            if let existing = latest[key], existing.drivenAt >= pass.drivenAt { continue }
            latest[key] = pass
        }

        return latest.values.sorted { $0.drivenAt < $1.drivenAt }
    }

    // MARK: - Folding

    /// Fold passes from every drive into one lookup.
    ///
    /// Filed under every form of the key, the same way `ApproachInventory`
    /// indexes observations: a pass recorded against a feed that carried no
    /// agency ids still has to meet a summary built from one that does.
    public static func fold(_ passes: [ApproachPass]) -> [String: ApproachCoverage] {
        var folded: [String: ApproachCoverage] = [:]

        for pass in passes {
            for index in ApproachInventory.indexKeys(pass.key) {
                if let existing = folded[index] {
                    folded[index] = ApproachCoverage(
                        lastDrivenAt: max(existing.lastDrivenAt, pass.drivenAt),
                        passCount: existing.passCount + 1,
                        closestFeet: min(existing.closestFeet, pass.closestFeet),
                        hasTrackPass: existing.hasTrackPass || pass.source == .track
                    )
                } else {
                    folded[index] = ApproachCoverage(
                        lastDrivenAt: pass.drivenAt,
                        passCount: 1,
                        closestFeet: pass.closestFeet,
                        hasTrackPass: pass.source == .track
                    )
                }
            }
        }

        return folded
    }

    /// Look one approach up under whichever form of its key is on file.
    public static func coverage(
        for key: ApproachKey, in folded: [String: ApproachCoverage]
    ) -> ApproachCoverage? {
        for index in ApproachInventory.indexKeys(key) {
            if let coverage = folded[index] { return coverage }
        }
        return nil
    }
}
