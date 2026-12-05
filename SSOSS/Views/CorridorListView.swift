//
//  CorridorListView.swift
//  SSOSS
//
//  The Timing tab: the corridors you have defined, what timing data is loaded
//  to draw them with, and what that timing says is running right now.
//
//  The running-now section is the one to read before driving anywhere. A
//  coordinated arterial is coordinated for a few hours a day and free for the
//  rest, so "is plan 3 actually in" is the first question, and answering it
//  from a timing sheet and a wristwatch is exactly the chore this is here to
//  remove.
//

import SwiftUI
import SSOSSKit

struct CorridorListView: View {
    @EnvironmentObject var app: AppState

    @State private var isBuilding = false
    @State private var editing: Corridor?
    /// Ticks the running-now section along. A minute is enough: the thing it
    /// is watching for is a plan changeover, which happens on the quarter
    /// hour at the finest.
    @State private var now = Date()

    private let clock = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationStack {
            Group {
                // The list carries the running-now and declared-corridor
                // sections too, so it is the right screen as soon as there is
                // any timing — a corridor is not the only thing worth seeing.
                if app.corridors.corridors.isEmpty, app.sources.coordinationPlan.isEmpty {
                    emptyState
                } else {
                    list
                }
            }
            .navigationTitle("Timing")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isBuilding = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(app.sources.intersections.isEmpty)
                }
            }
            .sheet(isPresented: $isBuilding) {
                CorridorBuilderView()
            }
            .sheet(item: $editing) { corridor in
                CorridorBuilderView(editing: corridor)
            }
            .onReceive(clock) { now = $0 }
        }
    }

    private var emptyState: some View {
        EmptyStateView(
            symbol: "chart.xyaxis.line",
            title: app.sources.intersections.isEmpty ? "No signals loaded" : "No corridors yet",
            message: app.sources.intersections.isEmpty
                ? "A corridor is built from the signals in a loaded feed. Add a GTSS feed "
                    + "in Settings first."
                : "A corridor is a run of signals down one street, in the order you drive "
                    + "them. Build one, then open a drive against it to see your trace "
                    + "against the timing.",
            actionTitle: app.sources.intersections.isEmpty ? nil : "New corridor",
            action: app.sources.intersections.isEmpty ? nil : { isBuilding = true }
        )
    }

    private var list: some View {
        List {
            if app.corridors.corridors.isEmpty {
                Section {
                    Text(
                        "No corridors built yet. One can be added from the timing files "
                            + "below, or drawn by tapping signals on a map."
                    )
                    .foregroundStyle(.secondary)
                }
            }

            Section {
                ForEach(app.corridors.corridors) { corridor in
                    NavigationLink {
                        CorridorViewerView(corridor: corridor)
                    } label: {
                        row(corridor)
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            app.corridors.remove(corridor)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        Button {
                            editing = corridor
                        } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                        .tint(.ssossBlue)
                    }
                }
            } footer: {
                Text(
                    "Swipe a corridor to edit the chain or delete it. Open one to see a "
                        + "drive's trace against the signal timing."
                )
            }

            runningNowSection
            declaredCorridorsSection
            timingDataSection
        }
    }

    private func row(_ corridor: Corridor) -> some View {
        let outOfOrder = CorridorBuilder.backtracking(corridor.signals)

        return VStack(alignment: .leading, spacing: 3) {
            Text(corridor.name)
                .font(.headline)
            HStack(spacing: 8) {
                Label(
                    "\(corridor.signals.count) signals", systemImage: "light.beacon.max"
                )
                Text(corridor.direction.name)
                Text(Self.miles(corridor.lengthFeet))
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if !outOfOrder.isEmpty {
                Text(Self.orderWarning(outOfOrder))
                    .font(.caption2)
                    .foregroundStyle(Color.ssossWarning)
            }
        }
        .padding(.vertical, 2)
    }

    /// Said the same way wherever a chain doubles back, because the fix is
    /// the same: look at where that signal actually is.
    static func orderWarning(_ ids: [String]) -> String {
        let list = ids.joined(separator: ", ")
        return ids.count == 1
            ? "Signal \(list) sits back up the corridor from the one before it — check "
                + "the order, or whether it is on this street at all."
            : "Signals \(list) sit back up the corridor from the ones before them — "
                + "check the order."
    }

    static func miles(_ feet: Double) -> String {
        let miles = feet / Geo.feetPerMile
        return miles < 0.1
            ? "\(Int(feet.rounded())) ft"
            : String(format: "%.1f mi", miles)
    }

    // MARK: - What is running now

    /// What the time-of-day table says each coordinated group is doing, right
    /// now, with the changeover time.
    ///
    /// One row per group rather than per corridor: the schedule is written
    /// against the coordinated group, and two corridors that are the same
    /// street driven in opposite directions share it.
    @ViewBuilder
    private var runningNowSection: some View {
        let plan = app.sources.coordinationPlan
        if plan.hasSchedule {
            Section {
                ForEach(scheduledGroups, id: \.self) { group in
                    runningRow(group: group)
                }
            } header: {
                Text("Running now")
            } footer: {
                Text(
                    "From the time-of-day table in the timing files, read in the "
                        + "corridor's own time zone. This is what the sheet says should "
                        + "be running — a controller whose clock has drifted, or which "
                        + "has been put in manual, will not match it."
                )
            }
        }
    }

    /// The coordinated groups the schedule covers.
    ///
    /// A table with no group id at all still gets one row, under the feed's
    /// own name, rather than disappearing for want of a key.
    private var scheduledGroups: [String] {
        let plan = app.sources.coordinationPlan
        let declared = plan.corridors.map(\.corridorID)
        if !declared.isEmpty { return declared }
        let fromPatterns = Set(plan.patterns.compactMap(\.systemID)).sorted()
        return fromPatterns.isEmpty ? [""] : fromPatterns
    }

    private func runningRow(group: String) -> some View {
        let plan = app.sources.coordinationPlan
        let systemID = group.isEmpty ? nil : group
        let state = plan.state(
            at: now, systemID: systemID,
            calendar: plan.calendar(forSystemID: systemID)
        )
        let pattern = state.patternID.flatMap { plan.pattern(id: $0) }

        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(plan.corridors.first { $0.corridorID == group }?.name ?? (group.isEmpty ? "Timing" : group))
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text(state.isFree ? "Free" : (pattern?.displayName ?? "Unknown"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(
                        state.isFree
                            ? Color.secondary
                            : (pattern == nil ? Color.ssossWarning : Color.ssossAccent)
                    )
            }

            HStack(spacing: 8) {
                if let pattern, !state.isFree {
                    Label("\(Int(pattern.cycleLengthSeconds)) s cycle", systemImage: "clock")
                }
                if let until = state.until {
                    Text("until \(until.formatted(date: .omitted, time: .shortened))")
                        .monospacedDigit()
                }
                if let day = state.dayLabel {
                    Text(day.replacingOccurrences(of: "_", with: " ").capitalized)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if state.isUnknown {
                Text("No entry in the table covers this time.")
                    .font(.caption)
                    .foregroundStyle(Color.ssossWarning)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Corridors the files declare

    /// Corridors the timing files name, offered for import.
    ///
    /// Not imported on their own: a corridor is a thing somebody owns and can
    /// delete, and silently re-creating one that was deleted would be the app
    /// arguing with its user. Importing it is one tap, and it is only offered
    /// while the signals it names can actually be placed — without
    /// coordinates there is no distance axis, and the right thing to say then
    /// is which feed is missing.
    @ViewBuilder
    private var declaredCorridorsSection: some View {
        let declared = app.sources.coordinationPlan.corridors
        if !declared.isEmpty {
            Section {
                ForEach(declared) { feedCorridor in
                    declaredRow(feedCorridor)
                }
            } header: {
                Text("From the timing files")
            } footer: {
                Text(
                    "The timing files name their own corridors, in order, with the "
                        + "direction coordinated at each signal. Importing one takes "
                        + "the order from the files and the coordinates from the "
                        + "signal feed."
                )
            }
        }
    }

    private func declaredRow(_ feedCorridor: FeedCorridor) -> some View {
        let resolution = CorridorBuilder.resolvable(
            feedCorridor, specs: app.sources.intersections
        )
        let alreadyBuilt = app.corridors.corridors.contains {
            $0.systemID == feedCorridor.corridorID
        }

        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(feedCorridor.name)
                        .font(.subheadline)
                    Text(
                        "\(feedCorridor.signals.count) signals"
                            + (feedCorridor.primaryDirection.map { " · \($0)" } ?? "")
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if alreadyBuilt {
                    Label("Added", systemImage: "checkmark.circle.fill")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(Color.ssossAccent)
                } else {
                    Button("Add") { importCorridor(feedCorridor) }
                        .buttonStyle(.bordered)
                        .disabled(resolution.found.count < 2)
                }
            }

            if let preview = CorridorBuilder.build(
                feedCorridor, specs: app.sources.intersections
            ), case let outOfOrder = CorridorBuilder.backtracking(preview.signals),
               !outOfOrder.isEmpty {
                Text(Self.orderWarning(outOfOrder))
                    .font(.caption)
                    .foregroundStyle(Color.ssossWarning)
            }

            if resolution.found.count < 2 {
                Text(
                    "None of these signals are in a loaded feed, so there are no "
                        + "coordinates to place them with. Add the GTSS feed that "
                        + "carries \(resolution.missing.prefix(2).joined(separator: ", "))."
                )
                .font(.caption)
                .foregroundStyle(Color.ssossWarning)
            } else if !resolution.missing.isEmpty {
                Text(
                    "\(resolution.missing.count) of its signals are not in any loaded "
                        + "feed and will be left out: "
                        + resolution.missing.joined(separator: ", ")
                )
                .font(.caption)
                .foregroundStyle(Color.ssossWarning)
            }
        }
        .padding(.vertical, 2)
    }

    private func importCorridor(_ feedCorridor: FeedCorridor) {
        guard let corridor = CorridorBuilder.build(
            feedCorridor, specs: app.sources.intersections
        ) else { return }
        app.corridors.add(corridor)
    }

    // MARK: - What timing is loaded

    /// Where a mistyped timing file becomes visible.
    ///
    /// Without this the only symptom of a bad column name is a diagram with no
    /// bands on it, and the debugging loop is editing a CSV and staring at a
    /// drawing. Naming the patterns that loaded, and the rows that did not,
    /// turns that into reading one screen.
    private var timingDataSection: some View {
        Section {
            if app.sources.coordinationPlan.isEmpty {
                Text("No coordination data loaded.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(app.sources.coordinationPlan.patterns) { pattern in
                    LabeledContent(pattern.displayName) {
                        Text(
                            pattern.isFree
                                ? "free"
                                : "\(Int(pattern.cycleLengthSeconds)) s cycle"
                        )
                        .monospacedDigit()
                        .foregroundStyle(pattern.isFree ? .secondary : .primary)
                    }
                }
            }

            if !coordinationIssues.isEmpty {
                DisclosureGroup("\(coordinationIssues.count) warning(s)") {
                    ForEach(Array(coordinationIssues.enumerated()), id: \.offset) { _, issue in
                        Text(issue)
                            .font(.caption)
                            .foregroundStyle(Color.ssossWarning)
                    }
                }
            }
        } header: {
            Text("Timing data")
        } footer: {
            Text(
                "Cycle, offset and split come from extra files in the feed zip. Without "
                    + "them a corridor still draws its trace, but there are no bands to "
                    + "check it against."
            )
        }
    }

    /// Everything the timing files, and the tool that wrote them, want looked
    /// at.
    ///
    /// Timing sources contribute all of theirs: every warning such a source
    /// carries is about coordination, including the extractor's own
    /// `warnings.txt` — cycle mismatches against the reference signal, signals
    /// running free inside a coordinated pattern, schedule rows that never
    /// fire. Those are judgements about the data that no amount of parsing
    /// would produce, and they belong in front of whoever is about to drive
    /// against it.
    private var coordinationIssues: [String] {
        app.sources.sources
            .filter(\.isEnabled)
            .flatMap { source -> [String] in
                let all = source.warnings + source.errors
                let relevant = source.kind == .gtssTiming
                    ? all
                    : all.filter {
                        $0.contains("coord") || $0.contains("split")
                            || $0.contains("pattern") || $0.contains("Pattern")
                    }
                return relevant.map { "\(source.displayName): \($0)" }
            }
    }
}
