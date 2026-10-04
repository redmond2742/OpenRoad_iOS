//
//  RecentRunsView.swift
//  SSOSS
//

import MapKit
import SwiftUI
import SSOSSKit

/// Every drive, as a line on the ground, with what was found along it.
///
/// The rest of the Map tab answers "what is the state of the inventory". This
/// answers "where have we actually been" — which is the coverage question, and
/// the one a drawn track answers and a scatter of pins does not.
///
/// It used to show the last five runs and their photos as loose pins. Drawing
/// the tracks is the point: a gap in the lines is a road nobody has driven, and
/// that is invisible when only the finds are plotted.
struct RecentRunsView: View {
    @EnvironmentObject var app: AppState

    /// What to do when a drawn track is tapped. The tracks are the subject of
    /// this screen, so tapping one opens the drive it belongs to.
    var onOpenRun: (Recording) -> Void = { _ in }

    @State private var excluded: Set<UUID> = []
    @State private var viewer: ViewerContext?
    @State private var tracks: [UUID: [CLLocationCoordinate2D]] = [:]
    @State private var findings: [MapFinding] = []

    private var layers: Set<MapLayer> { app.settings.mapLayers }

    var body: some View {
        Group {
            if runs.isEmpty {
                EmptyStateView(
                    symbol: "clock.arrow.circlepath",
                    title: "No drives yet",
                    message: "Record and process a drive and its track appears here, "
                        + "with everything it found along the way."
                )
            } else {
                VStack(spacing: 0) {
                    runChips
                    Divider()
                    map
                    summary
                }
            }
        }
        .fullScreenCover(item: $viewer) { context in
            ImageViewer(entries: context.entries, startIndex: context.startIndex)
        }
        // Reading a GPX per drive is disk work, so it happens when the set of
        // drives changes rather than on every render.
        .task(id: signature) { await load() }
    }

    private var signature: String {
        "\(app.store.recordings.count)|\(excluded.count)"
            + "|\(layers.map(\.rawValue).sorted().joined(separator: ","))"
            + "|\(app.history.observations.count)"
    }

    // MARK: - Runs

    /// Every drive, newest first — not just the last five.
    private var runs: [Recording] { app.store.recordings }

    private var includedRuns: [Recording] {
        runs.filter { !excluded.contains($0.id) }
    }

    private var runChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                // With every drive listed rather than five, an all-on and
                // all-off shortcut stops being a nicety.
                Button(excluded.isEmpty ? "None" : "All") {
                    excluded = excluded.isEmpty ? Set(runs.map(\.id)) : []
                }
                .font(.caption.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(.secondarySystemFill), in: Capsule())
                .buttonStyle(.plain)

                ForEach(runs) { run in
                    let isOn = !excluded.contains(run.id)
                    Button {
                        if isOn { excluded.insert(run.id) } else { excluded.remove(run.id) }
                    } label: {
                        VStack(spacing: 1) {
                            Text(run.startedAt.formatted(date: .abbreviated, time: .omitted))
                                .font(.caption.weight(.medium))
                            Text(run.startedAt.formatted(date: .omitted, time: .shortened))
                                .font(.caption2)
                                .opacity(0.8)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            isOn ? Color.ssossAccent : Color(.secondarySystemFill), in: Capsule()
                        )
                        .foregroundStyle(isOn ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    // MARK: - Loading

    private func load() async {
        var loaded: [UUID: [CLLocationCoordinate2D]] = [:]
        for run in includedRuns {
            guard let points = try? app.store.track(for: run.id), !points.isEmpty else { continue }
            loaded[run.id] = points.map {
                CLLocationCoordinate2D(
                    latitude: $0.point.latitude, longitude: $0.point.longitude
                )
            }
        }
        tracks = loaded

        // Findings come from the same builder the Map and List use, then are
        // narrowed to the drives ticked above — so a photo's pin and its row
        // never disagree about what tag it carries.
        let wanted = Set(includedRuns.map(\.id))
        findings = MapLayer.allCases
            .filter { layers.contains($0) }
            .flatMap { app.findings(for: $0, approaches: app.approachSummaries()) }
            .filter { finding in
                guard let recordingID = finding.photo?.recordingID else {
                    // A target nobody has photographed belongs to no drive, so
                    // it is not part of a coverage view.
                    return false
                }
                return wanted.contains(recordingID)
            }
    }

    // MARK: - The map

    private var map: some View {
        MapCanvas(
            pins: pins,
            lines: lines,
            region: .framing(
                tracks.values.flatMap { $0 } + findings.map(\.coordinate2D),
                padding: 1.5, minimumSpan: 0.006
            ),
            onTapPin: { id in
                guard let index = findings.firstIndex(where: { $0.id == id }),
                      let photo = findings[index].photo
                else { return }
                let entries = findings.compactMap { $0.photo.map { GalleryEntry($0) } }
                viewer = ViewerContext(
                    entries: entries,
                    startIndex: entries.firstIndex { $0.id == photo.id } ?? 0
                )
            },
            onTapLine: { id in
                guard let run = includedRuns.first(where: { $0.id.uuidString == id })
                else { return }
                onOpenRun(run)
            }
        )
    }

    /// One line per drive, so overlapping runs stay individually visible rather
    /// than merging into a single smear.
    private var lines: [MapCanvas.Line] {
        includedRuns.compactMap { run in
            guard let coordinates = tracks[run.id], coordinates.count > 1 else { return nil }
            return MapCanvas.Line(
                id: run.id.uuidString,
                coordinates: coordinates,
                color: UIColor(Color.ssossAccent).withAlphaComponent(0.75),
                width: 4
            )
        }
    }

    @MainActor
    private var pins: [MapCanvas.Pin] {
        findings.compactMap { finding in
            MapCanvas.Pin.make(
                id: finding.id,
                coordinate: finding.coordinate2D,
                appearance: "run-\(finding.layer.rawValue)"
                    + "-\(finding.tag?.color.rawValue ?? "none")"
                    + "-\(finding.severity?.rawValue ?? "none")"
            ) {
                FindingPin(
                    symbolName: finding.layer.symbolName,
                    colour: finding.severity.map { Color.severity($0) }
                        ?? Color.tag(finding.tag)
                )
            }
        }
    }

    // MARK: - Summary

    private var summary: some View {
        HStack(spacing: 14) {
            ForEach(MapLayer.allCases.filter { layers.contains($0) }) { layer in
                let count = findings.count { $0.layer == layer }
                if count > 0 {
                    HStack(spacing: 4) {
                        Image(systemName: layer.symbolName)
                            .font(.system(size: 9, weight: .bold))
                        Text("\(count)").font(.caption2)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text("\(includedRuns.count) of \(runs.count) drive\(runs.count == 1 ? "" : "s")")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial)
    }
}
