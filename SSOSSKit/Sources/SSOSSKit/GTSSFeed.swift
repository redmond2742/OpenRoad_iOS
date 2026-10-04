//
//  GTSSFeed.swift
//  SSOSSKit
//
//  Ported from ssoss/core/gtss.py.
//
//  GTSS (General Traffic Signal Specification) ships a signal inventory as a
//  zip of comma-separated .txt files, the same shape GTFS uses. SSOSS needs two
//  of them:
//
//      signals.txt     signal_id, agency_id, latitude, longitude
//      approaches.txt  approach_id, signal_id, street_name, compass_bearing,
//                      posted_speed, free_right
//
//      phases.txt      phase, signal_id, movement_type, approach_id
//      basic_timings.txt
//                      phase, signal_id, yellow, all_red, min_green
//
//  The last two are optional and describe signal *timing* rather than geometry.
//  They are read for one reason: a controller's own log is keyed on phase
//  numbers, so anything meant to be compared against one has to speak the same
//  language, and `phases.txt` is the only place the phase behind an approach is
//  written down. `detectors.txt` is still ignored.
//
//  Parsing is deliberately forgiving: a row that will not parse is skipped and
//  recorded as an issue rather than aborting the load, so one bad latitude does
//  not cost you the other ninety-eight signals. Callers decide whether the
//  issues matter.
//

import Foundation

// MARK: - Records

public struct GTSSIssue: Hashable, Codable, Sendable, CustomStringConvertible {
    public enum Severity: String, Codable, Sendable {
        case error = "ERROR"
        case warning = "WARNING"
    }

    public var severity: Severity
    public var file: String
    public var message: String
    /// 1-based; the header is line 1.
    public var line: Int?

    public init(_ severity: Severity, _ file: String, _ message: String, line: Int? = nil) {
        self.severity = severity
        self.file = file
        self.message = message
        self.line = line
    }

    public var description: String {
        let where_ = line.map { "\(file):\($0)" } ?? file
        return "\(severity.rawValue) \(where_): \(message)"
    }
}

public struct GTSSSignal: Hashable, Codable, Sendable {
    public var signalID: String
    public var latitude: Double
    public var longitude: Double
    public var agencyID: String

    public init(signalID: String, latitude: Double, longitude: Double, agencyID: String = "") {
        self.signalID = signalID
        self.latitude = latitude
        self.longitude = longitude
        self.agencyID = agencyID
    }
}

/// One leg of an intersection.
///
/// `compassBearing` is the direction of travel *on* the approach — a northbound
/// approach reads near 0/360 — the same convention SSOSS uses. `postedSpeed` is
/// nil when the feed leaves it blank.
public struct GTSSApproach: Hashable, Codable, Sendable {
    public var approachID: String
    public var signalID: String
    public var streetName: String
    public var compassBearing: Double
    public var postedSpeed: Int?
    public var freeRight: String

    public init(
        approachID: String,
        signalID: String,
        streetName: String,
        compassBearing: Double,
        postedSpeed: Int? = nil,
        freeRight: String = ""
    ) {
        self.approachID = approachID
        self.signalID = signalID
        self.streetName = streetName
        self.compassBearing = compassBearing
        self.postedSpeed = postedSpeed
        self.freeRight = freeRight
    }
}

/// One phase of a signal, and the approach it serves.
///
/// `movementType` is the agency's own code: `T` through, `L` left, `R` right,
/// `TL`/`LT` a shared through-and-left, `FYA` a flashing yellow arrow, `PED` a
/// pedestrian phase. It is carried verbatim rather than parsed into an enum,
/// because the set is not closed and an unrecognised code should travel through
/// rather than be dropped.
public struct GTSSPhase: Hashable, Codable, Sendable {
    public var phase: Int
    public var signalID: String
    public var movementType: String
    public var approachID: String
    public var laneCount: Int?

