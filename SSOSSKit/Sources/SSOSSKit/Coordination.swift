//
//  Coordination.swift
//  SSOSSKit
//
//  Signal coordination: cycle, offset, split, and the time-of-day table that
//  says which of them is running.
//
//  None of this is in GTSS. A GTSS feed describes where signals are and which
//  phase serves which approach; it says nothing about when those phases run.
//  A time space diagram needs both, so these records come from extra files
//  shipped alongside the feed — or, increasingly, in a zip of their own,
//  because the timing comes out of controller sheets rather than out of the
//  inventory.
//
//  ### The file layout
//
//  Written by `timing2gtss`, which reads Trafficware/Cubic ATMS.now timing
//  sheets:
//
//    corridors.txt         one coordinated group: name, direction, time zone
//    corridorSignals.txt   its signals, in order, with the direction at each
//    Patterns.txt          pattern id, cycle, and where the offset is measured
//    PatternSignals.txt    per-signal offset and coordinated phase
//    Splits.txt            per-phase split, inclusive of yellow and all-red
//    Schedule.txt          day type and time window to pattern
//    PhaseSequence.txt     ring, barrier and position — read, not yet drawn
//    warnings.txt          what the extractor wants a human to look at
//
//  The earlier placeholder spellings (`coord_patterns`, `coord_offsets`,
//  `coord_schedule`, and the column names that went with them) are still
//  accepted. Reading both costs a list of aliases; refusing one would cost
//  somebody a feed that used to work.
//
//  ### Free is an answer, not a gap
//
//  Most of the week a corridor is not coordinated at all. The sheets say so
//  explicitly — a pattern with a cycle of zero, scheduled like any other — so
//  free operation is carried as a pattern rather than dropped as a bad row.
//  A diagram that draws nothing because the corridor is running free is
//  correct; one that draws nothing because the file failed to parse is not,
//  and the two must not look the same.
//

import Foundation

// MARK: - Offset reference

/// The instant in a signal's cycle that its offset actually points at.
///
/// This is per-controller, not per-agency: the same corridor can mix
/// conventions, and the choice is invisible in the data. Getting it wrong
/// slides every band by up to a full green while the diagram still looks
/// entirely plausible, which is why it is a declared value with no clever
/// default and why the UI names which one drew a given band.
public enum OffsetReference: String, Codable, Sendable, CaseIterable {
    /// The offset points at the moment the coordinated phase turns green.
    case beginGreen = "begin_green"
    /// The offset points at the end of coordinated green — the yield point,
    /// where yellow begins.
    case endGreen = "end_green"
    /// The offset points at the end of the yellow, where all-red begins.
    case endYellow = "end_yellow"
    /// The offset points at the end of all-red: the phase is fully over.
    case endAllRed = "end_all_red"
    /// The offset points at local cycle zero, which is not the coordinated
    /// green. Needs `coordGreenLagSeconds` to say how far apart they are,
    /// because phase sequence is not in a GTSS feed.
    case localZero = "local_zero"

    /// How long after the coordinated green begins this reference point falls.
    ///
    /// Subtracting it from the offset gives the green start, which is the one
    /// instant the band generator needs.
    public func secondsAfterGreenStart(
        green: Double, yellow: Double, allRed: Double, localZeroLag: Double
    ) -> Double {
        switch self {
        case .beginGreen: 0
        case .endGreen: green
        case .endYellow: green + yellow
        case .endAllRed: green + yellow + allRed
        // Local zero sits *before* the green rather than after it, so the lag
        // is negative in this frame.
        case .localZero: -localZeroLag
        }
    }

    public var label: String {
        switch self {
        case .beginGreen: "Start of coordinated green"
        case .endGreen: "End of coordinated green"
        case .endYellow: "End of yellow"
        case .endAllRed: "End of all-red"
        case .localZero: "Local cycle zero"
        }
    }

