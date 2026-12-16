//
//  SharedBundleStore.swift
//  SSOSS
//

import Foundation
import SSOSSKit

/// A photo bundle someone else exported, unpacked on this phone to look at.
///
/// Kept apart from this phone's own drives on purpose. A bundle carries the
/// photos and what was said about them, not the video or the processing
/// results a drive here is built from, so folding it into the Library would
/// make drives that cannot be reprocessed and tags that belong to someone
/// else's review. Here it is exactly what it was when it was sent.
struct SharedBundle: Identifiable, Hashable {
    let id: UUID
    let directory: URL
    var info: SharedBundleInfo
    var manifest: PhotoBundleManifest
    var schemes: TagSchemes?

    func imageURL(_ entry: PhotoBundleEntry) -> URL {
        directory.appendingPathComponent(entry.file)
    }

    func trackURL(_ drive: PhotoBundleDrive) -> URL? {
        drive.track.map { directory.appendingPathComponent($0) }
    }

    /// The tag as the sender's scheme defines it, for its colour and symbol.
    func schemeTag(for entry: PhotoBundleEntry) -> Tag? {
        guard let tag = entry.tag else { return nil }
        return schemes?[entry.kind].tag(for: tag.id)
    }
}

/// What this phone knows about a bundle beyond its manifest.
struct SharedBundleInfo: Codable, Hashable {
    var importedAt: Date
    /// The file it arrived as, for telling two imports apart.
    var sourceName: String
    /// Photos the manifest listed whose image was not in the zip.
    var missingPhotoCount: Int
    var byteCount: Int
}

enum SharedBundleError: LocalizedError {
    case notABundle
    case newerVersion(Int)
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .notABundle:
            "This file is not an OpenRoad photo bundle. Export one from Process › "
                + "Bundles on the phone that took the photos."
        case .newerVersion(let version):
            "This bundle was made by a newer version of OpenRoad (format \(version)). "
                + "Update OpenRoad to open it."
        case .unreadable(let reason):
            "The bundle could not be read: \(reason)."
        }
    }
}

@MainActor
final class SharedBundleStore: ObservableObject {

    @Published private(set) var bundles: [SharedBundle] = []
    @Published private(set) var isImporting = false
    /// Set when an import finishes, so whichever screen is showing can open
    /// it. Cleared by the screen that does.
    @Published var justImported: UUID?
    /// Set when an import fails, for an alert.
    @Published var importError: String?

    let root: URL
    private let fileManager = FileManager.default

    nonisolated static let infoFileName = "import.json"

    init(root: URL = SharedBundleStore.defaultRoot) {
        self.root = root
        try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        reload()
        clearAbandonedImports()
    }

