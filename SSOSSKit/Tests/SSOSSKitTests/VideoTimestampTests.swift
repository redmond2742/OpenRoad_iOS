//
//  VideoTimestampTests.swift
//  SSOSSKitTests
//
//  The text and placement of the stamp drawn into a drive's video.
//

import Testing
import Foundation
import CoreGraphics
@testable import SSOSSKit

@Suite("Video timestamp")
struct VideoTimestampTests {

    static let landscape = CGSize(width: 1920, height: 1080)
    static let portrait = CGSize(width: 1080, height: 1920)
    static let box = CGSize(width: 300, height: 40)

    @Test("Each corner sits inside its margins", arguments: [landscape, portrait])
    func corners(canvas: CGSize) {
        let margin = (min(canvas.width, canvas.height) * VideoTimestamp.marginFraction).rounded()
        let bounds = CGRect(origin: .zero, size: canvas)

        for corner in TimestampCorner.allCases {
            let rect = VideoTimestamp.placement(boxSize: Self.box, canvas: canvas, corner: corner)
            #expect(bounds.contains(rect))
            #expect(rect.size == Self.box)

            if corner.isLeft {
                #expect(rect.minX == margin)
            } else {
                #expect(rect.maxX == canvas.width - margin)
            }
            if corner.isTop {
                #expect(rect.minY == margin)
            } else {
                #expect(rect.maxY == canvas.height - margin)
            }
        }
    }

    @Test("Sizes grow in order and match across orientations")
    func sizes() {
        let heights = TimestampSize.allCases.map {
            VideoTimestamp.textHeight(for: $0, canvas: Self.landscape)
        }
        #expect(heights == heights.sorted())
        #expect(Set(heights).count == heights.count)

        for size in TimestampSize.allCases {
            #expect(
                VideoTimestamp.textHeight(for: size, canvas: Self.landscape)
                    == VideoTimestamp.textHeight(for: size, canvas: Self.portrait)
            )
        }
        // Small means small: under 3% of a 1080p frame's height.
        #expect(VideoTimestamp.textHeight(for: .small, canvas: Self.landscape) < 1080 * 0.03)
    }

    @Test("Text is fixed width and follows the time zone")
    func text() throws {
        let instant = Date(timeIntervalSince1970: 1_796_702_126)  // 2026-12-08 03:55:26 UTC
        let utc = try #require(TimeZone(identifier: "UTC"))
        let pacific = try #require(TimeZone(identifier: "America/Los_Angeles"))

        #expect(VideoTimestamp.text(for: instant, timeZone: utc) == "2026-12-08 03:55:26")
        #expect(VideoTimestamp.text(for: instant, timeZone: pacific) == "2026-12-07 19:55:26")

        let widths = (0..<48).map {
            VideoTimestamp.text(for: instant.addingTimeInterval(Double($0) * 3601), timeZone: utc).count
        }
        #expect(Set(widths) == [19])
    }

    @Test("A job keeps its time zone, and falls back when it is unknown")
    func jobTimeZone() throws {
        let style = VideoTimestampStyle(corner: .topLeft, size: .small)
        let job = VideoTimestampJob(
            style: style, timeZoneIdentifier: "Europe/London", replacesOriginal: true
        )
        #expect(job.timeZone.identifier == "Europe/London")

        let data = try JSONEncoder().encode(job)
        #expect(try JSONDecoder().decode(VideoTimestampJob.self, from: data) == job)

        let bogus = VideoTimestampJob(
            style: style, timeZoneIdentifier: "Not/AZone", replacesOriginal: false
        )
        #expect(bogus.timeZone == .current)
    }
}
