//
//  SourceLibrary.swift
//  SSOSS
//

import Foundation
import SSOSSKit

/// Every inventory the app analyses against.
///
/// Replaces the single-feed store. Each source keeps its own directory so the
/// bytes stay available offline and can be re-parsed after an update, and so a
/// source can be switched off without losing it.
///
///     Application Support/Sources/<uuid>/source.zip | targets.csv
///                                       /source.json
///                                       /stops.json     (transit feeds only)
@MainActor
final class SourceLibrary: ObservableObject {

    @Published private(set) var sources: [DataSource] = []
    /// The union of every *enabled* source, ready for `SightingEngine`.
    @Published private(set) var intersections: [IntersectionSpec] = []
    @Published private(set) var isLoading = false
    @Published var lastError: String?

    /// The approach-to-phase join from every enabled GTSS source.
    ///
    /// Kept beside the intersections rather than folded into them: a phase
    /// belongs to an agency approach id, `IntersectionSpec` already carries
    /// those, and four more parallel arrays on the spec would be worse than a
    /// side table. Empty for a feed that ships no `phases.txt`.
    @Published private(set) var phaseMap = SignalPhaseMap()

    /// Cycle, offset and split, joined across every enabled source. Empty
    /// until a feed carries coordination files; the time space diagram is the
    /// only thing that reads it.
    @Published private(set) var coordinationPlan = CoordinationPlan()

    private let fileManager = FileManager.default

    init() {
        migrateLegacyFeedIfNeeded()
        reload()
    }

    var hasAnySource: Bool { !intersections.isEmpty }

    /// Whether anything loaded can name the phase behind an approach. Without
    /// it a signal-state log has no number to match a controller log on.
    var hasPhaseData: Bool { !phaseMap.isEmpty }
    var enabledSources: [DataSource] { sources.filter(\.isEnabled) }

    /// Shown wherever the app used to name "the feed".
    var displayName: String {
        let enabled = enabledSources
        if enabled.isEmpty { return "No sources" }
        if enabled.count == 1 { return enabled[0].displayName }
        return "\(enabled.count) sources"
    }

    // MARK: - Paths

