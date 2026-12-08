//
//  RouteView.swift
//  SSOSS
//

import MapKit
import SwiftUI
import SSOSSKit

/// Driving an assignment: where the stops are, in what order, and how to reach
/// the next one.
struct RouteView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    let assignment: Assignment
    let summaries: [ApproachSummary]

    /// Measured, not inferred from the size class — which reports regular
    /// height in both orientations on an iPad, and so never said landscape.
    @Environment(\.screenLayout) private var layout
    private var isLandscape: Bool { layout.isLandscape }

    private var guide: RouteGuide { app.guide }

    /// Ordered stops, from guidance once started, otherwise a preview of what
    /// starting would give.
    private var stops: [ApproachSummary] {
        guide.assignmentID == assignment.id && !guide.stops.isEmpty
            ? guide.stops
            : RouteOrder.nearestFirst(from: app.track.currentLocation, stops: pending)
    }

    private var pending: [ApproachSummary] {
        let wanted = Set(assignment.remaining.map(ApproachInventory.indexKey))
        return summaries.filter { wanted.contains(ApproachInventory.indexKey($0.key)) }
    }

    private var isGuiding: Bool {
        guide.assignmentID == assignment.id && guide.isActive
    }

    var body: some View {
        Group {
            if isLandscape {
                // Stacking these sideways keeps the map its full height, which
                // is the whole reason to turn the phone while driving a route.
                HStack(spacing: 0) {
                    map
                    ScrollView { controls }
                        .frame(width: 330 * layout.panelScale)
                }
            } else {
                VStack(spacing: 0) {
                    map
                    controls
                }
            }
        }
        .navigationTitle("Route")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if isGuiding {
                    Button("End", role: .destructive) { guide.stop() }
                }
            }
        }
        .alert("Directions", isPresented: .constant(guide.lastError != nil)) {
            Button("OK") { guide.lastError = nil }
        } message: {
            Text(guide.lastError ?? "")
        }
    }

    // MARK: - Map

    private var map: some View {
        MapCanvas(
            pins: stopPins,
            // The driving line for the current leg only. Requesting all of them
            // up front would be throttled and stale on the first detour.
            lines: routeLine.map { [$0] } ?? [],
            region: .framing(stops.map { coordinate($0) })
        )
    }

    @MainActor
    private var stopPins: [MapCanvas.Pin] {
        stops.enumerated().compactMap { index, stop in
            MapCanvas.Pin.make(
                id: stop.key.description,
                coordinate: coordinate(stop),
                appearance: "stop-\(index + 1)-\(index == 0 && isGuiding)",
                subtitle: stop.legIndex.name
            ) {
                RouteStopPin(number: index + 1, isNext: index == 0 && isGuiding)
            }
        }
    }

    private var routeLine: MapCanvas.Line? {
        guard let route = guide.route, isGuiding else { return nil }
        return MapCanvas.Line(
            id: "leg",
            coordinates: route.polyline.coordinates,
            color: UIColor.tintColor,
            width: 6
        )
    }

    private func coordinate(_ stop: ApproachSummary) -> CLLocationCoordinate2D {
        let point = stop.markerLocation()
        return CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 12) {
            if stops.isEmpty {
                Text("Every approach in this assignment has been checked.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else if isGuiding, let stop = guide.currentStop {
                nextStopCard(stop)
            } else {
                summaryCard
            }
        }
        .padding(16)
        .background(.regularMaterial)
    }

    private var summaryCard: some View {
        VStack(spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(stops.count) stops")
                        .font(.headline)
                    Text(
                        "About \(RecordView.miles(RouteOrder.totalDistanceFeet(from: app.track.currentLocation, stops: stops))) "
                            + "in a straight line, nearest first"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Button {
                guide.start(
                    assignment: assignment,
                    summaries: summaries,
                    from: app.track.currentLocation
                )
            } label: {
                Label("Start route", systemImage: "location.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.ssossAccent)
            .disabled(stops.isEmpty)

            if app.track.currentLocation == nil {
                Text("Waiting for a GPS fix — stops are in priority order until then.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func nextStopCard(_ stop: ApproachSummary) -> some View {
        VStack(spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                LegBadge(leg: stop.legIndex, tag: app.tag(for: stop.latestStatus))
                VStack(alignment: .leading, spacing: 3) {
                    Text(stop.streetsDescription)
                        .font(.headline)
                        .lineLimit(2)
                    Text("\(stop.legIndex.name) approach · #\(stop.signalNumber)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let step = guide.currentStep, !step.instructions.isEmpty {
                        Label(step.instructions, systemImage: "arrow.triangle.turn.up.right.diamond")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                            .lineLimit(2)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(distanceText)
                        .font(.system(.headline, design: .rounded))
                    Text(guide.progressText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 10) {
                Button {
                    guide.advance(from: app.track.currentLocation)
                } label: {
                    Label("Skip", systemImage: "forward.end")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button {
                    guide.openInMaps(stop)
                } label: {
                    Label("Maps", systemImage: "map")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }

            Text(
                "Leaving for Apple Maps stops the camera, so use it only when you are "
                    + "not collecting footage."
            )
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
    }

    private var distanceText: String {
        guard let feet = guide.distanceToStopFeet else { return "—" }
        return RecordView.miles(feet)
    }
}

struct RouteStopPin: View {
    let number: Int
    var isNext = false

    var body: some View {
        ZStack {
            Circle()
                .fill(isNext ? Color.accentColor : Color.ssossAccent)
                .frame(width: isNext ? 32 : 26, height: isNext ? 32 : 26)
                .shadow(radius: 1.5, y: 1)
            Text("\(number)")
                .font(.system(size: isNext ? 14 : 11, weight: .bold))
                .foregroundStyle(.white)
        }
    }
}

// MARK: - Record overlay

/// Route guidance floating over the camera preview.
///
/// The whole reason guidance is in-app rather than handed to Apple Maps: you can
/// follow the route and keep filming. It draws over the preview and changes
/// nothing about the recording.
struct GuidanceOverlay: View {
    @EnvironmentObject var app: AppState
    @State private var offset: CGSize = .zero
    @State private var accumulated: CGSize = .zero
    /// Follows the vehicle, so the map is useful without being touched.
    @Binding var isVisible: Bool
    /// Sized with the Record screen's other chrome, so it is not a postage
    /// stamp beside an iPad-sized record button.
    @Environment(\.screenLayout) private var layout

    private var guide: RouteGuide { app.guide }

    var body: some View {
        if guide.isActive, let stop = guide.currentStop, isVisible {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "location.fill")
                        .font(.caption2)
                        .foregroundStyle(Color.ssossAccent)
                    Text(guide.progressText)
                        .font(.caption2.weight(.medium))
                    Spacer()
                    Button {
                        isVisible = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                // Interaction is disabled so the map never swallows the drag
                // that moves this card, and so a bump while driving cannot
                // knock it off course.
                MapCanvas(
                    pins: overlayPin(stop).map { [$0] } ?? [],
                    lines: guide.route.map {
                        [
                            MapCanvas.Line(
                                id: "leg", coordinates: $0.polyline.coordinates,
                                color: UIColor.tintColor, width: 4
                            )
                        ]
                    } ?? [],
                    // Interaction is off so the map never swallows the drag that
                    // moves this card, and a bump while driving cannot knock it
                    // off course.
                    isInteractive: false,
                    region: .framing(
                        [stopCoordinate(stop)] + (app.track.currentLocation.map {
                            [CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)]
                        } ?? []),
                        padding: 1.8, minimumSpan: 0.004
                    )
                )
                .frame(height: 108 * layout.scale)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .allowsHitTesting(false)

                Text(stop.streetsDescription)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text("\(stop.legIndex.name) approach")
                    Spacer()
                    Text(guide.distanceToStopFeet.map { RecordView.miles($0) } ?? "—")
                        .font(.footnote.weight(.bold).monospacedDigit())
                }
                .font(.caption2)
                .foregroundStyle(.secondary)

                if let step = guide.currentStep, !step.instructions.isEmpty {
                    Divider()
                    Text(step.instructions)
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(2)
                }
            }
            .padding(10 * layout.scale)
            .frame(width: 210 * layout.scale)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(radius: 6, y: 2)
            .offset(x: offset.width, y: offset.height)
            .gesture(
                DragGesture()
                    .onChanged { offset = CGSize(
                        width: accumulated.width + $0.translation.width,
                        height: accumulated.height + $0.translation.height
                    ) }
                    .onEnded { _ in accumulated = offset }
            )
        }
    }

    @MainActor
    private func overlayPin(_ stop: ApproachSummary) -> MapCanvas.Pin? {
        MapCanvas.Pin.make(
            id: "next", coordinate: stopCoordinate(stop),
            appearance: "next-\(stop.legIndex.rawValue)"
                + "-\(stop.latestStatus?.rawValue ?? "none")"
                + "-\(app.tag(for: stop.latestStatus)?.color.rawValue ?? "none")"
        ) {
            ApproachPin(summary: stop, tag: app.tag(for: stop.latestStatus))
        }
    }

    private func stopCoordinate(_ stop: ApproachSummary) -> CLLocationCoordinate2D {
        let point = stop.markerLocation()
        return CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
    }
}
