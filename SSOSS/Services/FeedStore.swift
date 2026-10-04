//
//  FeedStore.swift
//  SSOSS
//

import Foundation
import SSOSSKit

/// Holds the GTSS feed the app analyses against.
///
/// The zip itself is copied into the app container, so a feed imported once
/// keeps working offline and across launches. Re-importing replaces it.
@MainActor
final class FeedStore: ObservableObject {

    @Published private(set) var summary: FeedSummary?
    @Published private(set) var intersections: [IntersectionSpec] = []
    @Published private(set) var isLoading = false
    @Published var lastError: String?

    private let fileManager = FileManager.default
    private let summaryKey = "SSOSS.feedSummary"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        restore()
    }

    var hasFeed: Bool { !intersections.isEmpty }

    private var storedZipURL: URL {
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? fileManager.createDirectory(at: support, withIntermediateDirectories: true)
        return support.appendingPathComponent("gtss-feed.zip")
    }

    // MARK: - Importing

    /// Import from a file the user picked in Files.
    ///
    /// The picker hands back a security-scoped URL, which has to be opened
    /// before it can be read.
    func importFeed(from url: URL) async {
        let needsScope = url.startAccessingSecurityScopedResource()
        defer { if needsScope { url.stopAccessingSecurityScopedResource() } }

        do {
            let data = try Data(contentsOf: url)
            try await adopt(data, origin: .file(name: url.lastPathComponent))
        } catch {
            lastError = "Could not read \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    /// Import from a link. Google Drive share URLs are rewritten to their
    /// direct-download form; anything else is fetched as given.
    func importFeed(from remote: URL, isRefresh: Bool = false) async {
        isLoading = true
        defer { isLoading = false }

        let downloadURL = Self.directDownloadURL(for: remote)
        do {
            let (data, response) = try await URLSession.shared.data(from: downloadURL)

            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                lastError = "The server returned \(http.statusCode) for that link."
                return
            }
            guard GTSSReader.looksLikeFeed(zipData: data) else {
                // Drive serves an HTML interstitial for large files rather than
                // the file itself, which is the usual cause here.
                lastError = "That link did not return a GTSS zip. "
                    + "If it is a Google Drive link, check the file is shared with "
                    + "\"Anyone with the link\"."
                return
            }
            try await adopt(data, origin: .remote(url: remote))
        } catch {
            lastError = isRefresh
                ? "Could not refresh the feed: \(error.localizedDescription)"
                : "Could not download the feed: \(error.localizedDescription)"
        }
    }

    func refresh() async {
        guard case .remote(let url) = summary?.origin else { return }
        await importFeed(from: url, isRefresh: true)
    }

    /// Parse, adopt and persist a feed's bytes.
    private func adopt(_ data: Data, origin: FeedSummary.Origin) async throws {
        let feed = try GTSSReader.load(zipData: data)
        let adapted = GTSSAdapter.adapt(feed)

        guard !adapted.intersections.isEmpty else {
            lastError = feed.issues.first { $0.severity == .error }?.message
                ?? "That feed has no usable intersections."
            return
        }

        try data.write(to: storedZipURL, options: .atomic)

        let summary = FeedSummary(
            agencyName: feed.agencyName,
            signalCount: feed.signals.count,
            approachCount: feed.approaches.count,
            intersectionCount: adapted.intersections.count,
            importedAt: Date(),
            origin: origin,
            warnings: (feed.issues + adapted.issues)
                .filter { $0.severity == .warning }
                .map(\.message),
            errors: feed.issues.filter { $0.severity == .error }.map(\.message)
        )

        self.intersections = adapted.intersections
        self.summary = summary
        self.lastError = nil
        persist(summary)
    }

    func removeFeed() {
        try? fileManager.removeItem(at: storedZipURL)
        defaults.removeObject(forKey: summaryKey)
        intersections = []
        summary = nil
    }

    // MARK: - Persistence

    private func persist(_ summary: FeedSummary) {
        guard let data = try? JSONEncoder().encode(summary) else { return }
        defaults.set(data, forKey: summaryKey)
    }

    /// Re-read the stored zip on launch. The summary is cached, but the
    /// intersections are rebuilt so there is only one parser in the app.
    private func restore() {
        guard let data = defaults.data(forKey: summaryKey),
              let summary = try? JSONDecoder().decode(FeedSummary.self, from: data),
              let zipData = try? Data(contentsOf: storedZipURL)
        else { return }

        guard let feed = try? GTSSReader.load(zipData: zipData) else {
            lastError = "The saved GTSS feed could not be read. Import it again."
            return
        }
        self.intersections = GTSSAdapter.intersections(from: feed)
        self.summary = summary
    }

    // MARK: - Link handling

    /// Turn a share link into something that returns the file itself.
    ///
    /// Google Drive's share URLs render a preview page; the `uc?export=download`
    /// form serves the bytes. Dropbox needs `dl=1` for the same reason.
    /// Anything else is returned unchanged.
    static func directDownloadURL(for url: URL) -> URL {
        let text = url.absoluteString

        if text.contains("drive.google.com") {
            if let id = driveFileID(in: url) {
                return URL(string: "https://drive.google.com/uc?export=download&id=\(id)") ?? url
            }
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
