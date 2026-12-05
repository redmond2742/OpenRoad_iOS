//
//  VideoStorageView.swift
//  SSOSS
//

import SwiftUI
import SSOSSKit

/// Where the space actually went, and how to get it back.
///
/// A survey's footage is almost all of what it costs on disk — 4K video runs to
/// hundreds of megabytes a minute, while every photo, finding and track it
/// produced together is a rounding error. So the way to free a phone is to
/// delete footage, and the way to do that safely is to be able to ask the right
/// question first: what is biggest, what is oldest, what produced nothing worth
/// keeping.
///
/// Nothing here touches a finding. Deleting a drive's video leaves its images,
/// sightings, GPX track, motion trace, pavement, events and coverage in place —
/// the one thing lost is the ability to re-process that drive against a feed
/// loaded later.
struct VideoStorageView: View {
    @EnvironmentObject var app: AppState

    @State private var sort: SortField = .size
    @State private var isAscending = false
    @State private var threshold: Threshold = .all
    @State private var isSelecting = false
    @State private var selection: Set<UUID> = []
    @State private var pendingDeletion: Recording?
    @State private var isConfirmingBulk = false

    // MARK: - How the list is ordered and cut down

    /// What a drive can be ranked by.
    ///
    /// Each is a single number per drive, which is what lets one property serve
    /// both the sort and the filter — "sort by size" and "only over 250 MB" are
    /// the same question asked twice.
    enum SortField: String, CaseIterable, Identifiable {
        case size
        case distance
        case photos
        case age

        var id: String { rawValue }

        var title: String {
            switch self {
            case .size: "Size"
            case .distance: "Distance"
            case .photos: "Photos"
            case .age: "Age"
            }
        }

        var symbolName: String {
            switch self {
            case .size: "internaldrive"
            case .distance: "point.topleft.down.to.point.bottomright.curvepath"
            case .photos: "photo.on.rectangle"
            case .age: "calendar"
            }
        }

        /// What "descending" means in words, so the menu says which end of the
        /// list you are about to look at rather than making you work it out.
        func order(ascending: Bool) -> String {
            switch self {
            case .size: ascending ? "Smallest first" : "Largest first"
            case .distance: ascending ? "Shortest first" : "Longest first"
            case .photos: ascending ? "Fewest first" : "Most first"
            case .age: ascending ? "Newest first" : "Oldest first"
            }
        }

        /// The thresholds worth offering for this field.
        var thresholds: [Threshold] {
            switch self {
            case .size:
                [.all, .init("Over 50 MB", 50 * 1_000_000), .init("Over 250 MB", 250 * 1_000_000),
                 .init("Over 1 GB", 1_000_000_000)]
            case .distance:
                [.all, .init("Over 0.5 mi", 0.5 * Geo.feetPerMile),
                 .init("Over 2 mi", 2 * Geo.feetPerMile),
                 .init("Over 10 mi", 10 * Geo.feetPerMile)]
            case .photos:
                [.all, .init("No photos", 0, isExact: true), .init("Over 10", 10),
                 .init("Over 50", 50)]
            case .age:
                [.all, .init("Over a week", 7), .init("Over a month", 30),
                 .init("Over 6 months", 182)]
            }
        }
    }

    /// A cut-off in the sort field's own units.
    struct Threshold: Identifiable, Hashable {
        let label: String
        let minimum: Double
        /// True for "exactly this", which is what "No photos" means — a
        /// minimum of zero would match everything.
        let isExact: Bool

        var id: String { label }

        init(_ label: String, _ minimum: Double, isExact: Bool = false) {
            self.label = label
            self.minimum = minimum
            self.isExact = isExact
        }

        static let all = Threshold("All", -.greatestFiniteMagnitude)

        func admits(_ value: Double) -> Bool {
            isExact ? value == minimum : value >= minimum
        }
    }

    /// The one number a drive is ranked and filtered by, in the chosen field.
    private func value(of recording: Recording, by field: SortField) -> Double {
        switch field {
        case .size: Double(app.store.videoBytes(for: recording.id))
        case .distance: recording.distanceFeet
        // Every frame the drive produced, not only the sight-distance ones: the
        // question this answers is "did this footage give me anything", and a
        // drive of nothing but pavement photos did.
        case .photos: Double(recording.imageCount + recording.pavementCount)
        case .age: Date().timeIntervalSince(recording.startedAt) / 86_400
        }
    }

    // MARK: - The lists

    private var allWithVideo: [Recording] {
        app.store.recordings.filter { app.store.hasVideo(for: $0.id) }
    }

