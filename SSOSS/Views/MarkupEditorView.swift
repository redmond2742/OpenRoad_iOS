//
//  MarkupEditorView.swift
//  SSOSS
//

import SwiftUI
import SSOSSKit

// MARK: - Choosing which photo to mark

/// The photos about to be exported, as a wall, so the ones worth circling can
/// be found and the ones already done can be seen at a glance.
///
/// Deliberately shows the export's own selection rather than every photo in the
/// app: markup is done *for* a handout, and the question here is "which of the
/// pictures I am about to send needs an arrow on it".
///
/// Photos dropped from the bundle stay on this wall, greyed. They are still part
/// of what the filters matched, and taking one out has to be undoable from the
/// same place it was done.
struct MarkupGalleryView: View {
    @EnvironmentObject var app: AppState

    let photos: [TaggablePhoto]
    @Binding var excluded: Set<String>

    @State private var editing: TaggablePhoto?

    private var markedUp: [TaggablePhoto] { photos.filter(app.markup.hasMarkup) }

    var body: some View {
        Group {
            if photos.isEmpty {
                EmptyStateView(
                    symbol: "photo.on.rectangle",
                    title: "Nothing selected",
                    message: "Choose some photo kinds and tags on the export screen, "
                        + "and they appear here to be marked up."
                )
            } else {
                grid
            }
        }
        .navigationTitle("Mark up")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !markedUp.isEmpty || !excluded.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if !markedUp.isEmpty {
                            Button("Clear all markup", role: .destructive) {
                                for photo in markedUp { app.markup.clear(photo) }
                            }
                        }
                        if !excluded.isEmpty {
                            Button("Put back \(excluded.count) removed") {
                                excluded.removeAll()
                            }
                        }
                    } label: {
                        Label("More", systemImage: "ellipsis.circle")
                    }
                }
            }
        }
        .fullScreenCover(item: $editing) { photo in
            MarkupEditorView(
                photos: photos,
                startIndex: photos.firstIndex(of: photo) ?? 0,
                excluded: $excluded
            )
            .environmentObject(app)
        }
    }

    private var summary: String {
        var parts: [String] = []
        if markedUp.isEmpty {
            parts.append("Tap a photo to zoom in and draw round the problem.")
        } else {
            parts.append("\(markedUp.count) of \(photos.count) marked up.")
        }
        let flagged = app.markup.count(of: .high, in: photos)
        if flagged > 0 {
            parts.append("\(flagged) flagged high priority.")
        }
        if !excluded.isEmpty {
            parts.append("\(excluded.count) removed from the bundle.")
        }
        return parts.joined(separator: " ")
    }

    private var grid: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], spacing: 8
                ) {
                    ForEach(photos) { photo in
                        Button {
                            editing = photo
                        } label: {
                            thumbnail(photo)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.vertical, 12)
        }
    }

    private func thumbnail(_ photo: TaggablePhoto) -> some View {
        let isOut = excluded.contains(photo.id)

        return DiskImage(url: photo.url)
            .frame(height: 84)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            // Removed photos read as absent at a glance rather than needing the
            // badge to be found and decoded.
            .opacity(isOut ? 0.3 : 1)
            .overlay(alignment: .topTrailing) {
                let flag = app.markup.priority(for: photo)
                if !flag.isDefault {
                    // The flag replaces the scribble rather than crowding in
                    // beside it: on an 84-point thumbnail there is room for one
                    // mark, and urgency is the one worth having.
                    Image(systemName: flag.symbolName)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(Color.priority(flag), in: Circle())
                        .padding(4)
                } else if app.markup.hasMarkup(photo) {
                    MarkupBadge()
                }
            }
            .overlay(alignment: .bottomLeading) {
                if isOut {
                    Image(systemName: "nosign")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(Color.secondary, in: Circle())
                        .padding(4)
                }
            }
    }
}

/// The mark that says "somebody has drawn on this one".
///
/// One view, used on the gallery thumbnails and beside the counter in the
/// editor, so the same thing always looks the same.
struct MarkupBadge: View {
    var body: some View {
        Image(systemName: "scribble")
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(4)
            .background(Color.statusObstructed, in: Circle())
            .padding(4)
    }
}

// MARK: - Drawing on one photo

