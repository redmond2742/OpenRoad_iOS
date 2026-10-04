//
//  ObservationStore.swift
//  SSOSS
//

import Foundation
import SSOSSKit

/// The durable record of what has been seen at each approach.
///
/// This is the part of the app that has to outlive everything else. Photos get
/// deleted to reclaim space and recordings get tidied away, but the finding —
/// this approach was obstructed on this date — is the thing an agency accumulates
/// value in. So observations live here, in Application Support, and nothing in
/// `RecordingStore` can reach them.
@MainActor
final class ObservationStore: ObservableObject {

    @Published private(set) var observations: [Observation] = []
    @Published private(set) var assignments: [Assignment] = []

    private let fileManager = FileManager.default
    private let directory: URL

    /// Observations indexed the same way `ApproachKey.matches` compares, so a
    /// lookup and a comparison never disagree.
    private var index: [String: [Observation]] = [:]

    /// Photos whose reminder to tag has been waved off, keyed the same way.
    ///
    /// Not a tag and not a finding — it says only "stop asking me about this
    /// one". The photo stays in its gallery, keeps its place in the export and
    /// can still be tagged by opening it; it simply no longer counts towards
    /// the banner or the badge. Re-processing the drive clears it, because a
    /// re-run writes new photos and the question is genuinely open again.
    @Published private(set) var dismissedPhotos: Set<String> = []

    /// The observation against each photo, keyed by recording and file name.
    ///
    /// The Process tab asks "what tag does this photo carry" once per thumbnail
    /// per render. As a scan of `observations` that is a drive's photos times a
    /// season's findings on every frame — the single most expensive thing the
    /// gallery did. As a dictionary it is a hash lookup.
    private var byPhoto: [String: Observation] = [:]

    private static func photoKey(_ recordingID: UUID, _ fileName: String) -> String {
        "\(recordingID.uuidString)/\(fileName)"
    }

    init(directory: URL? = nil) {
        self.directory = directory ?? Self.defaultDirectory
        try? fileManager.createDirectory(at: self.directory, withIntermediateDirectories: true)
        load()
    }

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    private var observationsURL: URL {
        directory.appendingPathComponent("observations.json")
    }

    private var assignmentsURL: URL {
        directory.appendingPathComponent("assignments.json")
    }

    private var dismissalsURL: URL {
        directory.appendingPathComponent("dismissed-photos.json")
    }

    // MARK: - Reading

    func history(for key: ApproachKey) -> [Observation] {
        // Every form the key can be filed under, deduplicated: an observation
        // carrying both identifiers sits in two buckets.
        var seen = Set<UUID>()
        return ApproachInventory.indexKeys(key)
            .flatMap { index[$0] ?? [] }
            .filter { seen.insert($0.id).inserted }
            .sorted { $0.observedAt > $1.observedAt }
    }

    func latestStatus(for key: ApproachKey) -> TagID? {
        history(for: key).first?.status
    }

    /// True when this exact photo has already been classified.
    func hasReviewed(recordingID: UUID, imageFileName: String) -> Bool {
        byPhoto[Self.photoKey(recordingID, imageFileName)] != nil
    }

    /// True when this photo's reminder has been waved off.
    func isDismissed(recordingID: UUID, imageFileName: String) -> Bool {
        dismissedPhotos.contains(Self.photoKey(recordingID, imageFileName))
    }

    var reviewedCount: Int { observations.count }

    func observations(inAssignment id: UUID) -> [Observation] {
        observations.filter { $0.assignmentID == id }
    }

    // MARK: - Writing