    public init(
        phase: Int, signalID: String, movementType: String,
        approachID: String, laneCount: Int? = nil
    ) {
        self.phase = phase
        self.signalID = signalID
        self.movementType = movementType
        self.approachID = approachID
        self.laneCount = laneCount
    }

    /// Whether this phase carries traffic straight through the junction.
    ///
    /// A shared through-and-left counts: the head a driver in the through lane
    /// is looking at is the same one either way.
    public var servesThroughMovement: Bool {
        Self.throughMovements.contains(movementType.uppercased())
    }

    /// Exact through, which is preferred when an approach has both.
    public var isExactThrough: Bool { movementType.uppercased() == "T" }

    static let throughMovements: Set<String> = ["T", "TL", "LT", "TR", "RT"]
}

/// The programmed timing of one phase.
///
/// Only the intervals a camera could contradict are kept. This is what an
/// observed yellow gets measured against.
public struct GTSSTiming: Hashable, Codable, Sendable {
    public var phase: Int
    public var signalID: String
    public var yellowSeconds: Double?
    public var allRedSeconds: Double?
    public var minGreenSeconds: Double?

    public init(
        phase: Int, signalID: String, yellowSeconds: Double? = nil,
        allRedSeconds: Double? = nil, minGreenSeconds: Double? = nil
    ) {
        self.phase = phase
        self.signalID = signalID
        self.yellowSeconds = yellowSeconds
        self.allRedSeconds = allRedSeconds
        self.minGreenSeconds = minGreenSeconds
    }
}

public struct GTSSFeed: Sendable {
    public static let signalsFile = "signals.txt"
    public static let approachesFile = "approaches.txt"
    public static let phasesFile = "phases.txt"
    public static let timingsFile = "basic_timings.txt"
    public static let requiredFiles = [signalsFile, approachesFile]

    public var signals: [GTSSSignal]
    public var approaches: [GTSSApproach]
    /// Empty when the feed carries no `phases.txt`, which is allowed.
    public var phases: [GTSSPhase]
    /// Empty when the feed carries no `basic_timings.txt`, which is allowed.
    public var timings: [GTSSTiming]
    public var issues: [GTSSIssue]
    /// The agency name from `agency.txt`, when the feed carries one. Not
    /// required for the analysis, but worth showing in the app.
    public var agencyName: String?

    public init(
        signals: [GTSSSignal] = [],
        approaches: [GTSSApproach] = [],
        phases: [GTSSPhase] = [],
        timings: [GTSSTiming] = [],
        issues: [GTSSIssue] = [],
        agencyName: String? = nil
    ) {
        self.signals = signals
        self.approaches = approaches
        self.phases = phases
        self.timings = timings
        self.issues = issues
        self.agencyName = agencyName
    }

    public var isOK: Bool {
        !issues.contains { $0.severity == .error }
    }

    public var errorCount: Int { issues.count { $0.severity == .error } }
    public var warningCount: Int { issues.count { $0.severity == .warning } }

    /// Approaches grouped by signal, in feed order.
    public func approachesBySignal() -> [String: [GTSSApproach]] {
        var grouped: [String: [GTSSApproach]] = [:]
        for approach in approaches {
            grouped[approach.signalID, default: []].append(approach)
        }
        return grouped
    }

    public var summary: String {
        "GTSS feed: \(signals.count) signals, \(approaches.count) approaches, "
            + "\(errorCount) error(s), \(warningCount) warning(s)"
    }
}

// MARK: - Loading

public enum GTSSLoadError: Error, CustomStringConvertible {
    case unreadableArchive(underlying: Error)

    public var description: String {
        switch self {
        case .unreadableArchive(let underlying):
            "could not read the GTSS archive: \(underlying)"
        }
    }
}

public enum GTSSReader {

    /// Load a feed from the bytes of a `.zip`.
    public static func load(zipData: Data) throws -> GTSSFeed {
        let archive: MiniZip
        do {
            archive = try MiniZip(data: zipData)
        } catch {
            throw GTSSLoadError.unreadableArchive(underlying: error)
        }
        return load(from: { try archive.text(named: $0) })
    }