    /// Match a controller's own spelling.
    ///
    /// Punctuation and case are thrown away first, so `BegGreen`,
    /// `begin_green` and `BEG GRN` are one value. Begin-of-yellow and
    /// end-of-green are the same instant written from two different columns of
    /// the same sheet, and resolve to the same case.
    public static func parse(_ raw: String) -> OffsetReference? {
        switch raw.lowercased().filter(\.isLetter) {
        case "begingreen", "beggreen", "beggrn", "startgreen", "startofgreen":
            return .beginGreen
        case "endgreen", "endgrn", "endofgreen",
             "beginyellow", "begyellow", "begyel", "begyellw", "yieldpoint":
            return .endGreen
        case "endyellow", "endyel", "endofyellow":
            return .endYellow
        case "endallred", "endred", "endofallred":
            return .endAllRed
        case "localzero", "cyclezero", "localcyclezero", "zero":
            return .localZero
        default:
            return nil
        }
    }
}

// MARK: - Records

/// A timing plan: one cycle length, shared by the signals running it.
public struct CoordPattern: Hashable, Codable, Sendable, Identifiable {
    /// A string rather than an integer: agencies use `3`, `P3` and `CAL-SB-P01`.
    public var patternID: String
    /// Zero means free operation — no cycle, so no bands.
    public var cycleLengthSeconds: Double
    public var name: String?
    /// The controller's own pattern number, where the sheet carries one.
    /// 254 is the usual code for free and 255 for flash.
    public var patternNumber: Int?
    /// Groups patterns and schedule steps, so two corridors with different
    /// plans can live in one feed. The corridor id, in the current format.
    public var systemID: String?
    /// Used by any signal that does not declare its own.
    public var offsetReference: OffsetReference
    /// Seconds after local midnight that the master clock calls zero.
    public var masterReferenceSeconds: Double
    /// IANA identifier. Nil falls back to the device's zone.
    public var timeZoneIdentifier: String?

    public var id: String { patternID }

    public init(
        patternID: String,
        cycleLengthSeconds: Double,
        name: String? = nil,
        patternNumber: Int? = nil,
        systemID: String? = nil,
        offsetReference: OffsetReference = .beginGreen,
        masterReferenceSeconds: Double = 0,
        timeZoneIdentifier: String? = nil
    ) {
        self.patternID = patternID
        self.cycleLengthSeconds = cycleLengthSeconds
        self.name = name
        self.patternNumber = patternNumber
        self.systemID = systemID
        self.offsetReference = offsetReference
        self.masterReferenceSeconds = masterReferenceSeconds
        self.timeZoneIdentifier = timeZoneIdentifier
    }

    /// No cycle means the signals are not being held to one: each runs free on
    /// its own detection. Nothing can be drawn, and that is the right answer
    /// rather than a missing one.
    public var isFree: Bool { cycleLengthSeconds <= 0 }

    /// Short enough for a picker row.
    ///
    /// The extractor writes a description that carries the whole schedule —
    /// "Pattern 1 - WEEKDAY 07:15-09:00; WEEKDAY 11:30-16:00" — which is worth
    /// keeping but is not a label. Everything before the dash is.
    public var displayName: String {
        guard let name, !name.isEmpty else { return "Pattern \(patternID)" }
        return name.components(separatedBy: " - ").first.map {
            $0.trimmingCharacters(in: .whitespaces)
        } ?? name
    }

    /// The full description, when the files carried one.
    public var summary: String? { name }
}

/// What one signal does under one pattern.
public struct CoordOffset: Hashable, Codable, Sendable {
    public var patternID: String
    public var signalID: String
    public var offsetSeconds: Double
    /// Set when this signal runs a different cycle from the pattern's —
    /// half-cycling a minor intersection is the usual reason.
    public var cycleLengthSeconds: Double?
    /// Per-controller override of the pattern's reference point.
    public var offsetReference: OffsetReference?
    /// Seconds from local cycle zero to the coordinated green. Only consulted
    /// when the reference in force is `.localZero`.
    public var coordGreenLagSeconds: Double?
    /// The phases the sheet says are coordinated here.
    ///
    /// Authoritative when `declaresPhase` is true. It varies by pattern — the
    /// same signal can coordinate on 4 in the morning plan and 8 in the
    /// afternoon one, because the sequence differs — which is something no
    /// amount of deriving from the direction of travel could ever produce.
    public var coordPhases: [Int]
    /// True when the file carried a coordinated-phase column for this row,
    /// whether or not it was filled in. Without it, an empty value means
    /// "not stated"; with it, an empty value means "free at this signal".
    public var declaresPhase: Bool
    /// The intersection whose clock the offset is measured against, where the
    /// sheet names one. The master.
    public var referenceSignalID: String?
    public var note: String?