    nonisolated static var defaultRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Shared Bundles", isDirectory: true)
    }

    func bundle(id: UUID) -> SharedBundle? {
        bundles.first { $0.id == id }
    }

    func reload() {
        let folders = (try? fileManager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil
        )) ?? []
        let decoder = SSOSSCoding.makeDecoder()
        bundles = folders.compactMap { folder in
            guard let id = UUID(uuidString: folder.lastPathComponent),
                  let manifestData = try? Data(
                      contentsOf: folder.appendingPathComponent(PhotoBundle.manifestPath)
                  ),
                  let manifest = try? decoder.decode(PhotoBundleManifest.self, from: manifestData),
                  let infoData = try? Data(
                      contentsOf: folder.appendingPathComponent(Self.infoFileName)
                  ),
                  let info = try? decoder.decode(SharedBundleInfo.self, from: infoData)
            else { return nil }
            let schemes = (try? Data(
                contentsOf: folder.appendingPathComponent(PhotoBundle.schemesPath)
            )).flatMap { try? decoder.decode(TagSchemes.self, from: $0) }
            return SharedBundle(
                id: id, directory: folder, info: info, manifest: manifest, schemes: schemes
            )
        }
        .sorted { $0.info.importedAt > $1.info.importedAt }
    }

    // MARK: - Importing

    /// Unpack a bundle from a file the user picked or opened in OpenRoad.
    ///
    /// The same bundle opened twice is recognised by when it was exported and
    /// what it holds, and the copy already here is opened instead of a second
    /// one being made.
    ///
    /// - Parameter open: set `justImported` when done, for a bundle opened in
    ///   OpenRoad from another app, where nothing on screen asked for it.
    func importBundle(from url: URL, open: Bool = false) async {
        guard !isImporting else { return }
        isImporting = true
        defer { isImporting = false }

        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let root = self.root
        let existing = bundles.map { ($0.id, $0.manifest) }
        do {
            let outcome = try await Task.detached(priority: .userInitiated) {
                try Self.unpack(url, into: root, existing: existing)
            }.value
            reload()
            if open { justImported = outcome }
        } catch {
            importError = error.localizedDescription
        }
        removeInboxCopy(url)
    }

    func remove(_ id: UUID) {
        guard let bundle = bundle(id: id) else { return }
        try? fileManager.removeItem(at: bundle.directory)
        reload()
    }

    /// The work, off the main actor. Returns the id of the bundle to open.
    nonisolated private static func unpack(
        _ source: URL, into root: URL, existing: [(UUID, PhotoBundleManifest)]
    ) throws -> UUID {
        let manager = FileManager.default

        // Read through a coordinated copy: a file in iCloud Drive or another
        // provider may not be on the phone yet, and the coordinator fetches it.
        let local = manager.temporaryDirectory
            .appendingPathComponent("incoming-\(UUID().uuidString).zip")
        defer { try? manager.removeItem(at: local) }
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(
            readingItemAt: source, options: .withoutChanges, error: &coordinationError
        ) { readable in
            do { try manager.copyItem(at: readable, to: local) } catch { copyError = error }
        }
        if let error = coordinationError ?? copyError {
            throw SharedBundleError.unreadable(error.localizedDescription)
        }

        let zip: MiniZip
        do {
            zip = try MiniZip(contentsOf: local)
        } catch {
            throw SharedBundleError.notABundle
        }
        guard let prefix = PhotoBundle.rootPrefix(in: zip.paths),
              let manifestData = try zip.data(atPath: prefix + PhotoBundle.manifestPath),
              let manifest = try? SSOSSCoding.makeDecoder()
                  .decode(PhotoBundleManifest.self, from: manifestData),
              manifest.format == PhotoBundle.format
        else { throw SharedBundleError.notABundle }
        guard manifest.version <= PhotoBundle.version else {
            throw SharedBundleError.newerVersion(manifest.version)
        }

        if let match = existing.first(where: { _, other in
            other.exportedAt == manifest.exportedAt
                && other.application == manifest.application
                && other.photos.map(\.file) == manifest.photos.map(\.file)
        }) {
            return match.0
        }

        // Unpacked beside the finished bundles under a name `reload` ignores,
        // then renamed into place, so a half-written import never shows up.
        let id = UUID()
        let staging = root.appendingPathComponent(".importing-\(id.uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        var finished = false
        defer { if !finished { try? manager.removeItem(at: staging) } }

        func extract(_ path: String) throws -> Bool {
            // The manifest came from somewhere else; a path that climbs out of
            // the folder is refused, never followed.
            guard PhotoBundle.isSafeRelativePath(path),
                  let data = try zip.data(atPath: prefix + path)
            else { return false }
            let destination = staging.appendingPathComponent(path)
            try manager.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: destination)
            return true
        }

        var bytes = 0
        try manifestData.write(to: staging.appendingPathComponent(PhotoBundle.manifestPath))
        bytes += manifestData.count
        if let schemes = try zip.data(atPath: prefix + PhotoBundle.schemesPath) {
            try schemes.write(to: staging.appendingPathComponent(PhotoBundle.schemesPath))
            bytes += schemes.count
        }

        var missing = 0
        for entry in manifest.photos {
            try Task.checkCancellation()
            do {
                if try !extract(entry.file) { missing += 1 }
            } catch is MiniZipError {
                // One damaged image should not cost the rest of the bundle.
                missing += 1
            }
        }
        for drive in manifest.drives {
            if let track = drive.track { _ = try? extract(track) }
        }

        bytes += Self.size(of: staging)
        let info = SharedBundleInfo(
            importedAt: Date(),
            sourceName: source.lastPathComponent,
            missingPhotoCount: missing,
            byteCount: bytes
        )
        try SSOSSCoding.makeEncoder().encode(info)
            .write(to: staging.appendingPathComponent(infoFileName))

        try manager.moveItem(
            at: staging, to: root.appendingPathComponent(id.uuidString, isDirectory: true)
        )
        finished = true
        return id
    }

    nonisolated private static func size(of folder: URL) -> Int {
        let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.fileSizeKey]
        )
        var total = 0
        while let url = enumerator?.nextObject() as? URL {
            total += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        return total
    }

    /// A file opened in OpenRoad from another app arrives as a copy in
    /// Documents/Inbox, which the system leaves for the app to tidy. Only that
    /// copy is removed — never a file picked from Files, which is the user's.
    private func removeInboxCopy(_ url: URL) {
        let inbox = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Inbox", isDirectory: true)
            .standardizedFileURL.path
        guard url.standardizedFileURL.path.hasPrefix(inbox + "/") else { return }
        try? fileManager.removeItem(at: url)
    }

    /// Staging folders left by an import the app was killed in the middle of.
    private func clearAbandonedImports() {
        let folders = (try? fileManager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: []
        )) ?? []
        for folder in folders where folder.lastPathComponent.hasPrefix(".importing-") {
            try? fileManager.removeItem(at: folder)
        }
    }
}
