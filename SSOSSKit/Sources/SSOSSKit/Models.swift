//
//  Models.swift
//  SSOSSKit
//
//  Ported from ssoss/core/models.py.
//
//  Plain values with Codable conformance, so the whole input and output of the
//  analysis crosses a process or language boundary as JSON. That is what lets
//  the Swift port be checked against the Python implementation directly.
//

import Foundation

// MARK: - Legs

/// The four approach legs, in the order SSOSS has always used them.
///
/// The index appears in image filenames and labels, so the ordering is part of
/// the output contract, not an implementation detail.
public enum LegIndex: Int, CaseIterable, Codable, Sendable {
    case northbound = 0
    case eastbound = 1
    case southbound = 2
    case westbound = 3

    public var name: String {
        switch self {
        case .northbound: "NB"
        case .eastbound: "EB"
        case .southbound: "SB"
        case .westbound: "WB"
        }
    }

    /// The compass direction this leg is named after.
    public var cardinalBearing: Double {
        Double(rawValue) * 90
    }

    /// The leg whose cardinal direction is closest to `bearing`.
    ///
    /// 315-45 → NB, 45-135 → EB, 135-225 → SB, 225-315 → WB.
    public static func nearest(to bearing: Double) -> LegIndex {
        let normalized = bearing.truncatingRemainder(dividingBy: 360)
        let positive = normalized < 0 ? normalized + 360 : normalized
        let quadrant = Int((positive / 90).rounded()) % 4
        return LegIndex(rawValue: quadrant)!
    }
}

// MARK: - Geometry

public struct GeoPoint: Codable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    public func distanceFeet(to other: GeoPoint) -> Double {
        Geo.geodesicFeet(latitude, longitude, other.latitude, other.longitude)
    }
}

/// The two ends of a stop bar, as surveyed.
///
/// Present only when the input supplies coordinates (the 29-column CSV on the
/// desktop). A GTSS feed has no stop-bar geometry, so GTSS-sourced
/// intersections leave this nil and fall back to the intersection centre.
public struct StopBar: Codable, Hashable, Sendable {
    public var left: GeoPoint
    public var right: GeoPoint

    public init(left: GeoPoint, right: GeoPoint) {
        self.left = left
        self.right = right
    }
}

// MARK: - Static road objects

/// One signalised intersection and its four approach legs.
///
/// `speeds`, `bearings` and `stopBars` are all indexed by `LegIndex`. A leg
/// that does not exist carries `SightDistance.noApproachSpeed`, which resolves
/// to a sight distance of zero.
/// What an `IntersectionSpec` stands for.
public enum SpecKind: String, Codable, Sendable {
    /// A signalised intersection from a GTSS feed, with up to four legs.
    case signal
    /// A fixed roadside asset — a sign, a pavement marking — from a CSV. One
    /// leg, an explicit capture distance, and no posted speed.
    case asset
}

public struct IntersectionSpec: Codable, Hashable, Identifiable, Sendable {
    public var idNum: Int
    public var streetNames: [String]  // exactly two: the NB/SB street, then the EB/WB street
    public var center: GeoPoint
    public var speeds: [Int]          // four, by LegIndex
    public var bearings: [Double]     // four, by LegIndex
    public var stopBars: [StopBar?]   // four, by LegIndex
    /// The agency's own approach identifier for each leg, by LegIndex, or nil
    /// where the leg is unclaimed or the input has no such id.
    ///
    /// Opaque on purpose. In the Walnut Creek export, approach `SIG_077-1`
    /// belongs to signal 28 — the prefix is not the signal id and must never be
    /// parsed as one. It is carried because it is the most stable key an agency
    /// gives us for an approach's observation history.
    public var approachIDs: [String?]
    public var source: String
    /// The id as the source system wrote it. GTSS signal ids need not be
    /// numeric, so `idNum` may be a surrogate; this keeps the original.
    public var sourceID: String

    /// An explicit capture distance per leg, overriding the speed table.
    ///
    /// A signal's distance comes from the CA-MUTCD table for its posted speed.
    /// A sign or a pavement marking has no posted speed of its own and the
    /// distance to photograph it from is a survey decision, so it is carried
    /// here instead. Nil means "use the table", which is every GTSS approach.
    public var captureDistancesFeet: [Double?]

