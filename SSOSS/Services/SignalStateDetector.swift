//
//  SignalStateDetector.swift
//  SSOSS
//

import CoreVideo
import Foundation
import ImageIO
import SSOSSKit

/// What a detector made of one frame.
struct SignalReading: Sendable, Hashable {
    var state: SignalState
    /// 0-1. How far the winning colour stood out from everything else in the
    /// box, not how likely it is to be the right head.
    var confidence: Double
    /// How many separate colour candidates were in the box.
    ///
    /// More than one usually means the through head and a turn arrow were both
    /// in shot showing different things, and the reading is a choice between
    /// them rather than an observation of one. Carried onto the logged row so
    /// those can be filtered out later instead of quietly believed.
    var candidates: Int

    static let none = SignalReading(state: .unknown, confidence: 0, candidates: 0)
}

/// Names the colour of a signal head inside a predicted region of a frame.
///
/// A protocol with one implementation today, and that is the point. Finding the
/// head is already solved by geometry — `SignalProjection` says where it is — so
/// what is left is naming a colour inside a small box, and there is more than
/// one reasonable way to do that. A Core ML detector conforming to this replaces
/// the shipped one without anything above it changing.
protocol SignalStateDetector: Sendable {
    /// - Parameter region: normalised into the image, origin top-left, already
    ///   clamped to the frame by `SignalProjection`.
    func read(
        _ buffer: CVPixelBuffer,
        region: NormalisedRect,
        orientation: CGImagePropertyOrientation
    ) -> SignalReading
}

/// Names the colour by looking for a bright, saturated blob.
///
/// Deliberately unclever. Everything hard about spotting a traffic light in a
/// street scene — telling it from a brake light, a shop sign, the sun — is
/// already handled by only ever looking inside the box geometry predicted. What
/// remains is: of the pixels in this small region, are enough of them bright and
/// saturated, and what hue are they.
///
/// Works in daylight. Degrades at night, into low sun and through rain, which is
/// what `confidence` is for and why a controller-log comparison is the only real
/// proof of any of it.
struct ColourBlobDetector: SignalStateDetector {

    struct Tuning: Sendable, Hashable {
        /// How bright a pixel must be to be part of a lit lamp, 0-1.
        var minimumBrightness: Double
        /// How saturated. A lit signal lamp is one of the most saturated things
        /// in a street scene; grey sky and tarmac are not.
        var minimumSaturation: Double
        /// How many qualifying pixels a colour needs before it is a lamp rather
        /// than a few stray pixels of noise.
        var minimumPixels: Int
        /// How far ahead of the runner-up the winner must be to be worth
        /// reporting at full confidence.
        var dominanceRatio: Double

        init(
            minimumBrightness: Double = 0.55,
            minimumSaturation: Double = 0.45,
            minimumPixels: Int = 12,
            dominanceRatio: Double = 2.0
        ) {
            self.minimumBrightness = minimumBrightness
            self.minimumSaturation = minimumSaturation
            self.minimumPixels = minimumPixels
            self.dominanceRatio = dominanceRatio
        }

        static let `default` = Tuning()
    }

    var tuning: Tuning = .default

    func read(
        _ buffer: CVPixelBuffer,
        region: NormalisedRect,
        orientation: CGImagePropertyOrientation
    ) -> SignalReading {
        guard !region.isEmpty else { return .none }

        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return .none }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        guard width > 0, height > 0 else { return .none }

        // The region is expressed in the upright image the projection reasoned
        // about; the buffer is however the sensor delivered it. Mapping the box
        // is far cheaper than rotating the pixels.
        let box = Self.map(region, orientation: orientation)

        let left = max(0, Int(box.x * Double(width)))
        let top = max(0, Int(box.y * Double(height)))
        let right = min(width, Int((box.x + box.width) * Double(width)))
        let bottom = min(height, Int((box.y + box.height) * Double(height)))
        guard right > left, bottom > top else { return .none }

        var counts: [SignalState: Int] = [.red: 0, .yellow: 0, .green: 0]
        var strength: [SignalState: Double] = [.red: 0, .yellow: 0, .green: 0]

        // Every pixel in the box, which is a hundredth of the frame or so. A
        // stride would be faster and is the first thing to try if this ever
        // shows up in a trace.
        for y in top..<bottom {
            let row = base.advanced(by: y * bytesPerRow)
                .assumingMemoryBound(to: UInt8.self)
            for x in left..<right {
                let pixel = row.advanced(by: x * 4)
                // 32BGRA, as the output was configured to deliver.
                let blue = Double(pixel[0]) / 255
                let green = Double(pixel[1]) / 255
                let red = Double(pixel[2]) / 255

                let maximum = max(red, green, blue)
                let minimum = min(red, green, blue)
                guard maximum >= tuning.minimumBrightness else { continue }

                let delta = maximum - minimum
                let saturation = maximum > 0 ? delta / maximum : 0
                guard saturation >= tuning.minimumSaturation, delta > 0 else { continue }

                guard let state = Self.classify(
                    red: red, green: green, blue: blue, maximum: maximum, delta: delta
                ) else { continue }

                counts[state, default: 0] += 1
                strength[state, default: 0] += saturation * maximum
            }
        }

        let found = counts.filter { $0.value >= tuning.minimumPixels }
        guard let winner = found.max(by: { $0.value < $1.value }) else {
            return SignalReading(state: .unknown, confidence: 0, candidates: 0)
        }

        let runnerUp = found.filter { $0.key != winner.key }
            .map(\.value).max() ?? 0
        // A clear win is one colour well ahead of the next. Two lamps of
        // similar size in the box is two heads, and the reading is a guess.
        let margin = runnerUp == 0
            ? 1.0
            : min(1.0, (Double(winner.value) / Double(runnerUp)) / tuning.dominanceRatio)

        return SignalReading(
            state: winner.key,
            confidence: margin,
            candidates: found.count
        )
    }

    /// Hue, bucketed into the three a signal can show.
    ///
    /// Amber and red are neighbours on the wheel and the boundary between them
    /// is the one that matters, because mistaking one for the other moves a
    /// phase change by seconds. Amber is taken to be genuinely yellow — a
    /// strong green component — rather than merely orange-ish red.
    static func classify(
        red: Double, green: Double, blue: Double, maximum: Double, delta: Double
    ) -> SignalState? {
        var hue: Double
        if maximum == red {
            hue = (green - blue) / delta
        } else if maximum == green {
            hue = 2 + (blue - red) / delta
        } else {
            hue = 4 + (red - green) / delta
        }
        hue *= 60
        if hue < 0 { hue += 360 }

        switch hue {
        case 0..<20, 340...360: return .red
        case 20..<70: return .yellow
        case 70..<175: return .green
        default: return nil          // cyan through magenta is not a signal lamp
        }
    }

    /// Move a box expressed in the upright image into the buffer's own frame.
    static func map(
        _ region: NormalisedRect, orientation: CGImagePropertyOrientation
    ) -> NormalisedRect {
        switch orientation {
        case .up:
            return region
        case .down:
            return NormalisedRect(
                x: 1 - region.x - region.width, y: 1 - region.y - region.height,
                width: region.width, height: region.height
            )
        case .right:
            // The upright image is the buffer turned a quarter clockwise.
            return NormalisedRect(
                x: 1 - region.y - region.height, y: region.x,
                width: region.height, height: region.width
            )
        case .left:
            return NormalisedRect(
                x: region.y, y: 1 - region.x - region.width,
                width: region.height, height: region.width
            )
        default:
            return region
        }
    }
}
