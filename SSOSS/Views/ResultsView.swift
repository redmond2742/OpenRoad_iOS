//
//  ResultsView.swift
//  SSOSS
//

import Photos
import SwiftUI
import SSOSSKit

/// Value-based route to the recordings list.
///
/// Both destinations are registered on the Results stack root, so pushing is a
/// matter of appending a value rather than embedding a link somewhere the stack
/// cannot see.
struct RecordingsDestination: Hashable {}

/// The route to the photo bundle exporter.
struct ExportBundleDestination: Hashable {}
/// Export a bundle, or open one somebody sent.
struct BundlesDestination: Hashable {}

/// The route to the harsh braking and acceleration clips.
struct DrivingEventsDestination: Hashable {}

struct ResultsView: View {
    /// The galleries the Process tab groups photos into.
    ///
    /// `PhotoKind` has four cases, and asset photos are split further: transit
    /// stops are a different survey answering different questions, each asset
    /// file imported is its own inventory and gets its own gallery, and photos
    /// cut at Photo-Tap marks — things the driver saw that no file listed —
    /// are gathered on their own.
    enum PhotoGroup: Hashable, Identifiable {
        case sightDistance
        case signal
        case pavement
        case transit
        case tapped
        /// One imported asset list, GBFS feed or other asset source.
        case assetFile(UUID)
        /// Asset photos whose source has since been removed.
        case asset

        var id: Self { self }

        var kind: PhotoKind {
            switch self {
            case .sightDistance: .sightDistance
            case .signal: .signal
            case .pavement: .pavement
            case .transit, .tapped, .assetFile, .asset: .asset
            }
        }
    }

    /// One gallery as drawn: its group, and the name and symbol it is shown
    /// under — an asset file's own name, which the group alone cannot supply.
    struct GallerySection {
        let group: PhotoGroup
        let title: String
        let symbolName: String
        let photos: [TaggablePhoto]
    }

    @EnvironmentObject var app: AppState

