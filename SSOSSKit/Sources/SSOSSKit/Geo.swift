//
//  Geo.swift
//  SSOSSKit
//
//  Ported from ssoss/core/geo.py.
//
//  The Python version reimplements geopy, gpxpy and geographiclib in plain
//  Python precisely so this port would be a transcription. Its tests pin those
//  implementations against the real libraries, and GeoTests here pins this
//  against the same reference values, so the three stay in agreement.
//
//  Distances are in feet, matching the rest of SSOSS.
//

import Foundation

public enum Geo {

    // MARK: - Constants

    /// WGS-84 semi-major axis, metres.
    public static let wgs84A = 6_378_137.0
    /// WGS-84 flattening.
    public static let wgs84F = 1 / 298.257223563
    /// WGS-84 semi-minor axis, metres.
    public static let wgs84B = wgs84A * (1 - wgs84F)

    /// The spherical radius the cheap candidate filter is built on. Matches
    /// `gpxpy.geo.EARTH_RADIUS`.
    public static let earthRadiusMeters = 6_378_137.0

    /// The international foot is defined as exactly 0.3048 m. Spelling it as
    /// the reciprocal rather than the rounded 3.28084 keeps distances in
    /// agreement with geopy to floating-point precision; the rounded form is
    /// off by 3.2e-8 relative, which is small but shows up as a constant bias
    /// across every distance in the app.
    public static let metersToFeet = 1 / 0.3048
    public static let feetPerMile = 5280.0

    public static let msToMph = 2.23694
    public static let ftpsToMph = 0.681818
    public static let mphToFtps = 1 / ftpsToMph
    public static let msToFtps = msToMph * mphToFtps

    // MARK: - Distance

    /// Great-circle distance in feet on a sphere of `earthRadiusMeters`.
    ///
    /// Cheap and approximate: used to narrow the field of candidate objects
    /// before the exact distance is computed.
    public static func haversineFeet(
        _ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double
    ) -> Double {
        let phi1 = lat1 * .pi / 180
        let phi2 = lat2 * .pi / 180
        let dPhi = phi2 - phi1
        let dLambda = (lon2 - lon1) * .pi / 180

        let a = sin(dPhi / 2) * sin(dPhi / 2)
            + cos(phi1) * cos(phi2) * sin(dLambda / 2) * sin(dLambda / 2)
        return 2 * earthRadiusMeters * asin(sqrt(a)) * metersToFeet
    }

    /// Distance in metres on the WGS-84 ellipsoid, by Vincenty's inverse method.
    ///
    /// Stands in for `geopy.distance.distance(...).m`. geopy uses Karney's
    /// method; over the distances SSOSS works with the two agree far below the
    /// precision of consumer GPS.
    ///
    /// Vincenty does not converge for near-antipodal points. Rather than fail,
    /// those fall back to the haversine value — irrelevant for road geometry,
    /// but it keeps the function total.
    public static func geodesicMeters(
        _ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double
    ) -> Double {
        if lat1 == lat2 && lon1 == lon2 { return 0 }

        let phi1 = lat1 * .pi / 180
        let phi2 = lat2 * .pi / 180
        let ll = (lon2 - lon1) * .pi / 180

        let u1 = atan((1 - wgs84F) * tan(phi1))
        let u2 = atan((1 - wgs84F) * tan(phi2))
        let sinU1 = sin(u1), cosU1 = cos(u1)
        let sinU2 = sin(u2), cosU2 = cos(u2)

        var lambda = ll
        var sinSigma = 0.0, cosSigma = 0.0, sigma = 0.0
        var cosSqAlpha = 0.0, cos2SigmaM = 0.0
        var converged = false

        for _ in 0..<200 {
            let sinLambda = sin(lambda), cosLambda = cos(lambda)
            let term1 = cosU2 * sinLambda
            let term2 = cosU1 * sinU2 - sinU1 * cosU2 * cosLambda
            sinSigma = sqrt(term1 * term1 + term2 * term2)
            if sinSigma == 0 { return 0 }  // coincident points

            cosSigma = sinU1 * sinU2 + cosU1 * cosU2 * cosLambda
            sigma = atan2(sinSigma, cosSigma)

            let sinAlpha = cosU1 * cosU2 * sinLambda / sinSigma
            cosSqAlpha = 1 - sinAlpha * sinAlpha
            cos2SigmaM = cosSqAlpha == 0  // equatorial line
                ? 0
                : cosSigma - 2 * sinU1 * sinU2 / cosSqAlpha

            let c = wgs84F / 16 * cosSqAlpha * (4 + wgs84F * (4 - 3 * cosSqAlpha))
            let lambdaPrev = lambda
            lambda = ll + (1 - c) * wgs84F * sinAlpha
                * (sigma + c * sinSigma
                    * (cos2SigmaM + c * cosSigma * (-1 + 2 * cos2SigmaM * cos2SigmaM)))

            if abs(lambda - lambdaPrev) < 1e-12 {
                converged = true
                break
            }
        }

        guard converged else {
            return haversineFeet(lat1, lon1, lat2, lon2) / metersToFeet
        }

        let uSq = cosSqAlpha * (wgs84A * wgs84A - wgs84B * wgs84B) / (wgs84B * wgs84B)
        let a = 1 + uSq / 16384 * (4096 + uSq * (-768 + uSq * (320 - 175 * uSq)))
        let b = uSq / 1024 * (256 + uSq * (-128 + uSq * (74 - 47 * uSq)))
        let deltaSigma = b * sinSigma
            * (cos2SigmaM + b / 4
                * (cosSigma * (-1 + 2 * cos2SigmaM * cos2SigmaM)
                    - b / 6 * cos2SigmaM * (-3 + 4 * sinSigma * sinSigma)
                        * (-3 + 4 * cos2SigmaM * cos2SigmaM)))

        return wgs84B * a * (sigma - deltaSigma)
    }