/// Zoom into one photograph, draw red boxes and circles on it, and step to the
/// next.
///
/// Edits are committed as you leave each photo rather than held until the end.
/// A pager cannot honestly offer "cancel everything" — by the time you are six
/// pictures along, throwing away the five behind you is never what was meant —
/// so Undo and Clear are the way back, and Done simply closes.
struct MarkupEditorView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    let photos: [TaggablePhoto]
    @Binding var excluded: Set<String>

    @State private var index: Int
    @State private var annotations: [MarkupAnnotation] = []
    @State private var shape: MarkupShape = .rectangle
    /// The shape being dragged out right now, in normalised coordinates.
    @State private var draft: NormalisedRect?
    @State private var hasLoaded = false

    /// Zoom, not draw.
    ///
    /// Almost every photograph wants a closer look before anything is drawn on
    /// it — the branch worth circling is a small part of a street scene — and
    /// starting in Draw means the first instinctive drag leaves a stray box to
    /// undo. Starting in Zoom costs a tap only once the picture is framed.
    @State private var mode: Mode = .zoom
    @State private var note = ""
    @State private var priority: MarkupPriority = .normal
    @State private var isEditingNote = false

    init(photos: [TaggablePhoto], startIndex: Int = 0, excluded: Binding<Set<String>>) {
        self.photos = photos
        self._excluded = excluded
        self._index = State(initialValue: startIndex)
    }

    /// The photo's own aspect ratio, needed to know where in the container the
    /// image actually is: a drag has to be measured against the picture, not
    /// against the letterboxing round it.
    @State private var imageSize: CGSize?

    /// What a drag across the picture does.
    ///
    /// One finger cannot both pan and draw, and guessing which was meant gets it
    /// wrong exactly when it matters — a careful drag round a small branch is
    /// indistinguishable from a careful drag to reposition. So it is a mode, and
    /// the zoom survives switching between them: get the branch on screen at the
    /// size you want, then draw round it.
    enum Mode: String, CaseIterable, Identifiable {
        case zoom
        case draw

        var id: String { rawValue }

        var title: String {
            switch self {
            case .zoom: "Zoom"
            case .draw: "Draw"
            }
        }

        var symbolName: String {
            switch self {
            case .zoom: "arrow.up.left.and.down.right.magnifyingglass"
            case .draw: "pencil.tip"
            }
        }
    }

    // The live transform, and where it stood when the current gesture began.
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    private static let maxScale: CGFloat = 8

    private var current: TaggablePhoto? {
        photos.indices.contains(index) ? photos[index] : nil
    }

    private var isExcluded: Bool {
        current.map { excluded.contains($0.id) } ?? false
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                canvas
                navigationRow
                notePreview
                controls
            }
            .background(Color.black)
            // The counter, not the caption: it is short enough to leave the
            // leading button room for its label, and a bare red slash in the
            // top-left corner reads as "close" rather than "remove".
            .navigationTitle("\(index + 1) of \(photos.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { removeButton }
                ToolbarItem(placement: .topBarTrailing) { noteButton }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        commit()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .sheet(isPresented: $isEditingNote) {
            NoteSheet(
                caption: current?.caption ?? "", text: $note, priority: $priority
            )
        }
        .task {
            guard !hasLoaded else { return }
            hasLoaded = true
            annotations = current.map(app.markup.annotations) ?? []
            note = current.flatMap(app.markup.note) ?? ""
            priority = current.map(app.markup.priority) ?? .normal
            await measure()
        }
    }

    // MARK: - Dropping one from the bundle

    /// Take this photograph out of the export, or put it back.
    ///
    /// Only ever changes what this export contains. The photo stays on the
    /// phone, keeps its tag and keeps any shapes drawn on it, so a decision made
    /// while assembling one handout cannot quietly lose a frame from the next.
    private var removeButton: some View {
        Button(role: isExcluded ? nil : .destructive) {
            guard let current else { return }
            if isExcluded {
                excluded.remove(current.id)
            } else {
                excluded.insert(current.id)
            }
        } label: {
            // Text, not a `Label`: a toolbar collapses a Label to its icon even
            // against `.labelStyle(.titleAndIcon)`, and a bare red slash in the
            // top-left corner is read as "close" — the one thing this button
            // must not be mistaken for.
            Text(isExcluded ? "Put back" : "Remove")
                .font(.subheadline.weight(isExcluded ? .semibold : .regular))
        }
        .tint(isExcluded ? Color.ssossAccent : Color.statusObstructed)
    }

    /// A sentence to print under this picture in the PDF.
    ///
    /// Filled in when there is one, so a glance at the toolbar says whether this
    /// photograph has already been written about — the note itself is a sheet
    /// away and would otherwise be invisible while paging.
    private var noteButton: some View {
        Button {
            isEditingNote = true
        } label: {
            // The flag wins when one is set: a raised priority is the more
            // urgent of the two things this button holds, and it should be
            // visible from the toolbar without opening anything.
            if priority.isDefault {
                Image(systemName: hasNote ? "text.bubble.fill" : "text.bubble")
            } else {
                Image(systemName: priority.symbolName)
            }
        }
        .tint(
            priority.isDefault
                ? (hasNote ? Color.ssossAccent : nil)
                : Color.priority(priority)
        )
        .accessibilityLabel("Note and priority")
    }

    private var hasNote: Bool {
        !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - The picture

    private var canvas: some View {
        GeometryReader { proxy in
            // Everything — the picture and every shape on it — is positioned
            // against this one rectangle, so the shapes stay glued to the
            // picture through any amount of zooming and panning without a
            // second coordinate system to keep in step.
            let frame = displayFrame(in: proxy.size)

            ZStack(alignment: .topLeading) {
                Color.black

                if let current {
                    // Decoded generously rather than at screen size: the whole
                    // point of zooming is to see detail that a fitted view
                    // cannot show, and a 2000-pixel decode blown up eight times
                    // is a blurry answer to that.
                    DiskImage(url: current.url, maxPixel: 4000, contentMode: .fit)
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                        .id(current.id)
                }

                ForEach(annotations) { annotation in
                    shapeView(annotation.shape, in: rect(of: annotation.rect, in: frame))
                }

                if let draft {
                    shapeView(shape, in: rect(of: draft.standardized, in: frame))
                }
            }
            .clipped()
            .opacity(isExcluded ? 0.35 : 1)
            .overlay(alignment: .top) {
                if isExcluded {
                    Text("Not in the bundle")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.statusObstructed, in: Capsule())
                        .padding(.top, 10)
                }
            }
            .contentShape(Rectangle())
            .gesture(gesture(in: proxy.size, frame: frame))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The gesture for the mode currently selected.
    ///
    /// Returned as one `AnyGesture` rather than attached conditionally: two
    /// `.gesture` modifiers behind an `if` leave SwiftUI holding a half-finished
    /// drag when the mode changes mid-gesture.
    private func gesture(in container: CGSize, frame: CGRect) -> AnyGesture<Void> {
        switch mode {
        case .draw:
            return AnyGesture(drawGesture(in: frame).map { _ in () })
        case .zoom:
            return AnyGesture(
                magnifyGesture(in: container)
                    .simultaneously(with: panGesture(in: container))
                    .map { _ in () }
            )
        }
    }

    private func drawGesture(in frame: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                draft = normalised(from: value.startLocation, to: value.location, in: frame)
            }
            .onEnded { value in
                let final = normalised(
                    from: value.startLocation, to: value.location, in: frame
                ).standardized
                draft = nil
                let annotation = MarkupAnnotation(shape: shape, rect: final)
                // A stray tap is not a rectangle.
                guard !annotation.isNegligible else { return }
                annotations.append(annotation)
            }
    }

    private func magnifyGesture(in container: CGSize) -> some Gesture {
        MagnificationGesture()
            .onChanged { value in
                scale = min(max(lastScale * value, 1), Self.maxScale)
                offset = clamped(offset, in: container)
            }
            .onEnded { _ in
                lastScale = scale
                offset = clamped(offset, in: container)
                lastOffset = offset
            }
    }

    private func panGesture(in container: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                offset = clamped(
                    CGSize(
                        width: lastOffset.width + value.translation.width,
                        height: lastOffset.height + value.translation.height
                    ),
                    in: container
                )
            }
            .onEnded { _ in lastOffset = offset }
    }

    private func resetZoom() {
        scale = 1
        lastScale = 1
        offset = .zero
        lastOffset = .zero
    }

    private func shapeView(_ shape: MarkupShape, in rect: CGRect) -> some View {
        Group {
            switch shape {
            case .rectangle:
                Rectangle().stroke(Color.statusObstructed, lineWidth: 3)
            case .ellipse:
                Ellipse().stroke(Color.statusObstructed, lineWidth: 3)
            }
        }
        // The same dark halo the renderer draws, so what is on screen is what
        // comes out of the export.
        .shadow(color: .black.opacity(0.55), radius: 3)
        .frame(width: max(rect.width, 1), height: max(rect.height, 1))
        .offset(x: rect.minX, y: rect.minY)
        .allowsHitTesting(false)
    }

    // MARK: - Moving between photos

    /// Straight under the picture, because that is where a thumb already is
    /// after drawing on it.
    private var navigationRow: some View {
        HStack(spacing: 12) {
            Button {
                go(to: index - 1)
            } label: {
                Label("Previous", systemImage: "chevron.left")
                    .labelStyle(.iconOnly)
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 36)
            }
            .disabled(index == 0)

            HStack(spacing: 6) {
                if !annotations.isEmpty {
                    Image(systemName: "scribble")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.statusObstructed)
                }
                Text(current?.caption ?? "")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity)

            Button {
                go(to: index + 1)
            } label: {
                Label("Next", systemImage: "chevron.right")
                    .labelStyle(.iconOnly)
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 36)
            }
            .disabled(index >= photos.count - 1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .background(.regularMaterial)
    }

    /// The note, shown where it will be printed: under the picture.
    @ViewBuilder
    private var notePreview: some View {
        if hasNote || !priority.isDefault {
            Button {
                isEditingNote = true
            } label: {
                HStack(alignment: .top, spacing: 6) {
                    if priority.isDefault {
                        Image(systemName: "text.bubble.fill")
                            .font(.caption2)
                            .foregroundStyle(Color.ssossAccent)
                    } else {
                        Label(priority.title, systemImage: priority.symbolName)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.priority(priority), in: Capsule())
                    }
                    Text(note)
                        .font(.caption)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
            }
            .buttonStyle(.plain)
            .background(.regularMaterial)
        }
    }

    /// Save what is on this photo and show another.
    ///
    /// The zoom is deliberately not carried across. It was chosen to frame one
    /// thing in one picture, and applying it to the next would land somewhere
    /// arbitrary in a differently-composed scene.
    private func go(to next: Int) {
        guard photos.indices.contains(next), next != index else { return }
        commit()
        index = next
        annotations = current.map(app.markup.annotations) ?? []
        note = current.flatMap(app.markup.note) ?? ""
        priority = current.map(app.markup.priority) ?? .normal
        draft = nil
        resetZoom()
        mode = .zoom
        imageSize = nil
        Task { await measure() }
    }

    private func commit() {
        guard let current else { return }
        app.markup.set(annotations, for: current)
        app.markup.setNote(note, for: current)
        app.markup.setPriority(priority, for: current)
    }

    /// Read the photo's dimensions from a tiny decode.
    ///
    /// Guarded against arriving late: paging quickly leaves several of these in
    /// flight, and an earlier one landing last would size the canvas to the
    /// wrong picture.
    private func measure() async {
        guard let photo = current else { return }
        let size = await Task.detached(priority: .userInitiated) {
            MarkupRenderer.decode(photo.url, maxPixel: 64)?.size
        }.value
        guard current?.id == photo.id else { return }
        imageSize = size
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 10) {
            Picker("Mode", selection: $mode) {
                ForEach(Mode.allCases) { option in
                    Label(option.title, systemImage: option.symbolName).tag(option)
                }
            }
            .pickerStyle(.segmented)

            // One row, whichever mode is on, so the controls do not jump about
            // as it is switched.
            Group {
                switch mode {
                case .draw:
                    Picker("Shape", selection: $shape) {
                        ForEach(MarkupShape.allCases, id: \.self) { option in
                            Label(option.title, systemImage: option.symbolName).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)

                case .zoom:
                    HStack {
                        Text("Pinch to zoom, drag to move.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int((scale * 100).rounded()))%")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.secondary)
                        Button("Reset") { resetZoom() }
                            .font(.caption.weight(.semibold))
                            .disabled(scale == 1 && offset == .zero)
                    }
                    .frame(height: 32)
                }
            }

            HStack {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Spacer()

                Button {
                    if !annotations.isEmpty { annotations.removeLast() }
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                .disabled(annotations.isEmpty)

                Button(role: .destructive) {
                    annotations.removeAll()
                } label: {
                    Label("Clear", systemImage: "trash")
                }
                .disabled(annotations.isEmpty)
            }
            .font(.caption.weight(.semibold))
            .labelStyle(.titleAndIcon)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial)
    }

    /// What to say under the controls: the thing worth knowing right now.
    private var status: String {
        if mode == .zoom, scale > 1 {
            return "Draw keeps this zoom."
        }
        if annotations.isEmpty {
            return mode == .draw
                ? "Drag across the picture to draw."
                : "Nothing marked up yet."
        }
        return "\(annotations.count) shape\(annotations.count == 1 ? "" : "s")"
    }

    // MARK: - Coordinates

    /// Where the aspect-fitted picture actually sits inside the container.
    ///
    /// Without this every shape would be measured against the black bars as
    /// well as the photograph, and would land somewhere else entirely once it
    /// was drawn onto the full-size frame.
    private func imageFrame(in container: CGSize) -> CGRect {
        guard let imageSize, imageSize.width > 0, imageSize.height > 0 else {
            return CGRect(origin: .zero, size: container)
        }
        let fit = min(
            container.width / imageSize.width, container.height / imageSize.height
        )
        let size = CGSize(
            width: imageSize.width * fit, height: imageSize.height * fit
        )
        return CGRect(
            x: (container.width - size.width) / 2,
            y: (container.height - size.height) / 2,
            width: size.width, height: size.height
        )
    }

    /// The fitted picture after the current zoom and pan.
    ///
    /// Scaling is about the container's centre, which is where a pinch feels
    /// like it should happen, and is what makes the arithmetic here match what
    /// `scaleEffect` would have done — done by hand so that stroke widths do
    /// not scale with the picture and turn into slabs at 8x.
    private func displayFrame(in container: CGSize) -> CGRect {
        let base = imageFrame(in: container)
        let centreX = container.width / 2
        let centreY = container.height / 2
        return CGRect(
            x: centreX + (base.minX - centreX) * scale + offset.width,
            y: centreY + (base.minY - centreY) * scale + offset.height,
            width: base.width * scale,
            height: base.height * scale
        )
    }

    /// Keep the picture from being dragged away from under the finger.
    ///
    /// Panning is allowed only as far as there is picture off-screen to bring
    /// back. At 1x there is none, so this pins the offset to zero and the
    /// unzoomed view cannot be nudged out of place.
    private func clamped(_ proposed: CGSize, in container: CGSize) -> CGSize {
        let base = imageFrame(in: container)
        let limitX = max(0, (base.width * scale - container.width) / 2)
        let limitY = max(0, (base.height * scale - container.height) / 2)
        return CGSize(
            width: min(max(proposed.width, -limitX), limitX),
            height: min(max(proposed.height, -limitY), limitY)
        )
    }

    private func normalised(
        from start: CGPoint, to end: CGPoint, in frame: CGRect
    ) -> NormalisedRect {
        guard frame.width > 0, frame.height > 0 else { return .zero }
        // Clamped, so a drag that runs off the edge of the picture stops at it
        // rather than producing a shape outside the image.
        let x1 = min(max(start.x - frame.minX, 0), frame.width) / frame.width
        let y1 = min(max(start.y - frame.minY, 0), frame.height) / frame.height
        let x2 = min(max(end.x - frame.minX, 0), frame.width) / frame.width
        let y2 = min(max(end.y - frame.minY, 0), frame.height) / frame.height
        return NormalisedRect(x: x1, y: y1, width: x2 - x1, height: y2 - y1)
    }

    private func rect(of normalised: NormalisedRect, in frame: CGRect) -> CGRect {
        let scaled = normalised.scaled(width: frame.width, height: frame.height)
        return CGRect(
            x: frame.minX + scaled.x, y: frame.minY + scaled.y,
            width: scaled.width, height: scaled.height
        )
    }
}

