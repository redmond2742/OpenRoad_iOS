//
//  RecordingJournal.swift
//  SSOSS
//

import Foundation
import SSOSSKit

/// An append-only log of a drive, written while it happens.
///
/// The track and the motion samples used to live in memory until the moment
/// recording stopped, and `recording.json` was written at that moment too. So a
/// phone that ran out of battery or was killed by the system mid-drive lost the
/// track, the accelerometer data, and any record that the drive had happened at
/// all — the folder held one unfinalised video file and nothing to explain it.
///
/// This writes both streams to disk as they arrive and leaves a manifest behind
/// from the first second, so an interrupted drive is recoverable rather than
/// merely regrettable.
///
/// The format is deliberately the dumbest thing that works: newline-delimited
/// text, appended, never rewritten. A half-written final line is discarded on
/// read, which is the only corruption an append can produce.
final class RecordingJournal {

    private let trackURL: URL
    private let motionURL: URL
    private var trackHandle: FileHandle?
    private var motionHandle: FileHandle?

    /// Buffered so a 1 Hz GPS fix and 50 Hz motion do not mean a syscall each.
    /// Small enough that a crash costs a fraction of a second of data.
    private var trackBuffer = ""
    private var motionBuffer = ""
    private static let flushThreshold = 4_096

    init(directory: URL) {
        trackURL = directory.appendingPathComponent(Self.trackFileName)
        motionURL = directory.appendingPathComponent(Self.motionFileName)

        let manager = FileManager.default
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
        for url in [trackURL, motionURL] where !manager.fileExists(atPath: url.path) {
            manager.createFile(atPath: url.path, contents: nil)
        }
        trackHandle = try? FileHandle(forWritingTo: trackURL)
        motionHandle = try? FileHandle(forWritingTo: motionURL)
        try? trackHandle?.seekToEnd()
        try? motionHandle?.seekToEnd()
    }

    static let trackFileName = "track.live"
    static let motionFileName = "motion.live"

    // MARK: - Appending

    func append(_ point: TrackPoint) {
        trackBuffer += String(
            format: "%d,%.6f,%.7f,%.7f,%.3f\n",
            point.index, point.timestamp,
            point.point.latitude, point.point.longitude, point.speedMps
        )
        if trackBuffer.utf8.count >= Self.flushThreshold { flushTrack() }
    }

    func append(_ sample: MotionSample) {
        motionBuffer += sample.csvLine + "\n"
        if motionBuffer.utf8.count >= Self.flushThreshold { flushMotion() }
    }

    /// Push everything buffered to disk.
    ///
    /// Called when the app is about to go inactive as well as on a timer, since
    /// backgrounding is the most likely moment to be killed.
    func flush() {
        flushTrack()
        flushMotion()
    }

    private func flushTrack() {
        guard !trackBuffer.isEmpty, let handle = trackHandle else { return }
        try? handle.write(contentsOf: Data(trackBuffer.utf8))
        trackBuffer = ""
    }

    private func flushMotion() {
        guard !motionBuffer.isEmpty, let handle = motionHandle else { return }
        try? handle.write(contentsOf: Data(motionBuffer.utf8))
        motionBuffer = ""
    }

    func close() {
        flush()
        try? trackHandle?.close()
        try? motionHandle?.close()
        trackHandle = nil
        motionHandle = nil
    }

    deinit { close() }

    // MARK: - Recovery

    /// Read back a journal left by an interrupted drive.
    ///
    /// A trailing partial line is dropped: an append can be cut mid-write, and a
    /// half-written coordinate is the one thing this format can produce that is
    /// not valid.
    static func recoverTrack(from directory: URL) -> [TrackPoint] {
        let url = directory.appendingPathComponent(trackFileName)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }

        return text.split(separator: "\n", omittingEmptySubsequences: true)
            .compactMap { line in
                let fields = line.split(separator: ",")
                guard fields.count == 5,
                      let index = Int(fields[0]),
                      let timestamp = Double(fields[1]),
                      let latitude = Double(fields[2]),
                      let longitude = Double(fields[3]),
                      let speed = Double(fields[4])
                else { return nil }
                return TrackPoint(
                    index: index,
                    timestamp: timestamp,
                    point: GeoPoint(latitude: latitude, longitude: longitude),
                    speedMps: speed
                )
            }
    }

    static func recoverMotion(from directory: URL) -> [MotionSample] {
        let url = directory.appendingPathComponent(motionFileName)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }

        // A journal is recovered precisely because the app died mid-write, so
        // the last line is often torn. `init?(csvLine:)` drops it.
        return text.split(separator: "\n", omittingEmptySubsequences: true)
            .compactMap(MotionSample.init(csvLine:))
    }

    /// Remove the journal once the real `track.gpx` and `motion.csv` exist.
    static func discard(in directory: URL) {
        for name in [trackFileName, motionFileName] {
            try? FileManager.default.removeItem(
                at: directory.appendingPathComponent(name)
            )
        }
    }

    static func exists(in directory: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: directory.appendingPathComponent(trackFileName).path
        )
    }
}