    public init(
        patternID: String,
        signalID: String,
        offsetSeconds: Double,
        cycleLengthSeconds: Double? = nil,
        offsetReference: OffsetReference? = nil,
        coordGreenLagSeconds: Double? = nil,
        coordPhases: [Int] = [],
        declaresPhase: Bool = false,
        referenceSignalID: String? = nil,
        note: String? = nil
    ) {
        self.patternID = patternID
        self.signalID = signalID
        self.offsetSeconds = offsetSeconds
        self.cycleLengthSeconds = cycleLengthSeconds
        self.offsetReference = offsetReference
        self.coordGreenLagSeconds = coordGreenLagSeconds
        self.coordPhases = coordPhases
        self.declaresPhase = declaresPhase
        self.referenceSignalID = referenceSignalID
        self.note = note
    }

    /// The coordinated phase, where the file states one.
    public var coordinatedPhase: Int? { coordPhases.first }

    /// True when this signal sits out the pattern: the corridor is
    /// coordinated, this intersection is not part of it.
    public var runsFree: Bool { declaresPhase && coordPhases.isEmpty }
}

/// One phase's share of one signal's cycle under one pattern.
public struct SplitTime: Hashable, Codable, Sendable {
    public var patternID: String
    public var signalID: String
    public var phase: Int
    /// Seconds, **inclusive of yellow and all-red** — the standard definition,
    /// so green is this minus the clearance intervals from `basic_timings.txt`.
    public var splitSeconds: Double
    /// Reserved. Unused while only the coordinated phase is drawn; carried so
    /// full ring-barrier reconstruction needs no format change.
    public var ring: Int?
    public var barrier: Int?

    public init(
        patternID: String,
        signalID: String,
        phase: Int,
        splitSeconds: Double,
        ring: Int? = nil,
        barrier: Int? = nil
    ) {
        self.patternID = patternID
        self.signalID = signalID
        self.phase = phase
        self.splitSeconds = splitSeconds
        self.ring = ring
        self.barrier = barrier
    }
}

/// One position in one signal's ring-barrier sequence.
///
/// Read and carried but not yet drawn. It is what a full cycle diagram — every
/// phase, not just the coordinated one — would be built from, and reading it
/// now means that is a drawing change later rather than a format change.
public struct PhaseSequenceEntry: Hashable, Codable, Sendable {
    public var signalID: String
    public var sequenceID: String
    public var ring: Int
    public var position: Int
    public var phase: Int
    public var barrier: String?

    public init(
        signalID: String,
        sequenceID: String,
        ring: Int,
        position: Int,
        phase: Int,
        barrier: String? = nil
    ) {
        self.signalID = signalID
        self.sequenceID = sequenceID
        self.ring = ring
        self.position = position
        self.phase = phase
        self.barrier = barrier
    }
}

// MARK: - The time-of-day table

/// A date rule that is not a plain weekday: the floating holidays a controller
/// schedule carries, written by the extractor as
/// `SPECIAL_MONDAY_MAY_D25-31` — the Monday that falls between the 25th and
/// the 31st of May, which is Memorial Day.
///
/// Worth parsing rather than ignoring: these rows are exactly the ones that
/// take a corridor out of coordination for a day, and a diagram still drawing
/// bands on Thanksgiving would be confidently wrong on the one day somebody
/// might be out driving an empty arterial.
public struct SpecialDayRule: Hashable, Codable, Sendable {
    /// ISO weekday: 1 is Monday, 7 is Sunday.
    public var weekday: Int
    public var month: Int
    public var firstDay: Int
    public var lastDay: Int

    public init(weekday: Int, month: Int, firstDay: Int, lastDay: Int) {
        self.weekday = weekday
        self.month = month
        self.firstDay = firstDay
        self.lastDay = lastDay
    }