    func record(_ observation: Observation) {
        observations.append(observation)
        if let recordingID = observation.recordingID,
           let fileName = observation.imageFileName {
            // First write wins, matching the scan this replaced: it returned
            // the earliest match in `observations`.
            let key = Self.photoKey(recordingID, fileName)
            if byPhoto[key] == nil { byPhoto[key] = observation }
        }

        // Only approach observations are indexed or close out an assignment.
        // A pavement photo has no approach at all, and an assignment is a list
        // of approaches to go and look at.
        if let approach = observation.approach, observation.kind == .sightDistance {
            for key in ApproachInventory.indexKeys(approach) {
                index[key, default: []].append(observation)
            }

            // Close out the approach on any assignment that asked for it.
            for offset in assignments.indices
            where assignments[offset].contains(approach) {
                assignments[offset].markComplete(approach)
            }
        }

        save()
    }

    /// Correct a classification.
    ///
    /// Amends the existing record rather than adding a second one: it is the
    /// same photo of the same moment, so the approach should still read as one
    /// check, and its obstruction rate — which feeds the priority ranking —
    /// should reflect the corrected answer rather than the average of a mistake
    /// and its fix.
    @discardableResult
    func amend(_ observation: Observation, to status: TagID) -> Observation? {
        guard let offset = observations.firstIndex(where: { $0.id == observation.id }),
              observations[offset].status != status
        else { return nil }

        let corrected = observations[offset].amended(to: status)
        observations[offset] = corrected
        if let recordingID = corrected.recordingID, let fileName = corrected.imageFileName {
            let key = Self.photoKey(recordingID, fileName)
            if byPhoto[key]?.id == corrected.id { byPhoto[key] = corrected }
        }

        if let approach = corrected.approach {
            for key in ApproachInventory.indexKeys(approach) {
                if let position = index[key]?.firstIndex(where: { $0.id == corrected.id }) {
                    index[key]?[position] = corrected
                }
            }
        }

        save()
        return corrected
    }

    /// The classification of a particular photo, if it has one.
    func observation(recordingID: UUID, imageFileName: String) -> Observation? {
        byPhoto[Self.photoKey(recordingID, imageFileName)]
    }

    /// Undo a classification made moments ago in the reviewer.
    func remove(_ observation: Observation) {
        observations.removeAll { $0.id == observation.id }
        if let recordingID = observation.recordingID,
           let fileName = observation.imageFileName {
            let key = Self.photoKey(recordingID, fileName)
            if byPhoto[key]?.id == observation.id {
                // Another observation of the same photo may be behind it.
                byPhoto[key] = observations.first {
                    $0.recordingID == recordingID && $0.imageFileName == fileName
                }
            }
        }

        guard let approach = observation.approach else {
            // Nothing indexed it and no assignment tracked it, so removing the
            // record is the whole job.
            save()
            return
        }

        for key in ApproachInventory.indexKeys(approach) {
            index[key]?.removeAll { $0.id == observation.id }
        }

        // The approach may no longer be complete on its assignment.
        if let assignmentID = observation.assignmentID,
           let offset = assignments.firstIndex(where: { $0.id == assignmentID }),
           !observations.contains(where: {
               $0.assignmentID == assignmentID
                   && ($0.approach?.matches(approach) ?? false)
           }) {
            assignments[offset].completedApproaches = assignments[offset]
                .completedApproaches
                .filter { !$0.matches(approach) }
        }

        save()
    }

    /// Wave off the reminder for a batch of photos at once.
    ///
    /// Taken in one write rather than one per photo: a gallery of four hundred
    /// frames is one decision, and saving four hundred times would publish four
    /// hundred changes for every view watching this store to redraw through.
    func dismiss(_ photos: [(recordingID: UUID, fileName: String)]) {
        let keys = photos.map { Self.photoKey($0.recordingID, $0.fileName) }
        let updated = dismissedPhotos.union(keys)
        guard updated != dismissedPhotos else { return }
        dismissedPhotos = updated
        save()
    }

