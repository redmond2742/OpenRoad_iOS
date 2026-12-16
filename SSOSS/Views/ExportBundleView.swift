//
//  ExportBundleView.swift
//  SSOSS
//

import SwiftUI
import SSOSSKit

/// Hand the whole survey over as one file.
///
/// Photos have only ever left the phone two ways, and both drop half of what
/// matters: the gallery's share sheet hands over bare JPEGs with no record of
/// what they were tagged, and the GeoJSON export hands over points with no
/// pictures. This is the pair of them in one zip — the images, what has been
/// said about them, where they were taken, and the vocabulary to say the rest on
/// a desktop.
///
/// Untagged photos are in it on purpose. A drive photographed on the road and
/// reviewed at a desk is the normal shape of this work, and the bundle is how
/// the second half gets somewhere with a keyboard.
struct ExportBundleView: View {
    @EnvironmentObject var app: AppState

    @State private var kinds: Set<PhotoKind> = Set(PhotoKind.allCases)
    /// Unchecked tags. Held as the exclusions, matching the GeoJSON screen, so a
    /// tag used for the first time after this sheet opened is included rather
    /// than silently missing.
    @State private var excludedTags: Set<TagID> = []
    @State private var includesUntagged = true
    @State private var resizePhotos = false
    /// Put every image in one folder, named after what it shows.
    @State private var flattenImages = false
    /// Put each drive's GPX in the bundle, so the viewer can draw the routes.
    @State private var includeTracks = true
    @State private var output: Output = .bundle
    /// Photos taken out of this export by hand, by `TaggablePhoto.id`.
    ///
    /// Held on the screen rather than in a store on purpose: dropping a frame is
    /// a decision about *this* handout, and a durable exclusion would quietly
    /// leave it out of the next export too, which is the kind of surprise that
    /// loses evidence.
    @State private var excluded: Set<String> = []
    /// Narrow the selection to blocked approaches nobody has been told about.
    @State private var onlyUnreported = false
    /// Raised after a PDF is written, to ask whether to log it.
    @State private var isAskingToReport = false
    /// What the last export was called, so the log can name the document.
    @State private var lastDocumentName: String?
    @State private var reportedCount: Int?

    /// What the selected photos are turned into.
    ///
    /// The same photos and the same captions either way — the difference is who
    /// is on the other end. A zip is for a desktop tool that will read the
    /// manifest; a PDF is for a person who will read the pictures.
    private enum Output: String, CaseIterable, Identifiable {
        case bundle
        case pdf

        var id: String { rawValue }

        var title: String {
            switch self {
            case .bundle: "Bundle"
            case .pdf: "PDF"
            }
        }

        var symbolName: String {
            switch self {
            case .bundle: "shippingbox"
            case .pdf: "doc.richtext"
            }
        }

        var fileExtension: String {
            switch self {
            case .bundle: "zip"
            case .pdf: "pdf"
            }
        }
    }

    @State private var stage: Stage = .idle
    /// Bytes the selected photos occupy on disk, at full size.
    @State private var sourceBytes = 0

    /// Not named `State`: inside a `View` that shadows the property wrapper
    /// every other piece of state on the screen depends on.
    private enum Stage {
        case idle
        case preparing(done: Int, total: Int)
        case ready(url: URL, photoCount: Int, byteCount: Int)
        case failed(String)
    }

    @State private var task: Task<Void, Never>?

