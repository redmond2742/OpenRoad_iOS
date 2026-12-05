//
//  CoordinationPlan.swift
//  SSOSSKit
//
//  The coordination files, joined and ready to query.
//
//  Built in one pass from flat arrays, like `SignalPhaseMap`, and immutable
//  afterwards. The arrays come from however many feeds are loaded, so a signal
//  can take its geometry from one source and its timing from another — which
//  is the normal case, not the exotic one: the inventory comes from a GTSS
//  export and the timing from a zip of controller sheets.
//

import Foundation

// MARK: - Signal ids across sources

/// Matching a signal named by one file against the same signal named by
/// another.
///
/// The timing extractor writes `SIG-022`; the GTSS inventory writes `22`. They
/// are the same intersection — the convention is `SIG-<controller id>` — and a
/// join that insisted on the exact string would silently produce a corridor
/// with no timing on any of its signals, which looks identical to a corridor
/// whose timing failed to parse.
///
/// Exact matches always win. This is only the fallback.
public enum SignalID {

    /// A form two spellings of the same signal share.
    ///
    /// Punctuation and case go first. What is left is reduced to its digits
    /// when it has any, so `SIG-022`, `sig_22` and `22` all land on `22`, and
    /// a purely alphabetic id is left as its letters.
    public static func canonical(_ raw: String) -> String {
        let stripped = raw.lowercased().filter { $0.isLetter || $0.isNumber }
        let digits = stripped.drop { !$0.isNumber }
        guard !digits.isEmpty, digits.allSatisfy(\.isNumber) else { return stripped }
        let trimmed = digits.drop { $0 == "0" }
        return trimmed.isEmpty ? "0" : String(trimmed)
    }
}

// MARK: - What the schedule says

/// Which pattern the time-of-day table has running, and for how long.
///
/// Free is an answer here, not an absence: a corridor spends most of the week
/// uncoordinated, the sheets say so explicitly, and a screen that cannot tell
/// "running free" from "no data loaded" is a screen that cannot be trusted
/// when it does draw something.
public struct ScheduleState: Hashable, Sendable {
    /// The pattern in force, named even when it is the free one.
    public var patternID: String?
    /// True when nothing is being coordinated: a free or flash step, or a
    /// pattern whose cycle is zero.
    public var isFree: Bool
    /// When the step in force began and ends, where the table says.
    public var since: Date?
    public var until: Date?
    /// The day type as the file wrote it — `WEEKDAY`, `SPECIAL_MONDAY_MAY_D25-31`.
    public var dayLabel: String?

    public init(
        patternID: String? = nil,
        isFree: Bool = false,
        since: Date? = nil,
        until: Date? = nil,
        dayLabel: String? = nil
    ) {
        self.patternID = patternID
        self.isFree = isFree
        self.since = since
        self.until = until
        self.dayLabel = dayLabel
    }

    /// Nothing in the table covers this moment — which is different from the
    /// table saying the corridor is free.
    public var isUnknown: Bool { patternID == nil && !isFree }

    /// The pattern to draw with: nil while free, so a caller cannot
    /// accidentally draw bands for a corridor that is not running any.
    public var coordinatedPatternID: String? { isFree ? nil : patternID }
}

// MARK: - The plan

public struct CoordinationPlan: Sendable {

    private var patternsByID: [String: CoordPattern]
    private var offsetsByKey: [String: CoordOffset]
    private var splitsByKey: [String: SplitTime]
    private var scheduleSteps: [CoordScheduleStep]
    private var sequenceBySignal: [String: [PhaseSequenceEntry]]

    /// Every pattern, ordered for a picker.
    public let patterns: [CoordPattern]
    /// The coordinated groups the files declared, if any.
    public let corridors: [FeedCorridor]

