//
//  ApproachesView.swift
//  SSOSS
//

import MapKit
import SwiftUI
import SSOSSKit

/// The approach inventory: every leg in the loaded feed, driven or not.
/// Filters read in the language of the review workflow, with "Not driven"
/// promoted to its own bucket — it is the coverage gap, not a status.
///
/// Built from the active tag scheme rather than being a fixed set of cases, so
/// renaming a tag renames its chip and adding one adds a chip. Equality and
/// hashing deliberately ignore the label and colour and compare only `subject`:
/// a filter selected before a tag was relabelled must still match its own chip
/// afterwards.
struct ApproachStatusFilter: Identifiable, Hashable {
    enum Subject: Hashable {
        case all
        case tag(TagID)
        /// A problem nobody outside the app has been told about — the backlog.
        case toReport
        /// Has gone out in a document at least once.
        case reported
        /// No drive has covered this leg.
        ///
        /// This bucket used to be "Never checked", which meant *nobody has
        /// judged it* — and so it also held every leg driven that morning whose
        /// photographs were still in the review queue. Reading it as a list of
        /// places to go therefore sent the next drive back over ground it had
        /// just covered. Coverage is the question that bucket was being used to
        /// ask, so it is the question it now answers.
        case notDriven
    }

    let subject: Subject
    let title: String
    /// The tag this chip filters by, for its tint. Nil for the two buckets that
    /// are not tags.
    let tag: SSOSSKit.Tag?

    var id: String {
        switch subject {
        case .all: "all"
        case .tag(let id): "tag:\(id.rawValue)"
        case .toReport: "toReport"
        case .reported: "reported"
        case .notDriven: "notDriven"
        }
    }

    func matches(_ summary: ApproachSummary) -> Bool {
        switch subject {
        case .all: true
        case .tag(let id): summary.latestStatus == id
        case .toReport: summary.needsReporting
        case .reported: summary.isReported
        case .notDriven: !summary.isDriven
        }
    }

    var tint: Color {
        switch subject {
        case .all: .ssossAccent
        case .tag: Color.tag(tag)
        // Amber: not a verdict, a piece of admin that is outstanding.
        case .toReport: .ssossWarning
        case .reported: .statusClear
        case .notDriven: .secondary
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.subject == rhs.subject }
    func hash(into hasher: inout Hasher) { hasher.combine(subject) }

    static let all = ApproachStatusFilter(subject: .all, title: "All", tag: nil)
    static let notDriven = ApproachStatusFilter(
        subject: .notDriven, title: "Not driven", tag: nil
    )
    static let toReport = ApproachStatusFilter(
        subject: .toReport, title: "To report", tag: nil
    )
    static let reported = ApproachStatusFilter(
        subject: .reported, title: "Reported", tag: nil
    )

    /// All chips for a scheme. Retired tags are left out — filtering by one
    /// would show a bucket nothing new can ever enter.
    static func options(for scheme: TagScheme) -> [ApproachStatusFilter] {
        [.all]
            + scheme.activeTags.map {
                ApproachStatusFilter(subject: .tag($0.id), title: $0.label, tag: $0)
            }
            + [.toReport, .reported, .notDriven]
    }
}

/// A time window over visits.
///
/// The inventory is a running record, so "is this corridor in good shape" and
/// "what have we actually covered this year" are different questions. All time
/// stays the default because an approach nobody has ever driven is the point of
/// having an inventory, and any window at all hides it.
///
/// A visit is a drive *or* a check. Filtering on checks alone would put an
/// approach driven last week back into the window's blind spot the moment it
/// was driven and not yet judged — which is the state coverage exists to make
/// visible.
enum ApproachDateWindow: String, CaseIterable, Identifiable {
    case allTime, today, yesterday, thisWeek, thisMonth, thisYear, last365

    var id: String { rawValue }

    var title: String {
        switch self {
        case .allTime: "All time"
        case .today: "Today"
        case .yesterday: "Yesterday"
        case .thisWeek: "This week"
        case .thisMonth: "This month"
        case .thisYear: "This year"
        case .last365: "Last 365 days"
        }
    }

    /// The span an observation has to fall inside, or nil for no restriction.
    ///
    /// A range rather than a start date, because "yesterday" is the one window
    /// with an end as well: an approach checked this morning is not something
    /// yesterday's coverage can claim.
    func range(now: Date = Date(), calendar: Calendar = .current) -> DateInterval? {
        let today = calendar.startOfDay(for: now)

        switch self {
        case .allTime:
            return nil
        case .today:
            return DateInterval(start: today, end: .distantFuture)
        case .yesterday:
            guard let start = calendar.date(byAdding: .day, value: -1, to: today)
            else { return nil }
            return DateInterval(start: start, end: today)
        case .thisWeek:
            // The user's own week: `Calendar.current` puts its first day where
            // the device's region says it goes, Sunday or Monday.
            guard let week = calendar.dateInterval(of: .weekOfYear, for: now)
            else { return nil }
            return DateInterval(start: week.start, end: .distantFuture)
        case .thisMonth:
            guard let month = calendar.dateInterval(of: .month, for: now) else { return nil }
            return DateInterval(start: month.start, end: .distantFuture)
        case .thisYear:
            guard let year = calendar.dateInterval(of: .year, for: now) else { return nil }
            return DateInterval(start: year.start, end: .distantFuture)
        case .last365:
            guard let start = calendar.date(byAdding: .day, value: -365, to: now)
            else { return nil }
            return DateInterval(start: start, end: .distantFuture)
        }
    }