    var body: some View {
        Form {
            kindSection
            tagSection
            reportingSection
            markupSection
            outputSection
            if output == .bundle {
                layoutSection
                tracksSection
            }
            sizeSection
            exportSection
        }
            // On the Form, not on the section that shows the result: that
            // section switches over `stage`, so each change of stage rebuilt it,
            // which restarted a task attached there — and the restart reset the
            // stage back to idle the instant the export finished.
            //
            // Any change to what would be exported invalidates a bundle already
            // written, so the share sheet can never hand over yesterday's
            // selection.
            .task(id: signature) {
                task?.cancel()
                stage = .idle
                reportedCount = nil
                sourceBytes = selected.reduce(0) { $0 + bytes(of: $1.url) }
            }
        .navigationTitle("Export bundle")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { task?.cancel() }
        .confirmationDialog(
            "Mark these approaches as reported?",
            isPresented: $isAskingToReport,
            titleVisibility: .visible
        ) {
            Button("Mark \(app.reportableApproachCount(in: selected)) as reported") {
                reportedCount = app.recordReports(
                    for: selected, documentName: lastDocumentName
                )
            }
            Button("Not this time", role: .cancel) {}
        } message: {
            Text(
                "Each approach in this PDF gets a dated entry in its history saying it "
                    + "was reported, alongside what it was tagged. It does not change "
                    + "the tag — a blocked approach stays blocked until somebody "
                    + "photographs it clear.\n\nThat is what lets the next export skip "
                    + "the ones already sent."
            )
        }
    }

    // MARK: - Filters

