//
//  AssignmentsView.swift
//  SSOSS
//

import SwiftUI
import SSOSSKit

struct AssignmentsView: View {
    @EnvironmentObject var app: AppState
    @State private var isCreating = false

    var body: some View {
        content
            .navigationTitle("Assignments")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isCreating = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(!app.sources.hasAnySource)
                }
            }
            .sheet(isPresented: $isCreating) {
                CreateAssignmentView()
            }
    }

    @ViewBuilder
    private var content: some View {
        Group {
            if app.history.assignments.isEmpty {
                EmptyStateView(
                    symbol: "checklist",
                    title: "No assignments",
                    message: "An assignment is a list of approaches to go and check. "
                        + "Start from the priority ranking, or pick your own from the "
                        + "list or the map — a corridor, a district, whatever you are "
                        + "driving.",
                    actionTitle: "Create assignment",
                    action: { isCreating = true }
                )
            } else {
                List {
                    ForEach(sorted) { assignment in
                        NavigationLink {
                            AssignmentDetailView(assignmentID: assignment.id)
                        } label: {
                            AssignmentRow(assignment: assignment)
                        }
                    }
                    .onDelete(perform: delete)
                }
                .listStyle(.insetGrouped)
            }
        }
    }

    private var sorted: [Assignment] {
        app.history.assignments.sorted { a, b in
            if a.isComplete != b.isComplete { return !a.isComplete }
            return a.createdAt > b.createdAt
        }
    }

    private func delete(at offsets: IndexSet) {
        for offset in offsets { app.history.delete(sorted[offset]) }
    }
}

