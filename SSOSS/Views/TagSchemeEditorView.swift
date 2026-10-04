//
//  TagSchemeEditorView.swift
//  SSOSS
//

import SwiftUI
import SSOSSKit

/// Edit one photo kind's tags, and which gesture applies each.
///
/// Edits are made against a local copy and written back only when they are
/// valid. That is not just tidiness: `AppState.settings` persists on every
/// mutation, so binding the form straight to it would save a half-built scheme —
/// including intermediate states where a tag has no name yet — and the reviewer
/// reads the same value live.
///
/// The one thing deliberately not editable is a tag's `id`. It is the value
/// stored in every observation ever made against the tag, so changing it would
/// orphan that history. Labels, symbols and colours are free to change precisely
/// because they are not the identity.
struct TagSchemeEditorView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    let kind: PhotoKind

    @State private var draft: TagScheme?
    @State private var editingTag: TagID?
    @State private var isAddingTag = false

    var body: some View {
        Form {
            if let draft {
                enableSection(draft)
                if draft.isEnabled {
                    tagsSection(draft)
                    gesturesSection(draft)
                    buttonsSection(draft)
                }
                issuesSection(draft)
            }
        }
        .navigationTitle(kind.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { save() }
                    .fontWeight(.semibold)
                    .disabled(!(draft?.isValid ?? false))
            }
        }
        // The draft is seeded once. Re-seeding on every appearance would throw
        // away edits when a sheet is dismissed over this screen.
        .task {
            if draft == nil { draft = app.scheme(for: kind) }
        }
        .sheet(isPresented: $isAddingTag) {
            if let draft {
                TagEditorSheet(
                    existing: nil,
                    takenIDs: Set(draft.tags.map(\.id.rawValue)),
                    onSave: { tag in add(tag) }
                )
            }
        }
        .sheet(item: $editingTag) { id in
            if let draft, let tag = draft.tag(for: id) {
                TagEditorSheet(
                    existing: tag,
                    takenIDs: Set(draft.tags.map(\.id.rawValue)),
                    problemCount: observationCount(for: tag.id),
                    onSave: { update($0) }
                )
            }
        }
    }

    // MARK: - Sections

    private func enableSection(_ scheme: TagScheme) -> some View {
        Section {
            Toggle("Tag these photos", isOn: binding(\.isEnabled))
        } footer: {
            Text(
                scheme.isEnabled
                    ? "\(kind.photoAdjective.capitalizedFirst) photos join the review queue "
                        + "and count towards the Process badge."
                    : "\(kind.photoAdjective.capitalizedFirst) photos are still taken and "
                        + "still exported — they just never ask to be judged."
            )
        }
    }

    private func tagsSection(_ scheme: TagScheme) -> some View {
        Section {
            ForEach(scheme.tags) { tag in
                Button {
                    editingTag = tag.id
                } label: {
                    TagRowLabel(tag: tag, usage: usage(of: tag, in: scheme))
                }
                .buttonStyle(.plain)
            }
            .onMove { from, to in
                guard var draft else { return }
                draft.tags.move(fromOffsets: from, toOffset: to)
                self.draft = draft
            }

            Button {
                isAddingTag = true
            } label: {
                Label("Add a tag", systemImage: "plus.circle.fill")
            }
        } header: {
            HStack {
                Text("Tags")
                Spacer()
                // Reordering by drag needs an explicit affordance inside a Form
                // that is not already in edit mode.
                EditButton().font(.caption).textCase(nil)
            }
        } footer: {
            Text(
                "The order here is the order they appear in a photo's viewer. Tap one to "
                    + "rename it, change its colour, or set whether it counts as a problem."
            )
        }
    }

    private func gesturesSection(_ scheme: TagScheme) -> some View {
        Section {
            gesturePicker("Swipe right", \.swipeRight, in: scheme)
            gesturePicker("Swipe left", \.swipeLeft, in: scheme)
            gesturePicker("Swipe up", \.swipeUp, in: scheme)
            gesturePicker("Swipe down", \.swipeDown, in: scheme)
        } header: {
            Text("Swipe gestures")
        } footer: {
            Text(
                "Any direction can be set to Nothing, in which case dragging that way "
                    + "returns the photo and records no judgement. Up and down are only "
                    + "recognised once you bind one."
            )
        }
    }

    private func buttonsSection(_ scheme: TagScheme) -> some View {
        Section {
            ForEach(scheme.activeTags) { tag in
                Button {
                    toggleButton(tag.id)
                } label: {
                    HStack(spacing: 12) {
                        Image(
                            systemName: scheme.buttonTagIDs.contains(tag.id)
                                ? "checkmark.circle.fill" : "circle"
                        )
                        .foregroundStyle(
                            scheme.buttonTagIDs.contains(tag.id)
                                ? Color.ssossAccent : Color.secondary.opacity(0.5)
                        )
                        Label(tag.label, systemImage: tag.symbolName)
                            .foregroundStyle(Color.tag(tag))
                        Spacer()
                    }
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Buttons in the reviewer")
        } footer: {
            Text(
                "Shown under the photo in the swipe reviewer, for tags you would rather "
                    + "not give a gesture. Every tag is always available in a photo's "
                    + "full-screen viewer whether or not it is here."
            )
        }
    }

    @ViewBuilder
    private func issuesSection(_ scheme: TagScheme) -> some View {
        let issues = scheme.validate()
        if !issues.isEmpty {
            Section {
                ForEach(Array(issues.enumerated()), id: \.offset) { _, issue in
                    let isError = issue.severity == .error
                    Label {
                        Text(issue.message).font(.caption)
                    } icon: {
                        Image(
                            systemName: isError
                                ? "exclamationmark.octagon.fill"
                                : "exclamationmark.triangle.fill"
                        )
                    }
                    .foregroundStyle(isError ? Color.statusObstructed : Color.ssossWarning)
                }
            } header: {
                Text(scheme.isValid ? "Worth knowing" : "Needs fixing")
            } footer: {
                if !scheme.isValid {
                    Text("Done stays unavailable until these are resolved.")
                }
            }
        }
    }

    // MARK: - Controls

    private func gesturePicker(
        _ title: String,
        _ path: WritableKeyPath<TagScheme, TagID?>,
        in scheme: TagScheme
    ) -> some View {
        Picker(title, selection: binding(path)) {
            Text("Nothing").tag(TagID?.none)
            ForEach(scheme.activeTags) { tag in
                Text(tag.label).tag(TagID?.some(tag.id))
            }
        }
    }

    /// Add or remove a reviewer button.
    ///
    /// Written as a plain mutation rather than a `Binding`-backed `Toggle`: the
    /// on-path has to reorder the list, and reading `buttonTagIDs` inside a
    /// closure that assigns to it is a simultaneous access on the same variable.
    private func toggleButton(_ id: TagID) {
        guard var draft else { return }

        if draft.buttonTagIDs.contains(id) {
            draft.buttonTagIDs.removeAll { $0 == id }
        } else {
            // Rebuilt in the tag list's own order, so switching buttons on and
            // off cannot shuffle the row. `existing` is read before the assign.
            let existing = Set(draft.buttonTagIDs)
            draft.buttonTagIDs = draft.tags
                .map(\.id)
                .filter { $0 == id || existing.contains($0) }
        }

        self.draft = draft
    }

    private func binding<Value>(_ path: WritableKeyPath<TagScheme, Value>) -> Binding<Value> {
        Binding(
            get: { draft?[keyPath: path] ?? app.scheme(for: kind)[keyPath: path] },
            set: { newValue in
                guard var draft else { return }
                draft[keyPath: path] = newValue
                self.draft = draft
            }
        )
    }

    // MARK: - Editing

    private func add(_ tag: SSOSSKit.Tag) {
        guard var draft else { return }
        draft.tags.append(tag)
        // A new tag nobody can reach is a confusing outcome, so it starts as a
        // button. Gestures stay as they were — those are a deliberate choice.
        draft.buttonTagIDs.append(tag.id)
        self.draft = draft
    }

    private func update(_ tag: SSOSSKit.Tag) {
        guard var draft, let offset = draft.tags.firstIndex(where: { $0.id == tag.id })
        else { return }
        draft.tags[offset] = tag

        // Retiring a tag has to release anything pointing at it, or the scheme
        // becomes invalid in a way the user did not ask for and cannot see.
        if tag.isRetired {
            draft.buttonTagIDs.removeAll { $0 == tag.id }
            for path in [\TagScheme.swipeRight, \TagScheme.swipeLeft,
                         \TagScheme.swipeUp, \TagScheme.swipeDown] {
                if draft[keyPath: path] == tag.id { draft[keyPath: path] = nil }
            }
        }
        self.draft = draft
    }

    /// How many observations already carry a tag, so the editor can say what
    /// changing its role would move.
    private func observationCount(for id: TagID) -> Int {
        app.history.observations.count { $0.kind == kind && $0.status == id }
    }

    private func usage(of tag: SSOSSKit.Tag, in scheme: TagScheme) -> String? {
        if tag.isRetired { return "Retired" }
        var bits: [String] = []
        if scheme.swipeRight == tag.id { bits.append("swipe right") }
        if scheme.swipeLeft == tag.id { bits.append("swipe left") }
        if scheme.swipeUp == tag.id { bits.append("swipe up") }
        if scheme.swipeDown == tag.id { bits.append("swipe down") }
        if scheme.buttonTagIDs.contains(tag.id) { bits.append("button") }
        return bits.isEmpty ? nil : bits.joined(separator: " · ")
    }

    private func save() {
        guard let draft, draft.isValid else { return }
        app.settings.tagSchemes[kind] = draft
        dismiss()
    }
}

// MARK: - Row

private struct TagRowLabel: View {
    let tag: SSOSSKit.Tag
    let usage: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: tag.symbolName)
                .font(.body)
                .foregroundStyle(Color.tag(tag))
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(tag.label)
                    .foregroundStyle(tag.isRetired ? .secondary : .primary)
                HStack(spacing: 6) {
                    Text(tag.role.title)
                    if let usage {
                        Text("· \(usage)")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
    }
}

// MARK: - One tag

/// Add or edit a single tag.
private struct TagEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let existing: SSOSSKit.Tag?
    let takenIDs: Set<String>
    var problemCount: Int = 0
    let onSave: (SSOSSKit.Tag) -> Void

    @State private var label = ""
    @State private var symbolName = "circle.fill"
    @State private var color: TagColor = .blue
    @State private var role: TagRole = .indeterminate
    @State private var isRetired = false

    /// A curated list rather than a symbol browser. Free-text entry produces an
    /// invisible button whenever a name is misspelled, which is a worse outcome
    /// than a shorter choice.
    private static let symbols = [
        "checkmark.circle.fill", "xmark.circle.fill", "exclamationmark.triangle.fill",
        "questionmark.circle.fill", "eye.slash.fill", "eye.fill",
        "checkmark.seal.fill", "hand.thumbsdown", "hand.thumbsup",
        "arrow.up.and.down.circle", "wrench.and.screwdriver.fill", "leaf.fill",
        "car.fill", "trash.fill", "paintbrush.fill", "bolt.fill",
        "drop.fill", "snowflake", "sun.max.fill", "moon.fill",
        "flag.fill", "star.fill", "circle.fill", "square.fill"
    ]

    private var trimmedLabel: String {
        label.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool { !trimmedLabel.isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $label)
                    Picker("Counts as", selection: $role) {
                        ForEach(TagRole.allCases, id: \.self) { role in
                            Text(role.title).tag(role)
                        }
                    }
                    Text(role.explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    // Changing a role rewrites history's meaning, so say so
                    // before it happens rather than letting scores move quietly.
                    if let existing, existing.role != role, problemCount > 0 {
                        Label(
                            "\(problemCount) existing observation"
                                + "\(problemCount == 1 ? "" : "s") already "
                                + "\(existing.label.lowercased()). Changing this "
                                + "recalculates their approaches' priority.",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(Color.ssossWarning)
                    }
                }

                Section("Colour") {
                    Picker("Colour", selection: $color) {
                        ForEach(TagColor.allCases, id: \.self) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.navigationLink)
                }

                Section("Symbol") {
                    LazyVGrid(
                        columns: Array(
                            repeating: GridItem(.flexible(), spacing: 10), count: 6
                        ),
                        spacing: 10
                    ) {
                        ForEach(Self.symbols, id: \.self) { symbol in
                            Button {
                                symbolName = symbol
                            } label: {
                                Image(systemName: symbol)
                                    .font(.body)
                                    .frame(width: 38, height: 38)
                                    .background(
                                        symbolName == symbol
                                            ? Color.tag(preview).opacity(0.22)
                                            : Color(.secondarySystemFill),
                                        in: RoundedRectangle(
                                            cornerRadius: 9, style: .continuous
                                        )
                                    )
                                    .foregroundStyle(
                                        symbolName == symbol
                                            ? Color.tag(preview) : Color.primary
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }

                if existing != nil {
                    Section {
                        Toggle("Retire this tag", isOn: $isRetired)
                    } footer: {
                        Text(
                            "A retired tag can no longer be chosen, but photos already "
                                + "tagged with it keep showing it and keep counting the "
                                + "same way. This is why tags are retired rather than "
                                + "deleted."
                        )
                    }
                }

                Section {
                    HStack {
                        Text("Preview")
                        Spacer()
                        StatusPill(tag: preview)
                    }
                    if let existing {
                        HStack {
                            Text("Stored as")
                            Spacer()
                            Text(existing.id.rawValue)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    if existing != nil {
                        Text(
                            "The stored name is fixed when a tag is created, because every "
                                + "observation refers to it. Renaming above is safe and "
                                + "applies to records already made."
                        )
                    }
                }
            }
            .navigationTitle(existing == nil ? "New tag" : "Edit tag")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { commit() }
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                }
            }
            .task {
                guard let existing else { return }
                label = existing.label
                symbolName = existing.symbolName
                color = existing.color
                role = existing.role
                isRetired = existing.isRetired
            }
        }
    }

    private var preview: SSOSSKit.Tag {
        SSOSSKit.Tag(
            id: existing?.id ?? "preview",
            label: trimmedLabel.isEmpty ? "Untitled" : trimmedLabel,
            symbolName: symbolName, color: color, role: role, isRetired: isRetired
        )
    }

    private func commit() {
        guard canSave else { return }
        onSave(
            SSOSSKit.Tag(
                // Slugged once, at creation, and never again.
                id: existing?.id ?? TagID.slug(from: trimmedLabel, avoiding: takenIDs),
                label: trimmedLabel,
                symbolName: symbolName,
                color: color,
                role: role,
                isRetired: isRetired
            )
        )
        dismiss()
    }
}

// MARK: - Sheet plumbing

/// `sheet(item:)` needs an `Identifiable`, and `TagID` is a value we already
/// have. Wrapping it here keeps `TagID` free of a UI-only conformance.
extension View {
    fileprivate func sheet<Content: View>(
        item: Binding<TagID?>,
        @ViewBuilder content: @escaping (TagID) -> Content
    ) -> some View {
        sheet(
            isPresented: Binding(
                get: { item.wrappedValue != nil },
                set: { if !$0 { item.wrappedValue = nil } }
            )
        ) {
            if let value = item.wrappedValue { content(value) }
        }
    }
}

extension String {
    /// Title-cases only the first letter, leaving the rest alone — `capitalized`
    /// would turn "sight distance" into "Sight Distance".
    var capitalizedFirst: String {
        guard let first else { return self }
        return first.uppercased() + dropFirst()
    }
}
