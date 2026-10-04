//
//  SignalProjection.swift
//  SSOSSKit
//

import Foundation

/// Where a signal head should appear in the camera image, and how sure we can
/// be that it is there at all.
public struct SignalSighting: Hashable, Sendable {
    public var distanceFeet: Double
    /// Signed: negative to the left of the bonnet, positive to the right.
    public var offAxisDegrees: Double
    /// Normalised into the image, origin top-left, 0-1 on both axes.
    ///
    /// Clamped to the image, so a head half off the edge yields the half that
    /// is on it rather than a rectangle hanging into nowhere.
    public var region: NormalisedRect
    /// False when the head is outside the lens, behind the vehicle, or so far
    /// off that a reading would be somebody else's signal.
    public var isInView: Bool

    public init(
        distanceFeet: Double, offAxisDegrees: Double,
        region: NormalisedRect, isInView: Bool
    ) {
        self.distanceFeet = distanceFeet
        self.offAxisDegrees = offAxisDegrees
        self.region = region
        self.isInView = isInView
    }
}

/// A rectangle in image space, 0-1 on both axes, origin top-left.
///
/// Its own type rather than `CGRect` so the kit stays free of CoreGraphics and
/// keeps building on macOS for the tests.
public struct NormalisedRect: Hashable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public static let zero = NormalisedRect(x: 0, y: 0, width: 0, height: 0)

    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }
    public var isEmpty: Bool { width <= 0 || height <= 0 }

    /// Trim to the image, keeping whatever part of it is actually visible.
    ///
    /// A rectangle wholly off the image comes back as `.zero` rather than as an
    /// empty one parked at its original origin: clamping only the far edges
    /// leaves the near ones outside 0-1, and a caller reading `x` off that gets
    /// a coordinate that is not in the picture.
    public func clampedToUnitSquare() -> NormalisedRect {
        let left = max(0, min(1, x))
        let top = max(0, min(1, y))
        let right = max(0, min(1, x + width))
        let bottom = max(0, min(1, y + height))
        guard right > left, bottom > top else { return .zero }
        return NormalisedRect(
            x: left, y: top, width: right - left, height: bottom - top
        )
    }
}

/// Works out where in the frame a known signal ought to be.
///
/// Finding a traffic light in a street scene is a hard problem. Finding one when
/// you already know its coordinate, your own position, which way you are
/// pointing and the lens's field of view is mostly arithmetic — and that is the
/// situation this app is always in. Predicting the box is what lets a very
/// ordinary colour test do the rest: brake lights, shop signs and the sun are
/// rejected because they are not where the signal is.
///
/// Everything here is pure. It never sees a pixel.
public enum SignalProjection {

    public struct Tuning: Hashable, Sendable {
        /// How high above the camera the head sits.
        ///
        /// A mast-arm head is typically 17-19 ft over the roadway and the phone
        /// is about 4 ft up, so the rise is a little over a storey. It is a
        /// guess, and it is the first thing to tune against real footage.
        public var headHeightFeet: Double
        /// How much slack to leave around the predicted point, as a fraction of
        /// the frame.
        ///
        /// Mount pitch, road grade and where on the mast arm the head hangs are
        /// all unknown. A box slightly too big costs a little discrimination; a
        /// box too small misses the head altogether and reports nothing.
        public var padding: Double
        /// Beyond this the head is a few pixels and the reading is noise.
        public var maximumDistanceFeet: Double
        /// Inside this the head is overhead and out of frame.
        public var minimumDistanceFeet: Double
        /// How far off the lens axis a head may sit and still be trusted. Kept
        /// inside the true field of view, because a head at the very edge is
        /// distorted and is often the cross street's.
        public var usableFOVFraction: Double

        public init(
            headHeightFeet: Double = 14,
            padding: Double = 0.10,
            maximumDistanceFeet: Double = 500,
            minimumDistanceFeet: Double = 40,
            usableFOVFraction: Double = 0.8
        ) {
            self.headHeightFeet = headHeightFeet
            self.padding = padding
            self.maximumDistanceFeet = maximumDistanceFeet
            self.minimumDistanceFeet = minimumDistanceFeet
            self.usableFOVFraction = usableFOVFraction
        }

        public static let `default` = Tuning()
    }

    /// Signed angle from `course` to `bearing`, in -180...180.
    ///
    /// `Geo.bearingDifference` answers "how far apart", which is all the
    /// sighting engine ever needed. A box has to know left from right.
    public static func signedBearingDifference(
        from course: Double, to bearing: Double
    ) -> Double {
        var delta = (bearing - course).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        return delta
    }

    /// Where the head should be, given where we are and where it is.
    ///
    /// - Parameters:
    ///   - horizontalFOVDegrees: from `AVCaptureDevice.activeFormat.videoFieldOfView`,
    ///     which reports the real lens rather than a guess.
    ///   - aspect: image width divided by height, for deriving the vertical field.
    public static func project(
        from position: GeoPoint,
        courseDegrees: Double,
        to signal: GeoPoint,
        horizontalFOVDegrees: Double,
        aspect: Double,
        tuning: Tuning = .default
    ) -> SignalSighting {
        let distance = position.distanceFeet(to: signal)
        let bearing = Geo.courseDegrees(
            position.latitude, position.longitude, signal.latitude, signal.longitude
        )
        let offAxis = signedBearingDifference(from: courseDegrees, to: bearing)

        // Anything at or past a right angle is beside or behind the vehicle,
        // and the pinhole model has nothing to say about it — `tan` runs away
        // at 90 degrees and changes sign past it, so a signal 170 degrees off
        // would otherwise project as though it were just off the bonnet.
        guard horizontalFOVDegrees > 0, aspect > 0, abs(offAxis) < 80 else {
            return SignalSighting(
                distanceFeet: distance, offAxisDegrees: offAxis,
                region: .zero, isInView: false
            )
        }

        // The vertical field follows from the horizontal one and the shape of
        // the image, through the focal length they share.
        let halfHorizontal = horizontalFOVDegrees / 2 * .pi / 180
        let halfVertical = atan(tan(halfHorizontal) / aspect)

        let usableHalfHorizontal = halfHorizontal * tuning.usableFOVFraction
        let offAxisRadians = offAxis * .pi / 180

        // Rise to the head, as an angle above the lens axis. The camera is
        // assumed level: a windscreen mount is roughly so, and the padding is
        // there to absorb the rest.
        let rise = distance > 0 ? atan(tuning.headHeightFeet / distance) : 0

        // Gnomonic projection — the pinhole model. Tangents rather than angles,
        // because a lens is flat and an angle is not.
        let x = 0.5 + tan(offAxisRadians) / (2 * tan(halfHorizontal))
        let y = 0.5 - tan(rise) / (2 * tan(halfVertical))

        let side = tuning.padding
        let region = NormalisedRect(
            x: x - side / 2, y: y - side / 2, width: side, height: side
        ).clampedToUnitSquare()

        let inView = abs(offAxisRadians) <= usableHalfHorizontal
            && distance <= tuning.maximumDistanceFeet
            && distance >= tuning.minimumDistanceFeet
            && !region.isEmpty

        return SignalSighting(
            distanceFeet: distance, offAxisDegrees: offAxis,
            region: region, isInView: inView
        )
    }
}