    /// Nil means no restriction.
    func start(now: Date = Date(), calendar: Calendar = .current) -> Date? {
        range(now: now, calendar: calendar)?.start
    }

    func matches(_ summary: ApproachSummary, now: Date = Date()) -> Bool {
        guard let range = range(now: now) else { return true }
        guard let visited = summary.lastActivityAt else { return false }
        // Half-open: the end of "yesterday" is the start of today, and a visit
        // made at midnight belongs to the day it started.
        return visited >= range.start && visited < range.end
    }

    /// Whether a drive inside this window covered the approach.
    ///
    /// Coverage is shown against the window rather than absolutely, so setting
    /// "This month" makes a leg last driven in March read as wanting a drive
    /// again — which is what a window is for.
    func hasDriven(_ summary: ApproachSummary, now: Date = Date()) -> Bool {
        guard let driven = summary.lastDrivenAt else { return false }
        guard let range = range(now: now) else { return true }
        return driven >= range.start && driven < range.end
    }
}

struct ApproachesView: View {
    @EnvironmentObject var app: AppState
    @State private var isExporting = false

    @State private var mode: Mode = .map
    @State private var filter: ApproachStatusFilter = .all
    @State private var sort: SignalSort = .lastChecked
    @State private var searchText = ""
    @State private var window: ApproachDateWindow = .allTime
    /// Held rather than left implicit, so Runs can push a drive's own page when
    /// its track is tapped.
    @State private var path = NavigationPath()

    enum Mode: String, CaseIterable { case list, map, runs }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if !app.sources.hasAnySource {
                    EmptyStateView(
                        symbol: "map",
                        title: "No GTSS feed loaded",
                        message: "The approach inventory comes from the agency's GTSS feed. "
                            + "Load one in Settings and every approach will appear here, "
                            + "whether or not it has been driven."
                    )
                } else {
                    VStack(spacing: 0) {
                        modePicker
                        if mode != .runs {
                            filterBar
                            Divider()
                        }
                        content
                    }
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            // Free when nothing has changed — the service compares what it last
            // folded and returns. Here as well as at the root because a feed
            // imported after launch changes the answer, and this is the screen
            // that shows it.
            .task { app.refreshCoverage() }
            .sheet(isPresented: $isExporting) { ExportGeoJSONView() }
            .toolbar { toolbar }
            .navigationDestination(for: SignalRoute.self) { route in
                SignalDetailView(route: route)
            }
            .navigationDestination(for: Recording.self) { recording in
                RecordingDetailView(recording: recording)
            }
        }
    }

    // MARK: - Chrome