    /// Load a feed from a directory of loose `.txt` files.
    public static func load(directory: URL) throws -> GTSSFeed {
        load(from: { name in
            let url = directory.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            var text = try String(contentsOf: url, encoding: .utf8)
            if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
            return text
        })
    }

    /// True when this looks like a GTSS feed rather than one of the CSV inputs.
    public static func looksLikeFeed(zipData: Data) -> Bool {
        guard let archive = try? MiniZip(data: zipData) else { return false }
        return archive.contains(GTSSFeed.signalsFile)
    }

    /// The shared body: `openFile` returns a member's text, or nil if absent.
    static func load(from openFile: (String) throws -> String?) -> GTSSFeed {
        var issues: [GTSSIssue] = []
        var signals: [GTSSSignal] = []
        var approaches: [GTSSApproach] = []
        var phases: [GTSSPhase] = []
        var timings: [GTSSTiming] = []
        var agencyName: String?

        func text(_ name: String) -> String? {
            do {
                return try openFile(name)
            } catch {
                issues.append(.init(.error, name, "could not be read: \(error)"))
                return nil
            }
        }

        if let signalsText = text(GTSSFeed.signalsFile) {
            signals = readSignals(signalsText, into: &issues)
        } else {
            issues.append(.init(.error, GTSSFeed.signalsFile, "required file missing from feed"))
        }

        if let approachesText = text(GTSSFeed.approachesFile) {
            approaches = readApproaches(approachesText, into: &issues)
        } else {
            issues.append(.init(.error, GTSSFeed.approachesFile, "required file missing from feed"))
        }

        // Optional. A feed without them loads exactly as it did before they
        // were read at all, and only the phase log goes without.
        if let phasesText = try? openFile(GTSSFeed.phasesFile) {
            phases = readPhases(phasesText, into: &issues)
        }

        if let timingsText = try? openFile(GTSSFeed.timingsFile) {
            timings = readTimings(timingsText, into: &issues)
        }

        // Optional, and purely cosmetic: it gives the app something to label
        // the loaded feed with.
        if let agencyText = try? openFile("agency.txt") {
            var ignored: [GTSSIssue] = []
            let rows = CSV.rows(agencyText, required: ["agency_name"], file: "agency.txt", issues: &ignored)
            agencyName = rows.first?.row["agency_name"]
        }

        let known = Set(signals.map(\.signalID))
        let orphans = Set(approaches.map(\.signalID)).subtracting(known).sorted()
        if !orphans.isEmpty {
            issues.append(
                .init(
                    .warning, GTSSFeed.approachesFile,
                    "approach(es) reference unknown signal_id(s): \(orphans.joined(separator: ", "))"
                )
            )
        }

        return GTSSFeed(
            signals: signals, approaches: approaches, phases: phases, timings: timings,
            issues: issues, agencyName: agencyName
        )
    }

    // MARK: Files

    private static func readSignals(_ text: String, into issues: inout [GTSSIssue]) -> [GTSSSignal] {
        let file = GTSSFeed.signalsFile
        let rows = CSV.rows(
            text, required: ["signal_id", "latitude", "longitude"], file: file, issues: &issues
        )

        var signals: [GTSSSignal] = []
        var seen = Set<String>()

        for (lineNumber, row) in rows {
            let signalID = row["signal_id"] ?? ""
            guard !signalID.isEmpty else {
                issues.append(.init(.error, file, "row skipped: blank signal_id", line: lineNumber))
                continue
            }
            guard let latitude = Double(row["latitude"] ?? ""),
                  let longitude = Double(row["longitude"] ?? "")
            else {
                issues.append(
                    .init(
                        .error, file,
                        "row skipped: signal \(signalID) has a non-numeric coordinate "
                            + "(\(row["latitude"] ?? ""), \(row["longitude"] ?? ""))",
                        line: lineNumber
                    )
                )
                continue
            }
            guard (-90...90).contains(latitude), (-180...180).contains(longitude) else {
                issues.append(
                    .init(
                        .error, file,
                        "row skipped: signal \(signalID) coordinate out of range "
                            + "(\(latitude), \(longitude))",
                        line: lineNumber
                    )
                )
                continue
            }
            guard seen.insert(signalID).inserted else {
                issues.append(
                    .init(
                        .warning, file,
                        "duplicate signal_id \(signalID); keeping the first", line: lineNumber
                    )
                )
                continue
            }

            signals.append(
                GTSSSignal(
                    signalID: signalID,
                    latitude: latitude,
                    longitude: longitude,
                    agencyID: row["agency_id"] ?? ""
                )
            )
        }

        return signals
    }