struct AssignmentRow: View {
    let assignment: Assignment

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(assignment.title).font(.subheadline.weight(.medium))
                Spacer()
                if assignment.isComplete {
                    Label("Done", systemImage: "checkmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(Color.statusClear)
                } else if assignment.isOverdue {
                    Label("Overdue", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(Color.statusObstructed)
                }
            }

            ProgressView(
                value: Double(assignment.completedApproaches.count),
                total: Double(max(assignment.approaches.count, 1))
            )
            .tint(assignment.isComplete ? Color.statusClear : .ssossAccent)

            Text(
                "\(assignment.completedApproaches.count) of \(assignment.approaches.count) checked"
                    + (assignment.dueDate.map {
                        " · due \($0.formatted(date: .abbreviated, time: .omitted))"
                    } ?? "")
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Creating

/// Build an assignment two ways, in any mixture: let the ranking fill it, or
/// pick approaches yourself from a searchable list or the map.
///
/// The selection is the single source of truth. The ranking seeds it — so
/// opening this and tapping Create still gives the top fifteen, as before — but
/// nothing about it is fixed after that.
struct CreateAssignmentView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var title = AssignmentGenerator.suggestedTitle()
    @State private var size = 15
    @State private var hasDueDate = false
    @State private var dueDate = Date().addingTimeInterval(7 * 86_400)
    @State private var skipClaimed = true
    @State private var selection: Set<ApproachKey> = []
    @State private var hasSeeded = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Assignment") {
                    TextField("Title", text: $title)
                    Toggle("Due date", isOn: $hasDueDate)
                    if hasDueDate {
                        DatePicker("Due", selection: $dueDate, displayedComponents: .date)
                    }
                }

                buildSection
                selectedSection
            }
            .navigationTitle("New assignment")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { create() }
                        .disabled(selection.isEmpty)
                }
            }
            .onAppear(perform: seedOnce)
        }
    }

    // MARK: - Building the list

    private var buildSection: some View {
        Section {
            NavigationLink {
                ApproachPickerView(
                    selection: $selection,
                    claimed: skipClaimed ? app.history.claimedApproachKeys : Set<String>()
                )
            } label: {
                Label("Choose from list or map", systemImage: "hand.tap")
            }

            Stepper("Top \(size) by priority", value: $size, in: 1...100)

            Button {
                addTopByPriority()
            } label: {
                Label("Add top \(size)", systemImage: "sparkles")
            }

            Toggle("Skip approaches already assigned", isOn: $skipClaimed)
        } header: {
            Text("Add approaches")
        } footer: {
            Text(
                "The ranking weighs required sight distance, obstruction history and "
                    + "how long since each was last checked. Adding from it never removes "
                    + "anything you picked yourself — search a street name to take a whole "
                    + "corridor in one go."
            )
        }
    }

    private var selectedSection: some View {
        Section {
            if selected.isEmpty {
                Text("Nothing selected yet.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(selected) { summary in
                    HStack(spacing: 10) {
                        LegBadge(leg: summary.legIndex, tag: app.tag(for: summary.latestStatus))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(summary.streetsDescription)
                                .font(.subheadline)
                                .lineLimit(1)
                            Text(summary.priority.reasons.first ?? "Routine check")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            selection.remove(summary.key)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        } header: {
            HStack {
                Text("\(selection.count) selected")
                if !selection.isEmpty {
                    Spacer()
                    Button("Clear") { selection.removeAll() }
                        .font(.caption.weight(.semibold))
                        .textCase(nil)
                }
            }
        }
    }

    // MARK: - Data

    /// Selected approaches in visit-priority order — the order the assignment is
    /// stored in, and what the route falls back to without a GPS fix.
    private var selected: [ApproachSummary] {
        app.approachSummaries()
            .filter { selection.contains($0.key) }
            .sorted(by: .priority)
    }

    private func seedOnce() {
        guard !hasSeeded else { return }
        hasSeeded = true
        addTopByPriority()
    }

    /// Union, never replace: the ranking tops the list up around whatever has
    /// already been chosen by hand.
    private func addTopByPriority() {
        let excluded = skipClaimed ? app.history.claimedApproachKeys : []
        let proposed = AssignmentGenerator.propose(
            from: app.approachSummaries(),
            // Over-fetch, because anything already selected does not count
            // towards the requested number of new ones.
            count: size + selection.count,
            excluding: excluded
        )
        .filter { !selection.contains($0.key) }
        .prefix(size)

        for summary in proposed { selection.insert(summary.key) }
    }

    private func create() {
        let assignment = Assignment(
            title: title.trimmingCharacters(in: .whitespaces).isEmpty
                ? AssignmentGenerator.suggestedTitle() : title,
            dueDate: hasDueDate ? dueDate : nil,
            approaches: selected.map(\.key)
        )
        app.history.add(assignment)
        dismiss()
    }
}

// MARK: - Detail

struct AssignmentDetailView: View {
    @EnvironmentObject var app: AppState
    let assignmentID: UUID

    @State private var isReviewing = false
    @State private var isEditingApproaches = false
    @State private var editSelection: Set<ApproachKey> = []

    private var assignment: Assignment? {
        app.history.assignments.first { $0.id == assignmentID }
    }

    var body: some View {
        Group {
            if let assignment {
                List {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            ProgressView(
                                value: Double(assignment.completedApproaches.count),
                                total: Double(max(assignment.approaches.count, 1))
                            )
                            .tint(.ssossAccent)
                            Text(
                                "\(assignment.completedApproaches.count) of "
                                    + "\(assignment.approaches.count) checked"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)

                        NavigationLink {
                            RouteView(assignment: assignment, summaries: app.approachSummaries())
                        } label: {
                            Label("Route to these approaches", systemImage: "location.fill")
                        }
                        .disabled(assignment.remaining.isEmpty)

                        Button {
                            isReviewing = true
                        } label: {
                            Label("Review photos for this assignment", systemImage: "square.stack")
                        }
                        .disabled(pendingPhotoCount == 0)

                        if pendingPhotoCount == 0 {
                            Text(
                                "No unreviewed photos yet for these approaches. Record a drive "
                                    + "past them, then come back."
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }

                    Section {
                        ForEach(summaries, id: \.key) { summary in
                            // Opens the junction, on the leg this row is about.
                            //
                            // Pushes the view rather than a value, as every other
                            // link on this screen does. Assignments is reached
                            // through a view-based link, so it sits on the stack
                            // without being in the stack's `path` — and a
                            // value-based link from here appends to a path that
                            // does not describe where we are, which pushes
                            // nothing at all.
                            NavigationLink {
                                SignalDetailView(
                                    route: SignalRoute(
                                        signalID: summary.key.signalID,
                                        focusLeg: summary.legIndex.rawValue
                                    )
                                )
                            } label: {
                                HStack {
                                    ApproachRow(summary: summary)
                                    if assignment.completedApproaches.contains(where: {
                                        $0.matches(summary.key)
                                    }) {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(Color.statusClear)
                                    }
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Text("Approaches")
                            Spacer()
                            Button("Edit") { beginEditing(assignment) }
                                .font(.caption.weight(.semibold))
                                .textCase(nil)
                        }
                    }
                }
                .navigationTitle(assignment.title)
                .navigationBarTitleDisplayMode(.inline)
                .fullScreenCover(isPresented: $isReviewing) {
                    ReviewView(assignment: assignment)
                }
                .sheet(isPresented: $isEditingApproaches, onDismiss: applyEdits) {
                    NavigationStack {
                        ApproachPickerView(
                            selection: $editSelection,
                            claimed: claimedElsewhere
                        )
                    }
                }
            } else {
                EmptyStateView(
                    symbol: "checklist",
                    title: "Assignment removed",
                    message: "This assignment no longer exists."
                )
            }
        }
    }

    private var summaries: [ApproachSummary] {
        guard let assignment else { return [] }
        let wanted = Set(assignment.approaches.map(ApproachInventory.indexKey))
        return app.approachSummaries()
            .filter { wanted.contains(ApproachInventory.indexKey($0.key)) }
            .sorted(by: .priority)
    }

    // MARK: - Editing the approach list

    /// Approaches spoken for by *other* open assignments. This one's own
    /// approaches are obviously claimed by it, and flagging them would be noise.
    private var claimedElsewhere: Set<String> {
        Set(
            app.history.openAssignments
                .filter { $0.id != assignmentID }
                .flatMap(\.remaining)
                .flatMap(ApproachInventory.indexKeys)
        )
    }

    private func beginEditing(_ assignment: Assignment) {
        editSelection = Set(assignment.approaches)
        isEditingApproaches = true
    }

    private func applyEdits() {
        guard var assignment else { return }
        guard Set(assignment.approaches) != editSelection else { return }

        let ordered = app.approachSummaries()
            .filter { editSelection.contains($0.key) }
            .sorted(by: .priority)
            .map(\.key)

        assignment.approaches = ordered
        // A dropped approach takes its tick with it, so progress keeps meaning
        // "checked, out of what is actually in this assignment".
        assignment.completedApproaches = assignment.completedApproaches.filter { done in
            ordered.contains { $0.matches(done) }
        }
        app.history.update(assignment)
    }

    private var pendingPhotoCount: Int {
        guard let assignment else { return 0 }
        let wanted = Set(assignment.approaches.map(ApproachInventory.indexKey))
        return app.reviewQueue().count { photo in
            guard let sighting = photo.sighting,
                  let key = app.approachKey(for: sighting)
            else { return false }
            return wanted.contains(ApproachInventory.indexKey(key))
        }
    }
}
