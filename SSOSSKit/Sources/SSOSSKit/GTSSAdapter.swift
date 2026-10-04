//
//  GTSSAdapter.swift
//  SSOSSKit
//
//  Ported from ssoss/core/gtss_to_intersections.py.
//
//  GTSS describes an intersection as a signal plus a list of approaches, each
//  with its own bearing, street and posted speed. SSOSS describes the same
//  intersection as four fixed slots — NB, EB, SB, WB — because that is what
//  image filenames and labels have always used. This maps one onto the other.
//
//  The two representations line up exactly. Signal 2 of the Walnut Creek export
//  (approaches at 342/70/159/238 degrees, 35/30/35/30 mph) reproduces row 1 of
//  the desktop tool's intersection_template.csv field for field.
//
//  What GTSS does not carry is stop-bar geometry — detectors.txt has a setback
//  distance but no coordinates — so intersections built here leave the stop bars
//  empty and the analysis falls back to the intersection centre.
//

import Foundation

public struct AdaptedFeed: Sendable {
    public var intersections: [IntersectionSpec]
    public var issues: [GTSSIssue]

    public init(intersections: [IntersectionSpec], issues: [GTSSIssue]) {
        self.intersections = intersections
        self.issues = issues
    }
}

public enum GTSSAdapter {

    /// Beyond this many approaches the exhaustive assignment is pointless work:
    /// only four can be placed, so the worst-aimed extras are dropped first.
    static let maxCandidates = 8

    /// A leg whose bearing is further than this from the direction it is named
    /// after is worth telling the user about.
    static let skewWarningDegrees = 60.0

    /// Intersections from a feed, discarding the adaptation issues.
    public static func intersections(from feed: GTSSFeed) -> [IntersectionSpec] {
        adapt(feed).intersections
    }

    /// Build one `IntersectionSpec` per signal in the feed.
    public static func adapt(_ feed: GTSSFeed) -> AdaptedFeed {
        let grouped = feed.approachesBySignal()
        let ids = numericIDs(feed)

        var issues: [GTSSIssue] = []
        var intersections: [IntersectionSpec] = []

        for signal in feed.signals {
            let approaches = grouped[signal.signalID] ?? []
            guard !approaches.isEmpty else {
                issues.append(
                    .init(
                        .warning, GTSSFeed.approachesFile,
                        "signal \(signal.signalID) has no approaches; skipped"
                    )
                )
                continue
            }

            let (legs, legIssues) = assignLegs(approaches, signalID: signal.signalID)
            issues.append(contentsOf: legIssues)

            intersections.append(
                IntersectionSpec(
                    idNum: ids[signal.signalID] ?? 0,
                    streetNames: streetNames(legs),
                    center: GeoPoint(latitude: signal.latitude, longitude: signal.longitude),
                    speeds: LegIndex.allCases.map { leg in
                        legs[leg.rawValue]?.postedSpeed ?? SightDistance.noApproachSpeed
                    },
                    bearings: LegIndex.allCases.map { leg in
                        legs[leg.rawValue]?.compassBearing ?? leg.cardinalBearing
                    },
                    // The agency's own id for each leg, kept opaque. It is the
                    // most stable key we have for an approach's history.
                    approachIDs: LegIndex.allCases.map { leg in
                        legs[leg.rawValue]?.approachID
                    },
                    source: "gtss",
                    sourceID: signal.signalID
                )
            )
        }

        return AdaptedFeed(intersections: intersections, issues: issues)
    }

    // MARK: - Leg assignment