// MARK: - Writing the note

/// One sentence about one photograph, for the PDF.
struct NoteSheet: View {
    @Environment(\.dismiss) private var dismiss

    let caption: String
    @Binding var text: String
    @Binding var priority: MarkupPriority

    /// Edited on copies, so Cancel means what it says.
    @State private var draft = ""
    @State private var draftPriority: MarkupPriority = .normal
    @FocusState private var isFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Priority", selection: $draftPriority) {
                        ForEach(MarkupPriority.allCases, id: \.self) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Priority")
                } footer: {
                    Text(
                        draftPriority.isDefault
                            ? "Printed above the note in the PDF when it is not normal. "
                                + "Normal prints nothing — a flag on every page flags "
                                + "nothing."
                            : "\(draftPriority.printedLabel ?? "") is printed above the "
                                + "note in the PDF, so whoever reads it knows where to "
                                + "start."
                    )
                }

                Section {
                    TextField("What should the reader know?", text: $draft, axis: .vertical)
                        .lineLimit(3...8)
                        .focused($isFocused)
                } header: {
                    Text("Note")
                } footer: {
                    Text(
                        "Printed under this photograph in the PDF. Neither this nor the "
                            + "priority is the photo's tag, and neither travels in the "
                            + "bundle manifest — they are for whoever opens the document."
                    )
                }

                if !draft.isEmpty || !draftPriority.isDefault {
                    Section {
                        Button("Clear note and priority", role: .destructive) {
                            text = ""
                            priority = .normal
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(caption.isEmpty ? "Note" : caption)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        text = draft
                        priority = draftPriority
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                draft = text
                draftPriority = priority
                isFocused = true
            }
        }
    }
}
