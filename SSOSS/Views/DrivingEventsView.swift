//
//  DrivingEventsView.swift
//  SSOSS
//

import AVKit
import MapKit
import SwiftUI
import SSOSSKit

/// Every harsh stop and hard launch, on a map and in a list.
///
/// Reached from the Process tab rather than living on it: the galleries there
/// are photographs of things beside the road, and this is footage of how the car
/// was driven. Same drives, different question.
struct DrivingEventsView: View {
    @EnvironmentObject var app: AppState

    enum Filter: String, CaseIterable, Identifiable {
        case all, braking, acceleration

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: "All"
            case .braking: "Braking"
            case .acceleration: "Acceleration"
            }
        }

        var kind: DrivingEventKind? {
            switch self {
            case .all: nil
            case .braking: .harshBraking
            case .acceleration: .harshAcceleration
            }
        }
    }

    @State private var filter: Filter = .all
    @State private var fitRequest = 0

    private var events: [DrivingEventRecord] {
        guard let kind = filter.kind else { return app.drivingEvents }
        return app.drivingEvents.filter { $0.event.kind == kind }
    }

    var body: some View {
        Group {
            if app.drivingEvents.isEmpty {
                EmptyStateView(
                    symbol: "exclamationmark.brakesignal",
                    title: "No driving events",
                    message: "Drives are watched for harsh braking and hard "
                        + "acceleration while they record. Anything found gets "
                        + "fifteen seconds of footage and a pin here.\n\nDrives "
                        + "recorded before this existed cannot be checked — the "
                        + "readings it needs were never saved."
                )
            } else {
                content
            }
        }
        .navigationTitle("Driving events")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var content: some View {
        VStack(spacing: 0) {
            map
                .frame(height: 240)
                .overlay(alignment: .topTrailing) { fitButton }

            Picker("Show", selection: $filter) {
                ForEach(Filter.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            list
        }
    }

    // MARK: - Map

    private var map: some View {
        MapCanvas(
            pins: pins,
            showsUserLocation: false,
            region: .framing(events.map(\.event.point.coordinate2D)),
            regionNonce: fitRequest
        )
    }

    @MainActor
    private var pins: [MapCanvas.Pin] {
        events.compactMap { record in
            MapCanvas.Pin.make(
                id: record.id,
                coordinate: record.event.point.coordinate2D,
                // The same key the Map tab uses, so the two draw one artwork
                // between them rather than two copies of it.
                appearance: "event-\(record.event.kind.rawValue)-"
                    + record.event.severity.rawValue
            ) {
                FindingPin(
                    symbolName: record.event.kind == .harshBraking
                        ? "arrow.down.forward" : "arrow.up.forward",
                    colour: .eventSeverity(record.event.severity)
                )
            }
        }
    }

    private var fitButton: some View {
        Button {
            fitRequest += 1
        } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.ssossAccent)
                .frame(width: 40, height: 40)
                .background(.regularMaterial, in: Circle())
                .shadow(radius: 2, y: 1)
        }
        .disabled(events.isEmpty)
        .padding(12)
    }

    // MARK: - List

    @ViewBuilder
    private var list: some View {
        if events.isEmpty {
            // The filter, not the feature, is what emptied it.
            VStack(spacing: 8) {
                Text("Nothing matches")
                    .font(.headline)
                Text("No \(filter.title.lowercased()) events on any drive.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(events) { record in
                    NavigationLink {
                        DrivingEventDetailView(record: record)
                    } label: {
                        DrivingEventRow(record: record, posterURL: poster(for: record))
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    private func poster(for record: DrivingEventRecord) -> URL? {
        let url = app.store.eventPosterURL(record)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

// MARK: - Row

struct DrivingEventRow: View {
    let record: DrivingEventRecord
    let posterURL: URL?

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                if let posterURL {
                    DiskImage(url: posterURL)
                } else {
                    Rectangle().fill(Color(.tertiarySystemFill))
                    Image(systemName: "video.slash")
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(width: 76, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(record.caption)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)

                Text(record.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text(record.recordedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 8)

            Circle()
                .fill(Color.eventSeverity(record.event.severity))
                .frame(width: 10, height: 10)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Detail

struct DrivingEventDetailView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    let record: DrivingEventRecord

    @State private var isConfirmingDelete = false

    private var clipURL: URL? {
        guard record.hasClip else { return nil }
        let url = app.store.eventClipURL(record)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                clip
                figures
                map
            }
            .padding(16)
        }
        .navigationTitle(record.caption)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if let clipURL {
                        ShareLink(item: clipURL) {
                            Label("Share clip", systemImage: "square.and.arrow.up")
                        }
                    }
                    Button(role: .destructive) {
                        isConfirmingDelete = true
                    } label: {
                        Label("Delete event", systemImage: "trash")
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
        }
        .confirmationDialog(
            "Delete this event?", isPresented: $isConfirmingDelete, titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                app.deleteDrivingEvent(record)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "The clip and its pin go. The drive it came from is untouched, "
                    + "and re-processing that drive will find this again."
            )
        }
    }

    @ViewBuilder
    private var clip: some View {
        if let clipURL {
            VideoPlayer(player: AVPlayer(url: clipURL))
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            VStack(spacing: 10) {
                Image(systemName: "video.slash")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(.tertiary)
                Text("No footage of this one")
                    .font(.subheadline.weight(.medium))
                Text(
                    "The camera was not running when this happened — iOS stops "
                        + "capture the moment the app leaves the screen, while the "
                        + "accelerometer and GPS carry on. The measurement and the "
                        + "position are still good."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
            .card()
        }
    }

    private var figures: some View {
        VStack(spacing: 0) {
            figure("Peak", String(format: "%.2f g", record.event.peakG))
            Divider()
            figure(
                "Speed",
                "\(Int(record.event.speedMphAtStart.rounded())) → "
                    + "\(Int(record.event.speedMphAtEnd.rounded())) mph"
            )
            Divider()
            figure("Held for", String(format: "%.1f s", record.event.durationSeconds))
            Divider()
            figure("Heading", "\(Int(record.event.headingDegrees.rounded()))°")
            Divider()
            figure(
                "When",
                record.recordedAt.formatted(date: .abbreviated, time: .standard)
            )
        }
        .card()
    }

    private func figure(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.subheadline.weight(.medium))
                .monospacedDigit()
        }
        .padding(.vertical, 8)
    }

    private var map: some View {
        MapCanvas(
            pins: [
                MapCanvas.Pin.make(
                    id: record.id,
                    coordinate: record.event.point.coordinate2D,
                    appearance: "event-\(record.event.kind.rawValue)-"
                        + record.event.severity.rawValue
                ) {
                    FindingPin(
                        symbolName: record.event.kind == .harshBraking
                            ? "arrow.down.forward" : "arrow.up.forward",
                        colour: .eventSeverity(record.event.severity)
                    )
                },
            ].compactMap { $0 },
            showsUserLocation: false,
            isInteractive: false,
            region: MKCoordinateRegion(
                center: record.event.point.coordinate2D,
                latitudinalMeters: 300,
                longitudinalMeters: 300
            )
        )
        .frame(height: 200)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

extension GeoPoint {
    var coordinate2D: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}