    /// Distance in feet on the WGS-84 ellipsoid.
    ///
    /// Stands in for `geopy.distance.distance(p1, p2).ft`, which is what nearly
    /// every distance call in SSOSS uses.
    public static func geodesicFeet(
        _ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double
    ) -> Double {
        geodesicMeters(lat1, lon1, lat2, lon2) * metersToFeet
    }

    // MARK: - Bearings

    /// Rhumb-line course from point 1 to point 2, degrees clockwise from north.
    ///
    /// Stands in for `gpxpy.geo.get_course` with its default `loxodromic=True`.
    /// A rhumb line, not a great circle: over a GPS sample interval the
    /// difference is negligible, but matching the original matters because the
    /// result is compared against surveyed approach bearings.
    public static func courseDegrees(
        _ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double
    ) -> Double {
        var dLon = (lon2 - lon1) * .pi / 180
        let phi1 = lat1 * .pi / 180
        let phi2 = lat2 * .pi / 180

        if abs(dLon) > .pi {
            dLon = dLon > 0 ? -(2 * .pi - dLon) : (2 * .pi + dLon)
        }

        let y = dLon
        let quarterPi = Double.pi / 4
        let x = log(tan(quarterPi + 0.5 * phi2) / tan(quarterPi + 0.5 * phi1))

        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Smallest angle between two compass bearings, 0-180 degrees.
    public static func bearingDifference(_ a: Double, _ b: Double) -> Double {
        min(abs(a - b), abs(360 - a + b), abs(360 - b + a))
    }

    // MARK: - Geometry

    /// Perpendicular distance in feet from `point` to the segment p1-p2.
    ///
    /// The triangle-area form: with side lengths a (the line), b and c, the
    /// height onto a is `2 * area / a`. Returns 0 when the line has no length,
    /// which is how callers signal "fall back to the centre point".
    public static func perpendicularDistanceFeet(
        _ p1: GeoPoint, _ p2: GeoPoint, _ point: GeoPoint
    ) -> Double {
        let a = geodesicFeet(p1.latitude, p1.longitude, p2.latitude, p2.longitude)
        guard a > 0 else { return 0 }

        let b = geodesicFeet(p1.latitude, p1.longitude, point.latitude, point.longitude)
        let c = geodesicFeet(p2.latitude, p2.longitude, point.latitude, point.longitude)

        let s = (a + b + c) / 2
        return 2 * sqrt(abs(s * (s - a) * (s - b) * (s - c))) / a
    }

    /// Signed distance in feet from `p1` towards `p2` at which `point`
    /// projects onto that line.
    ///
    /// Negative when `point` lies behind `p1`, and greater than the segment
    /// length when it lies beyond `p2` — the value is deliberately unclamped,
    /// because a caller walking a polyline needs to know a point overshot a
    /// segment before it can decide which segment the point really belongs to.
    ///
    /// This is the piece `perpendicularDistanceFeet` cannot give: that returns
    /// how far off the line a point is, this returns how far *along* it. A time
    /// space diagram needs the second one, because its vertical axis is
    /// distance travelled down a corridor.
    ///
    /// The law of cosines on the triangle with sides a = |p1 p2|,
    /// b = |p1 point|, c = |p2 point|: the projection of b onto a is
    /// `(a² + b² − c²) / 2a`. Returns 0 for a zero-length line, matching how
    /// `perpendicularDistanceFeet` signals the same case.
    public static func alongTrackFeet(
        _ p1: GeoPoint, _ p2: GeoPoint, _ point: GeoPoint
    ) -> Double {
        let a = geodesicFeet(p1.latitude, p1.longitude, p2.latitude, p2.longitude)
        guard a > 0 else { return 0 }

        let b = geodesicFeet(p1.latitude, p1.longitude, point.latitude, point.longitude)
        let c = geodesicFeet(p2.latitude, p2.longitude, point.latitude, point.longitude)

        return (a * a + b * b - c * c) / (2 * a)
    }

    /// Distance in feet from `point` to the infinite line through p1-p2,
    /// derived from the same triangle as `alongTrackFeet`.
    ///
    /// Unsigned, and consistent with `alongTrackFeet` by construction — the two
    /// are the legs of one right triangle, so `along² + cross² == b²`. Prefer
    /// this over `perpendicularDistanceFeet` when both numbers are wanted,
    /// since it costs three distance calls instead of six.
    public static func crossTrackFeet(
        _ p1: GeoPoint, _ p2: GeoPoint, _ point: GeoPoint
    ) -> Double {
        let a = geodesicFeet(p1.latitude, p1.longitude, p2.latitude, p2.longitude)
        let b = geodesicFeet(p1.latitude, p1.longitude, point.latitude, point.longitude)
        guard a > 0 else { return b }

        let along = alongTrackFeet(p1, p2, point)
        // Clamped at zero: floating point can make this a hair negative for a
        // point sitting exactly on the line.
        return sqrt(max(0, b * b - along * along))
    }

    /// The point `meters` away from `origin` along `bearingDegrees`.
    ///
    /// Spherical, not ellipsoidal: this positions map markers a few tens of
    /// metres out, where the difference is under a centimetre. It is not used
    /// for any sight-distance calculation.
    public static func destination(
        from origin: GeoPoint, bearingDegrees: Double, meters: Double
    ) -> GeoPoint {
        let angular = meters / earthRadiusMeters
        let bearing = bearingDegrees * .pi / 180
        let phi1 = origin.latitude * .pi / 180
        let lambda1 = origin.longitude * .pi / 180

        let phi2 = asin(
            sin(phi1) * cos(angular) + cos(phi1) * sin(angular) * cos(bearing)
        )
        let lambda2 = lambda1 + atan2(
            sin(bearing) * sin(angular) * cos(phi1),
            cos(angular) - sin(phi1) * sin(phi2)
        )

        return GeoPoint(
            latitude: phi2 * 180 / .pi,
            longitude: (lambda2 * 180 / .pi + 540).truncatingRemainder(dividingBy: 360) - 180
        )
    }

    /// Point a fraction `ratio` of the way from `p1` to `p2`.
    ///
    /// Linear in lat/lon. Over a single GPS sample interval the error against a
    /// true geodesic interpolation is well under an inch.
    public static func interpolate(
        _ p1: GeoPoint, _ p2: GeoPoint, ratio: Double
    ) -> GeoPoint {
        GeoPoint(
            latitude: p1.latitude + (p2.latitude - p1.latitude) * ratio,
            longitude: p1.longitude + (p2.longitude - p1.longitude) * ratio
        )
    }

    // MARK: - Units

    /// Convert a GPS speed in m/s to the ft/s SSOSS calculates in.
    public static func metersPerSecondToFeetPerSecond(_ speedMps: Double) -> Double {
        speedMps * msToFtps
    }
}