    private var modePicker: some View {
        Picker("View", selection: $mode) {
            Label("List", systemImage: "list.bullet").tag(Mode.list)
            Label("Map", systemImage: "map").tag(Mode.map)
            Label("Runs", systemImage: "clock.arrow.circlepath").tag(Mode.runs)
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ApproachStatusFilter.options(for: app.scheme(for: .sightDistance))) { option in
                    // Signals, not approaches: the list is a junction at a time,
                    // and a chip whose count does not match the rows under it is
                    // worse than no count.
                    let count = signals.count { signal in
                        signal.approaches.contains { option.matches($0) }
                    }
                    FilterChip(
                        title: option.title,
                        count: count,
                        tint: option.tint,
                        isOn: filter == option
                    ) {
                        filter = option
                    }
                }

                // A window silently drops every never-checked approach, so it
                // has to be visible and one tap from off.
                if window != .allTime {
                    Button {
                        window = .allTime
                    } label: {
                        Label(window.title, systemImage: "xmark.circle.fill")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.ssossAccent.opacity(0.18), in: Capsule())
                            .foregroundStyle(Color.ssossAccent)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                isExporting = true
            } label: {
                Label("Export GeoJSON", systemImage: "square.and.arrow.up")
            }
        }
        // One control for all three modes. List and Map disagreeing about what
        // is being looked at was the confusing part: the map could show transit
        // stops while the list insisted the inventory was 375 approaches.
        ToolbarItem(placement: .topBarTrailing) {
            LayerMenu(summaries: filtered)
        }
        ToolbarItem(placement: .topBarLeading) {
            NavigationLink {
                AssignmentsView()
            } label: {
                Label("Assignments", systemImage: "checklist")
            }
            .badge(app.history.openAssignments.count)
        }
        ToolbarItem(placement: .topBarTrailing) {
            // Sort only. A NavigationLink must never live inside a Menu: the
            // menu's content is built lazily and outside the navigation
            // hierarchy, so any `navigationDestination` declared by the view it
            // pushes is never registered with the stack — which is what stopped
            // recordings from opening. Recordings now lives on Results.
            Menu {
                Picker("Sort", selection: $sort) {
                    ForEach(SignalSort.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
                Picker("Checked", selection: $window) {
                    ForEach(ApproachDateWindow.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down.circle")
            }
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch mode {
        case .list:
            ApproachListView(
                signals: filteredSignals, summaries: filtered, searchText: $searchText
            )
        case .map:
            ApproachMapView(summaries: filtered, window: window) { path.append($0) }
        case .runs:
            // The recent-runs view answers a different question from the
            // inventory, so the status and date filters above do not apply to
            // it — it is scoped by which drives you tick instead.
            RecentRunsView { path.append($0) }
        }
    }

    private var summaries: [ApproachSummary] {
        app.approachSummaries()
    }

    private var signals: [SignalSummary] {
        app.signalSummaries()
    }

    /// The list's rows: a signal is in when any of its legs is.
    ///
    /// "Any leg" is the only reading that keeps the chips useful at this
    /// granularity — a junction with one obstructed approach is a junction worth
    /// showing under Obstructed, whatever its other three say.
    private var filteredSignals: [SignalSummary] {
        var result = signals.filter { signal in
            signal.approaches.contains { filter.matches($0) && window.matches($0) }
        }
        if !searchText.isEmpty {
            result = result.filter {
                $0.streetsDescription.localizedCaseInsensitiveContains(searchText)
                    || String($0.signalNumber) == searchText
            }
        }
        return result.sorted(by: sort)
    }

    private var filtered: [ApproachSummary] {
        var result = summaries.filter { filter.matches($0) && window.matches($0) }
        if !searchText.isEmpty {
            result = result.filter {
                $0.streetsDescription.localizedCaseInsensitiveContains(searchText)
                    || String($0.signalNumber) == searchText
            }
        }
        return result
    }
}

// MARK: - List

struct ApproachListView: View {
    @EnvironmentObject var app: AppState
    /// The inventory itself, a junction at a time.
    let signals: [SignalSummary]
    /// The same approaches unfolded, for the layers that are not the inventory
    /// and for the counts in the layer menu.
    let summaries: [ApproachSummary]
    @Binding var searchText: String

    @State private var viewer: ViewerContext?
    /// Built off the render path, for the same reason the map does it: a transit
    /// feed is over a thousand findings and a `List` body is evaluated far more
    /// often than the data changes.
    @State private var sections: [(layer: MapLayer, rows: [MapFinding])] = []
    /// Which sections are open.
    ///
    /// A long section is collapsed on arrival, because with 375 approaches
    /// listed first everything below them — pavement, assets, a thousand
    /// transit stops — was 375 rows of scrolling away and might as well not
    /// have been there.
    @State private var collapsed: Set<MapLayer> = []

    private var layers: Set<MapLayer> { app.settings.mapLayers }

    var body: some View {
        Group {
            if sections.isEmpty && !showsSignals {
                EmptyStateView(
                    symbol: "line.3.horizontal.decrease.circle",
                    title: "Nothing matches",
                    message: searchText.isEmpty
                        ? "No results in the layers you have switched on."
                        : "Nothing matches “\(searchText)”. Clear the search or try a "
                            + "street name, stop name or signal number."
                )
            } else {
                List {
                    // The inventory first, and by signal. The other layers keep
                    // their own sections below it, so a thousand bus stops never
                    // bury it and the list still agrees with the map about what
                    // is being looked at.
                    if showsSignals {
                        Section {
                            if !collapsed.contains(.approaches) {
                                ForEach(signals) { signal in
                                    NavigationLink(
                                        value: SignalRoute(signalID: signal.signalID)
                                    ) {
                                        SignalRow(signal: signal)
                                    }
                                }
                            }
                        } header: {
                            sectionHeader(
                                layer: .approaches,
                                title: signals.count == 1
                                    ? "1 signal" : "\(signals.count) signals"
                            )
                        }
                    }

                    ForEach(sections, id: \.layer) { section in
                        Section {
                            if !collapsed.contains(section.layer) {
                                ForEach(section.rows) { finding in
                                    row(for: finding)
                                }
                            }
                        } header: {
                            sectionHeader(
                                layer: section.layer,
                                title: "\(section.rows.count) "
                                    + "\(section.layer.title.lowercased())"
                            )
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .task(id: signature) {
            let rebuilt = rebuild()
            sections = rebuilt
            // Anything long starts closed, so every section's header is on
            // screen at once and none of them is buried under another. The
            // inventory is judged by the same rule as the rest.
            var closed = Set(
                rebuilt.filter { $0.rows.count > Self.collapseThreshold }.map(\.layer)
            )
            if signals.count > Self.collapseThreshold { closed.insert(.approaches) }
            collapsed = closed
        }
        // Outside the branch on purpose. Attached to the List, it disappeared
        // the moment a search matched nothing — taking with it the only way to
        // correct or clear the query that caused it.
        .searchable(text: $searchText, prompt: "Street, stop or signal number")
        .fullScreenCover(item: $viewer) { context in
            ImageViewer(entries: context.entries, startIndex: context.startIndex)
        }
    }

    /// Above this a section arrives collapsed.
    static let collapseThreshold = 25

    private var showsSignals: Bool { layers.contains(.approaches) && !signals.isEmpty }

    private func sectionHeader(layer: MapLayer, title: String) -> some View {
        Button {
            if collapsed.contains(layer) {
                collapsed.remove(layer)
            } else {
                collapsed.insert(layer)
            }
        } label: {
            HStack {
                Label(title, systemImage: layer.symbolName)
                Spacer()
                Image(systemName: collapsed.contains(layer) ? "chevron.right" : "chevron.down")
                    .font(.caption2.weight(.semibold))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var signature: String {
        layers.map(\.rawValue).sorted().joined(separator: ",")
            + "|\(signals.count)|\(summaries.count)|\(searchText)"
            + "|\(app.sources.intersections.count)"
            + "|\(app.history.observations.count)"
    }

    private func rebuild() -> [(layer: MapLayer, rows: [MapFinding])] {
        MapLayer.allCases
            // Approaches are drawn from `signals` instead: one row per junction
            // rather than one per leg.
            .filter { layers.contains($0) && $0 != .approaches }
            .compactMap { layer in
                let items = rows(for: layer)
                return items.isEmpty ? nil : (layer, items)
            }
    }

    /// One layer's rows, already searched.
    ///
    /// The approach layer arrives pre-filtered by the status chips and date
    /// window; the others are unfiltered because those controls are about the
    /// review workflow and mean nothing for a stretch of road surface.
    private func rows(for layer: MapLayer) -> [MapFinding] {
        let found = app.findings(for: layer, approaches: summaries)
        guard !searchText.isEmpty else { return found }
        return found.filter {
            $0.title.localizedCaseInsensitiveContains(searchText)
                || $0.detail.localizedCaseInsensitiveContains(searchText)
        }
    }

    @ViewBuilder
    private func row(for finding: MapFinding) -> some View {
        if let photo = finding.photo {
            Button {
                viewer = ViewerContext(entries: [GalleryEntry(photo)], startIndex: 0)
            } label: {
                FindingRow(finding: finding, hasPhoto: true)
            }
            .buttonStyle(.plain)
        } else {
            FindingRow(finding: finding, hasPhoto: false)
        }
    }
}

/// One junction in the inventory list.
///
/// The strip of leg badges is the row's whole point: which directions are
/// blocked, and which nobody has looked at, without opening anything. A filled
/// badge is a judgement; a hollow one is a gap.
struct SignalRow: View {
    @EnvironmentObject var app: AppState
    let signal: SignalSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(signal.streetsDescription)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 8)
                // `verbatim`, or the localised number formatter turns signal
                // 4000023 into "4,000,023" — an id read as a quantity.
                Text(verbatim: "#\(signal.signalNumber)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                ForEach(signal.approaches) { approach in
                    LegChip(
                        leg: approach.legIndex,
                        tag: app.tag(for: approach.latestStatus),
                        isChecked: approach.isObserved,
                        isDriven: approach.isDriven
                    )
                }
                Spacer(minLength: 8)
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 3)
    }

    /// What the row says when the badges are not enough.
    ///
    /// Coverage first, because it is the question this list gets scanned for:
    /// planning a drive means finding the junctions that still need one, and
    /// what is merely unjudged can be settled from an armchair.
    private var status: String {
        if !signal.undrivenLegs.isEmpty {
            let driven = signal.approaches.count - signal.undrivenLegs.count
            return driven == 0
                ? "Not driven"
                : "\(driven) of \(signal.approaches.count) legs driven"
        }
        if !signal.uncheckedLegs.isEmpty {
            return "\(signal.uncheckedLegs.count) unchecked"
        }
        guard let last = signal.lastObservedAt else { return "Driven, not checked" }
        return last.formatted(date: .abbreviated, time: .omitted)
    }
}

/// One leg of a signal, small enough that four fit on a list row.
struct LegChip: View {
    let leg: LegIndex
    let tag: SSOSSKit.Tag?
    let isChecked: Bool
    /// Whether a drive has covered this leg, judged or not.
    var isDriven = false

    var body: some View {
        Text(leg.name)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(
                isChecked ? .white : (isDriven ? Color.ssossAccent : Color.statusUnknown)
            )
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background {
                if isChecked {
                    Capsule().fill(Color.tag(tag))
                } else {
                    // Hollow either way: an unlooked-at approach must never read
                    // as a verdict. The colour says whether it still wants a
                    // drive — the same distinction the map's ring draws.
                    Capsule().strokeBorder(
                        isDriven
                            ? Color.ssossAccent
                            : Color.statusUnknown.opacity(0.5),
                        lineWidth: isDriven ? 1.5 : 1
                    )
                }
            }
    }
}

/// One approach in a list.
///
/// Used by the assignment picker and an assignment's own list of approaches,
/// which is why it takes a summary and nothing else.
struct ApproachRow: View {
    @EnvironmentObject var app: AppState
    let summary: ApproachSummary

    var body: some View {
        HStack(spacing: 12) {
            LegBadge(leg: summary.legIndex, tag: app.tag(for: summary.latestStatus))

            VStack(alignment: .leading, spacing: 3) {
                Text(summary.streetsDescription)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(verbatim: "#\(summary.signalNumber)")
                    if let speed = summary.postedSpeedMph { Text("· \(speed) mph") }
                    Text("· \(Int(summary.sightDistanceFeet)) ft")
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                HStack(spacing: 6) {
                    StatusPill(tag: app.tag(for: summary.latestStatus))
                    if summary.isDrivenUnjudged {
                        Label("Driven", systemImage: "checkmark.circle")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.ssossAccent)
                    }
                }
            }

            Spacer(minLength: 8)
        }
        .padding(.vertical, 2)
    }
}

/// A list row for pavement, an asset or a transit stop.
struct FindingRow: View {
    let finding: MapFinding
    var hasPhoto = false

    var body: some View {
        HStack(spacing: 12) {
            FindingPin(symbolName: finding.pinSymbolName, colour: finding.pinColour)
                .frame(width: 30, height: 30)

            // Stacked rather than trailing, matching `ApproachRow`. Sitting the
            // pill beside the title left both fighting for width, which wrapped
            // "Severe" onto two lines and truncated every name.
            VStack(alignment: .leading, spacing: 3) {
                Text(finding.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)

                HStack(spacing: 6) {
                    if let severity = finding.severity {
                        Text(severity.title)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.severity(severity))
                    }
                    if let event = finding.event {
                        Text(event.severity.title)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.eventSeverity(event.severity))
                    }
                    Text(finding.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                StatusPill(tag: finding.tag)
            }

            Spacer(minLength: 8)

            if hasPhoto {
                Image(systemName: "photo")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

struct ApproachMapView: View {
    @EnvironmentObject var app: AppState

    /// Approaches, already narrowed by the status chips and date window above.
    /// Those controls are about the review workflow and apply to that layer
    /// alone — a pavement finding has no Clear/Obstructed to filter on.
    let summaries: [ApproachSummary]
    /// The window the chips above are filtered by. The map honours it too, so
    /// the lines and the rings tell the same story as the list: with "This
    /// month" set, a leg last driven in March is not covered.
    var window: ApproachDateWindow = .allTime
    /// Push a junction's page. Owned by the view that owns the navigation path,
    /// so the map can send somewhere without holding the stack itself.
    var openSignal: (SignalRoute) -> Void = { _ in }

    @State private var selected: MapFinding?
    /// Built off the render path. `findings` walks every source and every
    /// recording, and a thousand transit stops is not something to recompute
    /// because a callout appeared.
    @State private var findings: [MapFinding] = []
    /// Bumped by "Zoom to fit", so the camera moves even when the fitted region
    /// is the one it was already told about.
    @State private var fitRequest = 0
    @State private var viewer: ViewerContext?

    private var layers: Set<MapLayer> { app.settings.mapLayers }

    var body: some View {
        MapCanvas(
            pins: pins,
            // Where the vehicle has actually been, under everything else.
            // MapKit draws overlays beneath annotations, so a road that has been
            // covered reads at a glance without competing with the pins.
            lines: driveLines,
            // Opens framed on the approaches, not on everything drawn: switching
            // the transit layer on would otherwise pull the camera out to the
            // whole agency's service area and lose the corridor being looked at.
            // "Zoom to fit" then frames whatever is actually on.
            region: fitRegion,
            regionNonce: fitRequest,
            onTapPin: { id in tapped(findings.first { $0.id == id }) }
        )
        .overlay(alignment: .topTrailing) { fitButton }
        .safeAreaInset(edge: .bottom) {
            if let selected { callout(for: selected) }
        }
        .animation(.snappy(duration: 0.2), value: selected?.id)
        .task(id: signature) {
            findings = rebuild()
            // A layer switched off must take its callout with it.
            if let current = selected, !layers.contains(current.layer) { selected = nil }
        }
        .fullScreenCover(item: $viewer) { context in
            ImageViewer(entries: context.entries, startIndex: context.startIndex) { route in
                // Close the photo first, then push. Asking the stack underneath
                // to navigate while the cover is still on screen is the same
                // "already presenting" fight that swallowed the share sheet on
                // the Process tab; letting the dismissal finish avoids it.
                viewer = nil
                Task {
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    openSignal(route)
                }
            }
        }
    }

    /// What a pin does.
    ///
    /// An approach pin goes straight to its photograph: a pin on this map marks
    /// somewhere that was looked at, and "what did it look like" is the question
    /// being asked by tapping it — the callout in between was a step to get past
    /// rather than an answer. Where the photo has been cleared to reclaim space
    /// there is nothing to show, so the junction's page is the honest
    /// destination instead.
    ///
    /// Everything else keeps its callout: a stretch of pavement or a bus stop
    /// has no page to open, and the callout carries its severity or its name,
    /// which the pin alone does not.
    private func tapped(_ finding: MapFinding?) {
        guard let finding else { return }

        guard let summary = finding.approach else {
            selected = finding
            return
        }

        selected = nil
        if let photo = finding.photo ?? newestPhoto(of: summary) {
            viewer = ViewerContext(entries: [GalleryEntry(photo)], startIndex: 0)
        } else {
            openSignal(route(to: summary))
        }
    }

    /// The most recent photograph of an approach that is still on disk.
    ///
    /// The pin carries the newest observation that *names* a file, which is not
    /// the same as one whose file survived — images get cleared to reclaim space
    /// while their findings stay. Rather than give up and show the page, this
    /// walks back through the approach's history for a picture that can actually
    /// be opened, which is what the tap asked for.
    ///
    /// Done on the tap rather than while building the pins: it is one lookup for
    /// one approach, against a map that redraws constantly.
    private func newestPhoto(of summary: ApproachSummary) -> TaggablePhoto? {
        app.history.history(for: summary.key)
            .lazy
            .compactMap { app.photo(for: $0) }
            .first
    }

    // MARK: - Layers

    /// What the camera frames: the approaches on first appearance, everything
    /// drawn once "Zoom to fit" has been asked for.
    private var fitRegion: MKCoordinateRegion? {
        if fitRequest > 0 {
            return .framing(findings.map(\.coordinate2D))
        }
        return .framing(summaries.map { summary in
            let point = summary.markerLocation()
            return CLLocationCoordinate2D(
                latitude: point.latitude, longitude: point.longitude
            )
        })
    }

    /// Framing stays on the map, where the camera is.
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
        .disabled(findings.isEmpty)
        .padding(12)
    }

    // MARK: - Callout

    /// Pavement, assets and transit stops only — approaches go straight to their
    /// photograph and never land here.
    @ViewBuilder
    private func callout(for finding: MapFinding) -> some View {
        Group {
            if let photo = finding.photo {
                Button {
                    viewer = ViewerContext(entries: [GalleryEntry(photo)], startIndex: 0)
                } label: {
                    FindingCallout(finding: finding, photo: photo)
                }
                .buttonStyle(.plain)
                .background(
                    .regularMaterial,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            } else {
                FindingCallout(finding: finding, photo: nil)
                    .background(
                        .regularMaterial,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// The map still draws a pin per approach, and each one opens its own
    /// junction — landing on the leg that was tapped rather than at the top of
    /// a page with four of them.
    private func route(to summary: ApproachSummary) -> SignalRoute {
        SignalRoute(signalID: summary.key.signalID, focusLeg: summary.legIndex.rawValue)
    }

    // MARK: - Pins

    /// The part of a pin's look that can change without its tag changing.
    ///
    /// Recolouring a tag has to invalidate the rendered-pin cache, so the colour
    /// goes in the key alongside the id. Without it, editing a tag's colour left
    /// every pin on the map drawn in the old one until the app restarted.
    private func appearance(of finding: MapFinding) -> String {
        let colour = finding.tag?.color.rawValue ?? "none"
        switch finding.layer {
        case .approaches:
            let leg = finding.approach?.legIndex.rawValue ?? 0
            // The ring belongs in the key. Rendered pins are cached by this
            // string, so a component left out of it silently hands back the
            // artwork for a different state.
            let driven = finding.approach.map { window.hasDriven($0) } ?? false
            return "approach-\(leg)-\(finding.tag?.id.rawValue ?? "none")-\(colour)"
                + (driven ? "-driven" : "")
        case .pavement:
            return "pavement-\(finding.severity?.rawValue ?? "none")-\(colour)"
        case .drivingEvents:
            let event = finding.event
            return "event-\(event?.kind.rawValue ?? "none")-\(event?.severity.rawValue ?? "none")"
        case .assets, .transitStops:
            return "\(finding.layer.rawValue)-\(colour)"
        }
    }

    @MainActor
    private var pins: [MapCanvas.Pin] {
        findings.compactMap { finding in
            MapCanvas.Pin.make(
                id: finding.id,
                coordinate: finding.coordinate2D,
                appearance: appearance(of: finding),
                subtitle: finding.layer == .approaches
                    ? finding.approach?.legIndex.name : nil
            ) {
                pinArtwork(for: finding)
            }
        }
    }

    @ViewBuilder
    private func pinArtwork(for finding: MapFinding) -> some View {
        if let summary = finding.approach {
            ApproachPin(
                summary: summary, tag: finding.tag, isDriven: window.hasDriven(summary)
            )
        } else {
            FindingPin(symbolName: finding.pinSymbolName, colour: finding.pinColour)
        }
    }

    /// One faint line per drive, the same shape the Runs view uses.
    ///
    /// Thinner and paler than that view's, because there it is the subject and
    /// here it is the ground the pins stand on.
    private var driveLines: [MapCanvas.Line] {
        app.coverage.tracks
            .filter { track in
                guard let range = window.range() else { return true }
                return track.recordedAt >= range.start && track.recordedAt < range.end
            }
            .map { track in
                MapCanvas.Line(
                    id: "drive-\(track.id.uuidString)",
                    coordinates: track.coordinates,
                    color: UIColor(Color.ssossAccent).withAlphaComponent(0.35),
                    width: 3
                )
            }
    }

    // MARK: - Building

    private func rebuild() -> [MapFinding] {
        MapLayer.allCases
            .filter { layers.contains($0) }
            .flatMap { app.findings(for: $0, approaches: summaries) }
    }

    /// Everything that changes what is drawn. Cheap to compute and stable, so
    /// the findings are rebuilt when they need to be and not on every render.
    private var signature: String {
        // Built as a list rather than a chain of `+`: at eight terms the type
        // checker gives up on the concatenation.
        let parts: [String] = [
            layers.map(\.rawValue).sorted().joined(separator: ","),
            String(summaries.count),
            String(app.sources.intersections.count),
            String(app.history.observations.count),
            String(app.store.recordings.count),
            String(app.drivingEventCount),
            String(app.coverage.coverage.count),
            window.rawValue,
        ]
        return parts.joined(separator: "|")
    }
}

/// Which layers List, Map and Runs are all looking at.
struct LayerMenu: View {
    @EnvironmentObject var app: AppState
    let summaries: [ApproachSummary]

    var body: some View {
        Menu {
            ForEach(MapLayer.allCases) { layer in
                Button {
                    var next = app.settings.mapLayers
                    if next.contains(layer) { next.remove(layer) } else { next.insert(layer) }
                    // At least one has to stay on, or every mode goes blank with
                    // no obvious way back.
                    if !next.isEmpty { app.settings.mapLayers = next }
                } label: {
                    Label(
                        "\(layer.title) (\(app.layerCount(layer, approaches: summaries)))",
                        systemImage: app.settings.mapLayers.contains(layer)
                            ? "checkmark" : layer.symbolName
                    )
                }
            }
        } label: {
            Label("Layers", systemImage: "square.3.layers.3d")
        }
    }
}

extension MapFinding {
    /// The glyph a pin, a row and a callout all draw this finding with.
    ///
    /// Shared rather than repeated three times: the map pin and the list row
    /// disagreeing about what a thing looks like is exactly the bug that makes
    /// a legend useless.
    var pinSymbolName: String {
        guard let event else { return layer.symbolName }
        // Which way the car was pushed, so a wall of pins reads as
        // braking-heavy or launch-heavy at a glance.
        return event.kind == .harshBraking ? "arrow.down.forward" : "arrow.up.forward"
    }

    var pinColour: Color {
        if let event { return .eventSeverity(event.severity) }
        if let severity { return .severity(severity) }
        return .tag(tag)
    }
}

/// A pin for anything that is not a signal approach.
///
/// One shape for pavement, assets and transit stops: they differ by glyph and
/// colour, not by structure, and three near-identical pin views is how the
/// galleries ended up duplicated.
struct FindingPin: View {
    let symbolName: String
    let colour: Color

    var body: some View {
        ZStack {
            Circle()
                .fill(colour)
                .frame(width: 22, height: 22)
                .shadow(radius: 1.5, y: 1)
            Circle()
                .strokeBorder(.white, lineWidth: 1.5)
                .frame(width: 22, height: 22)
            Image(systemName: symbolName)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
        }
    }
}

/// What a tapped pin says, and — when there is a photo — a way into it.
struct FindingCallout: View {
    let finding: MapFinding
    var photo: TaggablePhoto?

    var body: some View {
        HStack(spacing: 12) {
            if let url = photo?.url ?? finding.imageURL {
                // A driving event has a poster frame but no `TaggablePhoto`: it
                // is a picture of what happened, not something anyone tags.
                DiskImage(url: url)
                    .frame(width: 52, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            } else {
                FindingPin(symbolName: finding.pinSymbolName, colour: finding.pinColour)
                    .frame(width: 34, height: 34)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(finding.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    // Pavement carries both: what the accelerometer measured and
                    // what a person said about it. Neither replaces the other.
                    if let severity = finding.severity {
                        Text(severity.title)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.severity(severity))
                    }
                    if let event = finding.event {
                        Text(event.severity.title)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.eventSeverity(event.severity))
                    }
                    Text(finding.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()
            StatusPill(tag: finding.tag)
        }
        .padding(12)
        .contentShape(Rectangle())
    }
}

struct ApproachPin: View {
    let summary: ApproachSummary
    /// Resolved by the caller. Rendered pins are cached by an appearance string,
    /// so the caller must fold this tag's identity *and* colour into that key —
    /// see the `appearance:` arguments at each construction site.
    let tag: SSOSSKit.Tag?
    /// Whether a drive has covered this leg inside the active window.
    var isDriven = false

    /// Only an unjudged pin is ringed.
    ///
    /// Almost everything judged was also driven, so ringing those too would put
    /// an outline on nearly all 375 pins and say nothing. The ring is here to
    /// answer one question — is there any reason to drive this again — and the
    /// only pins where that is still open are the ones nobody has judged.
    private var showsRing: Bool { isDriven && tag == nil }

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.tag(tag))
                .frame(width: 26, height: 26)
                .shadow(radius: 1.5, y: 1)
            if showsRing {
                Circle()
                    .strokeBorder(Color.ssossAccent, lineWidth: 3)
                    .frame(width: 26, height: 26)
            }
            // The leg name doubles as a direction cue, so the fan of four
            // markers reads as the intersection's geometry.
            Text(summary.legIndex.name)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
        }
    }
}

// MARK: - Shared pieces

struct LegBadge: View {
    let leg: LegIndex
    let tag: SSOSSKit.Tag?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.tag(tag).opacity(0.16))
                .frame(width: 42, height: 42)
            VStack(spacing: 1) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 11, weight: .bold))
                    .rotationEffect(.degrees(Double(leg.rawValue) * 90))
                Text(leg.name)
                    .font(.system(size: 11, weight: .bold))
            }
            .foregroundStyle(Color.tag(tag))
        }
    }
}

/// A resolved tag, or "Never checked" when there is none.
///
/// Takes the `Tag` rather than a `TagID` on purpose: resolving needs a scheme,
/// and threading an `@EnvironmentObject` into a component this small would make
/// it unpreviewable and would re-resolve the same tag once per table row.
struct StatusPill: View {
    let tag: SSOSSKit.Tag?

    var body: some View {
        Label {
            Text(tag?.label ?? "Never checked")
        } icon: {
            Image(systemName: tag?.symbolName ?? "circle.dashed")
        }
        .font(.caption2.weight(.medium))
        // Never let the label wrap: a two-line pill makes every row in the
        // list taller than it needs to be.
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Color.tag(tag).opacity(0.15), in: Capsule())
        .foregroundStyle(Color.tag(tag))
    }
}

struct FilterChip: View {
    let title: String
    var count: Int?
    var tint: Color = .ssossAccent
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                if let count {
                    Text("\(count)")
                        .font(.caption2.weight(.semibold))
                        .opacity(0.75)
                }
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(isOn ? tint : Color(.secondarySystemFill), in: Capsule())
            .foregroundStyle(isOn ? .white : .primary)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Colours

extension Color {
    static let statusClear = Color(red: 0.16, green: 0.71, blue: 0.44)
    static let statusObstructed = Color(red: 0.86, green: 0.24, blue: 0.24)
    static let statusUnknown = Color(red: 0.55, green: 0.55, blue: 0.58)

    /// Grey for never checked, so an unchecked approach never reads as clear.
    ///
    /// The first three cases are the colours the old fixed statuses used, which
    /// is why the default schemes render identically to before.
    static func tag(_ tag: SSOSSKit.Tag?) -> Color {
        guard let tag else { return Color(.systemGray3) }
        switch tag.color {
        case .green: return .statusClear
        case .red: return .statusObstructed
        case .grey: return .statusUnknown
        case .amber: return .ssossWarning
        case .blue: return Color(red: 0.20, green: 0.48, blue: 0.86)
        case .purple: return Color(red: 0.51, green: 0.33, blue: 0.78)
        case .teal: return Color(red: 0.13, green: 0.63, blue: 0.64)
        case .orange: return Color(red: 0.90, green: 0.49, blue: 0.13)
        }
    }

    /// How urgently somebody wants a photograph looked at.
    ///
    /// Its own scale rather than a tag colour: a high-priority photo can carry
    /// any tag at all, and borrowing the tag palette would make the two look
    /// like the same statement.
    static func priority(_ priority: MarkupPriority) -> Color {
        switch priority {
        case .high: .statusObstructed
        case .normal: .statusUnknown
        case .low: Color(red: 0.20, green: 0.48, blue: 0.86)
        }
    }

    /// The measured pavement score, which is not a tag: it is what the
    /// accelerometer said, and it keeps its own colours whatever a person
    /// later tagged the photo.
    static func severity(_ severity: PavementSeverity) -> Color {
        switch severity {
        case .severe: .statusObstructed
        case .moderate: .ssossWarning
        case .mild: .ssossAccent
        }
    }

    static func eventSeverity(_ severity: DrivingEventSeverity) -> Color {
        switch severity {
        case .severe: .statusObstructed
        case .harsh: .ssossWarning
        case .moderate: .ssossAccent
        }
    }

    static func priority(_ band: PriorityScore.Band) -> Color {
        switch band {
        case .low: .secondary
        case .medium: .ssossWarning
        case .high: .statusObstructed
        }
    }
}

extension ApproachSummary: Hashable {
    public static func == (lhs: ApproachSummary, rhs: ApproachSummary) -> Bool {
        lhs.key == rhs.key
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(key)
    }
}
