//
//  SignalStateLog.swift
//  SSOSSKit
//

import Foundation

/// What the head was showing.
public enum SignalState: String, Codable, CaseIterable, Sendable {
    case red, yellow, green
    /// The head was looked for and could not be read — glare, occlusion, or an
    /// LED caught between flickers. Logged rather than dropped, because a gap
    /// in the record and a moment nobody could read are different facts.
    case unknown

    public var title: String {
        switch self {
        case .red: "Red"
        case .yellow: "Yellow"
        case .green: "Green"
        case .unknown: "Unknown"
        }
    }
}

/// One tenth of a second of watching one approach's signal head.
///
/// The reverse of a controller log: a controller writes what it commanded, this
/// writes what the street actually showed. The two are keyed the same way — a
/// phase number and a wall-clock instant — so they can be laid side by side.
public struct SignalStateSample: Hashable, Sendable {
    public var timestamp: TimeInterval
    /// The drive that saw it. On every row because the log is per intersection
    /// and outlives any one drive.
    public var recordingID: UUID
    public var signalID: String
    public var approachID: String?
    public var leg: Int
    /// Nil for an approach with no through phase in the feed.
    public var phase: Int?
    /// The agency movement code behind `phase`, verbatim.
    public var movement: String?
    public var state: SignalState
    /// 0-1. How strongly the reading stood out from everything else in the box.
    public var confidence: Double
    /// How many colour candidates were in the box. More than one means the
    /// through head and a turn arrow were both in shot, and the row is a guess
    /// between them.
    public var candidates: Int
    public var distanceFeet: Double
    public var offAxisDegrees: Double

    public init(
        timestamp: TimeInterval,
        recordingID: UUID,
        signalID: String,
        approachID: String?,
        leg: Int,
        phase: Int?,
        movement: String?,
        state: SignalState,
        confidence: Double,
        candidates: Int,
        distanceFeet: Double,
        offAxisDegrees: Double
    ) {
        self.timestamp = timestamp
        self.recordingID = recordingID
        self.signalID = signalID
        self.approachID = approachID
        self.leg = leg
        self.phase = phase
        self.movement = movement
        self.state = state
        self.confidence = confidence
        self.candidates = candidates
        self.distanceFeet = distanceFeet
        self.offAxisDegrees = offAxisDegrees
    }

    public var legName: String { LegIndex(rawValue: leg)?.name ?? "?" }
    public var date: Date { Date(timeIntervalSince1970: timestamp) }

    // MARK: - CSV

    /// The header, written once when a signal's log is created.
    ///
    /// Unlike `motion.csv`, this file is meant to be opened by a person in a
    /// spreadsheet and put beside a controller's own export, so it says what
    /// its columns are.
    public static let csvHeader =
        "timestamp,iso_time,recording_id,signal_id,approach_id,leg,phase,movement,"
        + "state,confidence,candidates,distance_ft,off_axis_deg"

    /// One row, without its newline.
    ///
    /// The epoch seconds come first because that is what sorts and joins; the
    /// ISO time sits beside it because a controller log is read by a human and
    /// 1786460419.3 is not.
    ///
    /// The formatter is passed in rather than shared. `ISO8601DateFormatter` is
    /// not `Sendable`, and the house answer to that is to build one per date
    /// (see `SSOSSCoding`) — which is fine for a few hundred observations and
    /// wasteful ten times a second, so the writer hoists one for the session.
    public func csvLine(using formatter: ISO8601DateFormatter) -> String {
        let fields: [String] = [
            String(format: "%.3f", timestamp),
            formatter.string(from: date),
            recordingID.uuidString,
            Self.escaped(signalID),
            Self.escaped(approachID ?? ""),
            String(leg),
            phase.map(String.init) ?? "",
            Self.escaped(movement ?? ""),
            state.rawValue,
            String(format: "%.2f", confidence),
            String(candidates),
            String(format: "%.1f", distanceFeet),
            String(format: "%.1f", offAxisDegrees),
        ]
        return fields.joined(separator: ",")
    }

    public var csvLine: String { csvLine(using: SSOSSCoding.makeFormatter()) }

    /// Parse one row. Nil for the header, a blank line, or a torn final write.
    public init?(csvLine: some StringProtocol) {
        let fields = Self.fields(in: String(csvLine))
        guard fields.count == 13 else { return nil }
        guard let timestamp = TimeInterval(fields[0]),
              let recordingID = UUID(uuidString: fields[2]),
              let leg = Int(fields[5]),
              let state = SignalState(rawValue: fields[8]),
              let confidence = Double(fields[9]),
              let candidates = Int(fields[10]),
              let distance = Double(fields[11]),
              let offAxis = Double(fields[12])
        else { return nil }

        self.init(
            timestamp: timestamp,
            recordingID: recordingID,
            signalID: fields[3],
            approachID: fields[4].isEmpty ? nil : fields[4],
            leg: leg,
            phase: Int(fields[6]),
            movement: fields[7].isEmpty ? nil : fields[7],
            state: state,
            confidence: confidence,
            candidates: candidates,
            distanceFeet: distance,
            offAxisDegrees: offAxis
        )
    }