    /// Every processed photo of every kind, flattened.
    ///
    /// Was sight-distance only, with pavement and asset photos exiled to their
    /// own pushed screens — so the tab called "Process" showed a third of what
    /// processing produced.
    @State private var photos: [TaggablePhoto] = []
    @State private var selection: Set<String> = []
    @State private var isSelecting = false
    @State private var tagFilter: TagID?
    @State private var viewer: ViewerContext?
    @State private var isShowingReceived = false
    @State private var receivedBundleID = UUID()
    @State private var searchText = ""
    @State private var saveMessage: String?
    @State private var reviewingKind: PhotoKind?
    /// Which galleries are open. Everything starts closed so the kinds of photo
    /// a drive produced are all readable at once, instead of the first kind
    /// filling the screen and burying the rest below a wall of thumbnails.
    @State private var expanded: Set<PhotoGroup> = []
    /// When a gallery was last opened or closed. A tap that arrives on a photo
    /// in the instant after a collapse is the tail of the collapse, not a
    /// request to open that photo — see `sectionHeader`.
    @State private var lastToggle = Date.distantPast
    @State private var isConfirmingClearTags = false
    /// The gallery whose reminder is about to be waved off, if the banner has
    /// been held down and the dismiss option chosen.
    @State private var dismissingKind: PhotoKind?

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 10)]

    var body: some View {
        NavigationStack {
            Group {
                if photos.isEmpty {
                    EmptyStateView(
                        symbol: "photo.on.rectangle.angled",
                        title: "No photos yet",
                        message: "Process a drive and everything it found — sight "
                            + "distance, pavement and assets — collects here."
                    )
                } else {
                    grid
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $searchText, prompt: "Street, signal number or direction"
            )
            // Declared on the stack root, before anything is pushed. Putting it
            // on the pushed list instead — or reaching that list from inside a
            // Menu — leaves it unregistered and the rows dead.
            .navigationDestination(for: RecordingsDestination.self) { _ in
                RecordingsListView()
            }
            .navigationDestination(for: Recording.self) { recording in
                RecordingDetailView(recording: recording)
            }
            .navigationDestination(for: ExportBundleDestination.self) { _ in
                ExportBundleView()
            }
            .navigationDestination(for: BundlesDestination.self) { _ in
                BundlesView()
            }
            // A bundle opened in OpenRoad from another app lands here once it
            // is unpacked. The id is held apart from the flag so the screen
            // keeps its content while it is being popped.
            .navigationDestination(isPresented: $isShowingReceived) {
                SharedBundleView(bundleID: receivedBundleID)
            }
            .onReceive(app.sharedBundles.$justImported) { id in
                guard let id else { return }
                receivedBundleID = id
                isShowingReceived = true
                app.sharedBundles.justImported = nil
            }
            .navigationDestination(for: DrivingEventsDestination.self) { _ in
                DrivingEventsView()
            }
            .toolbar { toolbar }
            .task { reload() }
            .onChange(of: app.processing.activeRecordingID) { _ in reload() }
            .fullScreenCover(item: $viewer) { context in
                ImageViewer(entries: context.entries, startIndex: context.startIndex)
            }
            .fullScreenCover(item: $reviewingKind, onDismiss: reload) { kind in
                ReviewView(kind: kind)
            }

            .alert("Remove every tag?", isPresented: $isConfirmingClearTags) {
                Button("Remove all tags", role: .destructive) { app.clearAllTags() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    "Every photo in every gallery goes back to untagged, and the "
                        + "findings they made — including the approach history behind "
                        + "the Map — go with them. Anything dismissed comes back into "
                        + "its queue. The photos and drives stay."
                )
            }
            .confirmationDialog(
                "Stop asking about these photos?",
                isPresented: Binding(
                    get: { dismissingKind != nil },
                    set: { if !$0 { dismissingKind = nil } }
                ),
                titleVisibility: .visible,
                presenting: dismissingKind
            ) { kind in
                Button(
                    "Dismiss \(app.pendingCounts[kind]) photo\(app.pendingCounts[kind] == 1 ? "" : "s")",
                    role: .destructive
                ) {
                    app.dismissReviews(for: kind)
                    dismissingKind = nil
                }
                Button("Cancel", role: .cancel) { dismissingKind = nil }
            } message: { _ in
                Text(
                    "The photos stay in their gallery and can still be tagged one "
                        + "at a time. Re-process the drive, or use Restore dismissed "
                        + "photos in the filter menu, to be asked again."
                )
            }
            .alert("Saved to Photos", isPresented: .constant(saveMessage != nil)) {
                Button("OK") { saveMessage = nil }
            } message: {
                Text(saveMessage ?? "")
            }
        }
    }

    // MARK: - Grid

    /// The way into the swipe reviewer. Deliberately the first thing on the
    /// screen when anything is unclassified — browsing photos is secondary to
    /// turning them into findings.
    /// One banner per kind that has work waiting, so pavement and asset photos
    /// are as reachable as sight-distance ones instead of being buried.
    @ViewBuilder
    private var reviewBanner: some View {
        ForEach(PhotoKind.allCases, id: \.self) { kind in
            let count = app.pendingCounts[kind]
            if count > 0 {
                Button {
                    reviewingKind = kind
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: kind.symbolName)
                            .font(.title2)
                            .foregroundStyle(.white)
                            .frame(width: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Tag \(count) \(kind.photoAdjective) photo\(count == 1 ? "" : "s")")
                                .font(.headline)
                                .foregroundStyle(.white)
                            Text(reviewHint(for: kind))
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.9))
                                .lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.white.opacity(0.9))
                    }
                    .padding(14)
                    .background(
                        Color.ssossAccent,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                // Held down, the banner offers to stop asking rather than to
                // start tagging. Keeping the photos and being nagged about them
                // are separate wants, and this is the way to have the first
                // without the second.
                .contextMenu {
                    Button(role: .destructive) {
                        dismissingKind = kind
                    } label: {
                        Label(
                            "Dismiss \(count) photo\(count == 1 ? "" : "s")",
                            systemImage: "bell.slash"
                        )
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
            }
        }
    }

    /// Names the gestures the reviewer will actually honour. Falls back to the
    /// buttons when every gesture is bound to nothing, so the banner never
    /// promises a swipe that does not work.
    private func reviewHint(for kind: PhotoKind) -> String {
        let scheme = app.scheme(for: kind)
        let bound = [("right", scheme.swipeRight), ("left", scheme.swipeLeft),
                     ("up", scheme.swipeUp), ("down", scheme.swipeDown)]
            .compactMap { direction, id -> String? in
                guard let tag = scheme.tag(for: id) else { return nil }
                return "\(direction) for \(tag.label.lowercased())"
            }

        guard !bound.isEmpty else { return "Tap a tag for each photo" }
        return "Swipe " + bound.joined(separator: ", ")
    }

    private var grid: some View {
        // The reader is here for one job: closing a gallery you have scrolled
        // deep into leaves the offset pointing past the end of the content,
        // which is a screen of nothing. Closing scrolls back to the heading.
        ScrollViewReader { proxy in
        ScrollView {
            reviewBanner
            filterBars

            if filtered.isEmpty {
                EmptyStateView(
                    symbol: "magnifyingglass",
                    title: "Nothing to show",
                    message: searchText.isEmpty
                        ? "No photos match the filters."
                        : "Nothing matches “\(searchText)”."
                )
            }

            // One collapsible gallery per kind. A flat grid mixed a signal
            // head, a patch of tarmac and a bus stop into one wall of
            // thumbnails; open headings mean the kinds a drive produced are
            // all readable without scrolling past a hundred of the first one.
            let groups = sections
            // Pinned headers: an open gallery is fourteen photos tall, and with
            // the heading scrolled off the top there was nothing left to tap to
            // close it again. Pinned, the heading of whatever you are looking at
            // stays under your thumb.
            LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                ForEach(groups, id: \.group) { section in
                    let isOpen = isExpanded(section.group, of: groups.count)
                    Section {
                        if isOpen {
                            LazyVGrid(columns: columns, spacing: 10) {
                                ForEach(section.photos) { photo in
                                    cell(for: photo, in: section.photos)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.top, 8)
                            .padding(.bottom, section.group == .pavement ? 0 : 18)

                            if section.group == .pavement { pavementFootnote }
                        }
                    } header: {
                        sectionHeader(
                            section, isOpen: isOpen, total: groups.count, proxy: proxy
                        )
                        .id(section.group)
                    }
                }
            }
            .padding(.bottom, 8)
        }
        }
    }

    /// Said plainly rather than left for someone to discover from a surprising
    /// result. A speed hump reads exactly like a failed joint to an
    /// accelerometer, and this cannot tell them apart.
    private var pavementFootnote: some View {
        Text(
            "Scores come from vertical acceleration and are comparable to each other, "
                + "not to a surveyed ride-quality index. Speed humps, railway crossings "
                + "and cattle grids score as severe every time."
        )
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 18)
    }

    /// The tap target that opens and closes one gallery. Built by hand rather
    /// than with `DisclosureGroup`, which indents its content and would leave
    /// the grid narrower than the one above it.
    private func sectionHeader(
        _ section: GallerySection,
        isOpen: Bool,
        total: Int,
        proxy: ScrollViewProxy
    ) -> some View {
        Button {
            // The last open gallery cannot be closed when it is the only one:
            // that would leave a screen of photos showing nothing at all.
            guard total > 1 else { return }
            // Deliberately not animated. Animating the grid out slides photos
            // up through the point the finger is still lifting from, and a cell
            // that arrives under an in-flight touch takes the tap — closing a
            // gallery opened a photo instead. Collapsing instantly leaves
            // nothing moving for the touch to land on.
            lastToggle = Date()
            if expanded.contains(section.group) {
                expanded.remove(section.group)
                proxy.scrollTo(section.group, anchor: .top)
            } else {
                expanded.insert(section.group)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: section.symbolName)
                    .frame(width: 20)
                Text(section.title)
                    .lineLimit(1)
                Text("\(section.photos.count)")
                    .foregroundStyle(.secondary)
                Spacer()
                if total > 1 {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .animation(.easeInOut(duration: 0.15), value: isOpen)
                }
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                Color(.secondarySystemFill),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            // Pinned, so it needs a floor of its own — otherwise the photos it
            // is pinned over show through the gaps around the capsule.
            .background(Color(.systemBackground))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// `gallery` is the section the photo sits in, and is what the full-screen
    /// viewer swipes through: opening a signal head and swiping into a patch of
    /// tarmac makes no sense now that the two are separate galleries.
    private func cell(for photo: TaggablePhoto, in gallery: [TaggablePhoto]) -> some View {
        PhotoCell(
            photo: photo,
            tag: app.tag(for: tag(of: photo), kind: photo.kind),
            isSelected: selection.contains(photo.id),
            isSelecting: isSelecting
        )
        // Hold to start selecting, rather than a Select button in the toolbar —
        // and the thing held is the first thing selected, which a mode switch
        // could not do.
        //
        // `exclusively` rather than two separate modifiers: with `onTapGesture`
        // and `onLongPressGesture` both attached, lifting a finger after a long
        // hold still satisfied the tap, so holding a photo opened it instead of
        // selecting it. This gives the long press first refusal.
        .gesture(
            LongPressGesture(minimumDuration: 0.35)
                .onEnded { _ in
                    if isSelecting {
                        toggle(photo)
                    } else {
                        isSelecting = true
                        selection = [photo.id]
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    }
                }
                .exclusively(
                    before: TapGesture().onEnded {
                        // See `lastToggle`: photos that land under the finger as
                        // a gallery closes do not count as having been tapped.
                        guard Date().timeIntervalSince(lastToggle) > 0.4 else { return }
                        if isSelecting {
                            toggle(photo)
                        } else {
                            // Snapshotted so swiping cannot fall off the end if
                            // the filter changes underneath.
                            let entries = gallery.map { GalleryEntry($0) }
                            viewer = ViewerContext(
                                entries: entries,
                                startIndex: entries.firstIndex { $0.id == photo.id } ?? 0
                            )
                        }
                    }
                )
        )
    }

    /// The tag filter. The leg picker that used to sit above it is gone —
    /// approach legs are what the section headings and search are for.
    @ViewBuilder
    private var filterBars: some View {
        if !availableTags.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    filterChip(title: "Any tag", isOn: tagFilter == nil) { tagFilter = nil }
                    ForEach(availableTags) { tag in
                        filterChip(title: tag.label, isOn: tagFilter == tag.id) {
                            tagFilter = tagFilter == tag.id ? nil : tag.id
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
            }
        }
    }

    private func filterChip(title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(isOn ? Color.ssossAccent : Color(.secondarySystemFill), in: Capsule())
                .foregroundStyle(isOn ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        // Leading items render in the order they are declared, so this pair is
        // Recordings then Driving events, left to right.
        ToolbarItem(placement: .topBarLeading) {
            NavigationLink(value: RecordingsDestination()) {
                Label("Recordings", systemImage: "film.stack")
            }
            .badge(app.store.recordings.count)
        }
        ToolbarItem(placement: .topBarLeading) {
            NavigationLink(value: DrivingEventsDestination()) {
                // The count sits in the label rather than in `.badge`, which
                // does nothing on a toolbar item — see the Recordings link
                // above, whose badge has never appeared — and rather than in an
                // overlay, which the toolbar drops. The number is the point:
                // it is how anyone learns a drive turned something up.
                HStack(spacing: 3) {
                    Image(systemName: "exclamationmark.brakesignal")
                    if app.drivingEventCount > 0 {
                        Text("\(app.drivingEventCount)")
                            .font(.footnote.weight(.semibold))
                            .monospacedDigit()
                    }
                }
                .accessibilityLabel(
                    "Driving events, \(app.drivingEventCount)"
                )
            }
        }
        // Here rather than with the GeoJSON export on Approaches: this one is
        // about the photographs, and the photographs are on this tab.
        //
        // Pushed rather than presented. As a sheet it was the third presentation
        // modifier on this view, alongside the two full-screen covers, and the
        // `ShareLink` inside it then had nowhere to present from: UIKit refused
        // with "already presenting" and no share sheet ever appeared. (The
        // GeoJSON export is a sheet and shares fine — its screen carries no
        // other presentation.) Pushing sidesteps the question entirely.
        // Always there, unlike the rest of the trailing items: a phone with no
        // drives of its own is exactly the one a bundle gets sent to.
        ToolbarItem(placement: .topBarTrailing) {
            NavigationLink(value: BundlesDestination()) {
                Label("Bundles", systemImage: "shippingbox")
            }
        }
        if !photos.isEmpty {
            ToolbarItem(placement: .topBarTrailing) {
                if isSelecting {
                    Button("Done") {
                        isSelecting = false
                        selection.removeAll()
                    }
                } else {
                    // The same choices as the pills on the page — the kinds
                    // are galleries now, so filtering by kind here would be a
                    // second way to do what the headings already do.
                    Menu {
                        Section("Tag") {
                            Button {
                                tagFilter = nil
                            } label: {
                                Label(
                                    "Any tag",
                                    systemImage: tagFilter == nil ? "checkmark" : "tag"
                                )
                            }
                            ForEach(availableTags) { tag in
                                Button {
                                    tagFilter = tagFilter == tag.id ? nil : tag.id
                                } label: {
                                    Label(
                                        "\(tag.label) (\(photos.count { self.tag(of: $0) == tag.id }))",
                                        systemImage: tagFilter == tag.id
                                            ? "checkmark" : tag.symbolName
                                    )
                                }
                            }
                        }
                        // The way back from a dismissal that was too broad,
                        // short of re-processing the drive it came from.
                        if app.dismissedCount > 0 {
                            Section {
                                Button {
                                    app.restoreDismissedReviews()
                                } label: {
                                    Label(
                                        "Restore \(app.dismissedCount) dismissed photo"
                                            + (app.dismissedCount == 1 ? "" : "s"),
                                        systemImage: "bell"
                                    )
                                }
                            }
                        }
                        Section {
                            Button(role: .destructive) {
                                isConfirmingClearTags = true
                            } label: {
                                Label("Remove all tags…", systemImage: "trash")
                            }
                        }
                    } label: {
                        Label("Filter", systemImage: tagFilter == nil
                            ? "line.3.horizontal.decrease.circle"
                            : "line.3.horizontal.decrease.circle.fill")
                    }
                }
            }
        }
        if isSelecting && !selection.isEmpty {
            ToolbarItemGroup(placement: .bottomBar) {
                ShareLink(items: selectedURLs) {
                    Label("Share \(selection.count)", systemImage: "square.and.arrow.up")
                }
                Spacer()
                Button {
                    Task { await saveToPhotos() }
                } label: {
                    Label("Save", systemImage: "square.and.arrow.down")
                }
            }
        }
    }

    // MARK: - State

    private var filtered: [TaggablePhoto] {
        var result = photos
        if let tagFilter {
            result = result.filter { tag(of: $0) == tagFilter }
        }
        if !searchText.isEmpty {
            result = result.filter { matches($0, searchText) }
        }
        return result
    }

    /// Grouped for display, in the fixed gallery order rather than however the
    /// files happened to be read.
    private var sections: [GallerySection] {
        let assetSources = app.sources.sources.filter { $0.kind.producesAssets }
        let byBlock = Dictionary(
            assetSources.map { ($0.idBlock, $0) }, uniquingKeysWith: { first, _ in first }
        )

        var buckets: [PhotoGroup: [TaggablePhoto]] = [:]
        for photo in filtered {
            buckets[group(of: photo, sourcesByBlock: byBlock), default: []].append(photo)
        }

        let fixed: [PhotoGroup] = [.sightDistance, .signal, .pavement, .transit, .tapped]
        let files = assetSources.filter { $0.kind != .gtfs }.map { PhotoGroup.assetFile($0.id) }
        return (fixed + files + [.asset]).compactMap { group in
            guard let items = buckets[group], !items.isEmpty else { return nil }
            let (title, symbol) = presentation(of: group, sources: assetSources)
            return GallerySection(group: group, title: title, symbolName: symbol, photos: items)
        }
    }

    private func presentation(
        of group: PhotoGroup, sources: [DataSource]
    ) -> (title: String, symbolName: String) {
        switch group {
        case .transit: return ("Transit stops", "bus")
        case .tapped: return ("Tapped photos", "hand.tap")
        case .assetFile(let id):
            guard let source = sources.first(where: { $0.id == id }) else {
                return (PhotoKind.asset.title, PhotoKind.asset.symbolName)
            }
            return (source.displayName, source.kind.symbolName)
        default: return (group.kind.title, group.kind.symbolName)
        }
    }

    /// A single gallery is always open: there is nothing to choose between.
    private func isExpanded(_ group: PhotoGroup, of total: Int) -> Bool {
        total == 1 || expanded.contains(group)
    }

    /// Which gallery a photo belongs in.
    ///
    /// A stored sighting keeps no reference to the source it came from except
    /// the block its object id sits in, so that is what separates a
    /// photographed bus stop from a sign, and one asset file from another —
    /// all of them are `.asset` photos. A tap photo says so in its own record.
    private func group(
        of photo: TaggablePhoto, sourcesByBlock: [Int: DataSource]
    ) -> PhotoGroup {
        switch photo.kind {
        case .sightDistance: return .sightDistance
        case .signal: return .signal
        case .pavement: return .pavement
        case .asset:
            guard let sighting = photo.sighting else { return .asset }
            if TapPhoto.isTap(sighting) { return .tapped }
            guard let source = sourcesByBlock[sighting.objectID / DataSource.idBlockSize]
            else { return .asset }
            return source.kind == .gtfs ? .transit : .assetFile(source.id)
        }
    }

    private func tag(of photo: TaggablePhoto) -> TagID? {
        app.history.observation(
            recordingID: photo.recordingID, imageFileName: photo.fileName
        )?.status
    }

    /// Matched against everything printed on the photo — the streets, the leg
    /// and the signal number — so what you can read you can search for.
    private func matches(_ photo: TaggablePhoto, _ query: String) -> Bool {
        if photo.caption.localizedCaseInsensitiveContains(query) { return true }
        if photo.detail.localizedCaseInsensitiveContains(query) { return true }
        if let leg = photo.sighting?.legName,
           leg.localizedCaseInsensitiveContains(query) { return true }
        return photo.sighting.map { String($0.objectID) == query } ?? false
    }

    /// Every tag in use on the photos currently shown.
    private var availableTags: [SSOSSKit.Tag] {
        var seen: [TagID: SSOSSKit.Tag] = [:]
        for photo in photos {
            guard let id = tag(of: photo), seen[id] == nil,
                  let resolved = app.tag(for: id, kind: photo.kind)
            else { continue }
            seen[id] = resolved
        }
        return seen.values.sorted { $0.label < $1.label }
    }

    private var selectedURLs: [URL] {
        photos.filter { selection.contains($0.id) }.map(\.url)
    }

    private var pendingCount: Int { app.pendingCounts.total }

    private func toggle(_ photo: TaggablePhoto) {
        if selection.contains(photo.id) {
            selection.remove(photo.id)
        } else {
            selection.insert(photo.id)
        }
    }

    private func reload() {
        app.store.reload()
        photos = PhotoKind.allCases.flatMap { app.photos($0) }
    }

    private func saveToPhotos() async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            saveMessage = "OpenRoad needs permission to add photos."
            return
        }

        let urls = selectedURLs
        do {
            try await PHPhotoLibrary.shared().performChanges {
                for url in urls {
                    PHAssetCreationRequest.forAsset()
                        .addResource(with: .photo, fileURL: url, options: nil)
                }
            }
            saveMessage = "\(urls.count) image\(urls.count == 1 ? "" : "s") saved."
            selection.removeAll()
            isSelecting = false
        } catch {
            saveMessage = "Could not save: \(error.localizedDescription)"
        }
    }
}