    /// Filtered and sorted, which is what the list actually shows.
    private var shown: [Recording] {
        allWithVideo
            .filter { threshold.admits(value(of: $0, by: sort)) }
            .sorted {
                let a = value(of: $0, by: sort)
                let b = value(of: $1, by: sort)
                // A stable tie-break, so two drives of identical size do not
                // swap places every time the view redraws.
                if a == b { return $0.startedAt > $1.startedAt }
                return isAscending ? a < b : a > b
            }
    }

    /// Drives whose footage has been freed.
    ///
    /// A GPS-only drive is deliberately not one of them: it has no video for
    /// the same reason a bicycle has no fuel gauge, and listing it under
    /// "Already freed" would claim space had been reclaimed from a drive that
    /// never took any.
    private var withoutVideo: [Recording] {
        app.store.recordings
            .filter { $0.recordedVideo && !app.store.hasVideo(for: $0.id) }
            .sorted { $0.startedAt > $1.startedAt }
    }

    private var reclaimable: Int64 {
        allWithVideo.reduce(0) { $0 + app.store.videoBytes(for: $1.id) }
    }

    private var hiddenByFilter: Int { allWithVideo.count - shown.count }

    private var selectedBytes: Int64 {
        selection.reduce(0) { $0 + app.store.videoBytes(for: $1) }
    }

