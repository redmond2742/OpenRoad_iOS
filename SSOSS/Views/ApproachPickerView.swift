//
//  ApproachPickerView.swift
//  SSOSS
//

import MapKit
import SwiftUI
import SSOSSKit

/// Pick any number of approaches, from a searchable list or from the map.
///
/// The generated assignment answers "what does the ranking say I should look
/// at". This answers the other half: "I am driving Ygnacio Valley on Thursday,
/// give me everything along it". Both feed the same selection, so a custom
/// assignment can start from the ranking and be edited, or be built from
/// nothing.
struct ApproachPickerView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    @Binding var selection: Set<ApproachKey>

    /// Approaches already spoken for by another open assignment. Shown, but
    /// marked, so you can still deliberately double up.
    var claimed: Set<String> = []

    @State private var mode: Mode = .list
    @State private var filter: ApproachStatusFilter = .all
    @State private var searchText = ""

    enum Mode: String, CaseIterable { case list, map }

    var body: some View {
        VStack(spacing: 0) {
            modePicker
            filterBar
            Divider()
            content
            selectionBar
        }
        .navigationTitle("Choose approaches")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Street or signal number")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { dismiss() }
                    .fontWeight(.semibold)
            }
        }
    }

    // MARK: - Chrome

    private var modePicker: some View {
        Picker("View", selection: $mode) {
            Label("List", systemImage: "list.bullet").tag(Mode.list)
            Label("Map", systemImage: "map").tag(Mode.map)
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ApproachStatusFilter.options(for: app.scheme(for: .sightDistance))) { option in
                    FilterChip(
                        title: option.title,
                        count: summaries.count { option.matches($0) },
                        tint: option.tint,
                        isOn: filter == option
                    ) {
                        filter = option
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch mode {
        case .list: list
        case .map: map
        }
    }

    private var list: some View {
        Group {
            if visible.isEmpty {
                EmptyStateView(
                    symbol: "magnifyingglass",
                    title: "Nothing matches",
                    message: searchText.isEmpty
                        ? "No approaches match this filter."
                        : "No approach matches “\(searchText)”."
                )
            } else {
                List {
                    Section {
                        ForEach(visible) { summary in
                            Button {
                                toggle(summary.key)
                            } label: {
                                PickerRow(
                                    summary: summary,
                                    tag: app.tag(for: summary.latestStatus),
                                    isSelected: selection.contains(summary.key),
                                    isClaimed: isClaimed(summary)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        listHeader
                    }
                }
                .listStyle(.plain)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var listHeader: some View {
        HStack {
            Text("\(visible.count) shown")
            Spacer()
            // The reason to filter or search at all: take the whole corridor in
            // one tap rather than forty.
            Button(allVisibleSelected ? "Deselect all" : "Select all") {
                let keys = visible.map(\.key)
                if allVisibleSelected {
                    keys.forEach { selection.remove($0) }
                } else {
                    keys.forEach { selection.insert($0) }
                }
            }
            .font(.caption.weight(.semibold))
            .textCase(nil)
            .disabled(visible.isEmpty)
        }
    }

    private var map: some View {
        MapCanvas(
            pins: pins,
            region: framedRegion,
            onTapPin: { id in
                guard let summary = visible.first(where: { $0.key.description == id })
                else { return }
                toggle(summary.key)
            }
        )
        .overlay(alignment: .top) {
            Text("Tap a pin to add or remove it")
                .font(.caption2)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.regularMaterial, in: Capsule())
                .padding(.top, 8)
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(selection.count) selected")
                    .font(.subheadline.weight(.semibold))
                    .contentTransition(.numericText())
                if selection.isEmpty {
                    Text("Pick as many as you want — there is no limit.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text(selectedSummaryText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if !selection.isEmpty {
                Button("Clear", role: .destructive) { selection.removeAll() }
                    .font(.caption.weight(.semibold))
            }
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
                .tint(.ssossAccent)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial)
    }

    // MARK: - Data

    private var summaries: [ApproachSummary] { app.approachSummaries() }

    private var visible: [ApproachSummary] {
        var result = summaries.filter { filter.matches($0) }
        if !searchText.isEmpty {
            result = result.filter {
                $0.streetsDescription.localizedCaseInsensitiveContains(searchText)
                    || String($0.signalNumber) == searchText
            }
        }
        return result.sorted(by: .priority)
    }

    private var allVisibleSelected: Bool {
        !visible.isEmpty && visible.allSatisfy { selection.contains($0.key) }
    }

    private var selectedSummaryText: String {
        let names = summaries
            .filter { selection.contains($0.key) }
            .prefix(3)
            .map(\.streetsDescription)
        let extra = selection.count - names.count
        return extra > 0
            ? names.joined(separator: ", ") + " +\(extra) more"
            : names.joined(separator: ", ")
    }

    private func isClaimed(_ summary: ApproachSummary) -> Bool {
        ApproachInventory.indexKeys(summary.key).contains { claimed.contains($0) }
    }

    private func toggle(_ key: ApproachKey) {
        if selection.contains(key) {
            selection.remove(key)
        } else {
            selection.insert(key)
        }
    }

    private func coordinate(_ summary: ApproachSummary) -> CLLocationCoordinate2D {
        let point = summary.markerLocation()
        return CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
    }

    /// Frame the whole feed once. Re-framing on every selection change would
    /// yank the map out from under the next tap.
    @MainActor
    private var pins: [MapCanvas.Pin] {
        visible.compactMap { summary in
            MapCanvas.Pin.make(
                id: summary.key.description,
                coordinate: coordinate(summary),
                appearance: "pick-\(summary.legIndex.rawValue)"
                    + "-\(summary.latestStatus?.rawValue ?? "none")"
                    + "-\(app.tag(for: summary.latestStatus)?.color.rawValue ?? "none")"
                    + "-\(selection.contains(summary.key))",
                subtitle: summary.legIndex.name
            ) {
                SelectablePin(
                    summary: summary,
                    tag: app.tag(for: summary.latestStatus),
                    isSelected: selection.contains(summary.key)
                )
            }
        }
    }

    /// Framed on the whole feed, not on the selection — so picking a pin never
    /// moves the map out from under the next tap. The same region on every
    /// redraw is ignored by `MapCanvas`, so panning survives too.
    private var framedRegion: MKCoordinateRegion? {
        .framing(summaries.map { coordinate($0) }, padding: 1.3, minimumSpan: 0.01)
    }

}

// MARK: - Pieces

private struct PickerRow: View {
    let summary: ApproachSummary
    /// Resolved by the caller, which has the scheme — same reason `StatusPill`
    /// takes a tag rather than looking one up per row.
    let tag: SSOSSKit.Tag?
    let isSelected: Bool
    let isClaimed: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(isSelected ? Color.ssossAccent : Color.secondary.opacity(0.5))

            LegBadge(leg: summary.legIndex, tag: tag)

            VStack(alignment: .leading, spacing: 3) {
                Text(summary.streetsDescription)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text("#\(summary.signalNumber)")
                    if let speed = summary.postedSpeedMph { Text("· \(speed) mph") }
                    if isClaimed {
                        Text("· in another assignment")
                            .foregroundStyle(Color.ssossWarning)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

private struct SelectablePin: View {
    let summary: ApproachSummary
    let tag: SSOSSKit.Tag?
    let isSelected: Bool

    var body: some View {
        ZStack {
            if isSelected {
                Circle()
                    .fill(Color.ssossAccent)
                    .frame(width: 30, height: 30)
                    .shadow(radius: 2, y: 1)
                Image(systemName: "checkmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
            } else {
                ApproachPin(summary: summary, tag: tag)
            }
        }
        // A pin is a small target on a busy map; widen what counts as a tap.
        .frame(width: 40, height: 40)
        .contentShape(Rectangle())
        .animation(.snappy(duration: 0.15), value: isSelected)
    }
}