    public func matches(_ date: Date, calendar: Calendar) -> Bool {
        let parts = calendar.dateComponents([.month, .day], from: date)
        guard let month = parts.month, let day = parts.day,
              month == self.month, day >= firstDay, day <= lastDay
        else { return false }
        return CoordinationPlan.isoWeekday(of: date, calendar: calendar) == weekday
    }

    /// `SPECIAL_MONDAY_MAY_D25-31`, and nothing else.
    public static func parse(_ raw: String) -> SpecialDayRule? {
        let parts = raw.uppercased().split(separator: "_").map(String.init)
        guard parts.count >= 4, parts[0] == "SPECIAL",
              let weekday = CoordScheduleStep.weekdayNumber(parts[1]),
              let month = Self.monthNumber(parts[2])
        else { return nil }

        let days = parts[3].hasPrefix("D") ? String(parts[3].dropFirst()) : parts[3]
        let bounds = days.split(separator: "-").compactMap { Int($0) }
        guard let first = bounds.first else { return nil }
        return SpecialDayRule(
            weekday: weekday, month: month,
            firstDay: first, lastDay: bounds.count > 1 ? bounds[1] : first
        )
    }

    static func monthNumber(_ raw: String) -> Int? {
        let names = [
            "JAN", "FEB", "MAR", "APR", "MAY", "JUN",
            "JUL", "AUG", "SEP", "OCT", "NOV", "DEC",
        ]
        let key = String(raw.prefix(3)).uppercased()
        return names.firstIndex(of: key).map { $0 + 1 }
    }
}

/// One step of a time-of-day table.
public struct CoordScheduleStep: Hashable, Codable, Sendable {
    /// The reserved value a step uses to mean "no coordination" — free or
    /// flash. Nothing is drawn for those.
    public static let freePatternID = "free"

    public var patternID: String
    /// ISO weekdays: 1 is Monday, 7 is Sunday. Empty when `special` carries
    /// the rule instead.
    public var days: Set<Int>
    /// A floating-date rule, for a holiday row.
    public var special: SpecialDayRule?
    /// Seconds after local midnight. May exceed 86,400 for an after-midnight
    /// step, as GTFS allows.
    public var startSeconds: Double
    /// Absent means "until the next step", which is how a controller's table
    /// actually behaves and removes any chance of a gap. A value at or below
    /// `startSeconds` means the step runs past midnight.
    public var endSeconds: Double?
    public var systemID: String?
    /// Higher wins where two steps cover the same instant. The extractor
    /// writes 10 for an ordinary day and 20 for a holiday override.
    public var priority: Int
    /// The day type as written, for a screen to show.
    public var label: String?

    public init(
        patternID: String,
        days: Set<Int>,
        special: SpecialDayRule? = nil,
        startSeconds: Double,
        endSeconds: Double? = nil,
        systemID: String? = nil,
        priority: Int = 0,
        label: String? = nil
    ) {
        self.patternID = patternID
        self.days = days
        self.special = special
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.systemID = systemID
        self.priority = priority
        self.label = label
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        patternID = try container.decode(String.self, forKey: .patternID)
        days = try container.decodeIfPresent(Set<Int>.self, forKey: .days) ?? []
        special = try container.decodeIfPresent(SpecialDayRule.self, forKey: .special)
        startSeconds = try container.decode(Double.self, forKey: .startSeconds)
        endSeconds = try container.decodeIfPresent(Double.self, forKey: .endSeconds)
        systemID = try container.decodeIfPresent(String.self, forKey: .systemID)
        priority = try container.decodeIfPresent(Int.self, forKey: .priority) ?? 0
        label = try container.decodeIfPresent(String.self, forKey: .label)
    }

    /// True when the step names free or flash by one of the reserved spellings.
    ///
    /// A pattern whose cycle is zero is also free, but that cannot be told from
    /// the step alone — `CoordinationPlan` resolves it against the patterns.
    public var isFree: Bool {
        let id = patternID.lowercased()
        return id == Self.freePatternID || id == "flash"
            || id.hasSuffix("-free") || id.hasSuffix("-flash")
    }

