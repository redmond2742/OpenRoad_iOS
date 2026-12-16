//
//  VideoJoin.swift
//  SSOSSKit
//
//  Where each piece of a drive's footage belongs on one timeline.
//
//  iOS takes the camera away from every app while the screen is locked, so a
//  drive during which the power button was pressed is filmed in pieces: the
//  movie up to the lock, then a new one from the moment the phone is unlocked.
//  Once the drive stops they are joined into the single video the rest of the
//  app expects — with the locked stretch left as a gap rather than closed up,
//  so that a moment *t* seconds after the first frame is still *t* seconds
//  into the movie. Close the gap and every sighting after it would be cut from
//  the wrong frame.
//

import Foundation

/// A further piece of a drive's footage, filmed after the camera was given
/// back.
///
/// The first piece is always the drive's own `video.mov`, starting at its
/// `videoStartWallClock`; these are the ones after it.
public struct VideoPart: Codable, Hashable, Sendable {
    /// The file's name inside the drive's folder.
    public var fileName: String
    /// The wall-clock instant of the piece's first frame.
    public var startedAt: Date

    public init(fileName: String, startedAt: Date) {
        self.fileName = fileName
        self.startedAt = startedAt
    }
}

public enum VideoJoin {

    /// Where each piece starts, in seconds after `timelineStart`.
    ///
    /// A piece goes where its first frame says it was filmed. The one
    /// exception is a piece that would overlap the one before — the two
    /// clocks behind these numbers are read a moment apart, so back-to-back
    /// pieces can disagree by a frame — which is moved just far enough to
    /// follow it. Pieces are never reordered and never overlap.
    ///
    /// - Parameters:
    ///   - starts: each piece's first frame, in filming order.
    ///   - durations: each piece's length in seconds, in the same order.
    ///   - timelineStart: the instant that is zero seconds into the movie.
    public static func offsets(
        starts: [Date], durations: [Double], timelineStart: Date
    ) -> [Double] {
        precondition(starts.count == durations.count)
        var offsets: [Double] = []
        var end = 0.0
        for (start, duration) in zip(starts, durations) {
            let offset = max(start.timeIntervalSince(timelineStart), end, 0)
            offsets.append(offset)
            end = offset + max(duration, 0)
        }
        return offsets
    }

    /// The stretches of the joined timeline with no footage, as
    /// `(start, end)` pairs in seconds.
    ///
    /// Gaps shorter than `tolerance` are left out: back-to-back pieces are a
    /// frame or so apart, and that is not a gap anybody needs to hear about.
    public static func gaps(
        offsets: [Double], durations: [Double], tolerance: Double = 0.1
    ) -> [(start: Double, end: Double)] {
        precondition(offsets.count == durations.count)
        var gaps: [(start: Double, end: Double)] = []
        var end = 0.0
        for (offset, duration) in zip(offsets, durations) {
            if offset - end > tolerance { gaps.append((end, offset)) }
            end = max(end, offset + max(duration, 0))
        }
        return gaps
    }

    /// The name the `index`th further piece is filmed to.
    ///
    /// Numbered from 2, because the first piece is `video.mov` itself.
    public static func partFileName(_ index: Int) -> String {
        "video-part\(index + 2).mov"
    }
}