    /// Commas and quotes in a street or movement code would shift every column
    /// after them.
    static func escaped(_ text: String) -> String {
        guard text.contains(",") || text.contains("\"") else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Split one line into its fields, honouring the quoting `escaped` writes.
    ///
    /// A plain `split(separator:)` was enough right up until a field contained
    /// a comma, at which point every column after it shifted and the row was
    /// silently dropped as torn. Since this file is meant to be opened in a
    /// spreadsheet, it writes real CSV — so it has to read real CSV back.
    ///
    /// Empty fields are kept: an approach with no phase writes two of them, and
    /// losing those would shift the columns just as badly.
    static func fields(in line: String) -> [String] {
        var fields: [String] = []
        var current = ""
        var inQuotes = false
        let characters = Array(line)
        var index = 0

        while index < characters.count {
            let character = characters[index]
            if inQuotes {
                if character == "\"" {
                    // A doubled quote is one literal quote.
                    if index + 1 < characters.count, characters[index + 1] == "\"" {
                        current.append("\"")
                        index += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    current.append(character)
                }
            } else if character == "\"" {
                inQuotes = true
            } else if character == "," {
                fields.append(current)
                current = ""
            } else {
                current.append(character)
            }
            index += 1
        }
        fields.append(current)
        return fields
    }

}

/// A stretch during which one phase showed one colour.
public struct PhaseInterval: Hashable, Sendable {
    public var phase: Int?
    public var state: SignalState
    public var start: TimeInterval
    public var end: TimeInterval
    public var sampleCount: Int
    /// Mean confidence across the interval.
    public var confidence: Double

    public init(
        phase: Int?, state: SignalState, start: TimeInterval, end: TimeInterval,
        sampleCount: Int, confidence: Double
    ) {
        self.phase = phase
        self.state = state
        self.start = start
        self.end = end
        self.sampleCount = sampleCount
        self.confidence = confidence
    }

    public var durationSeconds: TimeInterval { end - start }
}

/// Turns the 10 Hz record into the shape a controller log is written in.
///
/// A controller does not log ten times a second; it logs "phase 2 green at
/// 10:04:33.1". Intervals are what you actually diff, so they are derived here
/// rather than written to disk — the raw rows stay exactly as observed, and any
/// smoothing is visible as a step on the way out rather than baked into the
/// evidence.
public enum SignalStateAnalyzer {

    public struct Tuning: Hashable, Sendable {
        /// Width of the median filter, in samples, over the raw states.
        ///
        /// LED heads flicker at 60-120 Hz and a short exposure catches them
        /// mid-cycle, so an unfiltered series has single-tick dropouts that are
        /// artefacts of the shutter rather than anything the street did. Three
        /// samples removes a lone tick and costs about a tenth of a second of
        /// edge precision.
        public var medianWindow: Int
        /// Shorter than this is not a phase, it is a stutter.
        public var minimumIntervalSeconds: TimeInterval
        /// A gap longer than this means the vehicle left and came back; the
        /// interval is closed rather than bridged.
        public var maximumGapSeconds: TimeInterval

        public init(
            medianWindow: Int = 3,
            minimumIntervalSeconds: TimeInterval = 0.3,
            maximumGapSeconds: TimeInterval = 2.0
        ) {
            self.medianWindow = medianWindow
            self.minimumIntervalSeconds = minimumIntervalSeconds
            self.maximumGapSeconds = maximumGapSeconds
        }

        public static let `default` = Tuning()
    }

    /// Collapse samples into the intervals they describe.
    public static func intervals(
        from samples: [SignalStateSample], tuning: Tuning = .default
    ) -> [PhaseInterval] {
        guard !samples.isEmpty else { return [] }

        let ordered = samples.sorted { $0.timestamp < $1.timestamp }
        let smoothed = smooth(ordered, window: tuning.medianWindow)

        var intervals: [PhaseInterval] = []
        var runStart = 0

        func close(_ end: Int) {
            let run = smoothed[runStart...end]
            guard let first = run.first, let last = run.last else { return }
            let interval = PhaseInterval(
                phase: first.sample.phase,
                state: first.state,
                start: first.sample.timestamp,
                end: last.sample.timestamp,
                sampleCount: run.count,
                confidence: run.reduce(0) { $0 + $1.sample.confidence } / Double(run.count)
            )
            guard interval.durationSeconds >= tuning.minimumIntervalSeconds
                || run.count > 1
            else { return }
            intervals.append(interval)
        }

        for index in 1..<smoothed.count {
            let previous = smoothed[index - 1]
            let current = smoothed[index]
            let broke = current.state != previous.state
                || current.sample.phase != previous.sample.phase
                || current.sample.timestamp - previous.sample.timestamp > tuning.maximumGapSeconds

            if broke {
                close(index - 1)
                runStart = index
            }
        }
        close(smoothed.count - 1)

        return intervals
    }

    /// One sample and the state it reads as once its neighbours have a say.
    private struct Smoothed {
        var sample: SignalStateSample
        var state: SignalState
    }

    /// Median filter over the state series.
    ///
    /// Not a numeric median — states are not ordered — but the same idea: a
    /// sample surrounded by agreement that disagrees with all of it is noise.
    private static func smooth(
        _ samples: [SignalStateSample], window: Int
    ) -> [Smoothed] {
        guard window > 1, samples.count > 2 else {
            return samples.map { Smoothed(sample: $0, state: $0.state) }
        }

        let half = window / 2
        return samples.indices.map { index in
            let low = max(0, index - half)
            let high = min(samples.count - 1, index + half)

            var counts: [SignalState: Int] = [:]
            for neighbour in low...high {
                counts[samples[neighbour].state, default: 0] += 1
            }

            // Ties go to what was actually observed, so a genuine two-sample
            // state is not voted away by its neighbours.
            let own = samples[index].state
            let best = counts.max {
                $0.value != $1.value ? $0.value < $1.value : $0.key == own
            }
            return Smoothed(sample: samples[index], state: best?.key ?? own)
        }
    }

    /// How long each colour lasted, for comparing against a timing sheet.
    public static func durations(
        of state: SignalState, in intervals: [PhaseInterval]
    ) -> [Int?: [TimeInterval]] {
        var result: [Int?: [TimeInterval]] = [:]
        for interval in intervals where interval.state == state {
            result[interval.phase, default: []].append(interval.durationSeconds)
        }
        return result
    }
}
