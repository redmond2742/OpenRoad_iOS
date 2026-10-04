//
//  SignalLogsView.swift
//  SSOSS
//

import SwiftUI
import SSOSSKit

/// The observed-phase logs, one junction at a time.
///
/// The whole point of the log is to be laid beside a controller's own export,
/// which happens on a desktop — so this screen is mostly a way out. What it
/// shows before you share is the summary that says whether the reading is worth
/// trusting: how many rows, how much of it was readable, and what the longest
/// yellow looked like against what the feed says it was programmed to be.
struct SignalLogsView: View {
    @EnvironmentObject var app: AppState

    @State private var signalIDs: [String] = []

    var body: some View {
        Group {
            if signalIDs.isEmpty {
                EmptyStateView(
                    symbol: "light.beacon.max",
                    title: "No signal logs yet",
                    message: "Turn on \u{201C}Read the signal from the camera\u{201D} in "
                        + "Settings and drive a junction. What the head showed is "
                        + "written here, ten times a second, one file per junction."
                )
            } else {
                List {
                    ForEach(signalIDs, id: \.self) { signalID in
                        SignalLogRow(signalID: signalID)
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Signal logs")
        .navigationBarTitleDisplayMode(.inline)
        .task { signalIDs = app.signalLogs.loggedSignalIDs() }
    }
}

struct SignalLogRow: View {
    @EnvironmentObject var app: AppState
    let signalID: String

    @State private var summary: Summary?

    struct Summary {
        var rows: Int
        var readable: Int
        var intervals: [PhaseInterval]
        var lastSeen: Date?

        /// The longest yellow observed on each phase, against what the feed says
        /// it was programmed to be. The first comparison worth making.
        var yellows: [(phase: Int?, observed: TimeInterval)] {
            SignalStateAnalyzer.durations(of: .yellow, in: intervals)
                .compactMap { phase, durations in
                    durations.max().map { (phase, $0) }
                }
                .sorted { ($0.phase ?? 0) < ($1.phase ?? 0) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Signal \(signalID)")
                    .font(.subheadline.weight(.medium))
                Spacer()
                ShareLink(item: app.signalLogs.fileURL(forSignalID: signalID)) {
                    Label("Share", systemImage: "square.and.arrow.up")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.ssossAccent)
            }

            if let summary {
                Text(detail(summary))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ForEach(summary.yellows.prefix(3), id: \.phase) { entry in
                    HStack(spacing: 6) {
                        Text("Phase \(entry.phase.map(String.init) ?? "—")")
                        Text(String(format: "yellow %.1f s", entry.observed))
                            .monospacedDigit()
                        if let programmed = programmedYellow(phase: entry.phase) {
                            Text(String(format: "· sheet says %.1f s", programmed))
                                .foregroundStyle(
                                    abs(programmed - entry.observed) > 0.5
                                        ? Color.ssossWarning : .secondary
                                )
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
        .task { load() }
    }

    private func detail(_ summary: Summary) -> String {
        let readable = summary.rows > 0
            ? Int(Double(summary.readable) / Double(summary.rows) * 100)
            : 0
        var parts = [
            "\(summary.rows) row\(summary.rows == 1 ? "" : "s")",
            "\(readable)% readable",
            "\(summary.intervals.count) interval\(summary.intervals.count == 1 ? "" : "s")",
        ]
        if let last = summary.lastSeen {
            parts.append(last.formatted(date: .abbreviated, time: .shortened))
        }
        return parts.joined(separator: " · ")
    }

    private func programmedYellow(phase: Int?) -> Double? {
        guard let phase else { return nil }
        return app.sources.phaseMap.timing(signalID: signalID, phase: phase)?.yellowSeconds
    }

    private func load() {
        let samples = app.signalLogs.samples(forSignalID: signalID)
        summary = Summary(
            rows: samples.count,
            readable: samples.count { $0.state != .unknown },
            intervals: SignalStateAnalyzer.intervals(from: samples),
            lastSeen: samples.last?.date
        )
    }
}