    /// Whether this step's day rule covers a given date.
    public func covers(_ date: Date, calendar: Calendar) -> Bool {
        if let special { return special.matches(date, calendar: calendar) }
        return days.contains(CoordinationPlan.isoWeekday(of: date, calendar: calendar))
    }

    // MARK: Day types

    /// Turn a `day_type` into a set of ISO weekdays, or a floating-date rule.
    ///
    /// Handles everything the extractor emits — `DAILY`, `WEEKDAY`, `WEEKEND`,
    /// `SATURDAY`, `MON|WED|FRI`, `SPECIAL_...` — and returns nil for anything
    /// it does not recognise, which the reader reports rather than guessing at.
    public static func dayRule(_ raw: String) -> (days: Set<Int>, special: SpecialDayRule?)? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.uppercased().hasPrefix("SPECIAL") {
            return SpecialDayRule.parse(trimmed).map { (days: [], special: $0) }
        }

        var days: Set<Int> = []
        for token in trimmed.uppercased().split(whereSeparator: { "|,+ /".contains($0) }) {
            switch token {
            case "DAILY", "EVERYDAY", "ALL", "ALLDAYS":
                days.formUnion(1...7)
            case "WEEKDAY", "WEEKDAYS":
                days.formUnion(1...5)
            case "WEEKEND", "WEEKENDS":
                days.formUnion([6, 7])
            default:
                guard let number = weekdayNumber(String(token)) else { return nil }
                days.insert(number)
            }
        }
        return days.isEmpty ? nil : (days: days, special: nil)
    }

    /// ISO weekday from a name or its three-letter abbreviation.
    static func weekdayNumber(_ raw: String) -> Int? {
        let names = ["MON", "TUE", "WED", "THU", "FRI", "SAT", "SUN"]
        let key = String(raw.uppercased().prefix(3))
        return names.firstIndex(of: key).map { $0 + 1 }
    }
}

// MARK: - Corridors declared by the feed

/// A coordinated group, as the timing files describe it.
///
/// Distinct from `Corridor`, which is the app's own object with geometry and
/// stations worked out. This is only what the file said: an id, a name, an
/// order, and a time zone. Turning one into the other needs the signal
/// inventory, which these files do not carry.
public struct FeedCorridor: Hashable, Codable, Sendable, Identifiable {
    public var corridorID: String
    public var name: String
    public var notes: String?
    /// `NB`, `SB`, `EB`, `WB` — the direction the coordination is designed for.
    public var primaryDirection: String?
    public var referenceClock: String?
    public var timeZoneIdentifier: String?
    /// Signal ids in travel order, with the direction at each.
    public var signals: [FeedCorridorSignal]

    public var id: String { corridorID }

    public init(
        corridorID: String,
        name: String,
        notes: String? = nil,
        primaryDirection: String? = nil,
        referenceClock: String? = nil,
        timeZoneIdentifier: String? = nil,
        signals: [FeedCorridorSignal] = []
    ) {
        self.corridorID = corridorID
        self.name = name
        self.notes = notes
        self.primaryDirection = primaryDirection
        self.referenceClock = referenceClock
        self.timeZoneIdentifier = timeZoneIdentifier
        self.signals = signals
    }
}

public struct FeedCorridorSignal: Hashable, Codable, Sendable {
    public var corridorID: String
    public var sequence: Int
    public var signalID: String
    /// `NB`, `SB`, `EB`, `WB` at this signal, which is what decides the phase.
    public var direction: String?

    public init(corridorID: String, sequence: Int, signalID: String, direction: String? = nil) {
        self.corridorID = corridorID
        self.sequence = sequence
        self.signalID = signalID
        self.direction = direction
    }

    /// The leg a driver on this corridor uses here.
    public var leg: LegIndex? {
        switch direction?.uppercased().filter(\.isLetter) {
        case "NB", "N", "NORTH", "NORTHBOUND": .northbound
        case "EB", "E", "EAST", "EASTBOUND": .eastbound
        case "SB", "S", "SOUTH", "SOUTHBOUND": .southbound
        case "WB", "W", "WEST", "WESTBOUND": .westbound
        default: nil
        }
    }
}