// MARK: - Cell

/// One thumbnail in the Process gallery, whichever pass produced it.
///
/// Replaces the near-identical `ImageCell` and `PavementCell`, which carried the
/// same fixed-height fix and the same selection chrome in two places.
struct PhotoCell: View {
    let photo: TaggablePhoto
    var tag: SSOSSKit.Tag?
    let isSelected: Bool
    let isSelecting: Bool

    /// Thumbnails are a fixed height whatever the source shape.
    ///
    /// A phone held in portrait produces portrait frames, and the previous
    /// layout stacked two `aspectRatio(contentMode: .fill)` modifiers with no
    /// height bound — one inside `DiskImage`, one here. For a portrait source
    /// that scales the cell up without limit, which is why the grid showed one
    /// enormous image and pushed everything else out of reach.
    private static let thumbnailHeight: CGFloat = 116

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                DiskImage(url: photo.url)
                    .frame(maxWidth: .infinity)
                    .frame(height: Self.thumbnailHeight)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                // The measured score, in the opposite corner from the human
                // one. Pavement photos only — nothing else is measured.
                if let severity = photo.severity {
                    Text(severity.title)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.severity(severity), in: Capsule())
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if isSelecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? Color.ssossAccent : .white)
                        .shadow(radius: 2)
                        .padding(6)
                } else if let tag {
                    // Whether this one has been judged, without opening it.
                    Image(systemName: tag.symbolName)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(5)
                        .background(Color.tag(tag), in: Circle())
                        .padding(6)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? Color.ssossAccent : .clear, lineWidth: 3)
            }

            Text(photo.caption)
                .font(.caption.weight(.medium))
                .lineLimit(2)
            Text(photo.detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

/// A JPEG read off disk, downsampled for the grid.
///
/// The content mode is the caller's choice rather than baked in: a grid
/// thumbnail wants to fill a fixed box and be clipped, a full-screen viewer
/// wants to fit. Baking `.fill` in here and letting callers add a second
/// `aspectRatio` was what broke the grid on portrait images.
struct DiskImage: View {
    let url: URL
    var downsample = true
    /// The longest edge to decode to. A grid thumbnail is 150 points wide, so
    /// 450 pixels covers it on a 3x screen — decoding a 4032-pixel frame to 600
    /// for a box that size cost time and four times the memory per photo.
    var maxPixel: Double = 450
    var contentMode: ContentMode = .fill

    @State private var image: UIImage?

    /// Decoded thumbnails, kept between appearances.
    ///
    /// Scrolling a gallery back up used to re-read and re-decode every JPEG it
    /// had already shown. `NSCache` evicts under memory pressure by itself,
    /// which is exactly the behaviour wanted for a wall of photos.
    /// `NSCache` is thread-safe, which is what lets the decode task off the
    /// main actor read and fill it.
    nonisolated(unsafe) private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 300
        return cache
    }()

    /// Keyed by what the file is now, not just where it is: re-processing a
    /// drive writes new photos to the same paths, and a stale thumbnail of a
    /// frame that no longer exists is worse than a slow one.
    nonisolated private static func key(_ url: URL, _ target: Double) -> NSString {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let modified = (attributes?[.modificationDate] as? Date)?
            .timeIntervalSince1970 ?? 0
        let size = (attributes?[.size] as? Int) ?? 0
        return "\(url.path)|\(target)|\(modified)|\(size)" as NSString
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else {
                Rectangle().fill(Color(.tertiarySystemFill))
            }
        }
        .task(id: url) { await load() }
    }

    private func load() async {
        let target = downsample ? maxPixel : 0
        let loaded: UIImage? = await Task.detached(priority: .userInitiated) {
            let key = Self.key(url, target)
            if let cached = Self.cache.object(forKey: key) { return cached }

            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            if target > 0 {
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: target,
                ]
                if let thumb = CGImageSourceCreateThumbnailAtIndex(
                    source, 0, options as CFDictionary
                ) {
                    let image = UIImage(cgImage: thumb)
                    Self.cache.setObject(image, forKey: key)
                    return image
                }
            }
            guard let full = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            // Deliberately not cached: this path is the full-screen viewer, and
            // a few dozen full-resolution frames held in memory is how a photo
            // gallery gets itself killed by the watchdog.
            return UIImage(cgImage: full)
        }.value

        image = loaded
    }
}

