//
//  LiveTSDView.swift
//  SSOSS
//
//  The time space diagram while you are driving it.
//
//  Same plot as the review screen, on a window that slides with the clock
//  instead of framing a finished drive. Most of the width is the last few
//  minutes; a slice on the right is the near future, which is the part worth
//  looking at — it is where the band you are about to arrive at lives.
//
//  The corridor is chosen by where the vehicle is, and flipped to match which
//  way it is being driven. That second part is not a convenience: a corridor's
//  per-signal leg is what derives the phase, so showing the northbound
//  corridor to a driver heading south would draw a perfectly plausible diagram
//  of the wrong signals.
//
//  The pattern comes from the corridor's own time-of-day schedule, read in the
//  agency's time zone, and changes under the diagram as the clock crosses a
//  boundary. Most of the week that schedule says the corridor is running free,
//  and then there are no bands to draw — which the caption says in as many
//  words, because a diagram that is empty because nothing is coordinated and
//  one that is empty because the timing failed to load must not look alike.
//

import SwiftUI
import MapKit
import SSOSSKit

struct LiveTSDView: View {
    @EnvironmentObject var app: AppState

    /// Ticks the window along. The Record screen already runs one at 4 Hz;
    /// passing it in keeps this view from starting a second timer.
    let now: Date
    /// True in a small floating window, where labels and padding have to give
    /// way. False full-bleed.
    var isCompact = false

    /// The pinch in progress, as a multiple of the committed span.
    @State private var pinch: Double = 1
    /// Cached so the projection work happens once per GPS fix rather than
    /// once per frame of the sliding window.
    @State private var runs: [CorridorRun] = []
    @State private var corridor: Corridor?

    /// How much of the window is behind you. The rest is what is coming, which
    /// is the half a driver can still do something about.
    private static let historyFraction = 0.72
    private static let spanRange: ClosedRange<Double> = 45...1200

    /// What the schedule says is running on this corridor at this moment.
    ///
    /// Recomputed per tick rather than cached: it is a scan of a handful of
    /// rows, and the whole point is that the answer changes by itself at
    /// 16:00 while the phone sits in the cradle.
    private var scheduleState: ScheduleState {
        let plan = app.sources.coordinationPlan
        return plan.state(
            at: now,
            systemID: corridor?.systemID,
            // The table is written in the agency's local time, and the phone
            // need not be in it.
            calendar: plan.calendar(forSystemID: corridor?.systemID)
        )
    }

    /// The pattern to draw with, or nil when there is nothing to draw.
    ///
    /// The schedule decides. Where a feed carries no schedule at all and
    /// exactly one coordinated pattern, that one is used — there is no other
    /// candidate, so picking it cannot be picking the wrong one.
    private var activePattern: String? {
        let plan = app.sources.coordinationPlan
        if let scheduled = scheduleState.coordinatedPatternID { return scheduled }
        guard !plan.hasSchedule, plan.coordinatedPatterns.count == 1 else { return nil }
        return plan.coordinatedPatterns.first?.patternID
    }

    var body: some View {
        Group {
            if let corridor, !corridor.signals.isEmpty {
                plot(for: corridor)
            } else {
                unavailable
            }
        }
        .task(id: app.track.recentPoints.count) { refresh() }
        .task(id: app.corridors.corridors.count) { refresh() }
    }

    // MARK: - Plot

    private func plot(for corridor: Corridor) -> some View {
        TSDPlot(
            rows: rows(for: corridor),
            runs: runs,
            window: window,
            stationSpan: stationSpan(for: corridor),
            playhead: now.timeIntervalSince1970,
            onScrub: nil,            // read while moving, never touched
            onTapRow: nil,
            gutterWidth: isCompact ? 58 : 92
        )
        .overlay(alignment: .topTrailing) { caption(for: corridor) }
        .contentShape(Rectangle())
        .gesture(
            MagnificationGesture()
                .onChanged { pinch = $0 }
                .onEnded { _ in
                    app.settings.recordDiagramSpanSeconds = spanSeconds
                    pinch = 1
                }
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            "\(corridor.name), \(Int(spanSeconds)) seconds across"
        )
    }

