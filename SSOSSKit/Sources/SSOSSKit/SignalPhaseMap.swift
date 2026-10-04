//
//  SignalPhaseMap.swift
//  SSOSSKit
//

import Foundation

/// The phase a camera pointed down one approach is watching.
public struct PhaseAssignment: Hashable, Codable, Sendable {
    public var phase: Int
    public var signalID: String
    public var approachID: String
    /// The agency's movement code, verbatim — `T`, `TL`, `LT`…
    ///
    /// Carried onto every logged row so the assumption is visible in the data
    /// rather than only in this comment: a `TL` phase means the head being
    /// watched serves left turns as well, and a disagreement with a controller
    /// log might be about the arrow rather than the ball.
    public var movementType: String
    /// The programmed intervals for this phase, when the feed carried them.
    public var timing: GTSSTiming?

    public init(
        phase: Int, signalID: String, approachID: String,
        movementType: String, timing: GTSSTiming? = nil
    ) {
        self.phase = phase
        self.signalID = signalID
        self.approachID = approachID
        self.movementType = movementType
        self.timing = timing
    }

    /// True when the phase serves only the through movement, so what the camera
    /// sees is unambiguous.
    public var isExclusiveThrough: Bool { movementType.uppercased() == "T" }
}

/// Which phase serves each approach.
///
/// A controller's log is keyed on phase numbers, so anything meant to be
/// compared against one has to name the same phase. `approaches.txt` gives the
/// geometry and `phases.txt` gives the phase; this is the join between them, and
/// it is the whole reason `phases.txt` is now read.
///
/// Keyed on `approachID` rather than signal-and-leg because that is the id both
/// files agree on, and because `IntersectionSpec` already documents the agency
/// approach id as "the most stable key an agency gives us for an approach".
public struct SignalPhaseMap: Sendable {

    private var byApproach: [String: [GTSSPhase]]
    private var timings: [String: GTSSTiming]

    public init(phases: [GTSSPhase] = [], timings: [GTSSTiming] = []) {
        var byApproach: [String: [GTSSPhase]] = [:]
        for phase in phases {
            byApproach[phase.approachID, default: []].append(phase)
        }
        self.byApproach = byApproach

        self.timings = Dictionary(
            timings.map { (Self.timingKey(signalID: $0.signalID, phase: $0.phase), $0) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    public var isEmpty: Bool { byApproach.isEmpty }
    public var approachCount: Int { byApproach.count }

    /// The phase a windscreen camera on this approach is looking at.
    ///
    /// An exclusive through phase wins outright. Failing that, a shared
    /// through-and-left serves the same head and is the honest answer — in the
    /// Walnut Creek feed that is the difference between covering 212 approaches
    /// and covering 343 of them.
    ///
    /// Nil for an approach that carries only turn movements. There is no
    /// through head to watch, and inventing a phase would put a number in the
    /// log that nothing on the street corresponds to.
    public func throughPhase(forApproachID approachID: String) -> PhaseAssignment? {
        guard let candidates = byApproach[approachID] else { return nil }

        let chosen = candidates.first(where: \.isExactThrough)
            ?? candidates.first(where: \.servesThroughMovement)
        guard let chosen else { return nil }

        return PhaseAssignment(
            phase: chosen.phase,
            signalID: chosen.signalID,
            approachID: chosen.approachID,
            movementType: chosen.movementType,
            timing: timing(signalID: chosen.signalID, phase: chosen.phase)
        )
    }

    /// Every phase on an approach, for a screen that wants to show what else is
    /// there.
    public func phases(forApproachID approachID: String) -> [GTSSPhase] {
        byApproach[approachID] ?? []
    }

    public func timing(signalID: String, phase: Int) -> GTSSTiming? {
        timings[Self.timingKey(signalID: signalID, phase: phase)]
    }

    private static func timingKey(signalID: String, phase: Int) -> String {
        "\(signalID)#\(phase)"
    }
}

extension GTSSFeed {
    /// The approach-to-phase join for this feed. Empty when it carried no
    /// `phases.txt`.
    public var phaseMap: SignalPhaseMap {
        SignalPhaseMap(phases: phases, timings: timings)
    }
}