    public init(
        patterns: [CoordPattern] = [],
        offsets: [CoordOffset] = [],
        splits: [SplitTime] = [],
        schedule: [CoordScheduleStep] = [],
        corridors: [FeedCorridor] = [],
        phaseSequence: [PhaseSequenceEntry] = []
    ) {
        self.patternsByID = Dictionary(
            patterns.map { ($0.patternID, $0) }, uniquingKeysWith: { first, _ in first }
        )

        // Both spellings of every key. The exact one is inserted last so it
        // wins where a canonical form collides with a real id.
        var offsetIndex: [String: CoordOffset] = [:]
        for offset in offsets {
            let canonical = Self.key(offset.patternID, SignalID.canonical(offset.signalID))
            if offsetIndex[canonical] == nil { offsetIndex[canonical] = offset }
        }
        for offset in offsets {
            offsetIndex[Self.key(offset.patternID, offset.signalID)] = offset
        }
        self.offsetsByKey = offsetIndex

        var splitIndex: [String: SplitTime] = [:]
        for split in splits {
            let canonical = Self.key(
                split.patternID, SignalID.canonical(split.signalID), split.phase
            )
            if splitIndex[canonical] == nil { splitIndex[canonical] = split }
        }
        for split in splits {
            splitIndex[Self.key(split.patternID, split.signalID, split.phase)] = split
        }
        self.splitsByKey = splitIndex

        self.scheduleSteps = schedule
        self.corridors = corridors

        var bySignal: [String: [PhaseSequenceEntry]] = [:]
        for entry in phaseSequence {
            bySignal[SignalID.canonical(entry.signalID), default: []].append(entry)
        }
        self.sequenceBySignal = bySignal.mapValues {
            $0.sorted { ($0.ring, $0.position) < ($1.ring, $1.position) }
        }

        // Free last: it is the backdrop the others are read against, and a
        // picker that opens on it is opening on nothing.
        self.patterns = patterns.sorted {
            if $0.isFree != $1.isFree { return !$0.isFree }
            return $0.displayName.localizedStandardCompare($1.displayName)
                == .orderedAscending
        }
    }

    public var isEmpty: Bool { patternsByID.isEmpty }
    public var hasSchedule: Bool { !scheduleSteps.isEmpty }
    /// Patterns that actually hold signals to a cycle.
    public var coordinatedPatterns: [CoordPattern] { patterns.filter { !$0.isFree } }

    public func pattern(id: String) -> CoordPattern? { patternsByID[id] }

    public func offset(patternID: String, signalID: String) -> CoordOffset? {
        offsetsByKey[Self.key(patternID, signalID)]
            ?? offsetsByKey[Self.key(patternID, SignalID.canonical(signalID))]
    }

    public func split(patternID: String, signalID: String, phase: Int) -> SplitTime? {
        splitsByKey[Self.key(patternID, signalID, phase)]
            ?? splitsByKey[Self.key(patternID, SignalID.canonical(signalID), phase)]
    }

    /// The phase the files say is coordinated here, when they say.
    ///
    /// Authoritative over anything derived from the direction of travel: it
    /// varies by pattern, which no derivation from geometry can reproduce.
    public func coordinatedPhase(patternID: String, signalID: String) -> Int? {
        offset(patternID: patternID, signalID: signalID)?.coordinatedPhase
    }

    /// Whether this signal sits out the pattern while the rest of the corridor
    /// runs it.
    public func runsFree(patternID: String, signalID: String) -> Bool {
        if pattern(id: patternID)?.isFree == true { return true }
        return offset(patternID: patternID, signalID: signalID)?.runsFree ?? false
    }

    /// Patterns that mention this signal at all, for a per-signal picker.
    public func patterns(coveringSignalID signalID: String) -> [CoordPattern] {
        patterns.filter { offset(patternID: $0.patternID, signalID: signalID) != nil }
    }

    public func sequence(forSignalID signalID: String) -> [PhaseSequenceEntry] {
        sequenceBySignal[SignalID.canonical(signalID)] ?? []
    }

    public func timeZone(for pattern: CoordPattern) -> TimeZone {
        if let identifier = pattern.timeZoneIdentifier,
           let zone = TimeZone(identifier: identifier) {
            return zone
        }
        // The corridor carries it in the current format; the pattern did in
        // the old one.
        if let systemID = pattern.systemID,
           let corridor = corridors.first(where: { $0.corridorID == systemID }),
           let identifier = corridor.timeZoneIdentifier,
           let zone = TimeZone(identifier: identifier) {
            return zone
        }
        return .current
    }