    /// Which corridor, what is running on it, and how far across.
    ///
    /// The middle line is the one that earns its place: a diagram drawn
    /// against the wrong plan looks exactly like one drawn against the right
    /// plan, so the plan is named wherever the diagram is.
    private func caption(for corridor: Corridor) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(corridor.name)
                .font(isCompact ? .caption2 : .caption)
                .lineLimit(1)

            Text(patternLabel)
                .font(.caption2.weight(.medium))
                .foregroundStyle(patternTint)
                .lineLimit(1)

            if !isCompact {
                Text(Self.spanLabel(spanSeconds))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(6)
    }

    /// What is running, and until when.
    private var patternLabel: String {
        let plan = app.sources.coordinationPlan
        let state = scheduleState

        if state.isFree {
            let name = state.patternID.flatMap { plan.pattern(id: $0)?.displayName } ?? "Free"
            return isCompact ? "Free" : "\(name)\(Self.untilText(state.until))"
        }
        guard let patternID = activePattern, let pattern = plan.pattern(id: patternID) else {
            return plan.isEmpty ? "No timing loaded" : "No pattern scheduled"
        }

        let cycle = "\(Int(pattern.cycleLengthSeconds)) s"
        if isCompact { return "\(pattern.displayName) · \(cycle)" }
        return "\(pattern.displayName) · \(cycle)\(Self.untilText(scheduleState.until))"
    }

    private var patternTint: Color {
        if scheduleState.isFree { return .secondary }
        return activePattern == nil ? Color.ssossWarning : .primary
    }

    /// " until 16:00", or nothing when the table does not say.
    ///
    /// Shown because the next thing a diagram does on its own is change, and
    /// somebody watching one from a cradle should not have to wonder whether
    /// it just did.
    static func untilText(_ until: Date?) -> String {
        guard let until else { return "" }
        return " until " + until.formatted(date: .omitted, time: .shortened)
    }

