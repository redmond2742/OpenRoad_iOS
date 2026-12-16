//
//  VideoJoinTests.swift
//  SSOSSKitTests
//
//  Placing the pieces of a drive filmed either side of a locked screen.
//

import Testing
import Foundation
@testable import SSOSSKit

@Suite("Video join")
struct VideoJoinTests {

    static let zero = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("A piece goes where its first frame was filmed, keeping the gap")
    func keepsGap() {
        let offsets = VideoJoin.offsets(
            starts: [Self.zero, Self.zero.addingTimeInterval(95)],
            durations: [60, 30],
            timelineStart: Self.zero
        )
        #expect(offsets == [0, 95])

        let gaps = VideoJoin.gaps(offsets: offsets, durations: [60, 30])
        #expect(gaps.count == 1)
        #expect(gaps.first?.start == 60)
        #expect(gaps.first?.end == 95)
    }

    @Test("An overlapping piece is moved to follow the one before")
    func noOverlap() {
        let offsets = VideoJoin.offsets(
            starts: [Self.zero, Self.zero.addingTimeInterval(59.98)],
            durations: [60, 10],
            timelineStart: Self.zero
        )
        #expect(offsets == [0, 60])
        #expect(VideoJoin.gaps(offsets: offsets, durations: [60, 10]).isEmpty)
    }

    @Test("A missing first piece leaves a gap at the start, not a shifted timeline")
    func leadingGap() {
        let offsets = VideoJoin.offsets(
            starts: [Self.zero.addingTimeInterval(40)],
            durations: [20],
            timelineStart: Self.zero
        )
        #expect(offsets == [40])
        let gaps = VideoJoin.gaps(offsets: offsets, durations: [20])
        #expect(gaps.count == 1)
        #expect(gaps.first?.start == 0)
        #expect(gaps.first?.end == 40)
    }

    @Test("Several locks give several gaps, in order")
    func severalGaps() {
        let starts = [0.0, 100, 250].map { Self.zero.addingTimeInterval($0) }
        let durations = [80.0, 100, 10]
        let offsets = VideoJoin.offsets(
            starts: starts, durations: durations, timelineStart: Self.zero
        )
        #expect(offsets == [0, 100, 250])
        let gaps = VideoJoin.gaps(offsets: offsets, durations: durations)
        #expect(gaps.map(\.start) == [80, 200])
        #expect(gaps.map(\.end) == [100, 250])
    }

    @Test("Part files are numbered from 2")
    func partNames() {
        #expect(VideoJoin.partFileName(0) == "video-part2.mov")
        #expect(VideoJoin.partFileName(3) == "video-part5.mov")
    }

    @Test("A part round-trips through JSON")
    func coding() throws {
        let part = VideoPart(fileName: "video-part2.mov", startedAt: Self.zero)
        let data = try JSONEncoder().encode(part)
        #expect(try JSONDecoder().decode(VideoPart.self, from: data) == part)
    }
}