    /// Place approaches into the four SSOSS legs, indexed by `LegIndex`.
    ///
    /// Taking each approach's nearest cardinal direction in turn does not work:
    /// on a rotated intersection every approach can prefer the same leg, and
    /// whichever one loses gets pushed somewhere absurd. Signal 9 of the Walnut
    /// Creek export (bearings 47/135/229/308, a diamond turned 45 degrees) is
    /// exactly that case.
    ///
    /// So all four legs are assigned together, choosing the arrangement with the
    /// smallest total angular error. Four legs means at most 24 arrangements,
    /// and the result is the labelling a person would pick by eye.
    ///
    /// A leg nobody claims stays nil and becomes an approach with no posted
    /// speed, hence no sight distance and no sightings. Note that leg assignment
    /// only decides *labels*: a vehicle is matched to a leg on the recorded
    /// bearings themselves, so detection is unaffected either way.
    public static func assignLegs(
        _ approaches: [GTSSApproach], signalID: String = ""
    ) -> (legs: [GTSSApproach?], issues: [GTSSIssue]) {
        var issues: [GTSSIssue] = []
        var candidates = approaches

        if candidates.count > maxCandidates {
            candidates.sort { a, b in
                cardinalError(a) < cardinalError(b)
            }
            let dropped = candidates.count - maxCandidates
            candidates = Array(candidates.prefix(maxCandidates))
            issues.append(
                .init(
                    .warning, GTSSFeed.approachesFile,
                    "signal \(signalID) has \(approaches.count) approaches; \(dropped) "
                        + "the least aligned with a cardinal direction were dropped "
                        + "before leg assignment"
                )
            )
        }

        // Padding with nil lets a three-legged T leave whichever leg it lacks
        // empty, rather than being forced to fill NB/EB/SB and never WB.
        var pool: [GTSSApproach?] = candidates.map { $0 }
        while pool.count < 4 { pool.append(nil) }

        var bestOrder = Array(0..<4)
        var bestError = Double.infinity

        // Each arrangement says which pool entry fills NB, EB, SB, WB in turn.
        forEachArrangement(of: pool.count, choose: 4) { order in
            var error = 0.0
            for (legRaw, poolIndex) in order.enumerated() {
                guard let approach = pool[poolIndex] else { continue }
                error += Geo.bearingDifference(
                    approach.compassBearing, LegIndex(rawValue: legRaw)!.cardinalBearing
                )
            }
            if error < bestError {
                bestError = error
                bestOrder = order
            }
        }

        let legs = bestOrder.map { pool[$0] }

        if candidates.count > 4 {
            let placed = Set(bestOrder)
            for index in pool.indices where !placed.contains(index) {
                guard let approach = pool[index] else { continue }
                issues.append(
                    .init(
                        .warning, GTSSFeed.approachesFile,
                        "signal \(signalID) has more than four approaches; "
                            + "\(approach.approachID) "
                            + "(\(Int(approach.compassBearing.rounded())) deg) "
                            + "did not fit and was dropped"
                    )
                )
            }
        }

        // Worth surfacing: on a skewed intersection a leg's label can be a long
        // way from the direction it names, which shows up in filenames.
        for leg in LegIndex.allCases {
            guard let approach = legs[leg.rawValue] else { continue }
            let error = Geo.bearingDifference(approach.compassBearing, leg.cardinalBearing)
            if error > skewWarningDegrees {
                issues.append(
                    .init(
                        .warning, GTSSFeed.approachesFile,
                        "signal \(signalID): approach \(approach.approachID) "
                            + "(\(Int(approach.compassBearing.rounded())) deg) labelled "
                            + "\(leg.name), \(Int(error.rounded())) deg off that direction"
                    )
                )
            }
        }

        return (legs, issues)
    }

    /// Every ordered selection of `choose` items from `0..<n`, without repeats.
    ///
    /// Stands in for Python's `itertools.permutations`. For four approaches
    /// that is 24 arrangements; the candidate cap keeps the worst case at
    /// 8P4 = 1,680.
    static func forEachArrangement(
        of n: Int, choose: Int, _ body: ([Int]) -> Void
    ) {
        var current: [Int] = []
        var used = [Bool](repeating: false, count: n)

        func step() {
            if current.count == choose {
                body(current)
                return
            }
            for index in 0..<n where !used[index] {
                used[index] = true
                current.append(index)
                step()
                current.removeLast()
                used[index] = false
            }
        }

        guard choose <= n else { return }
        step()
    }

    private static func cardinalError(_ approach: GTSSApproach) -> Double {
        Geo.bearingDifference(
            approach.compassBearing,
            LegIndex.nearest(to: approach.compassBearing).cardinalBearing
        )
    }

    // MARK: - Names and ids

    /// The two cross-street names, in the order `IntersectionSpec` wants.
    ///
    /// Name 0 belongs to the NB/SB pair and name 1 to the EB/WB pair. Where the
    /// two approaches on an axis carry different street names — a T
    /// intersection, or a driveway opposite a street — the first one present
    /// wins, the same compromise the two-column CSV format makes.
    static func streetNames(_ legs: [GTSSApproach?]) -> [String] {
        func firstName(_ order: LegIndex...) -> String {
            for leg in order {
                if let name = legs[leg.rawValue]?.streetName, !name.isEmpty {
                    return name
                }
            }
            return ""
        }
        return [
            firstName(.northbound, .southbound),
            firstName(.eastbound, .westbound),
        ]
    }

    /// Map each GTSS `signal_id` onto the integer id SSOSS labels images with.
    ///
    /// Numeric ids are kept as they are, which is what makes a GTSS-sourced run
    /// line up with a CSV-sourced one. Agencies are free to use non-numeric ids
    /// though, so those get surrogate numbers above the numeric range; the
    /// original is preserved on `IntersectionSpec.sourceID`.
    static func numericIDs(_ feed: GTSSFeed) -> [String: Int] {
        var ids: [String: Int] = [:]
        var numeric = Set<Int>()

        for signal in feed.signals {
            guard let value = Int(signal.signalID), !numeric.contains(value) else { continue }
            ids[signal.signalID] = value
            numeric.insert(value)
        }

        var nextID = (numeric.max() ?? 0) + 1
        for signal in feed.signals where ids[signal.signalID] == nil {
            ids[signal.signalID] = nextID
            nextID += 1
        }

        return ids
    }
}