    /// What this spec describes. Assets are excluded from the approach
    /// inventory and the priority ranking, which are about signalised legs.
    public var kind: SpecKind

    public var id: Int { idNum }

    public init(
        idNum: Int,
        streetNames: [String],
        center: GeoPoint,
        speeds: [Int],
        bearings: [Double],
        stopBars: [StopBar?] = [nil, nil, nil, nil],
        approachIDs: [String?] = [nil, nil, nil, nil],
        source: String = "csv",
        sourceID: String = "",
        captureDistancesFeet: [Double?] = [nil, nil, nil, nil],
        kind: SpecKind = .signal
    ) {
        self.idNum = idNum
        self.streetNames = streetNames
        self.center = center
        self.speeds = speeds
        self.bearings = bearings
        self.stopBars = stopBars
        self.approachIDs = approachIDs
        self.source = source
        self.sourceID = sourceID
        self.captureDistancesFeet = captureDistancesFeet
        self.kind = kind
    }

    /// Stable identity for one of this intersection's legs.
    public func key(leg: LegIndex) -> ApproachKey {
        ApproachKey(
            signalID: sourceID.isEmpty ? String(idNum) : sourceID,
            leg: leg.rawValue,
            approachID: approachIDs[leg.rawValue]
        )
    }

    /// Whether this leg exists at all, regardless of whether its speed is known.
    ///
    /// Distinct from `hasLeg`, which asks whether the leg can produce a
    /// sighting. Three approaches in the Walnut Creek feed — Canal Trail, and
    /// two Newell Ave legs — carry no posted speed, so they can never be
    /// analysed. They are still real corners that an inspector may need to
    /// visit, so the inventory has to show them.
    public func hasApproach(_ leg: LegIndex) -> Bool {
        approachIDs[leg.rawValue] != nil || hasLeg(leg)
    }

    /// Every leg that physically exists, as a key.
    public var approachKeys: [ApproachKey] {
        LegIndex.allCases.filter(hasApproach).map(key(leg:))
    }

    public func postedSpeed(leg: LegIndex) -> Int? {
        let speed = speeds[leg.rawValue]
        return speed == SightDistance.noApproachSpeed ? nil : speed
    }

    public func sightDistanceFeet(leg: LegIndex) -> Int {
        if let override = captureDistancesFeet[leg.rawValue] {
            return Int(override.rounded())
        }
        return SightDistance.feet(forSpeedMph: speeds[leg.rawValue])
    }

    public func hasLeg(_ leg: LegIndex) -> Bool {
        if captureDistancesFeet[leg.rawValue] != nil { return true }
        return speeds[leg.rawValue] != SightDistance.noApproachSpeed
    }

    public func bearing(leg: LegIndex) -> Double {
        bearings[leg.rawValue]
    }

    /// Street carrying `leg`: NB/SB run on the first name, EB/WB the second.
    public func streetName(leg: LegIndex) -> String {
        switch leg {
        case .northbound, .southbound: streetNames.first ?? ""
        case .eastbound, .westbound: streetNames.count > 1 ? streetNames[1] : ""
        }
    }

    /// "First St+Second St", as `Intersection.get_name()` renders it.
    public var name: String {
        let first = streetNames.first ?? ""
        let second = streetNames.count > 1 ? streetNames[1] : ""
        return "\(first)+\(second)"
    }
}

/// A sign or other single-direction static object.
public struct SignSpec: Codable, Hashable, Identifiable, Sendable {
    public var idNum: Int
    public var streetName: String
    public var point: GeoPoint
    public var bearing: Double
    public var descriptionText: String
    public var distanceFeet: Double

    public var id: Int { idNum }

    public init(
        idNum: Int,
        streetName: String,
        point: GeoPoint,
        bearing: Double,
        descriptionText: String,
        distanceFeet: Double
    ) {
        self.idNum = idNum
        self.streetName = streetName
        self.point = point
        self.bearing = bearing
        self.descriptionText = descriptionText
        self.distanceFeet = distanceFeet
    }
}

// MARK: - Track