// MARK: - File and column names

/// Every file name the reader looks for, in the order it tries them.
///
/// The first spelling in each list is the current one; the rest are accepted
/// so a feed written against the earlier placeholder layout still loads.
public enum CoordFiles {
    public static let patterns = ["Patterns", "coord_patterns"]
    public static let patternSignals = ["PatternSignals", "coord_offsets"]
    public static let splits = ["Splits", "splits"]
    public static let schedule = ["Schedule", "coord_schedule"]
    public static let corridors = ["corridors", "Corridors"]
    public static let corridorSignals = [
        "corridorSignals", "CorridorSignals", "corridor_signals",
    ]
    public static let phaseSequence = ["PhaseSequence", "phase_sequence"]

    /// Not a table: free text the extractor wants a human to read.
    public static let warnings = "warnings.txt"

    /// Both extensions are accepted: GTSS ships `.txt`, but timing sheets are
    /// usually exported as `.csv` and renaming them is a pointless step.
    public static let extensions = ["txt", "csv"]

    /// Candidate file names for one logical table, in the order they are tried.
    public static func names(_ stems: [String]) -> [String] {
        stems.flatMap { stem in extensions.map { "\(stem).\($0)" } }
    }

    /// The name to use when reporting a problem with a table nobody named.
    public static func label(_ stems: [String]) -> String { "\(stems[0]).txt" }
}

// MARK: - Reading

extension GTSSFeed {

    /// Parse seconds from either a plain number or `HH:MM:SS`.
    ///
    /// Timing sheets write cycle lengths as numbers and times of day as
    /// clock strings, and both turn up in these files.
    static func seconds(_ raw: String?) -> Double? {
        guard let raw, !raw.isEmpty else { return nil }
        if let plain = Double(raw) { return plain }

        let parts = raw.split(separator: ":").map(String.init)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        var total = 0.0
        for part in parts {
            guard let value = Double(part) else { return nil }
            total = total * 60 + value
        }
        return total
    }

    /// The first of several accepted column spellings that this row carries.
    static func field(_ row: [String: String], _ names: String...) -> String? {
        for name in names {
            if let value = row[name], !value.isEmpty { return value }
        }
        return nil
    }

    static func readCoordPatterns(
        _ text: String, file: String, into issues: inout [GTSSIssue]
    ) -> [CoordPattern] {
        let rows = CSV.rows(
            text,
            requireAny: [["pattern_id"], ["cycle_length_s", "cycle_length"]],
            file: file, issues: &issues
        )

        return rows.compactMap { line, row in
            guard let patternID = row["pattern_id"], !patternID.isEmpty,
                  let cycle = seconds(field(row, "cycle_length_s", "cycle_length")),
                  cycle >= 0
            else {
                issues.append(
                    .init(
                        .warning, file,
                        "row skipped: needs a pattern_id and a cycle length", line: line
                    )
                )
                return nil
            }

            let referenceText = field(row, "reference_point", "offset_reference")
            return CoordPattern(
                patternID: patternID,
                cycleLengthSeconds: cycle,
                name: field(row, "description", "pattern_name"),
                patternNumber: field(row, "pattern_number").flatMap { Int($0) },
                systemID: field(row, "corridor_id", "system_id"),
                // A free pattern leaves the reference blank, and quite
                // reasonably: there is no cycle for it to point into.
                offsetReference: cycle > 0
                    ? (reference(referenceText, file: file, line: line, into: &issues)
                        ?? .beginGreen)
                    : .beginGreen,
                masterReferenceSeconds: seconds(field(row, "master_reference_time")) ?? 0,
                timeZoneIdentifier: field(row, "timezone")
            )
        }
    }

