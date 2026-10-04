//
//  TapMarkRecorder.swift
//  SSOSS
//

import Foundation
import SSOSSKit

/// Collects the taps made during one drive and writes them as they happen.
///
/// Appended rather than held and saved at the end, for the reason
/// `RecordingJournal` exists: a drive that ends by running out of battery should
/// not also lose the twenty poles somebody marked on the way. Each mark is on
/// disk within a line of being made.
///
/// The file is `taps.csv` in the drive's own folder, and it is the deliverable
/// rather than a journal — nothing later rewrites or discards it.
@MainActor
final class TapMarkRecorder: ObservableObject {

    /// This drive's marks, newest last. Published so the Record screen can count
    /// them without reading the file back.
    @Published private(set) var marks: [TapMark] = []

    private var handle: FileHandle?
    private let fileManager = FileManager.default

    static let fileName = "taps.csv"

    /// The drive being recorded, stamped onto every mark so the offsets in the
    /// file say which video they are offsets into.
    private var recordingID: UUID?

    var isRecording: Bool { handle != nil }
    var count: Int { marks.count }

    // MARK: - Control

    func start(recordingID: UUID, in directory: URL) {
        stop()
        marks = []
        self.recordingID = recordingID

        let url = directory.appendingPathComponent(Self.fileName)
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        // A fresh file per drive. Re-recording into a folder that already had
        // marks would interleave two drives' numbering in one list.
        try? fileManager.removeItem(at: url)
        fileManager.createFile(
            atPath: url.path, contents: Data((TapMark.csvHeader + "\n").utf8)
        )

        handle = try? FileHandle(forWritingTo: url)
        try? handle?.seekToEnd()
    }

    func stop() {
        try? handle?.close()
        handle = nil
        recordingID = nil
    }

    /// Record one tap.
    ///
    /// Returns the mark so the caller can flash and count, and nil when there is
    /// no position to attach it to — a mark without a coordinate is not a
    /// finding, it is a timestamp, and writing one would put a row in the file
    /// that no map could ever place.
    @discardableResult
    func mark(
        at point: GeoPoint?,
        courseDegrees: Double?,
        videoStart: Date? = nil,
        now: Date = Date()
    ) -> TapMark? {
        guard isRecording, let point else { return nil }

        // The moment does two jobs: it makes the id unique — two taps a second
        // apart at the same kerb are different marks — and, against the first
        // frame's wall clock, it says where in the footage to seek.
        let mark = TapMark(
            index: marks.count + 1,
            timestamp: now.timeIntervalSince1970,
            point: point,
            courseDegrees: courseDegrees,
            videoOffset: videoStart.map { now.timeIntervalSince($0) },
            recordingID: recordingID
        )

        marks.append(mark)
        // Unbuffered: a tap is a rare event, one line is a few dozen bytes, and
        // the whole point is that it survives whatever happens next.
        if let data = (mark.csvLine + "\n").data(using: .utf8) {
            try? handle?.write(contentsOf: data)
        }
        return mark
    }

    /// Undo the last one.
    ///
    /// Rewrites the file rather than truncating it, because a line's length in
    /// bytes is not fixed and seeking backwards by a guess would corrupt it.
    /// A drive's marks number in the tens, so rewriting is cheap.
    @discardableResult
    func undoLast(in directory: URL) -> TapMark? {
        guard !marks.isEmpty else { return nil }
        let removed = marks.removeLast()

        let url = directory.appendingPathComponent(Self.fileName)
        var text = TapMark.csvHeader + "\n"
        for mark in marks { text += mark.csvLine + "\n" }

        try? handle?.close()
        try? text.write(to: url, atomically: true, encoding: .utf8)
        handle = try? FileHandle(forWritingTo: url)
        try? handle?.seekToEnd()

        return removed
    }

    // MARK: - Reading

    static func marks(in directory: URL) -> [TapMark] {
        let url = directory.appendingPathComponent(fileName)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return TapMark.marks(inCSV: text)
    }

    static func exists(in directory: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: directory.appendingPathComponent(fileName).path
        )
    }
}
