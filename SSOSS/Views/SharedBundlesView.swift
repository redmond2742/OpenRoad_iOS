//
//  SharedBundlesView.swift
//  SSOSS
//

import MapKit
import SwiftUI
import UniformTypeIdentifiers
import SSOSSKit

/// Both directions of handing a survey over: export one to send, and open one
/// somebody sent.
///
/// A bundle opened here is looked at, not merged: it is someone else's photos
/// and someone else's tags, shown exactly as they were sent. This phone's own
/// drives and galleries are untouched by it.
struct BundlesView: View {
    @EnvironmentObject var app: AppState
    @State private var isPicking = false
    @State private var removing: SharedBundle?

    private var shared: SharedBundleStore { app.sharedBundles }

    private var hasPhotos: Bool {
        PhotoKind.allCases.contains { !app.photos($0).isEmpty }
    }

    var body: some View {
        List {
            Section {
                NavigationLink {
                    ExportBundleView()
                } label: {
                    Label("Export a bundle", systemImage: "square.and.arrow.up")
                }
                .disabled(!hasPhotos)
            } header: {
                Text("Send")
            } footer: {
                Text(
                    hasPhotos
                        ? "One zip of the photos you choose, their tags, the drive "
                            + "tracks (GPX) and a web page that shows it all on a map. "
                            + "Open it in OpenRoad on another iPhone or iPad, or unzip it "
                            + "on a computer and open index.html in any browser."
                        : "Process a drive first: a bundle is made from its photos."
                )
            }

            Section {
                Button {
                    isPicking = true
                } label: {
                    Label("Open a bundle…", systemImage: "tray.and.arrow.down")
                }
                .disabled(shared.isImporting)

                if shared.isImporting {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Unpacking the bundle…")
                            .foregroundStyle(.secondary)
                    }
                }

                ForEach(shared.bundles) { bundle in
                    NavigationLink {
                        SharedBundleView(bundleID: bundle.id)
                    } label: {
                        SharedBundleRow(bundle: bundle)
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            removing = bundle
                        } label: {
                            Label("Remove", systemImage: "trash")
                        }
                    }
                }
            } header: {
                Text("Received")
            } footer: {
                Text(
                    "Open a bundle's .zip from Files, or tap one in Mail, Messages or "
                        + "AirDrop and choose OpenRoad. It is shown as it was sent, "
                        + "apart from your own drives and tags."
                )
            }
        }
        .navigationTitle("Bundles")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.zip]) { result in
            if case .success(let url) = result {
                Task { await shared.importBundle(from: url) }
            }
        }
        .confirmationDialog(
            "Remove this bundle from this \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone")?",
            isPresented: Binding(
                get: { removing != nil },
                set: { if !$0 { removing = nil } }
            ),
            titleVisibility: .visible,
            presenting: removing
        ) { bundle in
            Button("Remove", role: .destructive) { shared.remove(bundle.id) }
            Button("Cancel", role: .cancel) {}
        } message: { bundle in
            Text(
                "Its \(bundle.manifest.photos.count) photos are deleted from this device. "
                    + "The zip it came from, and the photos on the phone that sent it, "
                    + "are not touched."
            )
        }
    }
}