    static func readCoordOffsets(
        _ text: String, file: String, into issues: inout [GTSSIssue]
    ) -> [CoordOffset] {
        let rows = CSV.rows(
            text,
            requireAny: [["pattern_id"], ["signal_id"], ["offset_s", "offset"]],
            file: file, issues: &issues
        )

        // Whether the file states coordinated phases at all. With the column
        // present, an empty cell means this signal sits the pattern out; with
        // it absent, it means the file simply never said, and the phase is
        // derived from the corridor instead.
        let declaresPhase = rows.first.map {
            $0.row.keys.contains("coordinated_phase") || $0.row.keys.contains("coord_phases")
        } ?? false

        return rows.compactMap { line, row in
            guard let patternID = row["pattern_id"], !patternID.isEmpty,
                  let signalID = row["signal_id"], !signalID.isEmpty,
                  let offset = seconds(field(row, "offset_s", "offset"))
            else {
                issues.append(
                    .init(
                        .warning, file,
                        "row skipped: needs a pattern_id, signal_id and offset", line: line
                    )
                )
                return nil
            }

            // `reference_point` on this table names the reference intersection,
            // not the point in the cycle — the same column name doing a
            // different job from the one it does on Patterns.
            let referenceSignal = field(row, "reference_point", "reference_signal_id")

            return CoordOffset(
                patternID: patternID,
                signalID: signalID,
                offsetSeconds: offset,
                cycleLengthSeconds: seconds(field(row, "cycle_length_s", "cycle_length")),
                offsetReference: reference(
                    field(row, "offset_reference"), file: file, line: line, into: &issues
                ),
                coordGreenLagSeconds: seconds(field(row, "coord_green_lag")),
                coordPhases: phaseList(field(row, "coordinated_phase", "coord_phases")),
                declaresPhase: declaresPhase,
                referenceSignalID: referenceSignal,
                note: field(row, "notes", "note")
            )
        }
    }

    static func readSplits(
        _ text: String, file: String, into issues: inout [GTSSIssue]
    ) -> [SplitTime] {
        let rows = CSV.rows(
            text,
            requireAny: [
                ["pattern_id"], ["signal_id"], ["phase_id", "phase"], ["split_s", "split"],
            ],
            file: file, issues: &issues
        )

        return rows.compactMap { line, row in
            guard let patternID = row["pattern_id"], !patternID.isEmpty,
                  let signalID = row["signal_id"], !signalID.isEmpty,
                  let phase = field(row, "phase_id", "phase").flatMap({ Int($0) }),
                  let split = seconds(field(row, "split_s", "split")), split > 0
            else {
                issues.append(
                    .init(
                        .warning, file,
                        "row skipped: needs a pattern_id, signal_id, phase and positive split",
                        line: line
                    )
                )
                return nil
            }

            return SplitTime(
                patternID: patternID,
                signalID: signalID,
                phase: phase,
                splitSeconds: split,
                ring: field(row, "ring", "ring_id").flatMap { Int($0) },
                barrier: field(row, "barrier").flatMap { Int($0) }
            )
        }
    }

    static func readPhaseSequence(
        _ text: String, file: String, into issues: inout [GTSSIssue]
    ) -> [PhaseSequenceEntry] {
        let rows = CSV.rows(
            text,
            requireAny: [["signal_id"], ["ring"], ["phase_id", "phase"]],
            file: file, issues: &issues
        )

        return rows.compactMap { line, row in
            guard let signalID = row["signal_id"], !signalID.isEmpty,
                  let ring = field(row, "ring", "ring_id").flatMap({ Int($0) }),
                  let phase = field(row, "phase_id", "phase").flatMap({ Int($0) })
            else {
                issues.append(
                    .init(
                        .warning, file,
                        "row skipped: needs a signal_id, ring and phase", line: line
                    )
                )
                return nil
            }

            return PhaseSequenceEntry(
                signalID: signalID,
                sequenceID: field(row, "sequence_id") ?? "",
                ring: ring,
                position: field(row, "position").flatMap { Int($0) } ?? 0,
                phase: phase,
                barrier: field(row, "barrier_id", "barrier")
            )
        }
    }

