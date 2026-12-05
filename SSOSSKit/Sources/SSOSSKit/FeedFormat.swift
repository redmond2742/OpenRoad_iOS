//
//  FeedFormat.swift
//  SSOSSKit
//
//  Working out what somebody just handed us.
//
//  Every format this app reads is published as a link or a file, and the person
//  pasting one knows what it is — but making them say so, once per format, meant
//  a Settings screen with a separate button for each and a wrong choice that
//  fails confusingly. The formats are trivially distinguishable from their first
//  few bytes, so the app can just look.
//
//  Detection is by content, never by file extension or URL. Agencies serve
//  `.zip` files from paths with no extension, `.json` from `.php`, and a share
//  link that ends in nothing at all — but a zip always starts `PK`, and a GTFS
//  archive always contains `stops.txt`.
//

import Foundation

/// What a downloaded or opened payload turned out to be.
public enum FeedFormat: String, Hashable, Sendable {
    /// A GTSS zip of signals and approaches.
    case gtss
    /// A zip of coordination alone — patterns, offsets, splits and a
    /// schedule — with no inventory to photograph.
    case gtssTiming
    /// A GTFS zip of transit stops.
    case gtfs
    /// GBFS `station_information.json`.
    case gbfsStations
    /// A GBFS discovery document, which names where the stations live.
    case gbfsDiscovery
    /// A CSV of fixed roadside assets.
    case csvTargets

    public var title: String {
        switch self {
        case .gtss: "GTSS feed"
        case .gtssTiming: "Signal timing"
        case .gtfs: "Transit feed (GTFS)"
        case .gbfsStations, .gbfsDiscovery: "Bike share feed (GBFS)"
        case .csvTargets: "Asset list (CSV)"
        }
    }

    /// True when reading this needs another request before there is anything
    /// to import.
    public var needsFollowing: Bool { self == .gbfsDiscovery }
}

public enum FeedDetector {

    /// Identify a payload, or nil when it is nothing recognised.
    public static func detect(_ data: Data) -> FeedFormat? {
        guard !data.isEmpty else { return nil }

        if isZip(data) {
            // Both are zips, so the question is which files are inside. GTSS is
            // checked first: it is the app's own format and its `signals.txt` is
            // unambiguous, whereas a GTFS archive occasionally ships extra files
            // that are not part of the spec.
            if GTSSReader.looksLikeFeed(zipData: data) { return .gtss }
            if GTSSReader.looksLikeCoordination(zipData: data) { return .gtssTiming }
            if GTFSReader.looksLikeFeed(zipData: data) { return .gtfs }
            return nil
        }

        if looksLikeJSON(data) {
            if GBFSReader.looksLikeStationFeed(data) { return .gbfsStations }
            if GBFSReader.stationFeedURL(inDiscovery: data) != nil { return .gbfsDiscovery }
            return nil
        }

        return looksLikeCSVTargets(data) ? .csvTargets : nil
    }

    /// A zip's local file header, `PK\u{03}\u{04}`.
    ///
    /// Also accepts the empty-archive and spanned markers, which are the other
    /// two things a valid zip can start with.
    static func isZip(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let magic = [UInt8](data.prefix(4))
        guard magic[0] == 0x50, magic[1] == 0x4B else { return false }
        return (magic[2] == 0x03 && magic[3] == 0x04)
            || (magic[2] == 0x05 && magic[3] == 0x06)
            || (magic[2] == 0x07 && magic[3] == 0x08)
    }

    /// First non-whitespace character is `{` or `[`.
    ///
    /// Skips a UTF-8 byte-order mark, which some servers prepend and which would
    /// otherwise make every JSON response look like something else.
    static func looksLikeJSON(_ data: Data) -> Bool {
        var bytes = [UInt8](data.prefix(64))
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            bytes.removeFirst(3)
        }
        for byte in bytes {
            switch byte {
            case 0x20, 0x09, 0x0A, 0x0D: continue          // whitespace
            case 0x7B, 0x5B: return true                   // { or [
            default: return false
            }
        }
        return false
    }

    /// A CSV the asset reader could actually use.
    ///
    /// Checked properly rather than assumed: "not a zip and not JSON" also
    /// describes an HTML error page, and importing one of those as an asset list
    /// produces a source with zero targets and no explanation.
    static func looksLikeCSVTargets(_ data: Data) -> Bool {
        guard let text = String(data: data.prefix(8_192), encoding: .utf8) else { return false }
        guard let header = text
            .split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).first
        else { return false }

        let columns = Set(
            header
                .replacingOccurrences(of: "\u{FEFF}", with: "")
                .split(separator: ",")
                .map {
                    $0.trimmingCharacters(in: .whitespaces)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                        .lowercased()
                }
        )

        // The reader's own aliases for the two columns it cannot do without.
        let latitude: Set<String> = ["latitude", "lat", "y"]
        let longitude: Set<String> = ["longitude", "lon", "lng", "long", "x"]
        return !columns.isDisjoint(with: latitude) && !columns.isDisjoint(with: longitude)
    }
}
