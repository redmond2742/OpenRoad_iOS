//
//  SettingsView.swift
//  SSOSS
//

import SSOSSKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject var app: AppState

    @State private var isImportingFile = false
    @State private var isEnteringLink = false
    @State private var linkText = ""
    @State private var isShowingFeedInfo = false
    @State private var expandedSource: UUID?
    @State private var tab: Tab = .basic
    /// Raised when the signal readout is switched on, and it is the switch:
    /// the setting only changes if the notice is accepted.
    @State private var isConfirmingSignalWatch = false

    /// Two screens rather than one very long one.
    ///
    /// Everything under Advanced is a sensor that runs for the whole drive and
    /// costs something to have on — battery, storage, a queue of photos to
    /// review. They are all off out of the box, so somebody who never opens this
    /// tab gets a phone that records a drive and finds signals, which is what
    /// the app is for. Everything that shapes that core job stays in Basic.
    enum Tab: String, CaseIterable, Identifiable {
        case basic
        case advanced

        var id: String { rawValue }
        var title: String {
            switch self {
            case .basic: "Basic"
            case .advanced: "Advanced"
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                switch tab {
                case .basic:
                    aboutSection
                    sourcesSection
                    processingSection
                    signalDistanceSection
                    tapDistanceSection
                    taggingSection
                    captureSection
                    imageSection
                    storageSection
                case .advanced:
                    advancedIntro
                    pavementSection
                    drivingEventsSection
                    signalStateSection
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // In the bar rather than the first row of the Form, so it stays
                // put while the settings under it scroll.
                ToolbarItem(placement: .principal) {
                    Picker("Settings", selection: $tab) {
                        ForEach(Tab.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                }
            }
            .fileImporter(
                isPresented: $isImportingFile,
                // Deliberately broad. Agencies publish zips with no extension
                // and CSVs served as plain text, so the file's own bytes decide
                // what it is, not its name.
                allowedContentTypes: [.zip, .archive, .commaSeparatedText, .json,
                                      .plainText, .data],
                allowsMultipleSelection: false
            ) { result in
                guard case .success(let urls) = result, let url = urls.first else { return }
                Task { await app.sources.importFile(from: url) }
            }
            .alert("Add feed link", isPresented: $isEnteringLink) {
                TextField("https://…", text: $linkText)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                Button("Cancel", role: .cancel) {}
                Button("Add") {
                    guard let url = URL(string: linkText.trimmingCharacters(in: .whitespaces))
                    else { return }
                    Task { await app.sources.importFromLink(url) }
                }
            } message: {
                Text("OpenRoad works out what the link is — GTSS, GTFS or GBFS.")
            }
            .sheet(isPresented: $isShowingFeedInfo) { FeedFormatsView() }
            .alert("Data source", isPresented: .constant(app.sources.lastError != nil)) {
                Button("OK") { app.sources.lastError = nil }
            } message: {
                Text(app.sources.lastError ?? "")
            }
        }
    }

    // MARK: - Data sources

    private var sourcesSection: some View {
        Section {
            if app.sources.sources.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("No sources loaded")
                        .font(.headline)
                    Text(
                        "OpenRoad needs something to look for: a GTSS feed of an agency's "
                            + "signals, a CSV of fixed assets like signs and markings, or both. "
                            + "Several can be loaded at once."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } else {
                ForEach(app.sources.sources) { source in
                    SourceRow(
                        source: source,
                        isExpanded: expandedSource == source.id,
                        onToggleDetail: {
                            expandedSource = expandedSource == source.id ? nil : source.id
                        }
                    )
                }
            }

            Button {
                isEnteringLink = true
            } label: {
                HStack {
                    Label("Add feed link", systemImage: "link")
                    Spacer()
                    // The formats are worth explaining, but not at the cost of
                    // five buttons on the screen behind them.
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                        .onTapGesture { isShowingFeedInfo = true }
                }
            }

            Button {
                isImportingFile = true
            } label: {
                Label("Add feed from a file", systemImage: "folder")
            }
        } header: {
            Text("Data sources")
        } footer: {
            Text(
                "Everything switched on is analysed together, so a drive crossing two "
                    + "agencies is processed against both. Sources are stored on this "
                    + "device, so processing works offline.\n\n"
                    + "Adding or refreshing a source does not touch drives already "
                    + "processed — re-process them from the Recordings list to apply it "
                    + "to footage you already have.\n\n"
                    + "A bike share feed is read for its docking stations. GBFS records "
                    + "no direction at all, so a station is photographed whichever way you "
                    + "drive past it.\n\n"
                    + "A transit feed is read for its stops. GTFS records no direction "
                    + "for a stop, so OpenRoad works out which way traffic is heading from "
                    + "the order buses call at them — a stop served both ways is skipped "
                    + "rather than photographed from the wrong kerb. A stop is only "
                    + "photographed on a pass driven the way its buses run, so a drive back "
                    + "down the other side of the road takes no picture of the far kerb.\n\n"
                    + "A CSV needs name, latitude, longitude and bearing columns. The name "
                    + "labels the object — it is what you see on the photo and search "
                    + "for — and bearing is the direction of travel that should "
                    + "photograph it. Optional: distance_ft, how far short of it to "
                    + "take the picture, plus type and notes."
            )
        }
    }

    // MARK: - Processing

    private var processingSection: some View {
        Section {
            Picker("After recording", selection: $app.settings.processingMode) {
                ForEach(ProcessingMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            Text(app.settings.processingMode.explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("Processing")
        }
    }

    // MARK: - Guidance

    /// Says what this tab is before the switches, because every one of them
    /// costs something and none of them is needed to survey a signal.
    private var advancedIntro: some View {
        Section {
            Text(
                "Extra sensors that run for the whole drive. Each one costs battery "
                    + "and storage, and each one adds photos to review, so they are off "
                    + "until you want them. None of them is needed to record a drive or "
                    + "to find signal sight distance."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - Pavement

    private var pavementSection: some View {
        Section {
            Toggle("Watch for rough pavement", isOn: $app.settings.recordMotion)

            if app.settings.recordMotion {
                Picker("Sensitivity", selection: $app.settings.pavementSensitivity) {
                    ForEach(PavementSensitivity.allCases) { level in
                        Text(level.title).tag(level)
                    }
                }
                .pickerStyle(.segmented)

                Text(app.settings.pavementSensitivity.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("Photo taken from", selection: $app.settings.pavementLookAheadFeet) {
                    Text("50 ft back").tag(50.0)
                    Text("75 ft back").tag(75.0)
                    Text("100 ft back").tag(100.0)
                }

                Text(
                    "By the time the car feels a bump the road is already behind the "
                        + "camera, so the photo is taken from this far short of it. "
                        + "Because it is a distance rather than a fixed delay, the "
                        + "surface fills the same amount of frame at any speed."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        } header: {
            Text("Pavement")
        } footer: {
            Text(
                "Vertical acceleration is measured against gravity, so it works "
                    + "however the phone is mounted. The score is a roughness proxy for "
                    + "comparing stretches to each other — it is not a surveyed "
                    + "ride-quality index, and a speed hump reads as severe."
            )
        }
    }

    // MARK: - Driving events

    private var drivingEventsSection: some View {
        Section {
            Toggle("Watch for harsh braking", isOn: $app.settings.detectDrivingEvents)
                // Same accelerometer trace, so there is nothing to read without
                // it. Shown rather than hidden, because a switch that silently
                // does nothing is worse than one that says why.
                .disabled(!app.settings.recordMotion)

            if app.settings.detectDrivingEvents && app.settings.recordMotion {
                Picker("Sensitivity", selection: $app.settings.drivingEventSensitivity) {
                    ForEach(DrivingEventSensitivity.allCases) { level in
                        Text(level.title).tag(level)
                    }
                }
                .pickerStyle(.segmented)

                Text(app.settings.drivingEventSensitivity.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !app.settings.recordMotion {
                Text("Turn on \u{201C}Watch for rough pavement\u{201D} above — both read the "
                    + "same accelerometer trace.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Driving events")
        } footer: {
            Text(
                "Each one gets fifteen seconds of footage, centred on the moment, "
                    + "and a pin on the Map. A stop only counts when the GPS agrees "
                    + "the car actually lost speed, which is what keeps a knock to "
                    + "the phone from reading as an emergency stop. Drives recorded "
                    + "before this feature existed cannot be checked."
            )
        }
    }

    // MARK: - Signal state

    private var signalStateSection: some View {
        Section {
            // Not a plain binding. This is the one feature in the app that
            // could be mistaken for something that tells a driver what to do,
            // so turning it on is where the disclaimer belongs — a footer four
            // paragraphs down is read by nobody. Turning it *off* needs no
            // ceremony.
            Toggle(
                "Read the signal from the camera",
                isOn: Binding(
                    get: { app.settings.watchSignalState },
                    set: { wanted in
                        if wanted {
                            isConfirmingSignalWatch = true
                        } else {
                            app.settings.watchSignalState = false
                        }
                    }
                )
            )
            .alert("Not a driving aid", isPresented: $isConfirmingSignalWatch) {
                Button("Cancel", role: .cancel) {}
                Button("Turn On") { app.settings.watchSignalState = true }
            } message: {
                Text(SignalWatchService.notADrivingAid)
            }

            if app.settings.watchSignalState {
                Toggle("Chime when it changes", isOn: $app.settings.signalStateSound)

                Text(
                    "A short tone on red to green and on green to yellow, ducking "
                        + "music rather than stopping it. The recorded video has no "
                        + "audio, so the chime never ends up in the footage."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            if app.settings.watchSignalState, !app.sources.hasPhaseData {
                Text(
                    "The loaded feed has no \u{201C}phases.txt\u{201D}, so rows will be "
                        + "logged against the approach but with no phase number to "
                        + "match a controller log on."
                )
                .font(.caption)
                .foregroundStyle(Color.ssossWarning)
            }
            NavigationLink {
                SignalLogsView()
            } label: {
                Label("Signal logs", systemImage: "list.bullet.rectangle")
            }
        } header: {
            Text("Signal state")
        } footer: {
            Text(
                "Where the signal is is already known from the feed and your heading, "
                    + "so the camera only has to name the colour inside a small box \u{2014} "
                    + "which is what keeps brake lights and shop signs out of it.\n\n"
                    + "What it sees is written ten times a second to a file per "
                    + "junction, with the GTSS phase, so it can be laid beside that "
                    + "controller's own log. Returning to a junction adds to the same "
                    + "file.\n\nThis is a record of what the camera believes it saw. "
                    + "It is not a driving aid and must not be relied on to drive."
            )
        }
    }

    // MARK: - Signal close-ups

    private var signalDistanceSection: some View {
        Section {
            ForEach(AppSettings.signalDistanceChoices, id: \.self) { feet in
                Button {
                    var next = app.settings.extraSignalDistancesFeet
                    if next.contains(feet) { next.remove(feet) } else { next.insert(feet) }
                    app.settings.extraSignalDistancesFeet = next
                } label: {
                    HStack(spacing: 12) {
                        Image(
                            systemName: app.settings.extraSignalDistancesFeet.contains(feet)
                                ? "checkmark.circle.fill" : "circle"
                        )
                        .foregroundStyle(
                            app.settings.extraSignalDistancesFeet.contains(feet)
                                ? Color.ssossAccent : Color.secondary.opacity(0.5)
                        )
                        Text(feet == 0 ? "At the signal" : "\(Int(feet)) ft away")
                        Spacer()
                        if feet == 0 {
                            Text("closest in shot")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Extra photos at signals")
        } footer: {
            Text(
                "The sight-distance photo is taken from however far back the posted speed "
                    + "demands — far enough that the head itself is only a few pixels. These "
                    + "are the same approach on the same pass, closer, for judging the "
                    + "hardware rather than the sight line.\n\n"
                    + "\"At the signal\" is the nearest the drive passed with the signal "
                    + "still in the camera's view — a vehicle goes beside an intersection "
                    + "rather than through its centre, and a few feet further on the head "
                    + "is overhead and out of the picture.\n\n"
                    + "Each photo is taken at the spot nearest the distance asked for on "
                    + "an approach actually driven through, so a signal a block away on "
                    + "another street is never photographed sideways.\n\n"
                    + "Each one is another photo per approach to store and to tag. Applies "
                    + "to the next processing run — re-process from the Recordings list to "
                    + "apply it to footage you already have."
            )
        }
    }

    // MARK: - Photo-Tap

    private var tapDistanceSection: some View {
        Section {
            ForEach(AppSettings.tapDistanceChoices, id: \.self) { feet in
                Button {
                    app.settings.tapPhotoDistanceFeet = feet
                } label: {
                    HStack(spacing: 12) {
                        let chosen = app.settings.tapPhotoDistanceFeet == feet
                        Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(
                                chosen ? Color.ssossAccent : Color.secondary.opacity(0.5)
                            )
                        Text(TapPhoto.distancePhrase(feet: feet))
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Tapped photos")
        } footer: {
            Text(
                "With Photo-Tap on, every tap on the camera picture during a drive marks "
                    + "a spot. Processing cuts a photo for each one, taken this far back "
                    + "along the route from where you tapped, so what you tapped for is "
                    + "ahead of the camera rather than beside it. They are listed in their "
                    + "own section on the Process tab.\n\n"
                    + "Applies to the next processing run — re-process from the Recordings "
                    + "list to apply it to drives you already have."
            )
        }
    }

    // MARK: - Tagging

    private var taggingSection: some View {
        Section {
            ForEach(PhotoKind.allCases, id: \.self) { kind in
                NavigationLink {
                    TagSchemeEditorView(kind: kind)
                } label: {
                    taggingRow(kind)
                }
            }
        } header: {
            Text("Tagging")
        } footer: {
            Text(
                "What you can say about each kind of photo, and which swipe says it. "
                    + "Pavement and asset photos are judged too — turn a kind off inside "
                    + "if you would rather collect those without reviewing them."
            )
        }
    }

    private func taggingRow(_ kind: PhotoKind) -> some View {
        let scheme = app.scheme(for: kind)
        return HStack(spacing: 12) {
            Image(systemName: kind.symbolName)
                .foregroundStyle(Color.ssossAccent)
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title)
                Text(
                    scheme.isEnabled
                        ? scheme.activeTags.map(\.label).joined(separator: " · ")
                        : "Not reviewed"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Spacer()

            if !scheme.isValid {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Color.ssossWarning)
            }
        }
    }

    // MARK: - Capture

    /// One row, opening a screen of its own.
    ///
    /// Resolution and frame rate used to sit here as a section. With the
    /// timestamp options beside them there was too much for a row in a long
    /// list, so they all moved behind this, with a summary that says what is
    /// set without opening it.
    private var captureSection: some View {
        Section {
            NavigationLink {
                VideoRecordingSettingsView()
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Video recording")
                    Text(VideoRecordingSettingsView.summary(of: app.settings))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Capture")
        }
    }

    // MARK: - Images

    private var imageSection: some View {
        Section {
            Toggle("Label images", isOn: $app.settings.labelImages)
            Toggle("Write GPS to EXIF", isOn: $app.settings.writeGPSExif)
        } header: {
            Text("Images")
        } footer: {
            Text(
                "Labels name the approach and sight distance along the bottom of each image. "
                    + "EXIF coordinates let them be mapped later."
            )
        }
    }

    // MARK: - Storage

    private var storageSection: some View {
        Section {
            LabeledContent("Road covered", value: Self.miles(app.store.totalDistanceFeet))
            LabeledContent(
                "Video",
                value: ByteCountFormatter.string(
                    fromByteCount: app.store.totalBytes, countStyle: .file
                )
            )

            if let capacity = app.store.deviceCapacity {
                let freeFraction = Double(capacity.free) / Double(capacity.total)
                // A link, because a full disk is a problem to act on rather than
                // a number to read. It leads to the footage, largest first.
                NavigationLink {
                    VideoStorageView()
                } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Device free")
                        Spacer()
                        // A nearly full disk rounds to "0%", which reads as a
                        // bug rather than as a warning.
                        Text(
                            freeFraction < 0.01
                                ? "<1%"
                                : "\(Int((freeFraction * 100).rounded()))%"
                        )
                        .foregroundStyle(freeFraction < 0.1 ? Color.statusObstructed : .secondary)
                        .monospacedDigit()
                    }
                    ProgressView(value: 1 - freeFraction)
                        .tint(freeFraction < 0.1 ? .statusObstructed : .ssossAccent)
                    Text(
                        ByteCountFormatter.string(
                            fromByteCount: capacity.free, countStyle: .file
                        ) + " of " + ByteCountFormatter.string(
                            fromByteCount: capacity.total, countStyle: .file
                        ) + " available"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
                }
            }
        } header: {
            Text("Storage")
        } footer: {
            Text(
                "4K video is roughly 350 MB a minute. Tap Device free to see the "
                    + "footage largest first and delete a drive's video on its own — "
                    + "its photos, findings, track and motion trace all stay."
            )
        }
    }

    /// Shared with the Record screen's readout so distances read the same
    /// everywhere.
    static func miles(_ feet: Double) -> String { RecordView.miles(feet) }

    // MARK: - About

    /// One row, at the top.
    ///
    /// What sight distance is and what the feed formats are all live behind it
    /// now: they are the same question — what does this app do — asked at three
    /// depths, and three sibling rows in a settings list made them look like
    /// three unrelated topics.
    private var aboutSection: some View {
        Section {
            NavigationLink {
                AboutOpenRoadView()
            } label: {
                Label {
                    LabeledContent("OpenRoad", value: Self.version)
                } icon: {
                    Image(systemName: "road.lanes").foregroundStyle(Color.ssossAccent)
                }
            }
        }
    }

    /// "v1.0" — the marketing version only.
    ///
    /// The build number used to be shown beside it, which is meaningful to
    /// whoever cut the build and to nobody else.
    static var version: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        return "v\(short)"
    }
}

/// What the feed actually is, for anyone who arrives without knowing.
struct AboutGTSSView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(
                    "GTSS — the General Traffic Signal Specification — is an open format "
                        + "for publishing a traffic signal inventory. One .zip holds a few "
                        + "plain comma-separated files: the signals, their approaches, the "
                        + "phases, the detectors and the basic timings."
                )

                Text("Why it makes this easy").font(.headline)
                Text(
                    "Sight distance needs three things about every approach: where the "
                        + "intersection is, which way the approach runs, and how fast "
                        + "traffic is posted to travel on it. GTSS carries all three, so "
                        + "loading one file gives OpenRoad every intersection in the agency "
                        + "at once."
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 10) {
                    row(
                        "Nothing to type",
                        "The desktop tool needs a hand-built CSV of intersections. "
                            + "Here the agency's own published file is the input."
                    )
                    row(
                        "Posted speeds come with it",
                        "The speed on each approach picks the required sight distance "
                            + "straight out of the CA-MUTCD table."
                    )
                    row(
                        "One file to update",
                        "When the agency republishes, replace the feed and every "
                            + "approach updates together. It is stored on the device, "
                            + "so processing still works with no signal."
                    )
                    row(
                        "Not tied to one agency",
                        "Any agency publishing GTSS can be driven with this app "
                            + "without a line of configuration."
                    )
                }
                .card()

                Text("What it does not carry").font(.headline)
                Text(
                    "GTSS has no stop-bar locations, so distances here are measured to "
                        + "the centre of the intersection. That is the one place OpenRoad "
                        + "differs from a survey, and it is consistent for every approach."
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)

                Link(destination: URL(string: "https://gtss.dev")!) {
                    Label("Read the specification at gtss.dev", systemImage: "arrow.up.right.square")
                        .font(.subheadline.weight(.medium))
                }
                .padding(.top, 4)
            }
            .padding(16)
        }
        .navigationTitle("GTSS")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.ssossAccent)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One imported source: what it is, whether it counts, and how to get rid of it.
struct SourceRow: View {
    @EnvironmentObject var app: AppState
    let source: DataSource
    let isExpanded: Bool
    let onToggleDetail: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: source.kind.symbolName)
                    .foregroundStyle(Color.ssossAccent)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 3) {
                    Text(source.displayName)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text(source.headline)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(
                        source.kind.title + " · imported "
                            + source.importedAt.formatted(date: .abbreviated, time: .omitted)
                    )
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                }

                Spacer()

                Toggle("", isOn: Binding(
                    get: { source.isEnabled },
                    set: { app.sources.setEnabled($0, for: source.id) }
                ))
                .labelsHidden()
            }

            // Every source of photographed things has a capture distance to
            // choose; a signal's comes from the MUTCD speed table. An asset
            // list starts at the distance each row gives and can be overridden
            // for the whole file.
            if source.kind == .gtfs || source.kind == .gbfs {
                Picker(
                    "Photo taken from",
                    selection: Binding(
                        get: {
                            source.captureDistanceFeet ?? GTFSReader.defaultCaptureDistanceFeet
                        },
                        set: { app.sources.setCaptureDistance($0, for: source.id) }
                    )
                ) {
                    ForEach(DataSource.captureDistanceChoices, id: \.self) { feet in
                        Text("\(Int(feet)) ft back").tag(feet)
                    }
                }
                .font(.caption)
            } else if source.kind == .csvTargets {
                Picker(
                    "Photo taken from",
                    selection: Binding(
                        get: { source.captureDistanceFeet },
                        set: { app.sources.setCaptureDistance($0, for: source.id) }
                    )
                ) {
                    Text("As in the file").tag(Double?.none)
                    ForEach(DataSource.captureDistanceChoices, id: \.self) { feet in
                        Text("\(Int(feet)) ft back").tag(Double?.some(feet))
                    }
                }
                .font(.caption)
            }

            if !source.warnings.isEmpty {
                Button(action: onToggleDetail) {
                    Label(
                        "\(source.warnings.count) warning"
                            + "\(source.warnings.count == 1 ? "" : "s")",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.caption)
                    .foregroundStyle(Color.ssossWarning)
                }
                .buttonStyle(.plain)

                if isExpanded {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(source.warnings.prefix(12), id: \.self) { warning in
                            Text("• \(warning)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if source.warnings.count > 12 {
                            Text("…and \(source.warnings.count - 12) more")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }

            HStack(spacing: 16) {
                if source.origin.isRemote {
                    Button("Refresh") {
                        Task { await app.sources.refresh(source) }
                    }
                    .font(.caption)
                    .disabled(app.sources.isLoading)
                }
                Button("Remove", role: .destructive) {
                    app.sources.remove(source)
                }
                .font(.caption)
            }
        }
        .padding(.vertical, 4)
        .opacity(source.isEnabled ? 1 : 0.55)
    }
}
