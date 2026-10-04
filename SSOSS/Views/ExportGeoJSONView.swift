//
//  ExportGeoJSONView.swift
//  SSOSS
//

import SwiftUI
import SSOSSKit

/// Hand the findings to a GIS.
///
/// Everything the app produced up to now left as JPEGs, a GPX and JSON shaped
/// for its own use, which makes a drive hard to hand on. A tagged photo is a
/// point with attributes, and that is precisely what GeoJSON is for.
///
/// The filters are per kind and per tag because that is how the question is
/// actually asked — "every stop I marked Damaged", "the pavement I confirmed
/// rough" — rather than exporting everything and expecting someone to filter it
/// downstream.
struct ExportGeoJSONView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var kinds: Set<PhotoKind> = Set(PhotoKind.allCases)
    /// Nil until first shown, then the set the user has narrowed to.
    @State private var excludedTags: Set<TagID> = []
    /// The written file, ready to hand over.
    ///
    /// Written eagerly rather than resolved during the share. The first attempt
    /// used a custom `Transferable` whose `url` was a computed property that
    /// wrote the file when read — so the file existed in the temp directory
    /// (which made it look correct when inspected) but the share sheet had
    /// nothing dependable to hand on, and the export silently produced nothing.
    @State private var exportURL: URL?
    @State private var exportError: String?

    var body: some View {
        NavigationStack {
            Form {
                kindSection
                tagSection
                summarySection
            }
            .navigationTitle("Export GeoJSON")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    // MARK: - Sections

    private var kindSection: some View {
        Section {
            ForEach(PhotoKind.allCases) { kind in
                Button {
                    if kinds.contains(kind) { kinds.remove(kind) } else { kinds.insert(kind) }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: kinds.contains(kind)
                            ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(kinds.contains(kind)
                                ? Color.ssossAccent : Color.secondary.opacity(0.5))
                        Label(kind.title, systemImage: kind.symbolName)
                        Spacer()
                        Text("\(tagged(kind).count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Photo kinds")
        } footer: {
            Text("Only photos you have tagged are exported — an untagged photo is not yet a finding.")
        }
    }

    @ViewBuilder
    private var tagSection: some View {
        let available = availableTags
        if !available.isEmpty {
            Section {
                ForEach(available, id: \.0) { pair in
                    let (id, label) = pair
                    Button {
                        if excludedTags.contains(id) {
                            excludedTags.remove(id)
                        } else {
                            excludedTags.insert(id)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: excludedTags.contains(id)
                                ? "circle" : "checkmark.circle.fill")
                                .foregroundStyle(excludedTags.contains(id)
                                    ? Color.secondary.opacity(0.5) : Color.ssossAccent)
                            Text(label)
                            Spacer()
                            Text("\(count(of: id))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("Tags")
            } footer: {
                Text("A tag appears here once it has been used on a photo of a selected kind.")
            }
        }
    }

    @ViewBuilder
    private var summarySection: some View {
        let result = build()

        Section {
            LabeledContent("Points") { Text("\(result.features.count)") }

            if result.unlocatable > 0 {
                // Said rather than silently dropped: these are findings whose
                // source feed has gone and which predate observations carrying
                // their own coordinate.
                Label(
                    "\(result.unlocatable) tagged photo\(result.unlocatable == 1 ? "" : "s") "
                        + "cannot be placed on a map and \(result.unlocatable == 1 ? "is" : "are") "
                        + "left out.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(Color.ssossWarning)
            }

            if result.features.isEmpty {
                Text("Nothing to export with these filters.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let exportURL {
                // A plain file URL, which is what every other export in the app
                // already uses successfully — the video, the GPX and the motion
                // CSV all share this way.
                ShareLink(item: exportURL) {
                    Label(
                        "Export \(result.features.count) points",
                        systemImage: "square.and.arrow.up"
                    )
                }
                Text(exportURL.lastPathComponent)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            } else if let exportError {
                Label(exportError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Color.statusObstructed)
            }
        } footer: {
            Text(
                "A FeatureCollection of points, one per tagged photo, carrying its tag, "
                    + "when it was seen and which drive it came from. Opens in QGIS, ArcGIS, "
                    + "Felt or anything else that reads GeoJSON."
            )
        }
        // Rebuilt whenever the filters move, so the share sheet always hands over
        // what the count above claims.
        .task(id: filterSignature) { write() }
    }

    // MARK: - Data

    /// Tagged observations of one kind.
    private func tagged(_ kind: PhotoKind) -> [Observation] {
        app.history.observations.filter { $0.kind == kind }
    }

    private var selected: [Observation] {
        app.history.observations.filter {
            kinds.contains($0.kind) && !excludedTags.contains($0.status)
        }
    }

    private func count(of id: TagID) -> Int {
        app.history.observations.count { kinds.contains($0.kind) && $0.status == id }
    }

    /// Every tag actually present on the selected kinds, labelled through its
    /// own scheme. Retired and deleted tags appear too — they are on records
    /// that still exist, so they are still exportable.
    private var availableTags: [(TagID, String)] {
        var seen: [TagID: String] = [:]
        for observation in app.history.observations where kinds.contains(observation.kind) {
            guard seen[observation.status] == nil else { continue }
            let scheme = app.scheme(for: observation.kind)
            seen[observation.status] = scheme.tag(for: observation.status)?.label
                ?? observation.status.rawValue
        }
        return seen.map { ($0.key, $0.value) }.sorted { $0.1 < $1.1 }
    }

    private func build() -> (features: [GeoJSONFeature], unlocatable: Int) {
        GeoJSON.features(
            for: selected,
            schemes: app.settings.tagSchemes,
            locate: { app.location(for: $0) }
        )
    }

    private var filterSignature: String {
        kinds.map(\.rawValue).sorted().joined(separator: ",")
            + "|" + excludedTags.map(\.rawValue).sorted().joined(separator: ",")
            + "|\(app.history.observations.count)"
    }

    /// Write the file now, so the share sheet is handed something that exists.
    private func write() {
        exportError = nil
        let result = build()
        guard !result.features.isEmpty else {
            exportURL = nil
            return
        }

        let stamp = Date().formatted(.iso8601.year().month().day())
        // Its own directory so each export replaces the last rather than
        // littering, and so the name stays predictable.
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Exports", isDirectory: true)
        let url = directory.appendingPathComponent("openroad-\(stamp).geojson")

        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true
            )
            try GeoJSON.featureCollection(result.features)
                .write(to: url, atomically: true, encoding: .utf8)
            exportURL = url
        } catch {
            exportURL = nil
            exportError = "Could not write the file: \(error.localizedDescription)"
        }
    }
}
