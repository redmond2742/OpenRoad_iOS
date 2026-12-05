//
//  SignalBands.swift
//  SSOSSKit
//
//  Timing numbers into coloured rectangles on a time axis.
//
//  Split into two halves on purpose. `resolve` does every lookup and every
//  calendar question and hands back six plain numbers; `bands` turns those six
//  numbers into a repeating sequence and knows nothing about patterns, feeds or
//  dates. The second half is where the arithmetic that must be right lives, and
//  it is a pure function of its arguments, so a test can state a claim about it
//  without building a feed.
//
//  ### What a band is, and is not
//
//  These are the *programmed* intervals: what the timing sheet says should
//  happen. On an actuated corridor the coordinated phase goes green early
//  whenever the side streets gap out, routinely by several seconds, so a
//  vehicle can quite legitimately sail through a band drawn red. The force-off
//  at the end of green is fixed; the start is not. Anything drawing these
//  should say so — see `Band.isStartFirm`.
//

import Foundation

public enum SignalBands {

    public enum Indication: String, Codable, Sendable {
        case green, yellow, red
    }

    /// One interval on one signal.
    ///
    /// Deliberately the same shape as `PhaseInterval`, which carries what the
    /// camera actually observed: drawing the two against each other is then a
    /// drawing change rather than a modelling one.
    public struct Band: Hashable, Sendable {
        public var indication: Indication
        /// Epoch seconds.
        public var start: TimeInterval
        public var end: TimeInterval

        public init(indication: Indication, start: TimeInterval, end: TimeInterval) {
            self.indication = indication
            self.start = start
            self.end = end
        }

        public var duration: TimeInterval { end - start }

        /// Whether this band's leading edge can be relied on.
        ///
        /// Only the green's is in doubt: it is the one that moves when the side
        /// streets gap out early. Yellow and red follow the force-off, which is
        /// fixed under coordination.
        public var isStartFirm: Bool { indication != .green }
    }

    /// Everything a band sequence needs, with every lookup already done.
    public struct Inputs: Hashable, Sendable {
        public var cycleSeconds: Double
        public var greenSeconds: Double
        public var yellowSeconds: Double
        public var allRedSeconds: Double
        /// The epoch second at which one coordinated green begins. Any cycle
        /// will do — the generator walks whole cycles from here.
        public var greenStartEpoch: TimeInterval

        public init(
            cycleSeconds: Double,
            greenSeconds: Double,
            yellowSeconds: Double,
            allRedSeconds: Double,
            greenStartEpoch: TimeInterval
        ) {
            self.cycleSeconds = cycleSeconds
            self.greenSeconds = greenSeconds
            self.yellowSeconds = yellowSeconds
            self.allRedSeconds = allRedSeconds
            self.greenStartEpoch = greenStartEpoch
        }

        /// What is left of the cycle once green, yellow and all-red are taken.
        ///
        /// Clamped at zero. A negative value means the split is shorter than
        /// its own clearance intervals, which is an input error — most often a
        /// half-cycle override applied against full-cycle splits — and
        /// `resolve` reports it rather than letting it draw a band backwards.
        public var redSeconds: Double {
            max(0, cycleSeconds - greenSeconds - yellowSeconds - allRedSeconds)
        }
    }

    /// What `resolve` could and could not work out.
    public struct Resolution: Sendable {
        public var inputs: Inputs?
        public var warnings: [String]
        /// The reference point that produced `greenStartEpoch`, for the
        /// inspector to name. Choosing this wrongly slides every band while
        /// the diagram still looks plausible, so it is never left implicit.
        public var reference: OffsetReference?
        /// True when yellow or all-red were missing and taken as zero.
        public var assumedClearance: Bool
        /// True when there is nothing to draw because nothing is being
        /// coordinated — a free pattern, or a signal left out of this one.
        ///
        /// Separate from `warnings` on purpose. Free operation is what the
        /// timing sheet says should be happening, not a problem with it, and
        /// a screen that shows it in warning amber teaches people to ignore
        /// the amber.
        public var isFree: Bool
        /// Why it is free, in a few words.
        public var freeReason: String?

        public init(
            inputs: Inputs? = nil,
            warnings: [String] = [],
            reference: OffsetReference? = nil,
            assumedClearance: Bool = false,
            isFree: Bool = false,
            freeReason: String? = nil
        ) {
            self.inputs = inputs
            self.warnings = warnings
            self.reference = reference
            self.assumedClearance = assumedClearance
            self.isFree = isFree
            self.freeReason = freeReason
        }
    }

