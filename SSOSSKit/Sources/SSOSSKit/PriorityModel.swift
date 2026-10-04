//
//  PriorityModel.swift
//  SSOSSKit
//
//  Which approach should somebody go and look at next.
//
//  The score is deliberately simple and deliberately explainable. An agency
//  being told to send a crew somewhere is owed a reason, so every score carries
//  the components that produced it and a plain-language summary. The weights
//  live in one struct so they can be tuned without hunting through the code.
//

import Foundation

/// A priority, with its reasoning attached.
public struct PriorityScore: Hashable, Sendable {
    /// 0–1, higher means check it sooner.
    public let total: Double
    /// How much it would matter if this approach were obstructed.
    public let consequence: Double
    /// What the observation history suggests.
    public let history: Double
    /// How overdue a look is.
    public let staleness: Double
    /// Short phrases explaining the ranking, strongest first.
    public let reasons: [String]

    public init(
        total: Double, consequence: Double, history: Double,
        staleness: Double, reasons: [String]
    ) {
        self.total = total
        self.consequence = consequence
        self.history = history
        self.staleness = staleness
        self.reasons = reasons
    }

    /// A coarse band, for colouring a row without reading the number.
    public var band: Band {
        switch total {
        case ..<0.4: .low
        case ..<0.65: .medium
        default: .high
        }
    }

    public enum Band: String, Sendable {
        case low, medium, high

        public var title: String {
            switch self {
            case .low: "Low"
            case .medium: "Medium"
            case .high: "High"
            }
        }
    }
}

/// Weights and thresholds for the ranking.
public struct PriorityModel: Sendable {

    /// Weights, normalised on use so they need not sum to 1.
    public var consequenceWeight: Double = 0.35
    public var historyWeight: Double = 0.40
    public var stalenessWeight: Double = 0.25

    /// An observation this old counts as fully stale.
    public var stalenessHorizonDays: Double = 365

    /// The sight-distance range the consequence term is scaled over — the span
    /// of the CA-MUTCD table, 20 mph to 60 mph.
    public var minSightDistanceFeet: Double = 175
    public var maxSightDistanceFeet: Double = 715

    /// How to name a problem observation in the explanations.
    ///
    /// "Obstructed every time" is right for a sight line and wrong for anything
    /// else; a user whose problem tag is "Damaged" should read "Damaged every
    /// time". `ApproachInventory.summaries` fills this in from the active scheme.
    public var problemLabel: String = defaultProblemLabel

    public static let defaultProblemLabel = "Obstructed"

    public init(problemLabel: String = defaultProblemLabel) {
        self.problemLabel = problemLabel
    }

    /// - Parameter lastDrivenAt: when a drive last covered this approach,
    ///   whether or not anyone has judged what it brought back. Defaulted, so
    ///   callers with no coverage to offer are unaffected.
    public func score(
        sightDistanceFeet: Double,
        observationCount: Int,
        obstructedCount: Int,
        lastObservedAt: Date?,
        lastDrivenAt: Date? = nil,
        now: Date = Date()
    ) -> PriorityScore {
        let consequence = self.consequence(sightDistanceFeet: sightDistanceFeet)
        let history = self.history(
            observationCount: observationCount, obstructedCount: obstructedCount
        )
        let staleness = self.staleness(
            lastObservedAt: lastObservedAt, lastDrivenAt: lastDrivenAt, now: now
        )

        let weightTotal = consequenceWeight + historyWeight + stalenessWeight
        let total = weightTotal > 0
            ? (consequence * consequenceWeight
                + history * historyWeight
                + staleness * stalenessWeight) / weightTotal
            : 0

        return PriorityScore(
            total: total,
            consequence: consequence,
            history: history,
            staleness: staleness,
            reasons: reasons(
                sightDistanceFeet: sightDistanceFeet,
                observationCount: observationCount,
                obstructedCount: obstructedCount,
                lastObservedAt: lastObservedAt,
                lastDrivenAt: lastDrivenAt,
                now: now
            )
        )
    }

    // MARK: - Components

    /// Consequence rises with the sight distance the approach's speed demands.
    /// A 45 mph leg needing 460 ft matters more than a 25 mph leg needing 215 ft.
    func consequence(sightDistanceFeet: Double) -> Double {
        let span = maxSightDistanceFeet - minSightDistanceFeet
        guard span > 0 else { return 0 }
        let normalized = (sightDistanceFeet - minSightDistanceFeet) / span
        return min(max(normalized, 0), 1)
    }

    /// The obstruction rate, Laplace-smoothed.
    ///
    /// `(obstructed + 1) / (total + 2)` keeps one obstructed observation from
    /// outranking eight of ten, and puts a never-observed approach at a neutral
    /// 0.5 rather than pretending it is clear.
    func history(observationCount: Int, obstructedCount: Int) -> Double {
        Double(obstructedCount + 1) / Double(observationCount + 2)
    }

    /// Zero just after a look, rising to one at the horizon. Never visited at
    /// all is fully stale: a coverage gap is itself a reason to go.
    ///
    /// A drive counts as a visit even though nobody has judged what it brought
    /// back. Without that, an approach photographed yesterday and still sitting
    /// in the review queue scores exactly as urgent as one nobody has ever
    /// been to, and the ranking sends the next drive straight back to it —
    /// which is the whole problem coverage exists to fix. The answer is
    /// outstanding; the *drive* is not.
    func staleness(lastObservedAt: Date?, lastDrivenAt: Date? = nil, now: Date) -> Double {
        let visited: Date?
        switch (lastObservedAt, lastDrivenAt) {
        case let (observed?, driven?): visited = max(observed, driven)
        case let (observed?, nil): visited = observed
        case let (nil, driven?): visited = driven
        case (nil, nil): visited = nil
        }

        guard let visited else { return 1 }
        let days = now.timeIntervalSince(visited) / 86_400
        guard days > 0 else { return 0 }
        return min(days / stalenessHorizonDays, 1)
    }

    // MARK: - Explanation

    func reasons(
        sightDistanceFeet: Double,
        observationCount: Int,
        obstructedCount: Int,
        lastObservedAt: Date?,
        lastDrivenAt: Date? = nil,
        now: Date
    ) -> [String] {
        var reasons: [String] = []

        if observationCount == 0 {
            // Two different jobs. One needs a drive; the other needs somebody
            // to look at what the last drive already brought back.
            reasons.append(lastDrivenAt == nil ? "Never driven" : "Driven, not yet checked")
        } else if obstructedCount == observationCount {
            reasons.append(
                observationCount == 1
                    ? "\(problemLabel) when last checked"
                    : "\(problemLabel) every time (\(obstructedCount) of \(observationCount))"
            )
        } else if obstructedCount > 0 {
            reasons.append("\(problemLabel) \(obstructedCount) of \(observationCount) times")
        }

        if let lastObservedAt {
            let days = Int(now.timeIntervalSince(lastObservedAt) / 86_400)
            if days >= Int(stalenessHorizonDays) {
                reasons.append("Not checked in over a year")
            } else if days >= 180 {
                reasons.append("Not checked in \(days / 30) months")
            }
        }

        if sightDistanceFeet >= 460 {
            reasons.append("Long sight distance required (\(Int(sightDistanceFeet)) ft)")
        }

        return reasons
    }
}