    /// The calendar to read a corridor's schedule in.
    ///
    /// A time-of-day table is written in the agency's local time, and a phone
    /// does not have to be in it. Using the device's zone would put the
    /// afternoon plan on screen while the corridor was still running the
    /// midday one.
    public func calendar(forSystemID systemID: String?, base: Calendar = .current) -> Calendar {
        guard let systemID,
              let corridor = corridors.first(where: { $0.corridorID == systemID }),
              let identifier = corridor.timeZoneIdentifier,
              let zone = TimeZone(identifier: identifier)
        else { return base }
        var calendar = base
        calendar.timeZone = zone
        return calendar
    }

    // MARK: - Time of day

    /// What the table says is running, and until when.
    ///
    /// Steps are matched against the date in force rather than a weekday
    /// number alone, so a holiday rule — the Monday between 25 and 31 May —
    /// can take the corridor out of coordination for the day. Where two steps
    /// cover the same instant the higher priority wins, which is how the
    /// extractor marks a holiday override; a tie goes to the later start.
    public func state(
        at date: Date, systemID: String? = nil, calendar: Calendar = .current
    ) -> ScheduleState {
        guard !scheduleSteps.isEmpty else { return ScheduleState() }

        let candidates = scheduleSteps.filter {
            systemID == nil || $0.systemID == nil || $0.systemID == systemID
        }
        guard !candidates.isEmpty else { return ScheduleState() }

        let now = date.timeIntervalSince1970
        var best: (window: (start: Double, end: Double), step: CoordScheduleStep)?

        // Yesterday as well as today: a window written 18:30 → 07:15 belongs to
        // the day it started on, and at 06:00 that is yesterday.
        for dayOffset in [0, -1] {
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: date)
            else { continue }
            let midnight = calendar.startOfDay(for: day).timeIntervalSince1970

            for step in candidates where step.covers(day, calendar: calendar) {
                let start = midnight + step.startSeconds
                let end = midnight + Self.endSeconds(of: step, among: candidates, on: day,
                                                     calendar: calendar)
                guard now >= start, now < end else { continue }

                if let current = best {
                    let better = (step.priority, start) > (current.step.priority,
                                                           current.window.start)
                    if !better { continue }
                }
                best = (window: (start: start, end: end), step: step)
            }
        }

        if let best {
            return Self.state(
                for: best.step, from: best.window.start, to: best.window.end,
                free: best.step.isFree || pattern(id: best.step.patternID)?.isFree == true
            )
        }