    private static func readPhases(
        _ text: String, into issues: inout [GTSSIssue]
    ) -> [GTSSPhase] {
        let file = GTSSFeed.phasesFile
        let rows = CSV.rows(
            text, required: ["phase", "signal_id", "movement_type"],
            file: file, issues: &issues
        )

        var phases: [GTSSPhase] = []

        for (lineNumber, row) in rows {
            guard let phase = Int(row["phase"] ?? "") else {
                issues.append(
                    .init(
                        .warning, file,
                        "row skipped: non-numeric phase \"\(row["phase"] ?? "")\"",
                        line: lineNumber
                    )
                )
                continue
            }
            let signalID = row["signal_id"] ?? ""
            guard !signalID.isEmpty else {
                issues.append(
                    .init(.warning, file, "row skipped: blank signal_id", line: lineNumber)
                )
                continue
            }

            // A phase with no approach cannot be tied to a direction of travel,
            // so it can never be the phase a camera is watching. Kept out
            // rather than carried as an unmatchable row.
            let approachID = row["approach_id"] ?? ""
            guard !approachID.isEmpty else { continue }

            phases.append(
                GTSSPhase(
                    phase: phase,
                    signalID: signalID,
                    movementType: row["movement_type"] ?? "",
                    approachID: approachID,
                    laneCount: Int(row["num_of_lanes"] ?? "")
                )
            )
        }

        return phases
    }

    private static func readTimings(
        _ text: String, into issues: inout [GTSSIssue]
    ) -> [GTSSTiming] {
        let file = GTSSFeed.timingsFile
        let rows = CSV.rows(
            text, required: ["phase", "signal_id"], file: file, issues: &issues
        )

        return rows.compactMap { _, row in
            guard let phase = Int(row["phase"] ?? ""),
                  let signalID = row["signal_id"], !signalID.isEmpty
            else { return nil }

            // Every interval is optional. A feed that fills in yellow and
            // leaves min_green blank is still worth having, because yellow is
            // the one a camera can argue with.
            return GTSSTiming(
                phase: phase,
                signalID: signalID,
                yellowSeconds: Double(row["yellow"] ?? ""),
                allRedSeconds: Double(row["all_red"] ?? ""),
                minGreenSeconds: Double(row["min_green"] ?? "")
            )
        }
    }

    private static func readApproaches(
        _ text: String, into issues: inout [GTSSIssue]
    ) -> [GTSSApproach] {
        let file = GTSSFeed.approachesFile
        let rows = CSV.rows(
            text, required: ["approach_id", "signal_id", "compass_bearing"],
            file: file, issues: &issues
        )

        var approaches: [GTSSApproach] = []

        for (lineNumber, row) in rows {
            let approachID = row["approach_id"] ?? ""
            guard let rawBearing = Double(row["compass_bearing"] ?? "") else {
                issues.append(
                    .init(
                        .error, file,
                        "row skipped: approach \(approachID) has a non-numeric compass_bearing "
                            + "(\(row["compass_bearing"] ?? ""))",
                        line: lineNumber
                    )
                )
                continue
            }
            var bearing = rawBearing.truncatingRemainder(dividingBy: 360)
            if bearing < 0 { bearing += 360 }

            // A blank posted speed is common and not an error; it means
            // "unknown", which the adapter turns into a leg that never fires.
            var postedSpeed: Int?
            let rawSpeed = row["posted_speed"] ?? ""
            if !rawSpeed.isEmpty {
                if let value = Double(rawSpeed) {
                    postedSpeed = Int(value)
                } else {
                    issues.append(
                        .init(
                            .warning, file,
                            "approach \(approachID) has a non-numeric posted_speed "
                                + "(\(rawSpeed)); treating as unknown",
                            line: lineNumber
                        )
                    )
                }
            }

            approaches.append(
                GTSSApproach(
                    approachID: approachID,
                    signalID: row["signal_id"] ?? "",
                    streetName: row["street_name"] ?? "",
                    compassBearing: bearing,
                    postedSpeed: postedSpeed,
                    freeRight: row["free_right"] ?? ""
                )
            )
        }

        return approaches
    }
}

