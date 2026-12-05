//
//  TSDTransform.swift
//  SSOSSKit
//
//  Between the time space diagram's two worlds: seconds and feet on one side,
//  points on a screen on the other.
//
//  Lives in the kit, and talks in `Double` rather than `CGFloat`, so the
//  mapping can be tested without a simulator and without CoreGraphics. The
//  naming follows `DriveTimeline`'s `position(of:width:)` / `time(at:width:)`,
//  which is the same idea one dimension smaller.
//

import Foundation

public struct TSDTransform: Hashable, Sendable {

    /// Epoch second at the left edge.
    public var timeStart: TimeInterval
    /// Seconds across the full width.
    public var timeSpan: Double
    /// Station in feet at the *bottom* edge.
    public var stationStart: Double
    /// Feet across the full height.
    public var stationSpan: Double
    public var width: Double
    public var height: Double

    public init(
        timeStart: TimeInterval,
        timeSpan: Double,
        stationStart: Double,
        stationSpan: Double,
        width: Double,
        height: Double
    ) {
        self.timeStart = timeStart
        self.timeSpan = timeSpan
        self.stationStart = stationStart
        self.stationSpan = stationSpan
        self.width = width
        self.height = height
    }

    public var timeEnd: TimeInterval { timeStart + timeSpan }
    public var stationEnd: Double { stationStart + stationSpan }

    // MARK: - Forward

    public func x(ofTime time: TimeInterval) -> Double {
        guard timeSpan > 0 else { return 0 }
        return (time - timeStart) / timeSpan * width
    }

    /// Station increases *upward*, so the vehicle's trace slopes up and to the
    /// right and its gradient reads as speed. Screen y grows downward, hence
    /// the inversion here — the one place it happens, so no view has to think
    /// about it.
    public func y(ofStation feet: Double) -> Double {
        guard stationSpan > 0 else { return height }
        return height - (feet - stationStart) / stationSpan * height
    }

    public func clampedX(ofTime time: TimeInterval) -> Double {
        min(max(x(ofTime: time), 0), width)
    }

    public func clampedY(ofStation feet: Double) -> Double {
        min(max(y(ofStation: feet), 0), height)
    }

    // MARK: - Back

    public func time(atX x: Double) -> TimeInterval {
        guard width > 0 else { return timeStart }
        return timeStart + min(max(x / width, 0), 1) * timeSpan
    }

    public func station(atY y: Double) -> Double {
        guard height > 0 else { return stationStart }
        return stationStart + (1 - min(max(y / height, 0), 1)) * stationSpan
    }

    // MARK: - Visibility

    public func isVisible(time: TimeInterval) -> Bool {
        time >= timeStart && time <= timeEnd
    }

    /// Whether any part of `[from, to]` falls inside the window. Bands are
    /// clipped rather than dropped, so a band straddling an edge still draws.
    public func intersects(from: TimeInterval, to: TimeInterval) -> Bool {
        to >= timeStart && from <= timeEnd
    }

    // MARK: - Ticks

    /// A round number of seconds between gridlines, chosen so the labels stay
    /// readable at the current span rather than crowding.
    public var timeTickSeconds: Double {
        let candidates: [Double] = [5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600]
        // Aim for roughly one tick per 80 points of width.
        let target = timeSpan / max(width / 80, 1)
        return candidates.first { $0 >= target } ?? candidates.last!
    }

    /// Tick times inside the window, on the whole-minute grid where the
    /// spacing allows it — a tick at 12:03:00 reads better than one at
    /// 12:02:47.
    public func timeTicks() -> [TimeInterval] {
        let step = timeTickSeconds
        guard step > 0, timeSpan > 0 else { return [] }

        var first = (timeStart / step).rounded(.up) * step
        var result: [TimeInterval] = []
        // Bounded independently of the arithmetic, so a pathological span
        // cannot produce a runaway array.
        while first <= timeEnd, result.count < 200 {
            result.append(first)
            first += step
        }
        return result
    }
}
