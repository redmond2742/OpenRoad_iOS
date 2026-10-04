//
//  SignalLogStore.swift
//  SSOSS
//

import Foundation
import SSOSSKit

/// The observed-phase logs, one file per intersection.
///
/// Deliberately not filed under the drive that produced the rows. A junction is
/// the thing being studied, and the question asked of this data — "what did
/// phase 2 actually do here" — spans every visit. So returning to a junction
/// appends to that junction's file, and every row carries the drive that saw it
/// so a row can still be traced back.
///
/// Lives in Application Support beside `observations.json` rather than under
/// `Recordings/`, for the same reason those do: it is the durable record, and
/// deleting a drive to reclaim space must not delete the findings it produced.
///
/// The write path is `RecordingJournal`'s: an open handle, a small buffer,
/// newline-delimited, appended and never rewritten. A half-written final line is
/// the only corruption an append can produce and `SignalStateSample.init?` drops
/// it on read.
@MainActor
final class SignalLogStore: ObservableObject {

    /// How many rows have been written this session, for the Record screen.
    @Published private(set) var rowsThisSession = 0

    private let root: URL
    private let fileManager = FileManager.default

    /// One open handle per junction seen this drive, closed when it ends.
    private var handles: [String: FileHandle] = [:]
    private var buffers: [String: String] = [:]

    /// Hoisted for the session. `ISO8601DateFormatter` is not `Sendable` and the
    /// house answer is one per date, which is right for a few hundred
    /// observations and wrong ten times a second.
    private let formatter = SSOSSCoding.makeFormatter()

    private static let flushThreshold = 4_096

    init(root: URL? = nil) {
        self.root = root ?? Self.defaultRoot
        try? fileManager.createDirectory(at: self.root, withIntermediateDirectories: true)
    }

    static var defaultRoot: URL {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        )[0]
        return support.appendingPathComponent("SignalLogs", isDirectory: true)
    }

    // MARK: - Paths

    /// A signal id is an agency string and can hold anything, including a
    /// slash — which would write a directory.
    func fileURL(forSignalID signalID: String) -> URL {
        let safe = signalID.components(
            separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters)
        ).joined(separator: "-")
        let name = safe.isEmpty ? "unknown" : safe
        return root.appendingPathComponent("signal-\(name).csv")
    }

    /// Every junction with a log on file.
    func loggedSignalIDs() -> [String] {
        let contents = (try? fileManager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil
        )) ?? []
        return contents
            .map(\.lastPathComponent)
            .filter { $0.hasPrefix("signal-") && $0.hasSuffix(".csv") }
            .map { String($0.dropFirst("signal-".count).dropLast(".csv".count)) }
            .sorted()
    }

    // MARK: - Writing

    func append(_ sample: SignalStateSample) {
        let key = sample.signalID
        if handles[key] == nil { open(key) }

        buffers[key, default: ""] += sample.csvLine(using: formatter) + "\n"
        rowsThisSession += 1

        if buffers[key]!.utf8.count >= Self.flushThreshold { flush(key) }
    }

    /// Push everything buffered to disk.
    ///
    /// Called when the app is about to go inactive as well as when a drive
    /// ends, since backgrounding is the most likely moment to be killed.
    func flush() {
        for key in buffers.keys { flush(key) }
    }

    func closeAll() {
        flush()
        for handle in handles.values { try? handle.close() }
        handles.removeAll()
        buffers.removeAll()
    }

    func beginSession() {
        rowsThisSession = 0
    }

    private func open(_ signalID: String) {
        let url = fileURL(forSignalID: signalID)
        let isNew = !fileManager.fileExists(atPath: url.path)
        if isNew {
            // The header goes in once, when the file is created. Unlike
            // `motion.csv` this is meant to be opened in a spreadsheet and laid
            // beside a controller's own export, so it says what its columns are.
            try? (SignalStateSample.csvHeader + "\n")
                .write(to: url, atomically: true, encoding: .utf8)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        try? handle.seekToEnd()
        handles[signalID] = handle
    }

    private func flush(_ signalID: String) {
        guard let text = buffers[signalID], !text.isEmpty,
              let handle = handles[signalID]
        else { return }
        try? handle.write(contentsOf: Data(text.utf8))
        buffers[signalID] = ""
    }

    // MARK: - Reading

    /// Every row logged for one junction, across every visit.
    func samples(forSignalID signalID: String) -> [SignalStateSample] {
        guard let text = try? String(
            contentsOf: fileURL(forSignalID: signalID), encoding: .utf8
        ) else { return [] }

        // The header and any torn final line come back nil and drop out.
        return text.split(separator: "\n").compactMap(SignalStateSample.init(csvLine:))
    }

    /// What that junction's signal actually did, as intervals.
    func intervals(forSignalID signalID: String) -> [PhaseInterval] {
        SignalStateAnalyzer.intervals(from: samples(forSignalID: signalID))
    }

    func delete(signalID: String) {
        if let handle = handles[signalID] { try? handle.close() }
        handles[signalID] = nil
        buffers[signalID] = nil
        try? fileManager.removeItem(at: fileURL(forSignalID: signalID))
    }
}