// MARK: - CSV

/// A small comma-separated reader for GTSS feed files.
///
/// Handles quoted fields and embedded commas, which street names occasionally
/// carry, and both LF and CRLF line endings.
enum CSV {

    typealias Row = (line: Int, row: [String: String])

    /// Parsed rows, keyed by header name, with the header checked first.
    /// Returns nothing if a required column is missing — the issue says why.
    static func rows(
        _ text: String, required: [String], file: String, issues: inout [GTSSIssue]
    ) -> [Row] {
        var records = parse(text)
        guard !records.isEmpty else {
            issues.append(.init(.error, file, "file is empty"))
            return []
        }

        let header = records.removeFirst().map { $0.trimmingCharacters(in: .whitespaces) }
        let missing = required.filter { !header.contains($0) }
        guard missing.isEmpty else {
            issues.append(
                .init(
                    .error, file,
                    "missing required column(s): \(missing.joined(separator: ", "))",
                    line: 1
                )
            )
            return []
        }

        var result: [Row] = []
        for (offset, fields) in records.enumerated() {
            // Blank lines are skipped rather than reported.
            guard fields.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
            else { continue }

            var row: [String: String] = [:]
            for (index, name) in header.enumerated() where index < fields.count {
                row[name] = fields[index].trimmingCharacters(in: .whitespaces)
            }
            result.append((line: offset + 2, row: row))
        }
        return result
    }

    /// Split into records of fields. RFC 4180 quoting, with `""` as an escaped
    /// quote inside a quoted field.
    static func parse(_ text: String) -> [[String]] {
        var records: [[String]] = []
        forEachRecord(text) { records.append($0) }
        return records
    }

    /// The same parse, one record at a time.
    ///
    /// A GTFS `stop_times.txt` runs to tens of thousands of rows — 82,685 in the
    /// County Connection feed — and materialising them all costs roughly nine
    /// strings per row for the whole file at once. The caller almost always wants
    /// three columns and can discard the rest, so handing records over as they
    /// complete keeps peak memory at one row instead of the entire file.
    static func forEachRecord(_ text: String, _ body: ([String]) -> Void) {
        var fields: [String] = []
        var field = ""
        var inQuotes = false
        var iterator = text.makeIterator()
        var pending: Character?

        func endField() {
            fields.append(field)
            field = ""
        }
        func endRecord() {
            endField()
            body(fields)
            fields = []
        }

        while let character = pending ?? iterator.next() {
            pending = nil

            if inQuotes {
                if character == "\"" {
                    if let next = iterator.next() {
                        if next == "\"" {
                            field.append("\"")  // escaped quote
                        } else {
                            inQuotes = false
                            pending = next
                        }
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(character)
                }
                continue
            }

            switch character {
            case "\"":
                inQuotes = true
            case ",":
                endField()
            case "\n", "\r\n", "\r":
                // Swift reads CRLF as one Character, so all three line endings
                // are a single case and no lookahead is needed.
                endRecord()
            default:
                field.append(character)
            }
        }

        // A final line with no trailing newline still counts.
        if !field.isEmpty || !fields.isEmpty { endRecord() }
    }
}
