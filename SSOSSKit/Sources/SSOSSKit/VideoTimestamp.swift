//
//  VideoTimestamp.swift
//  SSOSSKit
//
//  The date and time drawn into a drive's video, and where it goes.
//
//  The camera never draws on frames. It writes the clean, fragmented movie it
//  always has, because that file survives a phone dying mid-drive. The stamp is
//  added afterwards, by re-encoding, and everything that decides what that
//  re-encode draws lives here so it can be tested without a camera.
//

import Foundation
import CoreGraphics

/// Which corner of the frame the stamp sits in.
public enum TimestampCorner: String, Codable, CaseIterable, Identifiable, Sendable {
    case topLeft, topRight, bottomLeft, bottomRight

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .topLeft: "Top left"
        case .topRight: "Top right"
        case .bottomLeft: "Bottom left"
        case .bottomRight: "Bottom right"
        }
    }

    var isTop: Bool { self == .topLeft || self == .topRight }
    var isLeft: Bool { self == .topLeft || self == .bottomLeft }
}

/// How big the stamp is drawn. All three are small: it is a record, not a
/// caption, and it should never cover what the drive was filmed to show.
public enum TimestampSize: String, Codable, CaseIterable, Identifiable, Sendable {
    case small, medium, large

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .small: "S"
        case .medium: "M"
        case .large: "L"
        }
    }

    /// Text height as a share of the frame's short side.
    ///
    /// Measured against the short side so a portrait and a landscape drive at
    /// the same resolution get the same size of text. On 1080p these are about
    /// 24, 32 and 43 pixels.
    public var heightFraction: CGFloat {
        switch self {
        case .small: 0.022
        case .medium: 0.030
        case .large: 0.040
        }
    }
}

public struct VideoTimestampStyle: Codable, Hashable, Sendable {
    public var corner: TimestampCorner
    public var size: TimestampSize

    public init(corner: TimestampCorner, size: TimestampSize) {
        self.corner = corner
        self.size = size
    }
}

/// One stamping pass still to run, frozen when it was asked for.
///
/// Frozen because the pass may run long after the request — the next launch,
/// if the phone ran short of space or the app was suspended — and a drive
/// should get the stamp it was promised, not whatever the settings say by
/// then. The time zone is kept for the same reason: a drive filmed in one
/// zone and stamped after a flight still reads in local time where it was
/// driven.
public struct VideoTimestampJob: Codable, Hashable, Sendable {
    public var style: VideoTimestampStyle
    public var timeZoneIdentifier: String
    /// True to overwrite the drive's own video; false to write a stamped copy
    /// beside it and leave the original untouched.
    public var replacesOriginal: Bool

    public init(style: VideoTimestampStyle, timeZoneIdentifier: String, replacesOriginal: Bool) {
        self.style = style
        self.timeZoneIdentifier = timeZoneIdentifier
        self.replacesOriginal = replacesOriginal
    }

    public var timeZone: TimeZone {
        TimeZone(identifier: timeZoneIdentifier) ?? .current
    }
}

public enum VideoTimestamp {

    /// `2026-12-08 14:03:27`.
    ///
    /// Fixed width, so the box behind it does not change size every second,
    /// and the same in every locale — a video handed to someone else should
    /// not be ambiguous about whether 03/04 is March or April.
    public static func text(for date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    /// Gap between the stamp and the frame's edges, as a share of the short
    /// side.
    public static let marginFraction: CGFloat = 0.025

    /// Where a box of `boxSize` goes on `canvas`, with a top-left origin.
    ///
    /// Top-left because that is how people and SwiftUI think about corners;
    /// Core Image's bottom-left origin is converted in the one place that
    /// needs it.
    public static func placement(
        boxSize: CGSize, canvas: CGSize, corner: TimestampCorner
    ) -> CGRect {
        let margin = (min(canvas.width, canvas.height) * marginFraction).rounded()
        let x = corner.isLeft ? margin : canvas.width - margin - boxSize.width
        let y = corner.isTop ? margin : canvas.height - margin - boxSize.height
        return CGRect(origin: CGPoint(x: x, y: y), size: boxSize)
    }

    /// Text height in pixels for a frame of `canvas`.
    public static func textHeight(for size: TimestampSize, canvas: CGSize) -> CGFloat {
        max((min(canvas.width, canvas.height) * size.heightFraction).rounded(), 8)
    }
}