        return carriedOver(to: date, among: candidates, calendar: calendar)
    }

    /// What is running before the day's first action.
    ///
    /// A time-of-day row is an instruction to change plan, not a window: the
    /// controller runs what it was last told to until the next row fires. So
    /// the hours between midnight and the first action belong to the last
    /// action of the most recent day that had one — on this corridor, Sunday's
    /// free plan is still in force at three on Monday morning, because the
    /// weekday table's first entry is at 07:15.
    ///
    /// Deliberately only across a day boundary. Within a day an explicit end
    /// time means what it says, so a table with one short row does not claim
    /// its pattern is running all afternoon.
    private func carriedOver(
        to date: Date, among steps: [CoordScheduleStep], calendar: Calendar
    ) -> ScheduleState {
        let midnight = calendar.startOfDay(for: date).timeIntervalSince1970
        let todayFirst = steps
            .filter { $0.covers(date, calendar: calendar) }
            .map(\.startSeconds)
            .min()

        // Past the day's first action, a gap is a real gap: the table had
        // something to say about this time and said it was over.
        if let todayFirst, date.timeIntervalSince1970 >= midnight + todayFirst {
            return ScheduleState()
        }

        for back in 1...7 {
            guard let day = calendar.date(byAdding: .day, value: -back, to: date),
                  let last = steps
                    .filter({ $0.covers(day, calendar: calendar) })
                    .max(by: { ($0.startSeconds, $0.priority) < ($1.startSeconds, $1.priority) })
            else { continue }

            let start = calendar.startOfDay(for: day).timeIntervalSince1970 + last.startSeconds
            return Self.state(
                for: last,
                from: start,
                to: midnight + (todayFirst ?? 86_400),
                free: last.isFree || pattern(id: last.patternID)?.isFree == true
            )
        }

        return ScheduleState()
    }

    private static func state(
        for step: CoordScheduleStep, from: Double, to: Double, free: Bool
    ) -> ScheduleState {
        ScheduleState(
            patternID: step.patternID,
            isFree: free,
            since: Date(timeIntervalSince1970: from),
            until: Date(timeIntervalSince1970: to),
            dayLabel: step.label
        )
    }

    /// Where a step ends, in seconds after its own day's midnight.
    ///
    /// An explicit end at or before the start runs past midnight, so a day is
    /// added. With no explicit end the step runs until the next one fires,
    /// which is how a controller's table actually behaves: each row is an
    /// instruction to change plan, not a window, so Sunday's last plan is
    /// still running at two o'clock on Monday morning. Looking forward across
    /// days rather than stopping at midnight is what makes that come out
    /// right.
    private static func endSeconds(
        of step: CoordScheduleStep,
        among steps: [CoordScheduleStep],
        on day: Date,
        calendar: Calendar
    ) -> Double {
        if let end = step.endSeconds {
            return end > step.startSeconds ? end : end + 86_400
        }

        if let next = steps
            .filter({
                $0.covers(day, calendar: calendar) && $0.startSeconds > step.startSeconds
            })
            .map(\.startSeconds)
            .min() {
            return next
        }

        let midnight = calendar.startOfDay(for: day).timeIntervalSince1970
        for ahead in 1...7 {
            guard let future = calendar.date(byAdding: .day, value: ahead, to: day),
                  let first = steps
                    .filter({ $0.covers(future, calendar: calendar) })
                    .map(\.startSeconds)
                    .min()
            else { continue }
            // Measured between the two midnights rather than as a multiple of
            // 86,400, because a day either side of a clock change is not.
            return calendar.startOfDay(for: future).timeIntervalSince1970 - midnight + first
        }

        // One row, covering one day type, and nothing else all week.
        return 7 * 86_400
    }

    /// Which pattern the schedule says is running, or nil while free.
    ///
    /// The narrow form, kept for callers that only want a pattern to draw
    /// with. `state(at:)` says why there is nothing, which is the part worth
    /// putting on a screen.
    public func patternID(
        at date: Date, systemID: String? = nil, calendar: Calendar = .current
    ) -> String? {
        state(at: date, systemID: systemID, calendar: calendar).coordinatedPatternID
    }

    /// 1 is Monday, 7 is Sunday. `Calendar` counts from Sunday, so this shifts.
    static func isoWeekday(of date: Date, calendar: Calendar) -> Int {
        let sundayFirst = calendar.component(.weekday, from: date)
        return sundayFirst == 1 ? 7 : sundayFirst - 1
    }

    static func secondsAfterMidnight(_ date: Date, calendar: Calendar) -> Double {
        date.timeIntervalSince1970 - calendar.startOfDay(for: date).timeIntervalSince1970
    }

    // MARK: - Keys

    private static func key(_ pattern: String, _ signal: String) -> String {
        "\(pattern)#\(signal)"
    }

    private static func key(_ pattern: String, _ signal: String, _ phase: Int) -> String {
        "\(pattern)#\(signal)#\(phase)"
    }
}

extension GTSSFeed {
    /// This feed's coordination, joined. Empty when it carried no coord files.
    public var coordinationPlan: CoordinationPlan {
        CoordinationPlan(
            patterns: coordPatterns, offsets: coordOffsets,
            splits: splits, schedule: coordSchedule,
            corridors: feedCorridors, phaseSequence: phaseSequence
        )
    }
}
