//
//  DataSource.swift
//  SSOSS
//

import Foundation
import SSOSSKit

/// One imported inventory: a GTSS feed, a GTFS transit feed, or a CSV of fixed
/// roadside assets.
///
/// Several can be loaded at once and each can be switched off without being
/// removed, so a drive along a city boundary can be processed against both
/// agencies, and a seasonal asset list can be parked out of the way.
struct DataSource: Identifiable, Codable, Equatable {

    enum Kind: String, Codable {
        case gtss
        case gtfs
        case gbfs
        case csvTargets

        var title: String {
            switch self {
            case .gtss: "GTSS feed"
            case .gtfs: "Transit feed"
            case .gbfs: "Bike share feed"
            case .csvTargets: "Asset list"
            }
        }

        var symbolName: String {
            switch self {
            case .gtss: "point.topleft.down.to.point.bottomright.curvepath"
            case .gtfs: "bus"
            case .gbfs: "bicycle"
            case .csvTargets: "mappin.and.ellipse"
            }
        }

        var fileName: String {
            switch self {
            case .gtss, .gtfs: "source.zip"
            // JSON straight from the operator, not an archive.
            case .gbfs: "stations.json"
            case .csvTargets: "targets.csv"
            }
        }

        /// Whether this kind produces roadside assets rather than signals.
        var producesAssets: Bool { self != .gtss }
    }

    var id: UUID
    var kind: Kind
    var displayName: String
    var origin: FeedSummary.Origin
    var importedAt: Date
    var isEnabled: Bool

    /// The block of numeric ids this source owns.
    ///
    /// `IntersectionSpec.idNum` is the only thing tying a stored sighting back
    /// to its intersection, and from there to its observation history — so it
    /// has to stay stable for the life of the source, across launches and
    /// however many other sources come and go. Each source is therefore given a
    /// block once, at import, and never renumbered.
    ///
    /// Block 0 maps onto the agency's own ids unchanged, which is what a
    /// single-feed install already has on disk. That is why the first source
    /// imported — including the one migrated from the old single-feed store —
    /// takes block 0: every photo taken before this existed keeps working.
    var idBlock: Int

    var agencyName: String?
    var signalCount: Int
    var approachCount: Int
    var intersectionCount: Int
    var warnings: [String]
    var errors: [String]

    /// How far short of a stop its photo is taken, for a transit feed.
    ///
    /// GTFS has no equivalent of a posted speed or a MUTCD table — how much of
    /// the frame a bus stop should fill is a survey decision, so it is stored
    /// per source and can be changed without re-importing.
    var captureDistanceFeet: Double?

    static let captureDistanceChoices: [Double] = [50, 75, 100]

    /// Ids are spaced far enough apart that no real agency inventory reaches
    /// the next block.
    static let idBlockSize = 1_000_000

    func globalID(forLocalID local: Int) -> Int {
        idBlock * Self.idBlockSize + local
    }

    var isUsable: Bool { errors.isEmpty && intersectionCount > 0 }

    init(
        id: UUID,
        kind: Kind,
        displayName: String,
        origin: FeedSummary.Origin,
        importedAt: Date,
        isEnabled: Bool,
        idBlock: Int,
        agencyName: String? = nil,
        signalCount: Int = 0,
        approachCount: Int = 0,
        intersectionCount: Int = 0,
        warnings: [String] = [],
        errors: [String] = [],
        captureDistanceFeet: Double? = nil
    ) {
        self.id = id
        self.kind = kind
        self.displayName = displayName
        self.origin = origin
        self.importedAt = importedAt
        self.isEnabled = isEnabled
        self.idBlock = idBlock
        self.agencyName = agencyName
        self.signalCount = signalCount
        self.approachCount = approachCount
        self.intersectionCount = intersectionCount
        self.warnings = warnings
        self.errors = errors
        self.captureDistanceFeet = captureDistanceFeet
    }

    /// Hand-written so a `source.json` from an earlier build still decodes —
    /// the same reason `AppSettings` and `Observation` have one.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        kind = try container.decode(Kind.self, forKey: .kind)
        displayName = try container.decode(String.self, forKey: .displayName)
        origin = try container.decode(FeedSummary.Origin.self, forKey: .origin)
        importedAt = try container.decode(Date.self, forKey: .importedAt)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        idBlock = try container.decodeIfPresent(Int.self, forKey: .idBlock) ?? 0
        agencyName = try container.decodeIfPresent(String.self, forKey: .agencyName)
        signalCount = try container.decodeIfPresent(Int.self, forKey: .signalCount) ?? 0
        approachCount = try container.decodeIfPresent(Int.self, forKey: .approachCount) ?? 0
        intersectionCount = try container
            .decodeIfPresent(Int.self, forKey: .intersectionCount) ?? 0
        warnings = try container.decodeIfPresent([String].self, forKey: .warnings) ?? []
        errors = try container.decodeIfPresent([String].self, forKey: .errors) ?? []
        captureDistanceFeet = try container
            .decodeIfPresent(Double.self, forKey: .captureDistanceFeet)
    }

    var headline: String {
        switch kind {
        case .gtss:
            "\(signalCount) signals · \(approachCount) approaches"
        case .gbfs:
            "\(intersectionCount) station\(intersectionCount == 1 ? "" : "s") · "
                + "\(Int(captureDistanceFeet ?? GBFSReader.defaultCaptureDistanceFeet)) ft"
        case .gtfs:
            // signalCount carries the total read, so the gap between what the
            // feed contains and what can actually be photographed is visible
            // rather than looking like stops went missing.
            signalCount > intersectionCount
                ? "\(intersectionCount) of \(signalCount) stops · "
                    + "\(Int(captureDistanceFeet ?? GTFSReader.defaultCaptureDistanceFeet)) ft"
                : "\(intersectionCount) stops · "
                    + "\(Int(captureDistanceFeet ?? GTFSReader.defaultCaptureDistanceFeet)) ft"
        case .csvTargets:
            "\(intersectionCount) asset\(intersectionCount == 1 ? "" : "s")"
        }
    }
}