/// One recorded position: where, when, and how fast.
///
/// `timestamp` is epoch seconds and `speedMps` metres per second — what a GPX
/// track and CoreLocation both provide.
public struct TrackPoint: Codable, Hashable, Sendable {
    public var index: Int
    public var timestamp: TimeInterval
    public var point: GeoPoint
    public var speedMps: Double

    public init(index: Int, timestamp: TimeInterval, point: GeoPoint, speedMps: Double) {
        self.index = index
        self.timestamp = timestamp
        self.point = point
        self.speedMps = speedMps
    }

    public var speedFtps: Double {
        Geo.metersPerSecondToFeetPerSecond(speedMps)
    }
}

// MARK: - Result

/// A moment at which a static object should have become visible.
///
/// This is the analysis result and the app's contract with itself: the
/// `timestamp` is the epoch second at which the vehicle reached the required
/// sight distance, and that is what the frame extractor turns into an image.
public struct Sighting: Codable, Hashable, Identifiable, Sendable {
    public var objectID: Int
    public var objectType: String  // "intersection" | "sign"
    public var timestamp: TimeInterval
    public var sightDistanceFeet: Double
    public var descriptionText: String
    public var leg: Int?
    public var legName: String?
    public var streetNames: [String]
    public var errorFeet: Double?
    /// The agency's approach id, when the intersection came from a GTSS feed.
    ///
    /// Additive and optional: the Python writes no such key, so its
    /// `sightings.json` still decodes here, and its own reader takes explicit
    /// keys so it ignores this one. `descriptionText` is deliberately unchanged
    /// — it is the image filename, and altering it would orphan every image
    /// already on disk.
    public var approachID: String?

    public var id: String { "\(objectID)-\(leg.map(String.init) ?? "x")-\(timestamp)" }

    public init(
        objectID: Int,
        objectType: String,
        timestamp: TimeInterval,
        sightDistanceFeet: Double,
        descriptionText: String,
        leg: Int? = nil,
        legName: String? = nil,
        streetNames: [String] = [],
        errorFeet: Double? = nil,
        approachID: String? = nil
    ) {
        self.objectID = objectID
        self.objectType = objectType
        self.timestamp = timestamp
        self.sightDistanceFeet = sightDistanceFeet
        self.descriptionText = descriptionText
        self.leg = leg
        self.legName = legName
        self.streetNames = streetNames
        self.errorFeet = errorFeet
        self.approachID = approachID
    }

    // The Python writes snake_case; match it exactly so a sightings.json from
    // either implementation decodes in the other.
    enum CodingKeys: String, CodingKey {
        case objectID = "object_id"
        case objectType = "object_type"
        case timestamp
        case sightDistanceFeet = "sight_distance_ft"
        case descriptionText = "description"
        case leg
        case legName = "leg_name"
        case streetNames = "street_names"
        case errorFeet = "error_ft"
        case approachID = "approach_id"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        objectID = try container.decode(Int.self, forKey: .objectID)
        objectType = try container.decode(String.self, forKey: .objectType)
        timestamp = try container.decode(TimeInterval.self, forKey: .timestamp)
        sightDistanceFeet = try container.decode(Double.self, forKey: .sightDistanceFeet)
        descriptionText = try container.decode(String.self, forKey: .descriptionText)
        leg = try container.decodeIfPresent(Int.self, forKey: .leg)
        legName = try container.decodeIfPresent(String.self, forKey: .legName)
        streetNames = try container.decodeIfPresent([String].self, forKey: .streetNames) ?? []
        errorFeet = try container.decodeIfPresent(Double.self, forKey: .errorFeet)
        // Absent in anything the Python wrote, and in files this app wrote
        // before approach identity existed.
        approachID = try container.decodeIfPresent(String.self, forKey: .approachID)
    }

    /// Identity of the approach this sighting belongs to, given its signal id.
    ///
    /// The signal id has to be supplied because a `Sighting` carries the numeric
    /// display id, which may be a surrogate for a non-numeric agency id.
    public func approachKey(signalID: String) -> ApproachKey? {
        guard let leg else { return nil }
        return ApproachKey(signalID: signalID, leg: leg, approachID: approachID)
    }
}

public extension Array where Element == Sighting {
    /// Sightings as JSON, oldest first, in the shape `sightings_to_json` writes.
    func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(sorted { $0.timestamp < $1.timestamp })
    }
}