    private var root: URL {
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = support.appendingPathComponent("Sources", isDirectory: true)
        try? fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func directory(for id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func payloadURL(for source: DataSource) -> URL {
        directory(for: source.id).appendingPathComponent(source.kind.fileName)
    }

    private func manifestURL(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("source.json")
    }

    /// Where a transit feed's derived stops are cached.
    ///
    /// A GTFS feed is mostly `stop_times.txt`, and recovering each stop's
    /// direction of travel means reading all of it — 0.75 s for County
    /// Connection's 82,685 rows on a Mac, and more on a phone. `rebuildIntersections`
    /// runs on the main actor at launch and again whenever a source is toggled,
    /// so paying that there would stall the app every time. The stops are derived
    /// once at import and cached; the raw zip stays beside them so the cache can
    /// be rebuilt if a later version of the reader derives something different.
    private func stopsCacheURL(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("stops.json")
    }

    // MARK: - Importing

    // MARK: - Importing, without being told what it is

    /// Add whatever is at a link.
    ///
    /// One entry point rather than one per format. Every feed this app reads is
    /// identifiable from its own bytes, so making somebody pick the right button
    /// first only created a way to pick the wrong one — and the failure from
    /// that ("that link did not return a GTSS zip") described the button rather
    /// than the problem.
    func importFromLink(
        _ remote: URL, replacing: UUID? = nil, isRefresh: Bool = false
    ) async {
        isLoading = true
        defer { isLoading = false }

        do {
            var data = try await fetch(remote)
            var format = FeedDetector.detect(data)

            // A GBFS discovery document only says where the stations are, so it
            // takes one more request. One hop, never a loop.
            if format == .gbfsDiscovery,
               let stationURL = GBFSReader.stationFeedURL(inDiscovery: data) {
                data = try await fetch(stationURL)
                format = FeedDetector.detect(data)
            }

            guard let format, format != .gbfsDiscovery else {
                lastError = "That link did not return a feed OpenRoad recognises. "
                    + "It reads GTSS, signal timing and GTFS zips, GBFS station "
                    + "JSON, and asset CSVs. "
                    + "If it is a Drive or Dropbox link, check it is shared with anyone "
                    + "who has the link."
                return
            }

            try adopt(data, format: format, name: remote.host ?? "Linked feed",
                      origin: .remote(url: remote), replacing: replacing)
        } catch {
            lastError = isRefresh
                ? "Could not refresh: \(error.localizedDescription)"
                : "Could not download: \(error.localizedDescription)"
        }
    }

    /// Add whatever is in a file on the device.
    func importFile(from url: URL) async {
        let needsScope = url.startAccessingSecurityScopedResource()
        defer { if needsScope { url.stopAccessingSecurityScopedResource() } }

        let name = url.lastPathComponent
        do {
            let data = try Data(contentsOf: url)
            guard let format = FeedDetector.detect(data), format != .gbfsDiscovery else {
                lastError = "\(name) is not a feed OpenRoad recognises. It reads GTSS, signal "
                    + "timing and GTFS zips, GBFS station JSON, and asset CSVs."
                return
            }
            try adopt(data, format: format, name: name, origin: .file(name: name))
        } catch {
            lastError = "Could not read \(name): \(error.localizedDescription)"
        }
    }

    /// Hand a recognised payload to the reader that owns it.
    private func adopt(
        _ data: Data, format: FeedFormat, name: String, origin: FeedSummary.Origin,
        replacing: UUID? = nil
    ) throws {
        switch format {
        case .gtss:
            try adoptGTSS(data, name: name, origin: origin, replacing: replacing)
        case .gtssTiming:
            try adoptTiming(data, name: name, origin: origin, replacing: replacing)
        case .gtfs:
            let feed = try GTFSReader.load(zipData: data)
            try adoptGTFS(data, feed: feed, name: name, origin: origin, replacing: replacing)
        case .gbfsStations:
            try adoptGBFS(data, name: name, origin: origin, replacing: replacing)
        case .csvTargets:
            try adoptCSV(data, name: name, origin: origin)
        case .gbfsDiscovery:
            // Followed before this is reached; nothing to adopt.
            break
        }
    }

    /// Re-download a linked source in place, keeping its id block and settings.
    ///
    /// No routing by kind: the payload at the far end says what it is, and a
    /// feed that changed format between refreshes is somebody else's problem
    /// rather than a crash here.
    func refresh(_ source: DataSource) async {
        guard case .remote(let url) = source.origin else { return }
        await importFromLink(url, replacing: source.id, isRefresh: true)
    }

    private func adoptGBFS(
        _ data: Data, name: String, origin: FeedSummary.Origin, replacing: UUID? = nil
    ) throws {
        let feed = GBFSReader.stations(from: data)
        guard !feed.stations.isEmpty else {
            lastError = feed.issues.first { $0.severity == .error }?.message
                ?? "That feed has no usable stations."
            return
        }

        let id = replacing ?? UUID()
        let existing = sources.first { $0.id == id }

        let source = DataSource(
            id: id,
            kind: .gbfs,
            displayName: existing?.displayName ?? name,
            origin: origin,
            importedAt: Date(),
            isEnabled: true,
            idBlock: existing?.idBlock ?? nextIDBlock(),
            intersectionCount: feed.stations.count,
            warnings: feed.issues.filter { $0.severity == .warning }.map(\.message),
            errors: feed.issues.filter { $0.severity == .error }.map(\.message),
            captureDistanceFeet: existing?.captureDistanceFeet
                ?? GBFSReader.defaultCaptureDistanceFeet
        )

        try write(source, payload: data)
        lastError = nil
        reload()
    }

    private func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(
            from: SourceLibrary.directDownloadURL(for: url)
        )
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw NSError(
                domain: "GBFS", code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "the server returned \(http.statusCode)"]
            )
        }
        return data
    }

    private func adoptGTFS(
        _ data: Data,
        feed: GTFSFeed,
        name: String,
        origin: FeedSummary.Origin,
        replacing: UUID? = nil,
        captureDistanceFeet: Double? = nil
    ) throws {
        let directed = feed.directedStops
        guard !directed.isEmpty else {
            lastError = feed.issues.first { $0.severity == .error }?.message
                ?? "That feed has no stops whose direction of travel could be worked out."
            return
        }

        let id = replacing ?? UUID()
        let existing = sources.first { $0.id == id }
        let block = existing?.idBlock ?? nextIDBlock()

        let source = DataSource(
            id: id,
            kind: .gtfs,
            displayName: feed.agencyName ?? name,
            origin: origin,
            importedAt: Date(),
            isEnabled: true,
            idBlock: block,
            agencyName: feed.agencyName,
            // Every stop read, so the headline can show how many of them are
            // actually photographable.
            signalCount: feed.stops.count,
            approachCount: directed.count,
            intersectionCount: directed.count,
            warnings: feed.issues.filter { $0.severity == .warning }.map(\.message),
            errors: feed.issues.filter { $0.severity == .error }.map(\.message),
            captureDistanceFeet: captureDistanceFeet
                ?? existing?.captureDistanceFeet
                ?? GTFSReader.defaultCaptureDistanceFeet
        )

        try write(source, payload: data)
        cacheStops(feed.stops, for: id)
        lastError = nil
        reload()
    }

    /// Change how far short of a stop or an asset its photo is taken.
    ///
    /// Nil puts an asset list back to the distance each of its rows gives.
    /// Only the specs are rebuilt — the cached stops and the raw feed are
    /// untouched, so this is instant and costs no re-derivation.
    func setCaptureDistance(_ feet: Double?, for id: UUID) {
        guard var source = sources.first(where: { $0.id == id }),
              source.captureDistanceFeet != feet
        else { return }
        source.captureDistanceFeet = feet
        try? write(source)
        reload()
    }

    private func adoptGTSS(
        _ data: Data, name: String, origin: FeedSummary.Origin, replacing: UUID? = nil
    ) throws {
        let feed = try GTSSReader.load(zipData: data)
        let adapted = GTSSAdapter.adapt(feed)

        guard !adapted.intersections.isEmpty else {
            lastError = feed.issues.first { $0.severity == .error }?.message
                ?? "That feed has no usable intersections."
            return
        }

        // Refreshing keeps the id block, so a re-downloaded feed does not
        // detach every photo already taken against it.
        let id = replacing ?? UUID()
        let block = sources.first { $0.id == id }?.idBlock ?? nextIDBlock()

        let source = DataSource(
            id: id,
            kind: .gtss,
            displayName: feed.agencyName ?? name,
            origin: origin,
            importedAt: Date(),
            isEnabled: true,
            idBlock: block,
            agencyName: feed.agencyName,
            signalCount: feed.signals.count,
            approachCount: feed.approaches.count,
            intersectionCount: adapted.intersections.count,
            warnings: (feed.issues + adapted.issues)
                .filter { $0.severity == .warning }.map(\.message),
            errors: feed.issues.filter { $0.severity == .error }.map(\.message)
        )

        try write(source, payload: data)
        lastError = nil
        reload()
    }

    /// Take in a zip of coordination with no inventory.
    ///
    /// Kept apart from `adoptGTSS` because the guard that makes sense there —
    /// refuse a feed with no intersections — is exactly wrong here: having no
    /// intersections is what this format is. What it must have instead is
    /// patterns, and a corridor or two to hang them on.
    private func adoptTiming(
        _ data: Data, name: String, origin: FeedSummary.Origin, replacing: UUID? = nil
    ) throws {
        let feed = try GTSSReader.loadCoordination(zipData: data)

        guard feed.hasCoordination else {
            lastError = feed.issues.first { $0.severity == .error }?.message
                ?? "That zip has no usable coordination patterns."
            return
        }

        let id = replacing ?? UUID()
        let existing = sources.first { $0.id == id }

        let source = DataSource(
            id: id,
            kind: .gtssTiming,
            displayName: existing?.displayName ?? feed.feedCorridors.first?.name ?? name,
            origin: origin,
            importedAt: Date(),
            isEnabled: true,
            // A block it will never use. Timing creates no intersections, so
            // nothing of its is ever renumbered — but every source has one,
            // and handing out a fresh one keeps that invariant true.
            idBlock: existing?.idBlock ?? nextIDBlock(),
            agencyName: feed.agencyName,
            signalCount: Set(feed.coordOffsets.map(\.signalID)).count,
            approachCount: 0,
            intersectionCount: 0,
            warnings: feed.issues.filter { $0.severity == .warning }.map(\.message),
            errors: feed.issues.filter { $0.severity == .error }.map(\.message),
            patternCount: feed.coordPatterns.count
        )

        try write(source, payload: data)
        lastError = nil
        reload()
    }

    private func adoptCSV(_ data: Data, name: String, origin: FeedSummary.Origin) throws {
        guard let text = String(data: data, encoding: .utf8) else {
            lastError = "\(name) is not readable as text."
            return
        }
        let result = CSVTargetReader.read(text)

        guard !result.targets.isEmpty else {
            lastError = result.issues.first?.message
                ?? "No usable rows in \(name). Expected columns: name, latitude, "
                    + "longitude, bearing."
            return
        }

        let source = DataSource(
            id: UUID(),
            kind: .csvTargets,
            displayName: name,
            origin: origin,
            importedAt: Date(),
            isEnabled: true,
            idBlock: nextIDBlock(),
            agencyName: nil,
            signalCount: 0,
            approachCount: result.targets.count,
            intersectionCount: result.targets.count,
            warnings: result.issues.filter { $0.severity == .warning }.map(\.message),
            errors: result.issues.filter { $0.severity == .error }.map(\.message)
        )

        try write(source, payload: data)
        lastError = nil
        reload()
    }

    /// Manifest only, for a change that does not touch the payload.
    private func write(_ source: DataSource) throws {
        try fileManager.createDirectory(
            at: directory(for: source.id), withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(source).write(to: manifestURL(for: source.id), options: .atomic)
    }

    private func write(_ source: DataSource, payload: Data) throws {
        try fileManager.createDirectory(
            at: directory(for: source.id), withIntermediateDirectories: true
        )
        try payload.write(to: payloadURL(for: source), options: .atomic)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(source).write(to: manifestURL(for: source.id), options: .atomic)
    }

    /// Blocks are only ever handed out, never reused — removing a source does
    /// not free its block, because a photo taken against it may still exist.
    private func nextIDBlock() -> Int {
        (sources.map(\.idBlock).max().map { $0 + 1 }) ?? 0
    }

    // MARK: - Enabling and removing

    func setEnabled(_ enabled: Bool, for id: UUID) {
        guard var source = sources.first(where: { $0.id == id }),
              let payload = try? Data(contentsOf: payloadURL(for: source))
        else { return }
        source.isEnabled = enabled
        try? write(source, payload: payload)
        reload()
    }

    func remove(_ source: DataSource) {
        try? fileManager.removeItem(at: directory(for: source.id))
        reload()
    }

    // MARK: - Loading

    func reload() {
        let directories = (try? fileManager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil
        )) ?? []

        sources = directories
            .compactMap { url -> DataSource? in
                guard let id = UUID(uuidString: url.lastPathComponent),
                      let data = try? Data(contentsOf: manifestURL(for: id))
                else { return nil }
                return try? JSONDecoder().decode(DataSource.self, from: data)
            }
            .sorted { $0.importedAt < $1.importedAt }

        rebuildIntersections()
    }

    /// Re-parse every enabled source and renumber into its own id block.
    private func rebuildIntersections() {
        var combined: [IntersectionSpec] = []
        var phases: [GTSSPhase] = []
        var timings: [GTSSTiming] = []
        var coordPatterns: [CoordPattern] = []
        var coordOffsets: [CoordOffset] = []
        var splits: [SplitTime] = []
        var coordSchedule: [CoordScheduleStep] = []
        var declaredCorridors: [FeedCorridor] = []
        var phaseSequence: [PhaseSequenceEntry] = []

        for source in sources where source.isEnabled {
            guard let data = try? Data(contentsOf: payloadURL(for: source)) else { continue }

            switch source.kind {
            case .gtss:
                guard let feed = try? GTSSReader.load(zipData: data) else {
                    lastError = "\(source.displayName) could not be read. Import it again."
                    continue
                }
                combined += GTSSAdapter.intersections(from: feed).map {
                    renumber($0, into: source)
                }
                // Approach ids survive renumbering — they are the agency's, not
                // ours — so the phase join still lines up afterwards.
                phases += feed.phases
                timings += feed.timings
                // Keyed on the agency's own signal ids, which renumbering
                // leaves alone, so timing from one source still joins to
                // geometry from another.
                coordPatterns += feed.coordPatterns
                coordOffsets += feed.coordOffsets
                splits += feed.splits
                coordSchedule += feed.coordSchedule
                declaredCorridors += feed.feedCorridors
                phaseSequence += feed.phaseSequence

            case .gtssTiming:
                guard let feed = try? GTSSReader.loadCoordination(zipData: data) else {
                    lastError = "\(source.displayName) could not be read. Import it again."
                    continue
                }
                // Timing only: no intersections to renumber and no approaches
                // to join. Everything here is keyed on the agency's own signal
                // ids, which is what lets it answer for geometry that came
                // from an entirely different source.
                coordPatterns += feed.coordPatterns
                coordOffsets += feed.coordOffsets
                splits += feed.splits
                coordSchedule += feed.coordSchedule
                declaredCorridors += feed.feedCorridors
                phaseSequence += feed.phaseSequence

            case .gtfs:
                guard let stops = transitStops(for: source, zipData: data) else {
                    lastError = "\(source.displayName) could not be read. Import it again."
                    continue
                }
                let distance = source.captureDistanceFeet
                    ?? GTFSReader.defaultCaptureDistanceFeet
                combined += GTFSReader
                    .intersections(
                        from: GTFSFeed(stops: stops), captureDistanceFeet: distance
                    )
                    .map { renumber($0, into: source) }

            case .gbfs:
                let feed = GBFSReader.stations(from: data)
                guard !feed.stations.isEmpty else {
                    lastError = "\(source.displayName) could not be read. Import it again."
                    continue
                }
                combined += GBFSReader
                    .intersections(
                        from: feed,
                        captureDistanceFeet: source.captureDistanceFeet
                            ?? GBFSReader.defaultCaptureDistanceFeet
                    )
                    .map { renumber($0, into: source) }

            case .csvTargets:
                guard let text = String(data: data, encoding: .utf8) else { continue }
                let override = source.captureDistanceFeet
                combined += CSVTargetReader.read(text).targets.map { target in
                    var spec = renumber(target, into: source)
                    // One distance for the whole file, when one was chosen,
                    // in place of each row's own. Only the legs that exist —
                    // the others stay nil, which is what marks them absent.
                    if let override {
                        spec.captureDistancesFeet = spec.captureDistancesFeet.map {
                            $0 == nil ? nil : override
                        }
                    }
                    return spec
                }
            }
        }

        intersections = combined
        phaseMap = SignalPhaseMap(phases: phases, timings: timings)
        coordinationPlan = CoordinationPlan(
            patterns: coordPatterns, offsets: coordOffsets,
            splits: splits, schedule: coordSchedule,
            corridors: declaredCorridors, phaseSequence: phaseSequence
        )
    }

    /// The derived stops for a transit source, from cache or re-derived.
    private func transitStops(for source: DataSource, zipData: Data) -> [TransitStop]? {
        let cache = stopsCacheURL(for: source.id)
        if let data = try? Data(contentsOf: cache),
           let stops = try? JSONDecoder().decode([TransitStop].self, from: data) {
            return stops
        }

        // Cache miss — an upgrade, or a manifest restored without it. Re-derive
        // from the bytes we deliberately kept, and write the cache back.
        guard let feed = try? GTFSReader.load(zipData: zipData) else { return nil }
        cacheStops(feed.stops, for: source.id)
        return feed.stops
    }

    private func cacheStops(_ stops: [TransitStop], for id: UUID) {
        guard let data = try? JSONEncoder().encode(stops) else { return }
        try? fileManager.createDirectory(
            at: directory(for: id), withIntermediateDirectories: true
        )
        try? data.write(to: stopsCacheURL(for: id), options: .atomic)
    }

    /// Move a spec into its source's id block, leaving `sourceID` — the agency's
    /// own identifier, and what `ApproachKey` is built from — untouched.
    private func renumber(_ spec: IntersectionSpec, into source: DataSource) -> IntersectionSpec {
        guard source.idBlock != 0 else { return spec }
        var copy = spec
        copy.idNum = source.globalID(forLocalID: spec.idNum)
        return copy
    }

    // MARK: - Migration

    /// Adopt the feed the single-feed store left behind.
    ///
    /// It takes block 0, so its `idNum`s are exactly what they were and every
    /// photo already on the device still resolves to its approach.
    private func migrateLegacyFeedIfNeeded() {
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let legacyZip = support.appendingPathComponent("gtss-feed.zip")

        guard fileManager.fileExists(atPath: legacyZip.path) else { return }
        // Only once: afterwards a source directory exists and the zip is gone.
        let existing = (try? fileManager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil
        )) ?? []
        guard existing.isEmpty else { return }

        guard let data = try? Data(contentsOf: legacyZip),
              let feed = try? GTSSReader.load(zipData: data)
        else { return }

        let adapted = GTSSAdapter.adapt(feed)
        let source = DataSource(
            id: UUID(),
            kind: .gtss,
            displayName: feed.agencyName ?? "Imported feed",
            origin: .file(name: "gtss-feed.zip"),
            importedAt: Date(),
            isEnabled: true,
            idBlock: 0,
            agencyName: feed.agencyName,
            signalCount: feed.signals.count,
            approachCount: feed.approaches.count,
            intersectionCount: adapted.intersections.count,
            warnings: [],
            errors: []
        )

        do {
            try write(source, payload: data)
            try fileManager.removeItem(at: legacyZip)
        } catch {
            // Leave the legacy zip alone so the next launch can try again.
        }
    }

    // MARK: - Link handling

    /// Turn a share link into something that returns the file itself.
    ///
    /// Google Drive's share URLs render a preview page; the `uc?export=download`
    /// form serves the bytes. Dropbox needs `dl=1` for the same reason.
    static func directDownloadURL(for url: URL) -> URL {
        let text = url.absoluteString

        if text.contains("drive.google.com"), let id = driveFileID(in: url) {
            return URL(string: "https://drive.google.com/uc?export=download&id=\(id)") ?? url
        }

        if text.contains("dropbox.com") {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            var items = components?.queryItems?.filter { $0.name != "dl" } ?? []
            items.append(URLQueryItem(name: "dl", value: "1"))
            components?.queryItems = items
            return components?.url ?? url
        }

        return url
    }

    /// The file id out of the two share-link shapes Drive produces:
    /// `/file/d/<id>/view` and `?id=<id>`.
    static func driveFileID(in url: URL) -> String? {
        let parts = url.pathComponents
        if let dIndex = parts.firstIndex(of: "d"), dIndex + 1 < parts.count {
            return parts[dIndex + 1]
        }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        return components?.queryItems?.first { $0.name == "id" }?.value
    }
}
