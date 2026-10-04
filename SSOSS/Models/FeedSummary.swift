//
//  FeedSummary.swift
//  SSOSS
//

import Foundation
import SSOSSKit

/// What the app remembers about the loaded GTSS feed.
///
/// The parsed feed itself is rebuilt from the stored zip on launch; this is the
/// part worth showing in Settings without re-reading anything.
struct FeedSummary: Codable, Equatable {
    enum Origin: Codable, Equatable {
        case file(name: String)
        case remote(url: URL)

        var label: String {
            switch self {
            case .file(let name): name
            case .remote(let url): url.host ?? url.absoluteString
            }
        }

        var isRemote: Bool {
            if case .remote = self { return true }
            return false
        }
    }

    var agencyName: String?
    var signalCount: Int
    var approachCount: Int
    var intersectionCount: Int
    var importedAt: Date
    var origin: Origin
    /// Parse and adaptation warnings, worth showing but not worth blocking on.
    var warnings: [String]
    var errors: [String]

    var isUsable: Bool { errors.isEmpty && intersectionCount > 0 }

    var displayName: String {
        agencyName ?? origin.label
    }

    /// A one-line description for the Settings row.
    var headline: String {
        "\(signalCount) signals · \(approachCount) approaches"
    }
}
