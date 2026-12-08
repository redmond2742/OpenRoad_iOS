//
//  ReviewView.swift
//  SSOSS
//

import SwiftUI
import SSOSSKit

/// Tag photos by swiping.
///
/// Which tag each gesture applies is configuration, not code: the active
/// `TagScheme` for this `kind` names them, and any gesture may be bound to
/// nothing at all — in which case the card springs back and no judgement is
/// recorded. The shipped sight-distance defaults reproduce what this screen has
/// always done, right for Clear and left for Obstructed, with Unknown as a
/// button rather than a third gesture: "I cannot tell" should be a decision
/// somebody makes, not something a sloppy swipe produces.
struct ReviewView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    /// Which photo kind this session judges, and therefore which scheme applies.
    var kind: PhotoKind = .sightDistance
    /// When set, the session is attributed to this assignment.
    var assignment: Assignment?
    /// When set, only these photos are reviewed (re-reviewing a single one).
    var restrictedTo: [TaggablePhoto]?

    @State private var queue: [TaggablePhoto] = []
    @State private var index = 0
    @State private var drag: CGSize = .zero
    /// True while the top card's photo is zoomed in.
    ///
    /// A zoomed photo needs drags for panning, so the swipe that commits a tag
    /// stands down until it is back to fit. Without this, looking closely at a
    /// sign would fling it off the stack as Present.
    @State private var isZoomed = false
    /// What the Undo button can take back, most recent last.
    ///
    /// Deleting shares the stack with tagging rather than being irreversible:
    /// the button is a single tap with no dialog, exactly as asked, and the
    /// affordance for changing your mind is already sitting next to it. The
    /// bytes are held rather than the file moved, because a JPEG is a couple of
    /// hundred kilobytes and a review session deletes a handful.
    private enum ReviewStep {
        case tagged(Observation)
        case deleted(photo: TaggablePhoto, data: Data, at: Int)
    }

    /// What this approach was called the last few times somebody looked.
    ///
    /// Held in state rather than computed in `body`: the card is rebuilt on
    /// every frame of a drag, and a history lookup per frame is work nobody
    /// asked for. It only changes when the photo does.
    @State private var priors: [PriorVerdict] = []

    @State private var undoStack: [ReviewStep] = []
    @State private var reviewedCount = 0

    /// How far a card must travel before release counts as a decision.
    private let commitDistance: CGFloat = 110

    /// Where a committed card flies off to. Horizontal exits keep the small
    /// vertical drift the screen has always had; a tag reached by button rather
    /// than by gesture drops straight down.
    private enum Exit {
        static let right = CGSize(width: 700, height: 40)
        static let left = CGSize(width: -700, height: 40)
        static let up = CGSize(width: 0, height: -700)
        static let down = CGSize(width: 0, height: 500)
    }

    var scheme: TagScheme { app.scheme(for: kind) }

    /// True once any vertical gesture is bound. While nothing is, the drag test
    /// stays exactly the width-only one this screen shipped with, so the feel of
    /// a normal swipe cannot drift for someone who never configures one.
    private var usesVerticalGestures: Bool {
        scheme.swipeUp != nil || scheme.swipeDown != nil
    }

    /// Where a tag exits to, so a button and its gesture agree.
    private func exit(for id: TagID) -> CGSize {
        switch id {
        case scheme.swipeRight: Exit.right
        case scheme.swipeLeft: Exit.left
        case scheme.swipeUp: Exit.up
        default: Exit.down
        }
    }

    /// Measured, not inferred from the size class — which reports regular
    /// height in both orientations on an iPad, and so never said landscape.
    @Environment(\.screenLayout) private var layout
    private var isLandscape: Bool { layout.isLandscape }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.systemGroupedBackground).ignoresSafeArea()

                if queue.isEmpty {
                    EmptyStateView(
                        symbol: "checkmark.circle",
                        title: reviewedCount > 0 ? "All caught up" : "Nothing to review",
                        message: reviewedCount > 0
                            ? "You tagged \(reviewedCount) photo\(reviewedCount == 1 ? "" : "s")."
                            : "Process a recording and its \(kind.photoAdjective) photos "
                                + "will appear here to tag."
                    )
                } else if isLandscape {
                    // The photo is the thing being judged, so it keeps the full
                    // height and the controls move alongside it.
                    HStack(spacing: 20) {
                        cardStack
                        VStack(spacing: 18) {
                            progressBar
                            verticalActions
                            Spacer(minLength: 0)
                        }
                        .frame(width: 200 * layout.panelScale)
                    }
                    .padding(16)
                } else {
                    VStack(spacing: 16) {
                        progressBar
                        cardStack
                        actions
                    }
                    .padding(16)
                }
            }
            .navigationTitle(assignment?.title ?? "Review")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                // Declared before Undo, which is what puts it to the left of
                // it: trailing items render in declaration order.
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .destructive) {
                        deleteCurrent()
                    } label: {
                        Label("Delete photo", systemImage: "trash")
                    }
                    .disabled(queue.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        undo()
                    } label: {
                        Label("Undo", systemImage: "arrow.uturn.backward")
                    }
                    .disabled(undoStack.isEmpty)
                }
            }
            .task { load() }
        }
    }

    // MARK: - Progress

    private var progressBar: some View {
        VStack(spacing: 6) {
            HStack {
                Text("\(index + 1) of \(queue.count)")
                    .font(.subheadline.weight(.medium))
                Spacer()
                if let assignment {
                    Label(assignment.title, systemImage: "checklist")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            ProgressView(value: Double(index), total: Double(max(queue.count, 1)))
                .tint(.ssossAccent)
        }
    }

    // MARK: - Cards

    private var cardStack: some View {
        ZStack {
            // One card behind, so the stack reads as a queue rather than a
            // single photo that keeps changing.
            if index + 1 < queue.count {
                ReviewCard(image: queue[index + 1], scheme: scheme)
                    .scaleEffect(0.95)
                    .offset(y: 14)
                    .opacity(0.55)
            }

            if index < queue.count {
                ReviewCard(
                    image: queue[index], scheme: scheme, priors: priors,
                    onZoomChange: { zoomed in
                        isZoomed = zoomed
                        // Put the card back square the moment a close look
                        // begins. A pinch that started as a swipe would
                        // otherwise leave it stranded off-centre and tilted,
                        // under the picture being inspected.
                        if zoomed, drag != .zero {
                            withAnimation(.snappy(duration: 0.2)) { drag = .zero }
                        }
                    }
                )
                .offset(drag)
                .rotationEffect(.degrees(Double(drag.width / 22)))
                .overlay { verdictOverlay }
                .gesture(
                    DragGesture()
                        .onChanged { if !isZoomed { drag = $0.translation } }
                        .onEnded { value in
                            guard !isZoomed else { return }
                            ended(value.translation)
                        },
                    // Disabled outright while zoomed so the scroll view's pan is
                    // the only thing reading the drag.
                    including: isZoomed ? .subviews : .all
                )
            }
        }
        .frame(maxHeight: .infinity)
        // Keyed on the photo, not the index: undo puts a different photo at the
        // same index, and the strip has to follow the picture.
        .task(id: queue.indices.contains(index) ? queue[index].id : "") {
            priors = priorVerdicts()
        }
    }

    /// The last few verdicts on the approach in this photograph.
    ///
    /// Sight-distance photos only. A signal close-up of the same approach is
    /// judged with a different vocabulary — aimed, damaged, missing a backplate
    /// — and putting a row of Clear/Obstructed under it would invite somebody to
    /// rank the hardware by the sight line.
    ///
    /// The photo's own observation is excluded, so re-reviewing one does not
    /// show it its own answer.
    private func priorVerdicts(limit: Int = 4) -> [PriorVerdict] {
        guard queue.indices.contains(index) else { return [] }
        let photo = queue[index]
        guard photo.kind == .sightDistance,
              let sighting = photo.sighting,
              let key = app.approachKey(for: sighting)
        else { return [] }

        return app.history.history(for: key)
            .filter { observation in
                !(observation.recordingID == photo.recordingID
                    && observation.imageFileName == photo.fileName)
            }
            .prefix(limit)
            .map {
                PriorVerdict(
                    id: $0.id,
                    tag: app.tag(for: $0),
                    date: $0.observedAt,
                    isFieldWork: $0.isFieldWork
                )
            }
    }

    /// The verdict appears while dragging, so the outcome is obvious before the
    /// finger lifts — and stays absent when the direction is bound to nothing,
    /// which is how a null gesture announces that it will do nothing.
    @ViewBuilder
    private var verdictOverlay: some View {
        if let pending = pendingVerdict {
            let progress = min(pending.travel / commitDistance, 1)

            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.tag(pending.tag).opacity(0.22 * progress))
                .overlay(alignment: pending.alignment) {
                    Label(pending.tag.label, systemImage: pending.tag.symbolName)
                        .font(.headline)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.tag(pending.tag), in: Capsule())
                        .foregroundStyle(.white)
                        .rotationEffect(.degrees(pending.rotation))
                        .padding(20)
                        .opacity(progress)
                }
                .allowsHitTesting(false)
        }
    }

    /// What the current drag would apply, if anything.
    private var pendingVerdict: (tag: SSOSSKit.Tag, travel: CGFloat, alignment: Alignment,
                                 rotation: Double)? {
        guard let direction = direction(of: drag) else { return nil }
        guard let tag = scheme.tag(for: binding(for: direction)) else { return nil }

        switch direction {
        case .right: return (tag, abs(drag.width), .topLeading, -12)
        case .left: return (tag, abs(drag.width), .topTrailing, 12)
        case .up: return (tag, abs(drag.height), .bottomLeading, -6)
        case .down: return (tag, abs(drag.height), .topLeading, 6)
        }
    }

    // MARK: - Actions

    /// One button per configured tag. Was four near-identical members — two
    /// hardcoded lists and two button shapes — and is now one list and two
    /// shapes, because the shapes really are different and the list never was.
    ///
    /// Beyond four buttons a plain row squashes them past legibility, so it
    /// scrolls instead, the same way the filter bars do.
    @ViewBuilder
    private var actions: some View {
        let tags = scheme.buttonTags
        if tags.count > 4 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(tags) { roundButton($0).frame(width: 78) }
                }
                .padding(.horizontal, 2)
            }
        } else {
            HStack(spacing: 14) {
                ForEach(tags) { roundButton($0) }
            }
        }
    }

    /// The same tags, stacked for the landscape side panel.
    private var verticalActions: some View {
        VStack(spacing: 10) {
            ForEach(scheme.buttonTags) { wideButton($0) }
        }
    }

    private func wideButton(_ tag: SSOSSKit.Tag) -> some View {
        Button {
            commit(tag.id, exiting: exit(for: tag.id))
        } label: {
            Label(tag.label, systemImage: tag.symbolName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.tag(tag))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(
                    Color.tag(tag).opacity(0.16),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
        }
        .buttonStyle(.plain)
    }

    private func roundButton(_ tag: SSOSSKit.Tag) -> some View {
        Button {
            commit(tag.id, exiting: exit(for: tag.id))
        } label: {
            VStack(spacing: 5) {
                Image(systemName: tag.symbolName)
                    .font(.title2.weight(.semibold))
                    .frame(width: 56, height: 56)
                    .background(Color.tag(tag).opacity(0.16), in: Circle())
                    .foregroundStyle(Color.tag(tag))
                Text(tag.label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Behaviour

    private func load() {
        if let restrictedTo {
            // Whatever this session was handed, minus anything since deleted:
            // the list is fixed, so it cannot notice a file going away on its
            // own the way the derived queues do.
            queue = restrictedTo.filter {
                FileManager.default.fileExists(atPath: $0.url.path)
            }
        } else if let assignment {
            // Only photos belonging to this assignment's approaches.
            let wanted = Set(assignment.approaches.map(ApproachInventory.indexKey))
            queue = app.reviewQueue(kind).filter { photo in
                guard let sighting = photo.sighting,
                      let key = app.approachKey(for: sighting)
                else { return false }
                return wanted.contains(ApproachInventory.indexKey(key))
            }
        } else {
            queue = app.reviewQueue(kind)
        }
        index = 0
    }

    private enum Direction { case right, left, up, down }

    /// Which way a drag is pointing, or nil while it is too small to mean
    /// anything.
    private func direction(of translation: CGSize) -> Direction? {
        // While no vertical gesture is bound this is the width-only test the
        // screen has always used, so a diagonal flick cannot start behaving
        // differently for someone who never configured one.
        guard usesVerticalGestures else {
            if translation.width > 0 { return .right }
            if translation.width < 0 { return .left }
            return nil
        }

        if abs(translation.width) >= abs(translation.height) {
            if translation.width > 0 { return .right }
            if translation.width < 0 { return .left }
        } else {
            if translation.height < 0 { return .up }
            if translation.height > 0 { return .down }
        }
        return nil
    }

    private func binding(for direction: Direction) -> TagID? {
        switch direction {
        case .right: scheme.swipeRight
        case .left: scheme.swipeLeft
        case .up: scheme.swipeUp
        case .down: scheme.swipeDown
        }
    }

    private func ended(_ translation: CGSize) {
        guard let direction = direction(of: translation) else {
            withAnimation(.snappy) { drag = .zero }
            return
        }

        let travel = direction == .up || direction == .down
            ? abs(translation.height)
            : abs(translation.width)

        // Far enough, and pointing at something: commit. Otherwise spring back —
        // which is also what an unbound direction does, because `commit` treats a
        // nil tag as "no decision".
        guard travel > commitDistance else {
            withAnimation(.snappy) { drag = .zero }
            return
        }

        switch direction {
        case .right: commit(scheme.swipeRight, exiting: Exit.right)
        case .left: commit(scheme.swipeLeft, exiting: Exit.left)
        case .up: commit(scheme.swipeUp, exiting: Exit.up)
        case .down: commit(scheme.swipeDown, exiting: Exit.down)
        }
    }

    /// Apply a tag and advance. A nil tag is a bound-to-nothing gesture: the
    /// card returns and nothing is written.
    private func commit(_ tagID: TagID?, exiting offset: CGSize) {
        guard index < queue.count else { return }
        guard let tagID else {
            withAnimation(.snappy) { drag = .zero }
            return
        }
        let image = queue[index]

        withAnimation(.snappy(duration: 0.25)) {
            drag = offset
        }

        if let observation = app.tag(
            image, as: tagID, assignmentID: assignment?.id
        ) {
            undoStack.append(.tagged(observation))
        }
        reviewedCount += 1

        // Let the card leave before the next one takes its place.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            drag = .zero
            isZoomed = false
            index += 1
            if index >= queue.count { queue = []; index = 0 }
        }
    }

    /// Throw the photo on top away, in one tap and with no dialog.
    ///
    /// The card leaves downwards like a tag reached by button, and the next
    /// photo takes its place rather than the stack advancing — nothing was
    /// judged here, so nothing should count as reviewed.
    private func deleteCurrent() {
        guard index < queue.count else { return }
        let photo = queue[index]

        guard let data = app.deletePhoto(photo) else { return }
        undoStack.append(.deleted(photo: photo, data: data, at: index))

        withAnimation(.snappy(duration: 0.25)) { drag = Exit.down }

        // Let the card leave before the next one takes its place.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            drag = .zero
            isZoomed = false
            queue.remove(at: index)
            index = queue.isEmpty ? 0 : min(index, queue.count - 1)
        }
    }

    private func undo() {
        guard let last = undoStack.popLast() else { return }

        switch last {
        case .tagged(let observation):
            app.history.remove(observation)
            reviewedCount = max(0, reviewedCount - 1)

            if queue.isEmpty {
                load()
                index = max(0, queue.count - 1)
            } else {
                index = max(0, index - 1)
            }

        case .deleted(let photo, let data, let at):
            app.restorePhoto(photo, data: data)
            // Rebuilt rather than re-inserted: the queue is derived from what
            // is on disk, and the file being back is what puts the photo back.
            // A restricted session has no queue to rebuild from, so it says so
            // itself.
            load()
            index = min(at, max(0, queue.count - 1))
        }
    }
}

// MARK: - Card

/// One earlier verdict on the same approach, flattened for the review strip.
struct PriorVerdict: Identifiable, Hashable {
    let id: UUID
    /// Nil where the tag has since been deleted from the scheme — the check
    /// still happened, so it is shown rather than dropped.
    let tag: SSOSSKit.Tag?
    let date: Date
    /// A crew's report that they cleared it, rather than somebody's verdict on
    /// a photograph. Worth distinguishing: it explains a Clear with no picture
    /// behind it.
    let isFieldWork: Bool

    var label: String { tag?.label ?? "Unknown" }
}

struct ReviewCard: View {
    let image: TaggablePhoto
    let scheme: TagScheme
    /// What this approach was called before. Empty for the card behind, which
    /// nobody reads, and for kinds that have no approach history.
    var priors: [PriorVerdict] = []
    var onZoomChange: (Bool) -> Void = { _ in }

    /// "Swipe right for Clear, left for Obstructed." — built from whatever is
    /// actually bound, so an unbound direction is simply not mentioned rather
    /// than promised and then ignored.
    private var swipeHint: String? {
        let phrases = [
            ("right", scheme.swipeRight), ("left", scheme.swipeLeft),
            ("up", scheme.swipeUp), ("down", scheme.swipeDown)
        ].compactMap { direction, id -> String? in
            guard let tag = scheme.tag(for: id) else { return nil }
            return "\(direction) for \(tag.label)"
        }

        guard !phrases.isEmpty else { return nil }
        return "Swipe " + phrases.joined(separator: ", ") + "."
    }

    var body: some View {
        VStack(spacing: 0) {
            // Zoomable rather than a plain image: judging whether a signal head
            // is actually visible, or whether a sign face is faded, is not
            // something you can do at thumbnail size. Pinch, or double-tap.
            ZoomableImage(url: image.url, onZoomChange: onZoomChange)
                .frame(maxWidth: .infinity)
                .frame(height: 420)
                .clipShape(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 18, bottomLeadingRadius: 0,
                        bottomTrailingRadius: 0, topTrailingRadius: 18,
                        style: .continuous
                    )
                )

            VStack(alignment: .leading, spacing: 5) {
                Text(image.caption)
                    .font(.headline)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    // Each kind describes itself; the card does not need to know
                    // which one it is holding.
                    Label(image.detail, systemImage: image.kind.symbolName)
                        .lineLimit(1)
                    Spacer()
                    Text(image.observedAt.formatted(date: .abbreviated, time: .shortened))
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                historyStrip

                if let swipeHint {
                    Text(swipeHint)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
        }
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
    }

    /// What this approach was called before, newest first.
    ///
    /// The question a reviewer is actually answering is "is this the same as
    /// last time" — an approach obstructed on the last three passes is a
    /// different problem from one obstructed for the first time — and until now
    /// the only way to know was to leave the queue and open the junction.
    ///
    /// Deliberately one line and deliberately without a tap target: it is
    /// context for the decision, not another thing to do, and the card already
    /// owns every gesture on this screen.
    @ViewBuilder
    private var historyStrip: some View {
        if image.kind == .sightDistance {
            HStack(spacing: 8) {
                Text("Before")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)

                if priors.isEmpty {
                    Text("never checked")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                } else {
                    ForEach(priors) { prior in
                        HStack(spacing: 3) {
                            Circle()
                                .fill(Color.tag(prior.tag))
                                .frame(width: 6, height: 6)
                            if prior.isFieldWork {
                                Image(systemName: "scissors")
                                    .font(.system(size: 7, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                            Text(Self.shortDate(prior.date))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.top, 3)
        }
    }

    /// "11 Aug", with the year only when it is not this one — a survey run over
    /// a season is all one year, and printing it four times says nothing.
    static func shortDate(_ date: Date) -> String {
        let calendar = Calendar.current
        let sameYear = calendar.component(.year, from: date)
            == calendar.component(.year, from: Date())
        return sameYear
            ? date.formatted(.dateTime.day().month(.abbreviated))
            : date.formatted(.dateTime.day().month(.abbreviated).year(.twoDigits))
    }
}