    static func readCoordSchedule(
        _ text: String, file: String, into issues: inout [GTSSIssue]
    ) -> [CoordScheduleStep] {
        let rows = CSV.rows(
            text, requireAny: [["pattern_id"], ["start_time"]], file: file, issues: &issues
        )

        let dayColumns = [
            "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        ]

        return rows.compactMap { line, row in
            guard let patternID = row["pattern_id"], !patternID.isEmpty,
                  let start = seconds(row["start_time"])
            else {
                issues.append(
                    .init(
                        .warning, file,
                        "row skipped: needs a pattern_id and start_time", line: line
                    )
                )
                return nil
            }

            var days: Set<Int> = []
            var special: SpecialDayRule?
            var label: String?

            if let dayType = field(row, "day_type", "days") {
                guard let rule = CoordScheduleStep.dayRule(dayType) else {
                    issues.append(
                        .init(
                            .warning, file,
                            "row skipped: day_type \"\(dayType)\" was not understood",
                            line: line
                        )
                    )
                    return nil
                }
                days = rule.days
                special = rule.special
                label = dayType
            } else {
                // The older one-column-per-day layout.
                for (index, column) in dayColumns.enumerated() where row[column] == "1" {
                    days.insert(index + 1)
                }
            }

            guard !days.isEmpty || special != nil else {
                issues.append(
                    .init(.warning, file, "row skipped: no days are set", line: line)
                )
                return nil
            }

            return CoordScheduleStep(
                patternID: patternID,
                days: days,
                special: special,
                startSeconds: start,
                endSeconds: seconds(row["end_time"]),
                systemID: field(row, "corridor_id", "system_id"),
                priority: field(row, "priority").flatMap { Int($0) } ?? 0,
                label: label
            )
        }
    }

    static func readFeedCorridors(
        _ text: String, file: String, into issues: inout [GTSSIssue]
    ) -> [FeedCorridor] {
        let rows = CSV.rows(
            text, requireAny: [["corridor_id"]], file: file, issues: &issues
        )

        return rows.compactMap { line, row in
            guard let corridorID = row["corridor_id"], !corridorID.isEmpty else {
                issues.append(
                    .init(.warning, file, "row skipped: needs a corridor_id", line: line)
                )
                return nil
            }
            return FeedCorridor(
                corridorID: corridorID,
                name: field(row, "name") ?? corridorID,
                notes: field(row, "description"),
                primaryDirection: field(row, "primary_direction"),
                referenceClock: field(row, "reference_clock"),
                timeZoneIdentifier: field(row, "timezone")
            )
        }
    }

    static func readFeedCorridorSignals(
        _ text: String, file: String, into issues: inout [GTSSIssue]
    ) -> [FeedCorridorSignal] {
        let rows = CSV.rows(
            text, requireAny: [["corridor_id"], ["signal_id"]], file: file, issues: &issues
        )

        return rows.enumerated().compactMap { offset, entry in
            let (line, row) = entry
            guard let corridorID = row["corridor_id"], !corridorID.isEmpty,
                  let signalID = row["signal_id"], !signalID.isEmpty
            else {
                issues.append(
                    .init(
                        .warning, file,
                        "row skipped: needs a corridor_id and signal_id", line: line
                    )
                )
                return nil
            }
            return FeedCorridorSignal(
                corridorID: corridorID,
                // File order is the fallback, so a file with no sequence column
                // still comes out in the order it was written.
                sequence: field(row, "sequence", "order").flatMap { Int($0) } ?? offset + 1,
                signalID: signalID,
                direction: field(row, "direction")
            )
        }
    }

    /// An unrecognised reference is a warning and a fallback, never a failed
    /// load: the list of conventions is open-ended, and losing a whole corridor
    /// over one unfamiliar spelling would be the wrong trade.
    private static func reference(
        _ raw: String?, file: String, line: Int, into issues: inout [GTSSIssue]
    ) -> OffsetReference? {
        guard let raw, !raw.isEmpty else { return nil }
        if let known = OffsetReference.parse(raw) { return known }

        issues.append(
            .init(
                .warning, file,
                "unrecognised offset reference \"\(raw)\" — using the pattern's instead",
                line: line
            )
        )
        return nil
    }

    /// `2;6`, `2 6` or `2,6` inside a quoted field all mean the same thing.
    private static func phaseList(_ raw: String?) -> [Int] {
        guard let raw, !raw.isEmpty else { return [] }
        return raw
            .split(whereSeparator: { ";, ".contains($0) })
            .compactMap { Int($0) }
    }
}