private struct SharedBundleRow: View {
    let bundle: SharedBundle

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(
                "\(bundle.manifest.photos.count) photo"
                    + (bundle.manifest.photos.count == 1 ? "" : "s")
                    + (bundle.manifest.drives.isEmpty
                        ? ""
                        : " · \(bundle.manifest.drives.count) drive"
                            + (bundle.manifest.drives.count == 1 ? "" : "s"))
            )
            .font(.body.weight(.medium))
            Text("Exported \(bundle.manifest.exportedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let summary = SharedBundleSummary.tagLine(bundle) {
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Small pieces of wording and colour shared by the bundle screens.
enum SharedBundleSummary {

    /// "3 Obstructed · 12 Clear · 4 not yet tagged".
    static func tagLine(_ bundle: SharedBundle) -> String? {
        guard !bundle.manifest.photos.isEmpty else { return nil }
        var counts: [String: Int] = [:]
        var untagged = 0
        for photo in bundle.manifest.photos {
            if let tag = photo.tag { counts[tag.label, default: 0] += 1 } else { untagged += 1 }
        }
        var parts = counts
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map { "\($0.value) \($0.key)" }
        if untagged > 0 { parts.append("\(untagged) not yet tagged") }
        return parts.joined(separator: " · ")
    }

    static func color(for entry: PhotoBundleEntry, in bundle: SharedBundle) -> Color {
        if let tag = bundle.schemeTag(for: entry) { return Color.tag(tag) }
        switch entry.tag?.role {
        case .ok: return .statusClear
        case .problem: return .statusObstructed
        case .indeterminate: return .statusUnknown
        case nil: return Color(.systemGray3)
        }
    }

    static func symbol(for entry: PhotoBundleEntry, in bundle: SharedBundle) -> String {
        bundle.schemeTag(for: entry)?.symbolName ?? (entry.tag == nil ? "questionmark" : "tag.fill")
    }
}

// MARK: - One bundle

/// The photos of a received bundle on a map with the drives they came from,
/// and in a grid filtered by tag.
struct SharedBundleView: View {
    @EnvironmentObject var app: AppState
    let bundleID: UUID

    /// Tags switched off, keyed by tag id; the empty string stands for untagged.
    @State private var hiddenTags: Set<String> = []
    @State private var kind: PhotoKind?
    @State private var tracks: [UUID: [CLLocationCoordinate2D]] = [:]
    @State private var viewing: ViewerContext?
    @State private var fitRequest = 0

    private struct ViewerContext: Identifiable {
        let id = UUID()
        let entries: [PhotoBundleEntry]
        let start: Int
    }

    private var bundle: SharedBundle? { app.sharedBundles.bundle(id: bundleID) }

    var body: some View {
        Group {
            if let bundle {
                content(bundle)
            } else {
                EmptyStateView(
                    symbol: "shippingbox",
                    title: "Bundle removed",
                    message: "This bundle is no longer on this device."
                )
            }
        }
        .navigationTitle("Received bundle")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: bundleID) { await loadTracks() }
        .fullScreenCover(item: $viewing) { context in
            if let bundle {
                SharedPhotoViewer(bundle: bundle, entries: context.entries, startIndex: context.start)
            }
        }
    }

    private func content(_ bundle: SharedBundle) -> some View {
        let visible = filtered(bundle)
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                map(bundle, visible: visible)
                header(bundle)
                filters(bundle)
                if visible.isEmpty {
                    Text("No photos match these filters.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 30)
                } else {
                    grid(bundle, visible: visible)
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
    }

    // MARK: Map

    private func map(_ bundle: SharedBundle, visible: [PhotoBundleEntry]) -> some View {
        let pins: [MapCanvas.Pin] = visible.compactMap { entry in
            guard let point = entry.cameraLocation ?? entry.subjectLocation else { return nil }
            let symbol = SharedBundleSummary.symbol(for: entry, in: bundle)
            let colour = SharedBundleSummary.color(for: entry, in: bundle)
            return MapCanvas.Pin.make(
                id: entry.file,
                coordinate: point.coordinate2D,
                appearance: "shared-\(entry.tag?.id.rawValue ?? "none")-\(symbol)-\(entry.kind.rawValue)"
            ) {
                FindingPin(symbolName: symbol, colour: colour)
            }
        }
        let lines = tracks.map { id, coordinates in
            MapCanvas.Line(
                id: id.uuidString, coordinates: coordinates, color: .systemBlue, width: 3
            )
        }
        let everything = pins.map(\.coordinate) + tracks.values.flatMap { $0 }

        return ZStack(alignment: .topTrailing) {
            MapCanvas(
                pins: pins,
                lines: lines,
                showsUserLocation: false,
                region: .framing(everything),
                regionNonce: fitRequest,
                onTapPin: { file in
                    if let index = visible.firstIndex(where: { $0.file == file }) {
                        viewing = ViewerContext(entries: visible, start: index)
                    }
                }
            )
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
            .padding(10)
            .accessibilityLabel("Show everything")
        }
        .frame(height: 280)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func loadTracks() async {
        guard let bundle else { return }
        let files = bundle.manifest.drives.compactMap { drive in
            bundle.trackURL(drive).map { (drive.recordingID, $0) }
        }
        let loaded = await Task.detached(priority: .userInitiated) {
            var result: [UUID: [CLLocationCoordinate2D]] = [:]
            for (id, url) in files {
                guard let points = try? GPXTrack.read(contentsOf: url) else { continue }
                result[id] = PhotoBundle.viewerTrack(points).map {
                    CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1])
                }
            }
            return result
        }.value
        tracks = loaded
    }

    // MARK: Header and filters

    private func header(_ bundle: SharedBundle) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(
                "\(bundle.manifest.photos.count) photos · exported "
                    + bundle.manifest.exportedAt.formatted(date: .abbreviated, time: .shortened)
            )
            .font(.headline)
            Text(
                [
                    bundle.manifest.application,
                    bundle.manifest.photosAreResized ? "resized copies" : "full-size frames",
                    ByteCountFormatter.string(
                        fromByteCount: Int64(bundle.info.byteCount), countStyle: .file
                    ),
                ].joined(separator: " · ")
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            if !bundle.manifest.drives.contains(where: { $0.track != nil }) {
                Text("No drive tracks were included in this bundle.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if bundle.info.missingPhotoCount > 0 {
                Label(
                    "\(bundle.info.missingPhotoCount) photo"
                        + (bundle.info.missingPhotoCount == 1 ? " was" : "s were")
                        + " listed but missing from the zip.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(Color.ssossWarning)
            }
        }
    }

    private func tagKey(_ entry: PhotoBundleEntry) -> String { entry.tag?.id.rawValue ?? "" }

    private func filters(_ bundle: SharedBundle) -> some View {
        let kinds = Array(Set(bundle.manifest.photos.map(\.kind)))
            .sorted { $0.rawValue < $1.rawValue }
        var tagOrder: [String] = []
        var tagInfo: [String: (label: String, colour: Color, count: Int)] = [:]
        for entry in bundle.manifest.photos where kind == nil || entry.kind == kind {
            let key = tagKey(entry)
            if var info = tagInfo[key] {
                info.count += 1
                tagInfo[key] = info
            } else {
                tagOrder.append(key)
                tagInfo[key] = (
                    entry.tag?.label ?? "Not yet tagged",
                    SharedBundleSummary.color(for: entry, in: bundle),
                    1
                )
            }
        }
        tagOrder.sort { a, b in
            if a.isEmpty { return false }
            if b.isEmpty { return true }
            return (tagInfo[a]?.label ?? a) < (tagInfo[b]?.label ?? b)
        }

        return VStack(alignment: .leading, spacing: 8) {
            if kinds.count > 1 {
                Picker("Kind", selection: $kind) {
                    Text("All").tag(PhotoKind?.none)
                    ForEach(kinds) { kind in
                        Text(kind.title).tag(PhotoKind?.some(kind))
                    }
                }
                .pickerStyle(.segmented)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(tagOrder, id: \.self) { key in
                        let info = tagInfo[key]!
                        Button {
                            if hiddenTags.contains(key) { hiddenTags.remove(key) } else { hiddenTags.insert(key) }
                        } label: {
                            HStack(spacing: 6) {
                                Circle().fill(info.colour).frame(width: 9, height: 9)
                                Text(info.label)
                                Text("\(info.count)").foregroundStyle(.secondary)
                            }
                            .font(.subheadline)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color(.secondarySystemGroupedBackground)))
                            .opacity(hiddenTags.contains(key) ? 0.4 : 1)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func filtered(_ bundle: SharedBundle) -> [PhotoBundleEntry] {
        bundle.manifest.photos
            .filter { (kind == nil || $0.kind == kind) && !hiddenTags.contains(tagKey($0)) }
            .sorted { $0.observedAt < $1.observedAt }
    }

    // MARK: Grid

    private func grid(_ bundle: SharedBundle, visible: [PhotoBundleEntry]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
            ForEach(Array(visible.enumerated()), id: \.element.file) { index, entry in
                Button {
                    viewing = ViewerContext(entries: visible, start: index)
                } label: {
                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear
                            .aspectRatio(16 / 10, contentMode: .fit)
                            .overlay { DiskImage(url: bundle.imageURL(entry)) }
                            .clipped()
                            .overlay(alignment: .topLeading) {
                                Text(entry.tag?.label ?? "Not yet tagged")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(
                                        Capsule().fill(SharedBundleSummary.color(for: entry, in: bundle))
                                    )
                                    .padding(6)
                            }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.caption)
                                .font(.caption.weight(.semibold))
                                .lineLimit(2)
                            Text(entry.detail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Full screen

/// A received photo at full size, with everything the bundle says about it.
struct SharedPhotoViewer: View {
    @Environment(\.dismiss) private var dismiss
    let bundle: SharedBundle
    let entries: [PhotoBundleEntry]
    @State private var index: Int

    init(bundle: SharedBundle, entries: [PhotoBundleEntry], startIndex: Int) {
        self.bundle = bundle
        self.entries = entries
        _index = State(initialValue: startIndex)
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                TabView(selection: $index) {
                    ForEach(Array(entries.enumerated()), id: \.element.file) { i, entry in
                        ZoomableImage(url: bundle.imageURL(entry))
                            .tag(i)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                info(entries[index])
            }
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .padding(16)
            .accessibilityLabel("Close")
        }
        .preferredColorScheme(.dark)
    }

    private func info(_ entry: PhotoBundleEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.caption).font(.headline)
                Spacer()
                Text("\(index + 1) of \(entries.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(entry.detail).font(.subheadline).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Text(entry.tag?.label ?? "Not yet tagged")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(SharedBundleSummary.color(for: entry, in: bundle)))
                if entry.isMarkedUp {
                    Text("Marked up").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let point = entry.cameraLocation ?? entry.subjectLocation {
                    Button {
                        let item = MKMapItem(placemark: MKPlacemark(coordinate: point.coordinate2D))
                        item.name = entry.caption
                        item.openInMaps()
                    } label: {
                        Label("Maps", systemImage: "map")
                            .font(.caption.weight(.semibold))
                    }
                }
            }
            if let note = entry.tag?.note, !note.isEmpty {
                Text(note).font(.subheadline)
            }
            Text("Taken " + entry.observedAt.formatted(date: .abbreviated, time: .standard))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial)
    }
}