    // MARK: - Resolving

    /// Turn a (pattern, signal, phase, instant) into six numbers.
    ///
    /// `instant` matters because the master clock is referenced to local
    /// midnight, so the answer moves across a day boundary and across a
    /// daylight-saving change.
    public static func resolve(
        plan: CoordinationPlan,
        patternID: String,
        signalID: String,
        phase: Int,
        timing: GTSSTiming?,
        at instant: Date,
        calendar: Calendar = .current
    ) -> Resolution {
        guard let pattern = plan.pattern(id: patternID) else {
            return Resolution(warnings: ["No pattern \"\(patternID)\" is loaded."])
        }

        // Free operation: no cycle to hold anything to, so no bands — and
        // that is the answer, not a missing one.
        guard !pattern.isFree else {
            return Resolution(
                isFree: true,
                freeReason: "\(pattern.displayName) is free operation — no cycle, so "
                    + "nothing is coordinated."
            )
        }

        guard let offset = plan.offset(patternID: patternID, signalID: signalID) else {
            return Resolution(
                warnings: ["Signal \(signalID) has no offset under \(pattern.displayName)."]
            )
        }

        // The corridor is coordinated; this intersection is not part of it.
        guard !offset.runsFree else {
            return Resolution(
                isFree: true,
                freeReason: "This signal runs free under \(pattern.displayName)."
            )
        }
        guard let split = plan.split(patternID: patternID, signalID: signalID, phase: phase)
        else {
            return Resolution(
                warnings: [
                    "No split for phase \(phase) at signal \(signalID) under "
                        + "\(pattern.displayName)."
                ]
            )
        }

        var warnings: [String] = []

        let cycle = offset.cycleLengthSeconds ?? pattern.cycleLengthSeconds
        if let override = offset.cycleLengthSeconds,
           override > 0,
           abs((pattern.cycleLengthSeconds / override).rounded()
               - pattern.cycleLengthSeconds / override) > 0.001 {
            warnings.append(
                "This signal's \(Self.trim(override)) s cycle does not divide the "
                    + "pattern's \(Self.trim(pattern.cycleLengthSeconds)) s."
            )
        }

        let yellow = timing?.yellowSeconds
        let allRed = timing?.allRedSeconds
        let assumedClearance = yellow == nil || allRed == nil
        if assumedClearance {
            warnings.append(
                "No yellow or all-red for phase \(phase); the split is drawn as all green."
            )
        }

        // The split includes its clearance intervals, so green is what is left.
        let green = split.splitSeconds - (yellow ?? 0) - (allRed ?? 0)
        guard green > 0 else {
            return Resolution(
                warnings: warnings + [
                    "Phase \(phase)'s \(Self.trim(split.splitSeconds)) s split is shorter "
                        + "than its own clearance."
                ],
                reference: offset.offsetReference ?? pattern.offsetReference
            )
        }
        if green + (yellow ?? 0) + (allRed ?? 0) > cycle {
            warnings.append(
                "Phase \(phase)'s split exceeds the \(Self.trim(cycle)) s cycle."
            )
        }

        let reference = offset.offsetReference ?? pattern.offsetReference
        if reference == .localZero, offset.coordGreenLagSeconds == nil {
            warnings.append(
                "Local-zero reference with no coord_green_lag; treated as start of green."
            )
        }

        let lead = reference.secondsAfterGreenStart(
            green: green,
            yellow: yellow ?? 0,
            allRed: allRed ?? 0,
            localZeroLag: offset.coordGreenLagSeconds ?? 0
        )

        // Local midnight via the calendar, not by arithmetic: that is what
        // makes a daylight-saving day come out right, since the day is 23 or
        // 25 hours long and Foundation already knows it.
        let midnight = calendar.startOfDay(for: instant).timeIntervalSince1970
        let masterZero = midnight + pattern.masterReferenceSeconds
        let intoCycle = Self.mod(offset.offsetSeconds - lead, cycle)

        if offset.offsetSeconds >= cycle {
            warnings.append(
                "Offset \(Self.trim(offset.offsetSeconds)) s is at or beyond the "
                    + "\(Self.trim(cycle)) s cycle; taken modulo the cycle."
            )
        }

        return Resolution(
            inputs: Inputs(
                cycleSeconds: cycle,
                greenSeconds: green,
                yellowSeconds: yellow ?? 0,
                allRedSeconds: allRed ?? 0,
                greenStartEpoch: masterZero + intoCycle
            ),
            warnings: warnings,
            reference: reference,
            assumedClearance: assumedClearance
        )
    }