// MARK: - Viewer

/// One photo in a gallery, flattened so the viewer does not care whether it came
/// from a sight-distance sighting or a rough stretch of pavement.
struct GalleryEntry: Identifiable, Hashable {
    let id: String
    let url: URL
    let caption: String
    let detail: String
    /// What tagging needs, for any kind of photo.
    ///
    /// Every kind is taggable now, pavement included — the reason this was
    /// previously nil for pavement was that the only vocabulary was
    /// Clear/Obstructed, not that a road surface cannot be judged. It carries
    /// enough to *assign* a first tag, not only amend an existing one.
    var taggable: TaggablePhoto?

    var kind: PhotoKind { taggable?.kind ?? .sightDistance }
}

extension GalleryEntry {
    /// From an already-flattened photo — what the Map holds, since a pin knows
    /// its finding rather than which of the three image types produced it.
    init(_ photo: TaggablePhoto) {
        self.init(
            id: photo.id, url: photo.url, caption: photo.caption, detail: photo.detail,
            taggable: photo
        )
    }

    init(_ image: SightingImage, url: URL) {
        self.init(
            id: image.id, url: url, caption: image.caption, detail: image.detail,
            taggable: TaggablePhoto(image, url: url)
        )
    }

    init(_ image: PavementImage, url: URL) {
        self.init(
            id: image.id, url: url, caption: image.caption, detail: image.detail,
            taggable: TaggablePhoto(image, url: url)
        )
    }
}