    private var kindSection: some View {
        Section {
            ForEach(PhotoKind.allCases) { kind in
                Button {
                    if kinds.contains(kind) { kinds.remove(kind) } else { kinds.insert(kind) }
                } label: {
                    HStack(spacing: 12) {
                        check(kinds.contains(kind))
                        Label(kind.title, systemImage: kind.symbolName)
                        Spacer()
                        Text("\(app.photos(kind).count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Photo kinds")
        }
    }

    private var tagSection: some View {
        Section {
            ForEach(availableTags, id: \.0) { pair in
                let (id, label) = pair
                Button {
                    if excludedTags.contains(id) {
                        excludedTags.remove(id)
                    } else {
                        excludedTags.insert(id)
                    }
                } label: {
                    HStack(spacing: 12) {
                        check(!excludedTags.contains(id))
                        Text(label)
                        Spacer()
                        Text("\(count(of: id))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }

            // Its own row rather than a tag, because it is the absence of one —
            // and it is the half of the bundle the desktop is for.
            Button {
                includesUntagged.toggle()
            } label: {
                HStack(spacing: 12) {
                    check(includesUntagged)
                    Text("Not yet tagged")
                    Spacer()
                    Text("\(untaggedCount)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
        } header: {
            HStack {
                Text("Tags")
                Spacer()
                // "Just the obstructed ones" is two taps this way rather than
                // unchecking everything else one at a time.
                Button("All") {
                    excludedTags.removeAll()
                    includesUntagged = true
                }
                .font(.caption.weight(.semibold))
                .textCase(nil)
                Text("·").foregroundStyle(.secondary)
                Button("None") {
                    excludedTags = Set(availableTags.map(\.0))
                    includesUntagged = false
                }
                .font(.caption.weight(.semibold))
                .textCase(nil)
            }
        } footer: {
            Text(
                "A photo with no tag goes into the bundle with its classification "
                    + "left null, and the tag vocabulary travels with it, so the ones "
                    + "you have not got to yet can be done on the desktop."
            )
        }
    }

    // MARK: - Reporting

    /// The one selection that matters for getting something fixed.
    ///
    /// "Obstructed" alone re-sends corners somebody emailed about last week;
    /// "not yet reported" alone includes every clear approach nobody has ever
    /// needed to mention. Together they are the backlog.
    private var reportingSection: some View {
        Section {
            Toggle("Only blocked and not yet reported", isOn: $onlyUnreported)

            if onlyUnreported {
                LabeledContent(
                    "Approaches",
                    value: "\(app.reportableApproachCount(in: selected))"
                )
                .font(.subheadline)
            }
        } header: {
            Text("Reporting")
        } footer: {
            Text(
                onlyUnreported
                    ? "Sight-distance photos of approaches whose latest verdict is a "
                        + "problem and which have never gone out in a document. Everything "
                        + "else is filtered out, whatever the tag chips above say."
                    : "Switch this on to cut the selection down to the backlog — blocked "
                        + "approaches nobody outside the app has been told about yet."
            )
        }
    }

    // MARK: - Markup

    private var markupSection: some View {
        Section {
            NavigationLink {
                // The photos the filters matched, not the ones left after
                // removals: a photo taken out has to stay reachable, or it
                // cannot be put back.
                MarkupGalleryView(photos: matching, excluded: $excluded)
            } label: {
                HStack {
                    Label("Mark up images", systemImage: "scribble.variable")
                    Spacer()
                    if markedUpCount > 0 {
                        Text("\(markedUpCount)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.statusObstructed)
                    }
                }
            }
            .disabled(matching.isEmpty)

            if removedCount > 0 {
                HStack {
                    Label(
                        "\(removedCount) removed from this export",
                        systemImage: "nosign"
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    Spacer()
                    Button("Put back") { excluded.removeAll() }
                        .font(.caption.weight(.semibold))
                }
            }
        } header: {
            Text("Markup")
        } footer: {
            Text(markupFootnote)
        }
    }

    /// Split out of the section for the same reason `signature` is an array: as
    /// one expression the type checker times out on it.
    private var markupFootnote: String {
        var trailing = ""
        if notedCount > 0 {
            trailing += " \(notedCount) \(notedCount == 1 ? "carries a note" : "carry notes")"
                + ", printed under the picture in the PDF."
        }
        if flaggedCount > 0 {
            trailing += " \(flaggedCount) "
                + (flaggedCount == 1 ? "is flagged" : "are flagged")
                + " high priority."
        }
        let noted = trailing

        guard markedUpCount > 0 else {
            let lines = [
                "Zoom in and draw a red box or circle round the part of a photograph",
                "that matters, add a note for whoever reads it, or drop a photo from",
                "this export. None of it alters the original frame.",
            ]
            return lines.joined(separator: " ") + noted
        }

        let has = markedUpCount == 1 ? "has" : "have"
        let them = markedUpCount == 1 ? "it" : "them"
        let lines = [
            "\(markedUpCount) of these \(selected.count) photos \(has) a red box",
            "or circle on \(them). The shapes are drawn onto the copies that go into",
            "the export and the manifest says which those were — the frames on the",
            "phone are untouched.",
        ]
        return lines.joined(separator: " ") + noted
    }

    // MARK: - Output

    private var outputSection: some View {
        Section {
            Picker("Format", selection: $output) {
                ForEach(Output.allCases) { option in
                    Label(option.title, systemImage: option.symbolName).tag(option)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Format")
        } footer: {
            Text(
                output == .bundle
                    ? "A zip of the images, their tags, the drive tracks and a web page "
                        + "that shows it all on a map. Unzip it on a computer and open "
                        + "index.html, or open the zip in OpenRoad on another iPhone or iPad."
                    : "One document, a photograph a page, each captioned with what it "
                        + "is, what it was tagged and when it was taken — what goes into "
                        + "an email or a work order."
            )
        }
    }

    private var layoutSection: some View {
        Section {
            Toggle("One folder, named by approach", isOn: $flattenImages)
        } header: {
            Text("Images")
        } footer: {
            Text(
                flattenImages
                    ? "Every image in a single \u{201C}images\u{201D} folder, named "
                        + "\u{201C}4000023-California Blvd & Lacassie Ave-NB.jpg\u{201D} — "
                        + "the signal number, the streets and the direction of travel. "
                        + "Close-ups carry the distance they were taken from, and where "
                        + "two drives covered one approach the second is numbered, so "
                        + "nothing is overwritten."
                    : "Grouped into a folder per drive and then per kind, keeping the "
                        + "names the phone gave them. Switch this on for one flat folder "
                        + "of images named after the approach they show."
            )
        }
    }

    private var tracksSection: some View {
        Section {
            Toggle("Include drive tracks (GPX)", isOn: $includeTracks)
        } header: {
            Text("Drives")
        } footer: {
            Text(
                includeTracks
                    ? "The route of each of the \(driveCount) drive"
                        + (driveCount == 1 ? "" : "s")
                        + " these photos came from, as a GPX file any mapping tool opens. "
                        + "The bundle's web page draws them under the photos. A track "
                        + "shows everywhere the drive went, start and finish included."
                    : "Only the photos and where each was taken. Switch this on to send "
                        + "the routes of the drives as well."
            )
        }
    }

    private var driveCount: Int { Set(selected.map(\.recordingID)).count }

    private var sizeSection: some View {
        Section {
            Toggle("Smaller copies for sharing", isOn: $resizePhotos)
        } footer: {
            Text(
                resizePhotos
                    ? "Copies about \(Int(PhotoBundleExporter.resizedMaxPixel)) pixels on "
                        + "the long edge, usually under a tenth the size. The full-size "
                        + "frames stay on the phone.\n\nAt full size these \(selected.count) "
                        + "photos are \(formatted(sourceBytes))."
                    : "The frames as they were cut from the video — \(formatted(sourceBytes)) "
                        + "for \(selected.count) photo\(selected.count == 1 ? "" : "s"). "
                        + "Switch this on for something that will go through a share sheet "
                        + "more comfortably."
            )
        }
    }

    // MARK: - Export

    @ViewBuilder
    private var exportSection: some View {
        Section {
            switch stage {
            case .idle:
                Button {
                    prepare()
                } label: {
                    Label(
                        selected.isEmpty
                            ? "Nothing selected"
                            : (output == .bundle ? "Prepare bundle of " : "Combine ")
                                + "\(selected.count) photo"
                                + (selected.count == 1 ? "" : "s")
                                + (output == .bundle ? "" : " into a PDF"),
                        systemImage: output.symbolName
                    )
                }
                .disabled(selected.isEmpty)

            case .preparing(let done, let total):
                VStack(alignment: .leading, spacing: 8) {
                    ProgressView(value: Double(done), total: Double(max(total, 1)))
                        .tint(.ssossAccent)
                    HStack {
                        Text("Packing \(done) of \(total)…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Cancel") { task?.cancel() }
                            .font(.caption.weight(.semibold))
                    }
                }
                .padding(.vertical, 2)

            case .ready(let url, let photoCount, let byteCount):
                // A real file on disk, handed over as a plain URL — the same
                // thing every other export in the app shares successfully.
                ShareLink(item: url) {
                    Label(
                        "Share \(photoCount) photo"
                            + (photoCount == 1 ? "" : "s")
                            + " · \(formatted(byteCount))",
                        systemImage: "square.and.arrow.up"
                    )
                }
                Text(url.lastPathComponent)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)

                if let reportedCount, reportedCount > 0 {
                    Label(
                        "\(reportedCount) approach"
                            + (reportedCount == 1 ? "" : "es")
                            + " marked as reported",
                        systemImage: "checkmark.seal.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(Color.ssossAccent)
                }

            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Color.statusObstructed)
                Button("Try again") { prepare() }
            }
        } footer: {
            Text(
                output == .bundle
                    ? "One zip: the photos, a manifest of everything known about each "
                        + "one — its tag, when it was taken, where the subject is and "
                        + "where the vehicle was — the tag schemes, the drive tracks and "
                        + "a viewer page. Send it to Google Drive, AirDrop it to another "
                        + "iPhone or iPad, or anywhere else the share sheet reaches."
                    : "One PDF, ready to email or print. It carries the pictures and "
                        + "their captions, not the coordinates and the tag vocabulary — "
                        + "export the bundle when something on a desktop has to read it."
            )
        }
    }

    private func prepare() {
        let photos = selected
        guard !photos.isEmpty else { return }

        let items = PhotoBundleExporter.items(for: photos, in: app)
        let drives = PhotoBundleExporter.drives(for: photos, in: app)
        let tracks = includeTracks
        let schemes = app.settings.tagSchemes
        let resize = resizePhotos
        let layout: PhotoBundle.Layout = flattenImages ? .flat : .byDrive
        let format = output
        let destination = destinationURL()
        let application = Self.applicationVersion
        // Keyed the same way `TaggablePhoto.id` is, so the writer — which runs
        // off this actor and cannot reach the store — can find each photo's
        // shapes without carrying the store with it.
        let markups = Dictionary(
            uniqueKeysWithValues: photos.compactMap { photo in
                app.markup.markup(for: photo).map { (photo.id, $0) }
            }
        )

        stage = .preparing(done: 0, total: items.count)
        task = Task {
            do {
                let ready: Stage = try await Task.detached(priority: .userInitiated) {
                    let report: @Sendable (Int, Int) -> Void = { done, total in
                        Task { @MainActor in
                            // Only while this export is still the one running.
                            if case .preparing = stage {
                                stage = .preparing(done: done, total: total)
                            }
                        }
                    }

                    switch format {
                    case .bundle:
                        let result = try PhotoBundleExporter.write(
                            items: items,
                            schemes: schemes,
                            application: application,
                            resizePhotos: resize,
                            layout: layout,
                            drives: drives,
                            includeTracks: tracks,
                            to: destination,
                            progress: report
                        )
                        return .ready(
                            url: result.url,
                            photoCount: result.photoCount,
                            byteCount: result.byteCount
                        )
                    case .pdf:
                        let result = try await PhotoPDFExporter.write(
                            items: items,
                            markups: markups,
                            application: application,
                            to: destination,
                            progress: report
                        )
                        return .ready(
                            url: result.url,
                            photoCount: result.photoCount,
                            byteCount: result.byteCount
                        )
                    }
                }.value
                stage = ready
                // Asked after the document exists, not before: the question is
                // "log that you sent this", and there is nothing to have sent
                // until the file is written. A cancelled or failed export must
                // never leave a report behind.
                if case .pdf = format,
                   case .ready(let url, _, _) = ready,
                   app.reportableApproachCount(in: photos) > 0 {
                    lastDocumentName = url.lastPathComponent
                    isAskingToReport = true
                }
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: destination)
                stage = .idle
            } catch {
                try? FileManager.default.removeItem(at: destination)
                stage = .failed(
                    "Could not write the \(format.title.lowercased()): "
                        + error.localizedDescription
                )
            }
        }
    }

    /// A predictable name in a directory of its own, with the previous bundle
    /// cleared out — these run to hundreds of megabytes and temp is not
    /// somewhere to leave them stacking up.
    private func destinationURL() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Exports", isDirectory: true)
        let existing = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        )
        for url in existing ?? [] where url.lastPathComponent.hasPrefix("openroad-photos-") {
            try? FileManager.default.removeItem(at: url)
        }

        let stamp = Date().formatted(.iso8601.year().month().day())
        return directory.appendingPathComponent(
            "openroad-photos-\(stamp).\(output.fileExtension)"
        )
    }

    private static var applicationVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "OpenRoad \(version) (\(build))"
    }

    // MARK: - Selection

    private var allPhotos: [TaggablePhoto] {
        PhotoKind.allCases.flatMap { app.photos($0) }
    }

    /// Everything the kind and tag filters matched, removals included.
    private var matching: [TaggablePhoto] {
        allPhotos.filter { photo in
            guard kinds.contains(photo.kind) else { return false }
            guard !onlyUnreported || needsReporting(photo) else { return false }
            guard let tag = tagID(of: photo) else { return includesUntagged }
            return !excludedTags.contains(tag)
        }
    }

    /// Whether this photo shows an approach that is a problem and has never
    /// been sent anywhere.
    ///
    /// Read from the folded summary rather than recomputed, so the export screen
    /// and the map chip can never disagree about what the backlog is.
    private func needsReporting(_ photo: TaggablePhoto) -> Bool {
        guard photo.kind == .sightDistance,
              let sighting = photo.sighting,
              let key = app.approachKey(for: sighting)
        else { return false }
        return app.approachSummaries().first { $0.key.matches(key) }?.needsReporting ?? false
    }

    /// What actually goes into the export.
    private var selected: [TaggablePhoto] {
        matching.filter { !excluded.contains($0.id) }
    }

    /// How many of the matched photos have been taken out by hand.
    private var removedCount: Int {
        matching.count { excluded.contains($0.id) }
    }

    private func tagID(of photo: TaggablePhoto) -> TagID? {
        app.history
            .observation(recordingID: photo.recordingID, imageFileName: photo.fileName)?
            .status
    }

    /// Every tag actually on a photo of a selected kind, in its own scheme's
    /// words. A tag since retired or deleted still appears — it is on a real
    /// photo, and that photo is still exportable.
    private var availableTags: [(TagID, String)] {
        var seen: [TagID: String] = [:]
        for photo in allPhotos where kinds.contains(photo.kind) {
            guard let id = tagID(of: photo), seen[id] == nil else { continue }
            seen[id] = app.scheme(for: photo.kind).tag(for: id)?.label ?? id.rawValue
        }
        return seen.map { ($0.key, $0.value) }.sorted { $0.1 < $1.1 }
    }

    private func count(of id: TagID) -> Int {
        allPhotos.count { kinds.contains($0.kind) && tagID(of: $0) == id }
    }

    /// How many of the photos about to be exported carry shapes.
    private var markedUpCount: Int { selected.count(where: app.markup.hasShapes) }

    /// Photos carrying a written note, which changes the PDF but not the image.
    private var notedCount: Int { selected.count { app.markup.note(for: $0) != nil } }

    private var flaggedCount: Int { app.markup.count(of: .high, in: selected) }

    private var markupStampSource: [TaggablePhoto] { matching }

    private var untaggedCount: Int {
        allPhotos.count { kinds.contains($0.kind) && tagID(of: $0) == nil }
    }

    /// Built as an array rather than concatenated: past eight terms the type
    /// checker gives up on a chain of `+` between strings.
    private var signature: String {
        let parts: [String] = [
            kinds.map(\.rawValue).sorted().joined(separator: ","),
            excludedTags.map(\.rawValue).sorted().joined(separator: ","),
            "\(includesUntagged)",
            "\(resizePhotos)",
            "\(flattenImages)",
            "\(includeTracks)",
            output.rawValue,
            "\(app.history.observations.count)",
            "\(app.store.recordings.count)",
            // Marking a photo up, or dropping one, changes what would be
            // written — so a bundle prepared before either must not stay
            // shareable.
            "\(app.markup.markups.count)",
            "\(markupStamp)",
            excluded.sorted().joined(separator: ","),
            "\(onlyUnreported)",
            "\(app.reports.reports.count)",
        ]
        return parts.joined(separator: "|")
    }

    /// The latest edit to any of the selected photos' markup.
    ///
    /// The count alone would miss an edit that replaced one shape with another,
    /// which changes the export just as much as adding one.
    private var markupStamp: TimeInterval {
        markupStampSource
            .compactMap { app.markup.markup(for: $0)?.updatedAt.timeIntervalSince1970 }
            .max() ?? 0
    }

    // MARK: - Pieces

    private func check(_ isOn: Bool) -> some View {
        Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(isOn ? Color.ssossAccent : Color.secondary.opacity(0.5))
    }

    private func bytes(of url: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size])
            .flatMap { ($0 as? NSNumber)?.intValue } ?? 0
    }

    private func formatted(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
