//
//  SignalDetailView.swift
//  SSOSS
//

import MapKit
import SwiftUI
import SSOSSKit

/// Which signal a navigation link opens, and which of its approaches it lands on.
///
/// The route carries the signal's id rather than a whole `SignalSummary`,
/// because the summary is rebuilt whenever an observation is written: pushing
/// the value itself would leave a page frozen on the inventory as it stood at
/// the moment of the tap, showing a status the app had already replaced.
///
/// `focusLeg` is where the tap came from. Every approach pin on the map still
/// leads to one leg's worth of history, so arriving at the top of a four-legged
/// page and hunting for the one that was tapped would be a step backwards.
struct SignalRoute: Hashable {
    let signalID: String
    var focusLeg: Int?
}

/// Everything known about one signalised junction, on one page.
///
/// This replaced a page per approach. Four legs of the same intersection are
/// four answers to the same question — is this junction in good shape — and
/// holding them in your head across four screens was the work the app was
/// making a person do.
struct SignalDetailView: View {
    @EnvironmentObject var app: AppState
    let route: SignalRoute

    /// Nil means every approach. Set from `route.focusLeg` on first appearance.
    @State private var focus: LegIndex?
    @State private var hasSetInitialFocus = false
    @State private var viewer: ViewerContext?
    /// The approach whose clearance sheet is open, if any.
    @State private var clearing: ApproachSummary?

    private var signal: SignalSummary? {
        app.signalSummaries().first { $0.signalID == route.signalID }
    }

    var body: some View {
        Group {
            if let signal {
                content(for: signal)
            } else {
                // The feed can be replaced while this page is on the stack.
                EmptyStateView(
                    symbol: "mappin.slash",
                    title: "Signal not in the feed",
                    message: "The loaded GTSS feed no longer contains this signal. "
                        + "Its observations are kept and still export."
                )
            }
        }
        .navigationTitle(signal?.streetsDescription ?? "Signal")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(item: $viewer) { context in
            ImageViewer(entries: context.entries, startIndex: context.startIndex)
        }
        .sheet(item: $clearing) { approach in
            ClearApproachSheet(approach: approach)
                .environmentObject(app)
        }
    }