    var body: some View {
        List(selection: $selection) {
            summarySection
            if !allWithVideo.isEmpty { controlsSection }
            if !shown.isEmpty { videoSection }
            if !withoutVideo.isEmpty, !isSelecting { freedSection }
        }
        .environment(\.editMode, .constant(isSelecting ? .active : .inactive))
        .navigationTitle("Video storage")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .safeAreaInset(edge: .bottom) { if isSelecting { selectionBar } }
        .overlay {
            if app.store.recordings.isEmpty {
                EmptyStateView(
                    symbol: "film",
                    title: "No drives yet",
                    message: "Recorded footage appears here, largest first, so the "
                        + "space it takes can be reclaimed a drive at a time."
                )
            }
        }
        .confirmationDialog(
            "Delete this footage?",
            isPresented: .init(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { recording in
            Button(
                "Delete \(formatted(app.store.videoBytes(for: recording.id))) of video",
                role: .destructive
            ) {
                app.store.deleteVideo(for: recording.id)
                pendingDeletion = nil
            }
            Button("Cancel", role: .cancel) { pendingDeletion = nil }
        } message: { recording in
            Text(keptMessage(for: [recording]))
        }
        .confirmationDialog(
            "Delete \(selection.count) video\(selection.count == 1 ? "" : "s")?",
            isPresented: $isConfirmingBulk,
            titleVisibility: .visible
        ) {
            Button("Delete \(formatted(selectedBytes)) of video", role: .destructive) {
                deleteSelected()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(keptMessage(for: app.store.recordings.filter { selection.contains($0.id) }))
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if isSelecting {
                Button("Done") {
                    isSelecting = false
                    selection = []
                }
                .fontWeight(.semibold)
            } else if !allWithVideo.isEmpty {
                Button("Select") { isSelecting = true }
            }
        }
    }

    // MARK: - Sections

    private var summarySection: some View {
        Section {
            LabeledContent("Footage on disk", value: formatted(reclaimable))
            if let capacity = app.store.deviceCapacity {
                LabeledContent("Device free", value: formatted(capacity.free))
            }
        } footer: {
            Text(
                "Deleting a drive's video keeps everything it produced — its photos, "
                    + "what they were tagged, where the vehicle went and how the ride "
                    + "felt. Only the footage those were cut from goes."
            )
        }
    }

    /// Sort and filter together, because they are the same question.
    ///
    /// The thresholds change with the field rather than being a fixed list:
    /// "over 250 MB" is meaningless while sorting by distance, and offering it
    /// there would be four dead controls.
    private var controlsSection: some View {
        Section {
            Picker("Sort by", selection: $sort) {
                ForEach(SortField.allCases) { field in
                    Label(field.title, systemImage: field.symbolName).tag(field)
                }
            }
            .onChange(of: sort) { _ in threshold = .all }

            Toggle(sort.order(ascending: isAscending), isOn: $isAscending)
                .toggleStyle(.button)
                .buttonStyle(.plain)
                .foregroundStyle(Color.ssossAccent)
                .font(.subheadline)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(sort.thresholds) { option in
                        Button {
                            threshold = option
                        } label: {
                            Text(option.label)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    threshold == option
                                        ? Color.ssossAccent
                                        : Color(.tertiarySystemFill),
                                    in: Capsule()
                                )
                                .foregroundStyle(threshold == option ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        } header: {
            Text("Sort and filter")
        } footer: {
            if hiddenByFilter > 0 {
                Text("\(hiddenByFilter) hidden by the filter.")
            }
        }
    }

    private var videoSection: some View {
        Section {
            ForEach(shown) { recording in
                row(recording)
                    .tag(recording.id)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            pendingDeletion = recording
                        } label: {
                            Label("Delete video", systemImage: "trash")
                        }
                    }
            }
        } header: {
            Text(
                "\(shown.count) with video · \(sort.order(ascending: isAscending).lowercased())"
            )
        }
    }

    /// Drives already freed, listed rather than hidden.
    ///
    /// They still hold every photo and finding they produced, and somebody
    /// looking for a drive to re-process needs to see at a glance that this one
    /// cannot be.
    private var freedSection: some View {
        Section {
            ForEach(withoutVideo) { recording in
                VStack(alignment: .leading, spacing: 3) {
                    Text(recording.startedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.subheadline)
                    Text(subtitle(recording) + " · video deleted")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Already freed")
        } footer: {
            Text(
                "These keep their photos and findings. They cannot be re-processed, "
                    + "because the frames would have to be cut from footage that is "
                    + "no longer here."
            )
        }
    }

    private func row(_ recording: Recording) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(recording.startedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.subheadline)
                Text(subtitle(recording))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }

            Spacer()

            Text(formatted(app.store.videoBytes(for: recording.id)))
                .font(.subheadline.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)

            // Hidden while selecting: the row is a checkbox then, and a delete
            // button inside it would fire on a tap meant to tick it.
            if !isSelecting {
                Button {
                    pendingDeletion = recording
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(Color.statusObstructed)
                }
                // A plain style so the whole row does not become one tap target —
                // these are irreversible and the button should have to be hit.
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Selecting several

    private var selectionBar: some View {
        VStack(spacing: 8) {
            HStack {
                Button(selection.count == shown.count ? "Deselect all" : "Select all") {
                    selection = selection.count == shown.count
                        ? []
                        : Set(shown.map(\.id))
                }
                .font(.subheadline)
                Spacer()
                Text(
                    selection.isEmpty
                        ? "Nothing selected"
                        : "\(selection.count) selected · \(formatted(selectedBytes))"
                )
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            }

            Button(role: .destructive) {
                isConfirmingBulk = true
            } label: {
                Label(
                    selection.isEmpty
                        ? "Delete videos"
                        : "Delete \(selection.count) video"
                            + (selection.count == 1 ? "" : "s")
                            + " · \(formatted(selectedBytes))",
                    systemImage: "trash"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.statusObstructed)
            .disabled(selection.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial)
    }

    private func deleteSelected() {
        for id in selection { app.store.deleteVideo(for: id) }
        selection = []
        // Nothing left to pick from, so the mode has nothing to do.
        if allWithVideo.isEmpty { isSelecting = false }
    }

    // MARK: - Wording

    /// Said the same way for one drive and for twenty, so the reassurance does
    /// not quietly disappear from the bulk case where it matters most.
    private func keptMessage(for recordings: [Recording]) -> String {
        let photos = recordings.reduce(0) { $0 + $1.imageCount + $1.pavementCount }
        let subject = recordings.count == 1
            ? recordings.first.map {
                $0.startedAt.formatted(date: .abbreviated, time: .shortened)
            } ?? "this drive"
            : "these \(recordings.count) drives"

        var lines = [
            "The photos, findings, track and motion trace from \(subject) are all "
                + "kept. Only the video goes."
        ]
        if photos > 0 {
            lines.append("\(photos) photo\(photos == 1 ? "" : "s") stay on the phone.")
        }
        lines.append(
            recordings.count == 1
                ? "This drive can never be re-processed afterwards — new frames are "
                    + "cut from this file."
                : "None of them can be re-processed afterwards — new frames are cut "
                    + "from these files."
        )
        return lines.joined(separator: "\n\n")
    }

    /// What survives the deletion, said in the row so the trade is visible
    /// before the button is pressed rather than only in the confirmation.
    private func subtitle(_ recording: Recording) -> String {
        var parts = [duration(recording.duration)]
        let photos = recording.imageCount + recording.pavementCount
        if photos > 0 {
            parts.append("\(photos) photo\(photos == 1 ? "" : "s")")
        }
        if recording.distanceFeet > 0 {
            parts.append(RecordView.miles(recording.distanceFeet))
        }
        return parts.joined(separator: " · ")
    }

    private func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        let minutes = total / 60
        return minutes > 0 ? "\(minutes) min" : "\(total) s"
    }

    private func formatted(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
