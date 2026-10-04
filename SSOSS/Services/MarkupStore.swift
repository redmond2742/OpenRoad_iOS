//
//  MarkupStore.swift
//  SSOSS
//

import Foundation
import SSOSSKit

/// Where the shapes drawn on photographs are kept.
///
/// In Application Support beside `observations.json`, not under
/// `Recordings/<uuid>/`, and for the same reason: a person's annotation of a
/// photograph is work, and work should not be thrown away when a drive is
/// tidied up to reclaim the space its video was taking.
///
/// Nothing here touches an image file. Markup is data about a photograph, and
/// the photograph itself stays exactly as the processing pass cut it.
@MainActor
final class MarkupStore: ObservableObject {

    @Published private(set) var markups: [String: PhotoMarkup] = [:]

    private let fileManager = FileManager.default
    private let directory: URL

    init(directory: URL? = nil) {
        self.directory = directory ?? ObservationStore.defaultDirectory
        try? fileManager.createDirectory(at: self.directory, withIntermediateDirectories: true)
        load()
    }

    private var url: URL { directory.appendingPathComponent("markup.json") }

    // MARK: - Reading

    func markup(for photo: TaggablePhoto) -> PhotoMarkup? { markups[photo.id] }

    func annotations(for photo: TaggablePhoto) -> [MarkupAnnotation] {
        markups[photo.id]?.annotations ?? []
    }

    /// Anything at all added to this photo — shapes, a note, or both.
    func hasMarkup(_ photo: TaggablePhoto) -> Bool {
        !(markups[photo.id]?.isEmpty ?? true)
    }

    /// Only whether something was drawn on it.
    ///
    /// Kept apart from `hasMarkup` because the two have different consequences:
    /// shapes are burned into the exported image and declared in the manifest,
    /// while a note only changes the PDF page around the picture.
    func hasShapes(_ photo: TaggablePhoto) -> Bool {
        markups[photo.id]?.hasShapes ?? false
    }

    func note(for photo: TaggablePhoto) -> String? { markups[photo.id]?.note }

    func priority(for photo: TaggablePhoto) -> MarkupPriority {
        markups[photo.id]?.priority ?? .normal
    }

    /// Photos somebody has raised or lowered, for a count on the export screen.
    func count(of priority: MarkupPriority, in photos: [TaggablePhoto]) -> Int {
        photos.count { self.priority(for: $0) == priority }
    }

    var markedUpCount: Int { markups.count { !$0.value.isEmpty } }

    // MARK: - Writing

    /// Replace one photo's shapes wholesale.
    ///
    /// The editor holds the whole set while it is open and hands it back on the
    /// way out, so there is nothing to gain from add/remove/move here — and a
    /// single write is one publish for the screens watching this store.
    func set(_ annotations: [MarkupAnnotation], for photo: TaggablePhoto) {
        let kept = annotations.filter { !$0.isNegligible }
        // The note and the priority are carried across rather than replaced:
        // clearing every shape is not a decision to throw away what was written
        // about the picture, or how urgent somebody said it was.
        let existing = markups[photo.id]
        update(
            photo, annotations: kept,
            note: existing?.note, priority: existing?.priority ?? .normal
        )
    }

    func setNote(_ note: String?, for photo: TaggablePhoto) {
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = markups[photo.id]
        update(
            photo,
            annotations: existing?.annotations ?? [],
            note: (trimmed?.isEmpty ?? true) ? nil : trimmed,
            priority: existing?.priority ?? .normal
        )
    }

    func setPriority(_ priority: MarkupPriority, for photo: TaggablePhoto) {
        let existing = markups[photo.id]
        update(
            photo,
            annotations: existing?.annotations ?? [],
            note: existing?.note,
            priority: priority
        )
    }

    /// The one place a record is written, so an empty one is never left behind.
    private func update(
        _ photo: TaggablePhoto,
        annotations: [MarkupAnnotation],
        note: String?,
        priority: MarkupPriority
    ) {
        let markup = PhotoMarkup(
            photoID: photo.id, annotations: annotations, note: note, priority: priority
        )
        if markup.isEmpty {
            guard markups[photo.id] != nil else { return }
            markups[photo.id] = nil
        } else {
            markups[photo.id] = markup
        }
        save()
    }

    func clear(_ photo: TaggablePhoto) {
        guard markups[photo.id] != nil else { return }
        markups[photo.id] = nil
        save()
    }

    /// Drop every shape drawn on one drive's photos.
    ///
    /// Called when a drive is re-processed: the frames on disk are new ones cut
    /// from the same video, and a rectangle placed round a branch in the old
    /// frame is not a claim about the new one.
    func clearAll(for recordingID: UUID) {
        let prefix = "\(recordingID.uuidString)/"
        let remaining = markups.filter { !$0.key.hasPrefix(prefix) }
        guard remaining.count != markups.count else { return }
        markups = remaining
        save()
    }

    func clearEverything() {
        guard !markups.isEmpty else { return }
        markups = [:]
        save()
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? SSOSSCoding.makeDecoder().decode([PhotoMarkup].self, from: data)
        else { return }
        markups = Dictionary(uniqueKeysWithValues: decoded.map { ($0.photoID, $0) })
    }

    private func save() {
        // Sorted by key, so the file is a readable diff rather than a dictionary
        // in whatever order it happened to hash.
        let ordered = markups.values.sorted { $0.photoID < $1.photoID }
        try? SSOSSCoding.makeEncoder().encode(ordered).write(to: url, options: .atomic)
    }

    /// Test seam: reload from disk to prove what actually persisted.
    func reload() {
        markups = [:]
        load()
    }
}