    private var unavailable: some View {
        VStack(spacing: 6) {
            Image(systemName: "chart.xyaxis.line")
                .font(.system(size: isCompact ? 18 : 34, weight: .light))
                .foregroundStyle(.tertiary)
            Text(message)
                .font(isCompact ? .caption2 : .subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private var message: String {
        if app.corridors.corridors.isEmpty {
            return isCompact ? "No corridors" : "Build a corridor on the Timing tab first."
        }
        if app.track.currentLocation == nil {
            return isCompact ? "Waiting for GPS" : "Waiting for a GPS fix."
        }
        return isCompact ? "Off corridor" : "Not on a corridor you have defined."
    }

    // MARK: - Window

    private var spanSeconds: Double {
        min(
            max(app.settings.recordDiagramSpanSeconds / pinch, Self.spanRange.lowerBound),
            Self.spanRange.upperBound
        )
    }

    private var window: ClosedRange<TimeInterval> {
        let instant = now.timeIntervalSince1970
        let span = spanSeconds
        let from = instant - span * Self.historyFraction
        let to = instant + span * (1 - Self.historyFraction)
        return from...to
    }

    private func stationSpan(for corridor: Corridor) -> ClosedRange<Double> {
        let length = max(corridor.lengthFeet, 1)
        let margin = length * 0.06
        let bottom = -margin
        let top = length + margin
        return bottom...top
    }

    private func rows(for corridor: Corridor) -> [TSDPlot.Row] {
        let plan = app.sources.coordinationPlan
        let phaseMap = app.sources.phaseMap
        let specs = app.sources.intersections
        let pattern = activePattern

        return corridor.signals.map { signal in
            let spec = specs.first { CorridorBuilderView.id(of: $0) == signal.signalID }
            let assignment = corridor.coordinatedPhase(
                at: signal.signalID, patternID: pattern,
                plan: plan, specs: specs, phaseMap: phaseMap
            )

            var bands: [SignalBands.Band] = []
            if let pattern, let assignment {
                bands = SignalBands.bands(
                    plan: plan, patternID: pattern, signalID: signal.signalID,
                    phase: assignment.phase, timing: assignment.timing,
                    from: window.lowerBound, to: window.upperBound
                ).bands
            }

            return TSDPlot.Row(
                id: signal.signalID,
                label: CorridorViewerView.label(for: spec, leg: signal.legIndex)
                    ?? signal.signalID,
                stationFeet: signal.stationFeet,
                bands: bands,
                hasTiming: !bands.isEmpty,
                isFree: pattern.map {
                    plan.runsFree(patternID: $0, signalID: signal.signalID)
                } ?? scheduleState.isFree
            )
        }
    }

    // MARK: - Trace

    /// Recompute which corridor is in play and project the recent track onto
    /// it.
    ///
    /// Driven by the fix count rather than the window, so the projection runs
    /// about once a second while the window itself slides at the tick rate.
    /// Only the last few minutes are projected: an hour-long drive would
    /// otherwise re-project thousands of points that are nowhere near the
    /// visible window.
    private func refresh() {
        guard let position = app.track.currentLocation else {
            corridor = nil
            runs = []
            return
        }

        let chosen = CorridorTrace.nearest(
            to: position,
            courseDegrees: app.track.currentCourseDegrees,
            among: app.corridors.corridors
        )
        corridor = chosen

        guard let chosen else {
            runs = []
            return
        }

        // A margin either side of the window, so a run does not appear to
        // start at the edge of the screen.
        let earliest = window.lowerBound - spanSeconds
        let recent = app.track.recentPoints.filter { $0.timestamp >= earliest }
        runs = CorridorTrace.runs(from: recent, along: chosen)
    }

    static func spanLabel(_ seconds: Double) -> String {
        seconds < 120
            ? "\(Int(seconds)) s across"
            : "\(Int((seconds / 60).rounded())) min across"
    }
}

/// The Record screen's map, full-bleed.
///
/// Deliberately not the signal-map card blown up: that card answers "what is
/// coming" in a glance and is sized for it. Full screen the useful question is
/// different — where have I been, and does my track cover the corridor I came
/// out to drive — so this draws the live track and the corridor in play.
struct RecordMapSurface: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        MapCanvas(
            pins: pins,
            lines: lines,
            showsUserLocation: true,
            isInteractive: true,
            region: region
        )
    }

    private var corridor: Corridor? {
        guard let position = app.track.currentLocation else { return nil }
        return CorridorTrace.nearest(
            to: position,
            courseDegrees: app.track.currentCourseDegrees,
            among: app.corridors.corridors
        )
    }

    private var lines: [MapCanvas.Line] {
        var result: [MapCanvas.Line] = []

        if let corridor {
            result.append(
                MapCanvas.Line(
                    id: "corridor",
                    coordinates: corridor.chain.map {
                        CLLocationCoordinate2D(
                            latitude: $0.latitude, longitude: $0.longitude
                        )
                    },
                    color: UIColor(Color.ssossBlue).withAlphaComponent(0.55),
                    width: 7
                )
            )
        }

        // Every fifth fix: at 1 Hz an hour's drive is 3600 points, and a
        // polyline that long costs more to hand MapKit every redraw than the
        // extra precision is worth at this zoom.
        let track = app.track.recentPoints
        if track.count >= 2 {
            let thinned = stride(from: 0, to: track.count, by: 5)
                .map { track[$0] } + [track[track.count - 1]]
            result.append(
                MapCanvas.Line(
                    id: "track",
                    coordinates: thinned.map {
                        CLLocationCoordinate2D(
                            latitude: $0.point.latitude, longitude: $0.point.longitude
                        )
                    },
                    color: UIColor(Color.ssossAccent),
                    width: 4
                )
            )
        }
        return result
    }

    private var pins: [MapCanvas.Pin] {
        guard let corridor else { return [] }
        return corridor.signals.compactMap { signal in
            MapCanvas.Pin.make(
                id: signal.signalID,
                coordinate: CLLocationCoordinate2D(
                    latitude: signal.center.latitude, longitude: signal.center.longitude
                ),
                appearance: "record-corridor-signal"
            ) {
                Circle()
                    .fill(Color.ssossBlue)
                    .frame(width: 11, height: 11)
                    .overlay { Circle().strokeBorder(.white, lineWidth: 1.5) }
            }
        }
    }

    /// Framed once on the corridor when there is one, otherwise left to follow
    /// the user. The nonce is not bumped, so this never yanks the map back
    /// while somebody is panning it.
    private var region: MKCoordinateRegion? {
        guard let corridor else { return nil }
        return MKCoordinateRegion.framing(
            corridor.chain.map {
                CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
            }
        )
    }
}