    /// Put one drive's photos back in the queue.
    ///
    /// Called when a drive is re-processed: the frames on disk are new ones, so
    /// a decision made about the old ones does not carry over.
    func clearDismissals(for recordingID: UUID) {
        let prefix = "\(recordingID.uuidString)/"
        let updated = dismissedPhotos.filter { !$0.hasPrefix(prefix) }
        guard updated != dismissedPhotos else { return }
        dismissedPhotos = updated
        save()
    }

    /// Put every dismissed photo back in the queue.
    func clearAllDismissals() {
        guard !dismissedPhotos.isEmpty else { return }
        dismissedPhotos = []
        save()
    }

    /// Remove every classification, leaving the photos themselves alone.
    ///
    /// The counterpart to tagging a wall of photos by mistake — a scheme edited
    /// after the fact, or a pass judged against the wrong tags. Assignments keep
    /// their approach lists in step, because an approach is only complete while
    /// an observation says so.
    func removeAllObservations() {
        guard !observations.isEmpty else { return }
        observations.removeAll()
        byPhoto.removeAll()
        for offset in assignments.indices {
            assignments[offset].completedApproaches = []
        }
        rebuildIndex()
        save()
    }

    // MARK: - Assignments

    func add(_ assignment: Assignment) {
        assignments.append(assignment)
        save()
    }

    func update(_ assignment: Assignment) {
        guard let offset = assignments.firstIndex(where: { $0.id == assignment.id }) else { return }
        assignments[offset] = assignment
        save()
    }

    func delete(_ assignment: Assignment) {
        assignments.removeAll { $0.id == assignment.id }
        save()
    }

    var openAssignments: [Assignment] {
        assignments.filter { !$0.isComplete }.sorted { $0.createdAt > $1.createdAt }
    }

    /// Approaches already covered by an open assignment, so a new one can skip
    /// them rather than sending two crews to the same corner.
    var claimedApproachKeys: Set<String> {
        Set(
            openAssignments
                .flatMap(\.remaining)
                .flatMap(ApproachInventory.indexKeys)
        )
    }

    // MARK: - Persistence

    private func load() {
        let decoder = SSOSSCoding.makeDecoder()

        if let data = try? Data(contentsOf: observationsURL),
           let decoded = try? decoder.decode([Observation].self, from: data) {
            observations = decoded
        }
        if let data = try? Data(contentsOf: assignmentsURL),
           let decoded = try? decoder.decode([Assignment].self, from: data) {
            assignments = decoded
        }
        if let data = try? Data(contentsOf: dismissalsURL),
           let decoded = try? decoder.decode([String].self, from: data) {
            dismissedPhotos = Set(decoded)
        }

        rebuildIndex()
    }

    private func rebuildIndex() {
        index = [:]
        byPhoto = [:]
        for observation in observations {
            guard let recordingID = observation.recordingID,
                  let fileName = observation.imageFileName
            else { continue }
            let key = Self.photoKey(recordingID, fileName)
            if byPhoto[key] == nil { byPhoto[key] = observation }
        }

        // Mirrors `record`: only sight-distance observations of a real approach
        // belong in the approach index.
        for observation in observations where observation.kind == .sightDistance {
            guard let approach = observation.approach else { continue }
            for key in ApproachInventory.indexKeys(approach) {
                index[key, default: []].append(observation)
            }
        }
    }

    private func save() {
        // ISO-8601 with milliseconds: readable, portable, and precise enough
        // that a reloaded observation is identical to the one written.
        let encoder = SSOSSCoding.makeEncoder()

        try? encoder.encode(observations).write(to: observationsURL, options: .atomic)
        try? encoder.encode(assignments).write(to: assignmentsURL, options: .atomic)
        // Sorted, so the file is a readable diff rather than a set in whatever
        // order it happened to hash.
        try? encoder.encode(dismissedPhotos.sorted()).write(to: dismissalsURL, options: .atomic)
    }

    /// Test seam: reload from disk to prove what actually persisted.
    func reload() {
        observations = []
        assignments = []
        dismissedPhotos = []
        load()
    }
}
