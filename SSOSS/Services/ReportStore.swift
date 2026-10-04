//
//  ReportStore.swift
//  SSOSS
//

import Foundation
import SSOSSKit

/// The record of what has been sent to somebody, and when.
///
/// In Application Support beside `observations.json`, and durable for the same
/// reason: a drive can be deleted to reclaim the phone, but "we told the city
/// about this corner on the 17th" is the kind of fact an agency is asked to
/// produce a year later.
///
/// Kept apart from the observation store rather than folded into it, because a
/// report is not a verdict. Writing it as one would make an obstructed approach
/// stop reading as obstructed the moment somebody emailed a PDF about it, which
/// is precisely backwards.
@MainActor
final class ReportStore: ObservableObject {

    @Published private(set) var reports: [ApproachReport] = []

    private let fileManager = FileManager.default
    private let directory: URL

    /// Indexed the same way `ApproachKey.matches` compares, so a lookup and a
    /// comparison never disagree.
    private var index: [String: [ApproachReport]] = [:]

    init(directory: URL? = nil) {
        self.directory = directory ?? ObservationStore.defaultDirectory
        try? fileManager.createDirectory(at: self.directory, withIntermediateDirectories: true)
        load()
    }

    private var url: URL { directory.appendingPathComponent("reports.json") }

    // MARK: - Reading

    func reports(for key: ApproachKey) -> [ApproachReport] {
        var seen = Set<UUID>()
        return ApproachInventory.indexKeys(key)
            .flatMap { index[$0] ?? [] }
            .filter { seen.insert($0.id).inserted }
            .sorted { $0.reportedAt > $1.reportedAt }
    }

    func lastReported(for key: ApproachKey) -> Date? {
        reports(for: key).first?.reportedAt
    }

    func hasBeenReported(_ key: ApproachKey) -> Bool {
        !reports(for: key).isEmpty
    }

    // MARK: - Writing

    /// Log that these approaches went out in one document.
    ///
    /// Written as a batch because that is what it is — one PDF, one date, one
    /// decision — and because saving per approach would publish a change for
    /// every screen watching this store to redraw through, forty times over.
    func record(
        _ approaches: [ApproachKey],
        statuses: [String: TagID] = [:],
        documentName: String?,
        at date: Date = Date()
    ) {
        guard !approaches.isEmpty else { return }

        let new = approaches.map { key in
            ApproachReport(
                approach: key,
                reportedAt: date,
                status: statuses[key.description],
                documentName: documentName
            )
        }

        reports.append(contentsOf: new)
        for report in new {
            for key in ApproachInventory.indexKeys(report.approach) {
                index[key, default: []].append(report)
            }
        }
        save()
    }

    /// Undo one entry — a document that was prepared and never actually sent.
    func remove(_ report: ApproachReport) {
        reports.removeAll { $0.id == report.id }
        for key in ApproachInventory.indexKeys(report.approach) {
            index[key]?.removeAll { $0.id == report.id }
        }
        save()
    }

    func removeAll() {
        guard !reports.isEmpty else { return }
        reports = []
        index = [:]
        save()
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? SSOSSCoding.makeDecoder()
                .decode([ApproachReport].self, from: data)
        else { return }
        reports = decoded
        rebuildIndex()
    }

    private func rebuildIndex() {
        index = [:]
        for report in reports {
            for key in ApproachInventory.indexKeys(report.approach) {
                index[key, default: []].append(report)
            }
        }
    }

    private func save() {
        try? SSOSSCoding.makeEncoder().encode(reports).write(to: url, options: .atomic)
    }

    /// Test seam: reload from disk to prove what actually persisted.
    func reload() {
        reports = []
        index = [:]
        load()
    }
}