    // MARK: - Generating

    /// The repeating cycle, clipped to `[from, to]`.
    ///
    /// Bands that straddle an end of the window are included and trimmed, so a
    /// caller can draw them without checking.
    public static func bands(
        _ inputs: Inputs, from: TimeInterval, to: TimeInterval
    ) -> [Band] {
        guard inputs.cycleSeconds > 0, to > from else { return [] }

        let cycle = inputs.cycleSeconds
        // Start a whole number of cycles before the window, so the first band
        // emitted is the one already running when the window opens.
        let cyclesBack = ((from - inputs.greenStartEpoch) / cycle).rounded(.down)
        var cursor = inputs.greenStartEpoch + cyclesBack * cycle

        var result: [Band] = []
        result.reserveCapacity(Int((to - from) / cycle) * 3 + 6)

        let durations: [(Indication, Double)] = [
            (.green, inputs.greenSeconds),
            (.yellow, inputs.yellowSeconds),
            (.red, inputs.allRedSeconds + inputs.redSeconds),
        ]

        while cursor < to {
            for (indication, duration) in durations where duration > 0 {
                let end = cursor + duration
                if end > from, cursor < to {
                    result.append(
                        Band(
                            indication: indication,
                            start: max(cursor, from),
                            end: min(end, to)
                        )
                    )
                }
                cursor = end
            }
            // A cycle whose intervals are all zero would spin here forever.
            if durations.allSatisfy({ $0.1 <= 0 }) { break }
        }

        return result
    }

    /// The same, resolving as it goes and re-resolving at each local midnight.
    ///
    /// A window that crosses midnight crosses a new master zero, and on a
    /// daylight-saving day the two sides of that boundary are genuinely offset
    /// from one another. Chunking is cheap and makes a long review window
    /// correct for free.
    public static func bands(
        plan: CoordinationPlan,
        patternID: String,
        signalID: String,
        phase: Int,
        timing: GTSSTiming?,
        from: TimeInterval,
        to: TimeInterval,
        calendar: Calendar = .current
    ) -> (bands: [Band], warnings: [String]) {
        guard to > from else { return ([], []) }
        // Nothing to chunk and nothing to generate; skip straight out rather
        // than resolving once per local midnight to be told so each time.
        if plan.runsFree(patternID: patternID, signalID: signalID) { return ([], []) }

        var bands: [Band] = []
        var warnings: [String] = []
        var cursor = from

        while cursor < to {
            let instant = Date(timeIntervalSince1970: cursor)
            let dayEnd = calendar
                .startOfDay(for: instant.addingTimeInterval(86_400))
                .timeIntervalSince1970
            let chunkEnd = min(max(dayEnd, cursor + 1), to)

            let resolution = resolve(
                plan: plan, patternID: patternID, signalID: signalID,
                phase: phase, timing: timing, at: instant, calendar: calendar
            )
            if let inputs = resolution.inputs {
                bands.append(contentsOf: self.bands(inputs, from: cursor, to: chunkEnd))
            }
            for warning in resolution.warnings where !warnings.contains(warning) {
                warnings.append(warning)
            }

            cursor = chunkEnd
        }

        return (bands, warnings)
    }

    /// Which band covers an instant.
    ///
    /// Half-open — a band owns its start and not its end — so the instant a
    /// signal turns green belongs to the green, and no instant is claimed by
    /// two bands at once. Asking "what was showing when I crossed" at exactly
    /// a boundary is not a hypothetical: a crossing time interpolated between
    /// GPS fixes lands on one often enough to matter.
    public static func band(at instant: TimeInterval, in bands: [Band]) -> Band? {
        bands.first { instant >= $0.start && instant < $0.end }
            // The very end of the last band is the one instant half-open
            // intervals leave unowned; give it to that band rather than
            // answering nothing.
            ?? bands.last.flatMap { instant == $0.end ? $0 : nil }
    }

    // MARK: - Helpers

    /// Always non-negative, unlike `truncatingRemainder`.
    static func mod(_ value: Double, _ modulus: Double) -> Double {
        guard modulus > 0 else { return 0 }
        let remainder = value.truncatingRemainder(dividingBy: modulus)
        return remainder < 0 ? remainder + modulus : remainder
    }

    /// Seconds without a trailing `.0`, for warning text.
    static func trim(_ value: Double) -> String {
        value == value.rounded()
            ? String(Int(value))
            : String(format: "%.1f", value)
    }
}