    private func content(for signal: SignalSummary) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                header(for: signal)
                angleFilter(for: signal)
                ForEach(shown(in: signal)) { approach in
                    approachSection(approach)
                }
                signalPhotos(for: signal)
            }
            .padding(16)
        }
        .onAppear {
            // Once only: coming back from a photo must not throw away a filter
            // chosen on the page.
            guard !hasSetInitialFocus else { return }
            hasSetInitialFocus = true
            focus = route.focusLeg.flatMap(LegIndex.init(rawValue:))
        }
    }

    private func shown(in signal: SignalSummary) -> [ApproachSummary] {
        guard let focus else { return signal.approaches }
        return signal.approaches.filter { $0.legIndex == focus }
    }

    // MARK: - Header

    private func header(for signal: SignalSummary) -> some View {
        VStack(spacing: 12) {
            SignalMiniMap(signal: signal, tags: tagsByLeg(of: signal))
                .frame(height: 200)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(signal.streetsDescription).font(.headline)
                    Text(subtitle(for: signal))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .card()
    }

    /// The state of the junction in one line, in the order it is worth knowing:
    /// what is wrong, then what is unknown.
    private func subtitle(for signal: SignalSummary) -> String {
        var parts = ["Signal #\(signal.signalNumber)", "\(signal.approaches.count) approaches"]
        if !signal.problemLegs.isEmpty {
            let scheme = app.scheme(for: .sightDistance)
            let label = scheme.problemLabel?.lowercased() ?? "problem"
            parts.append("\(signal.problemLegs.map(\.name).joined(separator: ", ")) \(label)")
        }
        if !signal.uncheckedLegs.isEmpty {
            parts.append("\(signal.uncheckedLegs.count) never checked")
        }
        return parts.joined(separator: " · ")
    }

    private func tagsByLeg(of signal: SignalSummary) -> [Int: SSOSSKit.Tag] {
        var tags: [Int: SSOSSKit.Tag] = [:]
        for approach in signal.approaches {
            tags[approach.legIndex.rawValue] = app.tag(for: approach.latestStatus)
        }
        return tags
    }

    // MARK: - Angle filter

    /// One chip per approach, tinted by what that approach's history says.
    ///
    /// Doubles as the legend for the map above it: the same four colours in the
    /// same four directions, so a red arm on the map is one tap from its
    /// history.
    private func angleFilter(for signal: SignalSummary) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(
                    title: "All",
                    count: signal.observationCount,
                    tint: .ssossAccent,
                    isOn: focus == nil
                ) {
                    focus = nil
                }

                ForEach(signal.approaches) { approach in
                    FilterChip(
                        title: approach.legIndex.name,
                        count: approach.observationCount,
                        tint: Color.tag(app.tag(for: approach.latestStatus)),
                        isOn: focus == approach.legIndex
                    ) {
                        focus = focus == approach.legIndex ? nil : approach.legIndex
                    }
                }
            }
            .padding(.horizontal, 2)
        }
    }

    // MARK: - One approach

    private func approachSection(_ approach: ApproachSummary) -> some View {
        let tag = app.tag(for: approach.latestStatus)
        let history = app.history.history(for: approach.key)
        let reports = app.reports.reports(for: approach.key)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                LegBadge(leg: approach.legIndex, tag: tag)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(approach.legIndex.name) approach")
                        .font(.subheadline.weight(.semibold))
                    // One string rather than two Texts in an HStack: squeezed
                    // between the badge and the status pill, two of them wrapped
                    // the sight distance onto its own line.
                    Text(meta(for: approach))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    if let approachID = approach.key.approachID {
                        Text("Approach \(approachID)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    StatusPill(tag: tag)
                    if let sent = reports.first?.reportedAt {
                        Label(
                            "Reported \(sent.formatted(date: .abbreviated, time: .omitted))",
                            systemImage: "paperplane.fill"
                        )
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color.ssossAccent)
                    } else if approach.needsReporting {
                        Label("Not reported", systemImage: "paperplane")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Color.ssossWarning)
                    }
                }
            }

            clearButton(for: approach, tag: tag)

            if !history.isEmpty {
                HStack {
                    statistic("Checks", "\(approach.observationCount)")
                    statistic("Problems", "\(approach.obstructedCount)")
                    statistic(
                        "Rate",
                        approach.obstructionRate.map { "\(Int(($0 * 100).rounded()))%" } ?? "—"
                    )
                    statistic(
                        "Last",
                        approach.lastObservedAt?
                            .formatted(date: .abbreviated, time: .omitted) ?? "—"
                    )
                }
            }

            Divider()

            if history.isEmpty, reports.isEmpty {
                Text(
                    "Never checked. Record a drive on this approach, then review "
                        + "the photo to start its history."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                // Reports sit above the verdicts rather than interleaved with
                // them. They are a different kind of fact — what was said to
                // somebody, not what was seen — and threading them into the
                // same list would invite reading one as the other.
                ForEach(reports) { report in
                    ReportRow(report: report, tag: app.tag(for: report.status))
                    Divider()
                }

                ForEach(history) { observation in
                    ObservationRow(
                        observation: observation,
                        imageURL: app.imageURL(for: observation)
                    ) { url in
                        viewer = ViewerContext(
                            entries: [
                                GalleryEntry(
                                    id: observation.id.uuidString,
                                    url: url,
                                    caption: approach.title,
                                    detail: observation.observedAt
                                        .formatted(date: .abbreviated, time: .shortened),
                                    taggable: app.photo(for: observation)
                                )
                            ],
                            startIndex: 0
                        )
                    }
                    if observation.id != history.last?.id { Divider() }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    /// Log that this one approach was trimmed and is no longer obstructed.
    ///
    /// Sits in the approach's own card rather than the header, because a
    /// junction is cleared one direction at a time: a crew that trims the
    /// northbound sight line has said nothing about the other three.
    ///
    /// Shown whatever the current status. An approach reading Clear can still
    /// have been trimmed — that is often *why* it reads clear — and refusing to
    /// record the work because the app had not yet noticed the problem would
    /// lose exactly the history this is for.
    @ViewBuilder
    private func clearButton(for approach: ApproachSummary, tag: SSOSSKit.Tag?) -> some View {
        if let cleared = app.scheme(for: .sightDistance).clearedTag {
            HStack(spacing: 8) {
                Button {
                    clearing = approach
                } label: {
                    Label("Mark cleared", systemImage: "scissors")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(Color.tag(cleared))

                // Only worth explaining while there is something to clear.
                if tag?.role == .problem {
                    Text("Trimmed since the photo?")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }
    }

    /// "35 mph · 325 ft sight distance", or just the distance where the feed
    /// leaves the posted speed blank.
    private func meta(for approach: ApproachSummary) -> String {
        let distance = "\(Int(approach.sightDistanceFeet)) ft sight distance"
        guard let speed = approach.postedSpeedMph else { return distance }
        return "\(speed) mph · \(distance)"
    }

    private func statistic(_ title: String, _ value: String) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                // A date is the longest of the four and was wrapping to two
                // lines, which pushed its own caption out of line with the rest.
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Signal photos

    /// The close-ups of the head itself, and what has been said about them.
    ///
    /// A different question from every section above it: those are about sight
    /// lines, taken hundreds of feet back. These are taken from a few car
    /// lengths and answer whether the hardware is aimed, lit and undamaged — so
    /// they are judged with their own vocabulary and summarised in it.
    private func signalPhotos(for signal: SignalSummary) -> some View {
        let photos = closeUps(of: signal)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: PhotoKind.signal.symbolName)
                    .foregroundStyle(Color.ssossAccent)
                Text("Signal photos").font(.headline)
                Spacer()
                if !photos.isEmpty {
                    Text("\(photos.count)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if photos.isEmpty {
                Text(
                    "No close-ups of this signal yet. Switch on the extra signal "
                        + "distances in Settings and drive an approach, and the frames "
                        + "taken a few car lengths back appear here."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                summary(of: photos)

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], spacing: 8
                ) {
                    ForEach(photos) { photo in
                        Button {
                            viewer = ViewerContext(
                                entries: photos.map { GalleryEntry($0) },
                                startIndex: photos.firstIndex(of: photo) ?? 0
                            )
                        } label: {
                            DiskImage(url: photo.url)
                                .frame(height: 74)
                                .frame(maxWidth: .infinity)
                                .clipShape(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .overlay(alignment: .bottomLeading) {
                                    if let tag = tag(of: photo) {
                                        Image(systemName: tag.symbolName)
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(.white)
                                            .padding(4)
                                            .background(Color.tag(tag), in: Circle())
                                            .padding(4)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    /// "6 good · 1 misaimed · 2 untagged", in the scheme's own words and colours.
    private func summary(of photos: [TaggablePhoto]) -> some View {
        var counts: [TagID: Int] = [:]
        var untagged = 0
        for photo in photos {
            if let tag = tag(of: photo) {
                counts[tag.id, default: 0] += 1
            } else {
                untagged += 1
            }
        }

        let scheme = app.scheme(for: .signal)
        // In the scheme's own order, so the same junction always reads the same
        // way and the worst tag does not move about as counts change.
        let tallies = scheme.tags.compactMap { tag -> (SSOSSKit.Tag, Int)? in
            guard let count = counts[tag.id], count > 0 else { return nil }
            return (tag, count)
        }

        return HStack(spacing: 6) {
            ForEach(tallies, id: \.0.id) { tag, count in
                Text("\(count) \(tag.label.lowercased())")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.tag(tag).opacity(0.15), in: Capsule())
                    .foregroundStyle(Color.tag(tag))
            }
            if untagged > 0 {
                Text("\(untagged) untagged")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color(.tertiarySystemFill), in: Capsule())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    /// This signal's close-ups, newest first.
    ///
    /// Matched on the sighting's object id, which is the same numeric id the
    /// summary carries — an approach key would not do, since a close-up of the
    /// NB head belongs to the signal whichever leg it was taken from.
    private func closeUps(of signal: SignalSummary) -> [TaggablePhoto] {
        app.photos(.signal)
            .filter { $0.sighting?.objectID == signal.signalNumber }
            .sorted { $0.observedAt > $1.observedAt }
    }

    private func tag(of photo: TaggablePhoto) -> SSOSSKit.Tag? {
        app.history
            .observation(recordingID: photo.recordingID, imageFileName: photo.fileName)
            .flatMap { app.tag(for: $0) }
    }
}

// MARK: - The junction, drawn

/// Every approach of one signal, each pushed out from the centre along its own
/// arm and coloured by its latest judgement.
///
/// The same pin and the same offset the inventory map uses, so a junction looks
/// the same here as it does there.
struct SignalMiniMap: View {
    let signal: SignalSummary
    /// Resolved by the caller, keyed by `LegIndex.rawValue`. Rendered pins are
    /// cached by an appearance string, so the tag's colour has to be folded into
    /// that key or recolouring a tag leaves stale pins behind.
    let tags: [Int: SSOSSKit.Tag]

    var body: some View {
        MapCanvas(
            pins: pins,
            showsUserLocation: false,
            isInteractive: false,
            region: region
        )
        .allowsHitTesting(false)
    }

    @MainActor
    private var pins: [MapCanvas.Pin] {
        signal.approaches.compactMap { approach in
            let tag = tags[approach.legIndex.rawValue]
            let point = approach.markerLocation()
            return MapCanvas.Pin.make(
                id: "leg-\(approach.legIndex.rawValue)",
                coordinate: CLLocationCoordinate2D(
                    latitude: point.latitude, longitude: point.longitude
                ),
                appearance: "approach-\(approach.legIndex.rawValue)"
                    + "-\(approach.latestStatus?.rawValue ?? "none")"
                    + "-\(tag?.color.rawValue ?? "none")",
                subtitle: approach.legIndex.name
            ) {
                ApproachPin(summary: approach, tag: tag)
            }
        }
    }

    /// Tighter than the inventory map's span on purpose. The four markers sit
    /// 25 metres out from a shared centre, which at the wider zoom piles them
    /// into a single blob — and the whole point of this map is that the arms are
    /// separately legible.
    private var region: MKCoordinateRegion {
        MKCoordinateRegion(
            center: CLLocationCoordinate2D(
                latitude: signal.center.latitude, longitude: signal.center.longitude
            ),
            span: MKCoordinateSpan(latitudeDelta: 0.0012, longitudeDelta: 0.0012)
        )
    }
}

// MARK: - History rows

/// One document this approach went out in.
///
/// Drawn to the same shape as an observation row so the column reads as one
/// history, but marked with a paper plane rather than a photograph: nobody
/// looked at anything, somebody sent something.
struct ReportRow: View {
    let report: ApproachReport
    let tag: SSOSSKit.Tag?

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.ssossAccent.opacity(0.12))
                .frame(width: 78, height: 50)
                .overlay {
                    Image(systemName: "paperplane.fill")
                        .font(.subheadline)
                        .foregroundStyle(Color.ssossAccent)
                }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("Reported")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.ssossAccent.opacity(0.16), in: Capsule())
                        .foregroundStyle(Color.ssossAccent)
                    // What it was called at the time, which is the whole point
                    // of copying the status onto the report.
                    if let tag {
                        Text("as \(tag.label.lowercased())")
                            .font(.caption2)
                            .foregroundStyle(Color.tag(tag))
                    }
                }
                Text(report.reportedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                if let document = report.documentName, !document.isEmpty {
                    Text(document)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }
}

/// One entry in an approach's history.
///
/// The photo is optional on purpose. Once images are cleared to reclaim space
/// the finding remains, and this row is what that looks like — a date and a
/// status, with no thumbnail and no apology.
struct ObservationRow: View {
    let observation: Observation
    let imageURL: URL?
    var onTapImage: (URL) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if observation.isFieldWork {
                    // Not a missing photo — there was never one to miss. The
                    // scissors say so at a glance, so a run of history reads as
                    // "photo, photo, somebody fixed it, photo".
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.ssossAccent.opacity(0.12))
                        .frame(width: 78, height: 50)
                        .overlay {
                            Image(systemName: "scissors")
                                .font(.subheadline)
                                .foregroundStyle(Color.ssossAccent)
                        }
                } else if let imageURL {
                    Button {
                        onTapImage(imageURL)
                    } label: {
                        DiskImage(url: imageURL)
                            .frame(width: 78, height: 50)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                } else {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(.tertiarySystemFill))
                        .frame(width: 78, height: 50)
                        .overlay {
                            Image(systemName: "photo.badge.exclamationmark")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                // Tappable: a mis-swipe in the reviewer is corrected here.
                EditableStatusPill(observation: observation)
                Text(observation.observedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                if observation.isFieldWork {
                    Text("Cleared by \(observation.recordedBy ?? AppSettings.defaultClearedBy)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if imageURL == nil {
                    Text("Photo removed")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                if observation.wasAmended {
                    Text("Corrected")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                if let note = observation.note, !note.isEmpty {
                    Text(note).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Logging a clearance

/// Record that a crew went out and cleared one approach.
///
/// Deliberately not a confirmation dialog. Three of the four things worth
/// knowing about a clearance — when, by whom, and what was actually done —
/// cannot be captured by a yes/no, and the whole point of logging the event is
/// that somebody can be asked about it a year later.
struct ClearApproachSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    let approach: ApproachSummary

    /// Now, at the moment the sheet opened. Almost always right — a crew logs
    /// the work as they finish it — and adjustable for the times it is not.
    @State private var clearedAt = Date()
    @State private var clearedBy = AppSettings.defaultClearedBy
    @State private var note = ""

    private var cleared: SSOSSKit.Tag? { app.scheme(for: .sightDistance).clearedTag }

    private var previous: SSOSSKit.Tag? { app.tag(for: approach.latestStatus) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Approach") {
                        Text("\(approach.legIndex.name) of \(approach.streetsDescription)")
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Status now") {
                        Text(previous?.label ?? "Never checked")
                            .foregroundStyle(previous.map(Color.tag) ?? .secondary)
                    }
                } footer: {
                    if let cleared {
                        Text(
                            "Adds a new entry to this approach's history dated below, "
                                + "and makes \(cleared.label) its current status. "
                                + "Nothing already recorded is changed — the obstruction "
                                + "stays in the history, which is the record of why the "
                                + "crew was sent."
                        )
                    }
                }

                Section("Cleared") {
                    DatePicker(
                        "Date and time",
                        selection: $clearedAt,
                        in: ...Date(),
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    LabeledContent("By") {
                        TextField(AppSettings.defaultClearedBy, text: $clearedBy)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                    }
                }

                Section {
                    TextField("What was done", text: $note, axis: .vertical)
                        .lineLimit(1...4)
                } header: {
                    Text("Note")
                } footer: {
                    Text("Optional. \"Trimmed oak on the SE corner\" is the sort of "
                        + "thing that answers the question a year from now.")
                }
            }
            .navigationTitle("Mark cleared")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        app.recordClearance(
                            for: approach, at: clearedAt, by: clearedBy, note: note
                        )
                        dismiss()
                    }
                    .disabled(cleared == nil)
                }
            }
        }
    }
}
