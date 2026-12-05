//
//  CorridorStore.swift
//  SSOSS
//
//  The corridors somebody has defined, kept between launches.
//
//  In Application Support rather than inside a recording, because a corridor
//  outlives any one drive — the whole point is that the same corridor reopens
//  over whichever drive you want to look at.
//

import Foundation
import SSOSSKit

@MainActor
final class CorridorStore: ObservableObject {

    @Published private(set) var corridors: [Corridor] = []

    private let fileManager = FileManager.default
    private let directory: URL

    init(directory: URL? = nil) {
        self.directory = directory ?? ObservationStore.defaultDirectory
        try? fileManager.createDirectory(
            at: self.directory, withIntermediateDirectories: true
        )
        load()
    }

    private var url: URL { directory.appendingPathComponent("corridors.json") }

    // MARK: - Reading

    func corridor(id: UUID) -> Corridor? {
        corridors.first { $0.id == id }
    }

    /// Corridors that touch a signal, for "what runs through here".
    func corridors(containingSignalID signalID: String) -> [Corridor] {
        corridors.filter { $0.signal(id: signalID) != nil }
    }

    // MARK: - Writing

    func add(_ corridor: Corridor) {
        corridors.append(corridor)
        sortInPlace()
        save()
    }

    func update(_ corridor: Corridor) {
        guard let index = corridors.firstIndex(where: { $0.id == corridor.id }) else {
            return add(corridor)
        }
        corridors[index] = corridor
        sortInPlace()
        save()
    }

    func remove(_ corridor: Corridor) {
        remove(ids: [corridor.id])
    }

    /// Batched, like `ReportStore.record`: deleting a selection one at a time
    /// would publish a change for every screen to redraw through, once per
    /// corridor.
    func remove(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let before = corridors.count
        corridors.removeAll { ids.contains($0.id) }
        guard corridors.count != before else { return }
        save()
    }

    /// Re-derive stations and centres against the loaded inventory.
    ///
    /// Called when sources change: a corridor holds cached geometry, and a
    /// re-imported feed can move a signal. Saves only if something actually
    /// moved, so an unrelated import does not rewrite the file.
    func restation(against specs: [IntersectionSpec]) {
        guard !corridors.isEmpty, !specs.isEmpty else { return }

        let updated = corridors.map { CorridorBuilder.restation($0, specs: specs) }
        guard updated != corridors else { return }
        corridors = updated
        save()
    }

    // MARK: - Persistence

    private func sortInPlace() {
        corridors.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func load() {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? SSOSSCoding.makeDecoder().decode([Corridor].self, from: data)
        else { return }
        corridors = decoded
        sortInPlace()
    }

    private func save() {
        try? SSOSSCoding.makeEncoder().encode(corridors).write(to: url, options: .atomic)
    }

    /// Test seam: reload from disk to prove what actually persisted.
    func reload() {
        corridors = []
        load()
    }
}