/// The set of photos a viewer was opened on, snapshotted at the tap.
struct ViewerContext: Identifiable {
    let entries: [GalleryEntry]
    let startIndex: Int
    var id: String { (entries.first?.id ?? "empty") + "@\(startIndex)" }
}

struct ImageViewer: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    let entries: [GalleryEntry]
    /// Where to go to see everything else known about the junction in the
    /// photograph. Nil where there is nowhere to go — the viewer is opened from
    /// several screens, and only the ones inside a navigation stack that knows
    /// about signals can honour it.
    var onOpenSignal: ((SignalRoute) -> Void)?
    @State private var index: Int

    init(
        entries: [GalleryEntry],
        startIndex: Int = 0,
        onOpenSignal: ((SignalRoute) -> Void)? = nil
    ) {
        self.entries = entries
        self.onOpenSignal = onOpenSignal
        _index = State(initialValue: startIndex)
    }

    /// The review controls: what this photo is, whether it has been judged,
    /// how to judge it, and how to reach its neighbours.
    ///
    /// This is why the gallery opens here rather than in a plain viewer — every
    /// photo in the app is looked at in a screen that can also classify it.
    @ViewBuilder
    private var reviewBar: some View {
        if let current {
            VStack(spacing: 10) {
                VStack(spacing: 2) {
                    Text(current.caption)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text(current.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if let taggable = current.taggable,
                   app.scheme(for: taggable.kind).isEnabled {
                    classificationRow(for: taggable)
                } else {
                    Text("Tagging is switched off for these photos.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                intersectionButton

                navigationRow
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial)
        }
    }

    /// Every tag in the photo's scheme, not just the ones bound to a gesture:
    /// the viewer has room, and this is where a tag with no shortcut is reached.
    private func classificationRow(for image: TaggablePhoto) -> some View {
        let current = app.history.observation(
            recordingID: image.recordingID, imageFileName: image.fileName
        )
        let tags = app.scheme(for: image.kind).activeTags

        return VStack(spacing: 6) {
            HStack(spacing: 8) {
                ForEach(tags) { tag in
                    let isCurrent = current?.status == tag.id
                    Button {
                        if let current {
                            app.history.amend(current, to: tag.id)
                        } else {
                            app.tag(image, as: tag.id)
                        }
                    } label: {
                        Label(tag.label, systemImage: tag.symbolName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isCurrent ? .white : Color.tag(tag))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(
                                isCurrent
                                    ? Color.tag(tag)
                                    : Color.tag(tag).opacity(0.16),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            // Whether this one has been judged, stated rather than implied.
            Text(
                current == nil
                    ? "Not yet reviewed"
                    : current!.amendedAt == nil
                        ? "Reviewed \(current!.reviewedAt.formatted(date: .abbreviated, time: .shortened))"
                        : "Corrected \(current!.amendedAt!.formatted(date: .abbreviated, time: .shortened))"
            )
            .font(.caption2)
            .foregroundStyle(current == nil ? Color.ssossWarning : .secondary)
        }
    }

    /// The way out of the photograph and into everything else about the
    /// junction — its other approaches, their history, the close-ups.
    ///
    /// The photo is the fast answer to "what does this look like"; this is the
    /// slower question the photo tends to raise next.
    @ViewBuilder
    private var intersectionButton: some View {
        if let onOpenSignal, let route = signalRoute {
            Button {
                onOpenSignal(route)
            } label: {
                Label("Open this intersection", systemImage: PhotoKind.signal.symbolName)
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(
                        Color.ssossAccent.opacity(0.16),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .foregroundStyle(Color.ssossAccent)
            }
            .buttonStyle(.plain)
        }
    }

    /// The junction the photo on screen belongs to, where it belongs to one.
    ///
    /// Pavement and assets have no intersection page — a stretch of tarmac is
    /// not an approach of anything — so they get no button rather than a button
    /// that goes nowhere.
    private var signalRoute: SignalRoute? {
        guard let photo = current?.taggable,
              photo.kind == .sightDistance || photo.kind == .signal,
              let sighting = photo.sighting,
              let signalID = app.signalID(forObjectID: sighting.objectID)
        else { return nil }
        return SignalRoute(signalID: signalID, focusLeg: sighting.leg)
    }

    private var navigationRow: some View {
        HStack {
            Button {
                withAnimation { index = max(index - 1, 0) }
            } label: {
                Label("Previous", systemImage: "chevron.left")
                    .font(.caption.weight(.medium))
            }
            .disabled(index == 0)

            Spacer()
            Text("\(index + 1) of \(entries.count)")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer()

            Button {
                withAnimation { index = min(index + 1, entries.count - 1) }
            } label: {
                Label("Next", systemImage: "chevron.right")
                    .font(.caption.weight(.medium))
                    .labelStyle(.titleAndIcon)
            }
            .disabled(index >= entries.count - 1)
        }
    }

    private var current: GalleryEntry? {
        entries.indices.contains(index) ? entries[index] : entries.first
    }

    /// The classification of the photo on screen, if it can have one.
    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                TabView(selection: $index) {
                    ForEach(Array(entries.enumerated()), id: \.offset) { offset, entry in
                        // Zoom matters here: whether a signal head is actually
                        // obscured, or a marking worn through, is a detail
                        // judgement and the frame is full resolution.
                        ZoomableImage(url: entry.url)
                            .tag(offset)
                    }
                }
                // No page dots: they land on top of the caption and status
                // pill in the bottom bar, and the "3 of 12" title already says
                // where you are.
                .tabViewStyle(.page(indexDisplayMode: .never))
            }
            .navigationTitle(entries.count > 1 ? "\(index + 1) of \(entries.count)" : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if let current {
                        ShareLink(item: current.url) {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { reviewBar }
            .toolbarBackground(.visible, for: .navigationBar)
        }
    }
}


// MARK: - Zooming

/// A scroll view that says when it has been laid out.
///
/// The fit has to be recomputed when the frame changes — a rotation, a
/// different card size — and `layoutSubviews` is the only moment that is known
/// for certain. Doing it from `updateUIView` instead meant recomputing on every
/// SwiftUI render, which is what used to throw away the reader's zoom.
private final class ZoomScrollView: UIScrollView {
    var onLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

/// A full-resolution photo you can pinch into and keep there.
///
/// A `UIScrollView` rather than SwiftUI gestures, because it gives pinch,
/// double-tap and pan-while-zoomed for free and behaves the way Photos does.
///
/// It also cooperates with the surrounding page view without any coordination
/// code: at minimum zoom the content is no larger than the viewport, so there
/// is nothing to pan and the horizontal swipe falls through to the pager. Once
/// zoomed in, the scroll view consumes the pan and paging stops — which is what
/// you want while inspecting a detail.
struct ZoomableImage: UIViewRepresentable {
    let url: URL
    /// Reported whenever the image moves off or back to fit.
    ///
    /// The swipe reviewer needs it: while a photo is zoomed in, a drag has to
    /// pan the image, and once it is back to fit the same drag has to go back to
    /// meaning "tag this and move on".
    var onZoomChange: (Bool) -> Void = { _ in }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = ZoomScrollView()
        scrollView.delegate = context.coordinator
        scrollView.bouncesZoom = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.backgroundColor = .black
        scrollView.contentInsetAdjustmentBehavior = .never
        // A photo is not a list. Panning to a corner and having it drift on
        // afterwards makes a detail hard to hold still under the eye.
        scrollView.decelerationRate = .fast

        let imageView = UIImageView()
        imageView.contentMode = .scaleToFill
        imageView.backgroundColor = .clear
        imageView.isUserInteractionEnabled = true
        scrollView.addSubview(imageView)
        context.coordinator.imageView = imageView
        context.coordinator.scrollView = scrollView

        let doubleTap = UITapGestureRecognizer(
            target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:))
        )
        doubleTap.numberOfTapsRequired = 2
        // On the scroll view, not the image: with the image view sized to the
        // picture there are bars either side of it, and a double tap that lands
        // on one should still zoom rather than do nothing.
        scrollView.addGestureRecognizer(doubleTap)

        // Off until the image is actually zoomed. A scroll view that can scroll
        // claims the pan, which would swallow the reviewer's swipe.
        scrollView.isScrollEnabled = false
        context.coordinator.onZoomChange = onZoomChange

        let coordinator = context.coordinator
        scrollView.onLayout = { [weak coordinator] in coordinator?.viewportDidLayout() }

        context.coordinator.load(url)
        return scrollView
    }

    /// Deliberately does no layout.
    ///
    /// This runs on every render of the host — a tag landing, a history strip
    /// arriving, the zoom flag itself changing — and anything that touches the
    /// image view's frame here would snap a reader's zoom back to fit each time.
    func updateUIView(_ uiView: UIScrollView, context: Context) {
        context.coordinator.onZoomChange = onZoomChange
        context.coordinator.load(url)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var scrollView: UIScrollView?
        var imageView: UIImageView?
        var onZoomChange: (Bool) -> Void = { _ in }
        private var loadedURL: URL?
        private var wasZoomed = false
        /// True between the first and last touch of a pinch.
        private var isPinching = false
        /// The viewport the current fit was computed against, so a layout pass
        /// that changed nothing does not disturb the zoom.
        private var fittedViewport: CGSize = .zero

        func load(_ url: URL) {
            guard loadedURL != url else { return }
            loadedURL = url
            // Reset before the new photo lands. Zoom is held for as long as you
            // are looking at one picture, but it does not carry to the next:
            // the next one is framed differently and would open somewhere
            // arbitrary.
            imageView?.image = nil
            fittedViewport = .zero
            scrollView?.setZoomScale(1, animated: false)
            reportZoom()

            Task.detached(priority: .userInitiated) {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
                else { return }
                let image = UIImage(cgImage: cgImage)
                await MainActor.run {
                    guard self.loadedURL == url else { return }
                    self.imageView?.image = image
                    self.fit()
                    self.centreContent()
                    self.reportZoom()
                }
            }
        }

        /// Called from `layoutSubviews`, so it runs on every inset change too —
        /// hence the guard. Refitting unconditionally here would fight the
        /// centring below and reset the zoom mid-pinch.
        func viewportDidLayout() {
            guard let scrollView else { return }
            if scrollView.bounds.size != fittedViewport {
                fit()
            }
            centreContent()
        }

        /// Size the image view to the picture itself, at the scale that fits.
        ///
        /// The old version left the image view the size of the viewport and let
        /// `scaleAspectFit` letterbox inside it, which meant the pannable area
        /// included the black bars: zoomed in, the photo could be dragged half
        /// off the screen and there was no edge to stop against.
        private func fit() {
            guard let scrollView, let imageView, let image = imageView.image else { return }
            let viewport = scrollView.bounds.size
            guard viewport.width > 0, viewport.height > 0,
                  image.size.width > 0, image.size.height > 0
            else { return }

            fittedViewport = viewport
            scrollView.minimumZoomScale = 1
            scrollView.maximumZoomScale = 1
            scrollView.setZoomScale(1, animated: false)

            let scale = min(
                viewport.width / image.size.width, viewport.height / image.size.height
            )
            let size = CGSize(
                width: (image.size.width * scale).rounded(),
                height: (image.size.height * scale).rounded()
            )
            imageView.frame = CGRect(origin: .zero, size: size)
            scrollView.contentSize = size

            // Always far enough in to read the picture's own pixels and then
            // some, whatever its resolution, the size of the frame it is shown
            // in, or the density of the screen. The fixed ×6 this replaces
            // happened to land at about twice native for a 4K photo on a 3×
            // phone, but that was a coincidence of those three numbers rather
            // than a guarantee, and it moves with any of them.
            let display = max(scrollView.traitCollection.displayScale, 1)
            let native = 1 / (scale * display)
            scrollView.maximumZoomScale = min(max(native * 2, 6), 40)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        /// Stand the host's gestures down at the first touch of a pinch, rather
        /// than once the scale has actually moved.
        ///
        /// Without this the swipe reviewer read the opening of a two-fingered
        /// pinch as the beginning of a swipe, and the card slid and tilted out
        /// from under the picture being examined.
        func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
            isPinching = true
            guard !wasZoomed else { return }
            wasZoomed = true
            scrollView.isScrollEnabled = true
            onZoomChange(true)
        }

        func scrollViewDidEndZooming(
            _ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat
        ) {
            isPinching = false
            reportZoom()
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            centreContent()
            reportZoom()
        }

        /// Keep the image centred while it is smaller than the viewport, and let
        /// it fill the viewport once it is larger.
        private func centreContent() {
            guard let scrollView, let imageView else { return }
            let horizontal = max(0, (scrollView.bounds.width - imageView.frame.width) / 2)
            let vertical = max(0, (scrollView.bounds.height - imageView.frame.height) / 2)
            let inset = UIEdgeInsets(
                top: vertical, left: horizontal, bottom: vertical, right: horizontal
            )
            // Setting an inset triggers another layout pass, so only touch it
            // when it actually differs.
            guard scrollView.contentInset != inset else { return }
            scrollView.contentInset = inset
        }

        /// Hand panning to the scroll view only while there is something to pan,
        /// and tell the host so it can stand its own gestures down.
        private func reportZoom() {
            guard let scrollView else { return }
            let zoomed = scrollView.zoomScale > scrollView.minimumZoomScale + 0.01
            // A pinch that hovers around the fit scale must not hand the swipe
            // back mid-gesture; that is settled when the fingers lift.
            guard zoomed || !isPinching else { return }
            scrollView.isScrollEnabled = zoomed
            guard zoomed != wasZoomed else { return }
            wasZoomed = zoomed
            onZoomChange(zoomed)
        }

        @objc func handleDoubleTap(_ recogniser: UITapGestureRecognizer) {
            guard let scrollView, let imageView else { return }
            if scrollView.zoomScale > scrollView.minimumZoomScale + 0.01 {
                scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
                return
            }

            // Zoom to where the finger landed rather than the centre.
            let scale = min(scrollView.maximumZoomScale, 4)
            let point = recogniser.location(in: imageView)
            let size = CGSize(
                width: scrollView.bounds.width / scale, height: scrollView.bounds.height / scale
            )
            scrollView.zoom(
                to: CGRect(
                    x: point.x - size.width / 2, y: point.y - size.height / 2,
                    width: size.width, height: size.height
                ),
                animated: true
            )
        }
    }
}
