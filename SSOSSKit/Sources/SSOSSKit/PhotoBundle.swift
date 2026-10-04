//
//  PhotoBundle.swift
//  SSOSSKit
//
//  The shape of an exported photo bundle: what a desktop tool reads when a
//  survey is handed over as a single zip.
//
//  It lives here rather than in the app because it is a contract with something
//  outside the app, and a contract wants a version number, a test and a place
//  that cannot reach into a view. Everything is denormalised on purpose — a
//  reader should never have to resolve an id against a feed it does not have.
//

import Foundation

/// One photo as the bundle describes it.
public struct PhotoBundleEntry: Codable, Sendable, Hashable {
    /// Where the image sits inside the zip.
    public var file: String
    /// Which drive produced it, and the name it has on the phone. Together they
    /// identify the photo, and they are what a later export of the same photo
    /// will carry, so a desktop tool can recognise a re-export as the same thing.
    public var recordingID: UUID
    public var fileName: String

    public var kind: PhotoKind
    /// "NB approach of California Blvd & Lacassie Ave".
    public var caption: String
    /// "#4000023 · 325 ft".
    public var detail: String
    /// When the vehicle passed the thing photographed.
    public var observedAt: Date

    /// Where the thing photographed is.
    public var subjectLocation: GeoPoint?
    /// Where the vehicle was when the shutter fell. Different from the subject
    /// by design — a sight-distance frame is taken hundreds of feet away, and
    /// which of the two a map wants depends on the question.
    public var cameraLocation: GeoPoint?

    /// What it has been classified as, or nil for a photo nobody has judged yet.
    ///
    /// Nil is the reason untagged photos are in the bundle at all: they are the
    /// work still to do, and `tag-schemes.json` carries the vocabulary to do it
    /// with.
    public var tag: PhotoBundleTag?

    public var approach: PhotoBundleApproach?
    public var pavement: PhotoBundlePavement?
    public var asset: PhotoBundleAsset?

    /// True when shapes were drawn onto the exported copy of this image.
    ///
    /// Always present, never omitted, because its absence is the answer that
    /// matters: a reader checking whether a photograph is the untouched frame
    /// must be able to tell "no markup" from "written by a build that could not
    /// mark up". The originals on the phone are never altered either way.
    public var isMarkedUp: Bool

    /// Written by hand for one reason: the three fields whose *absence* is the
    /// answer must be present and null, not left out.
    ///
    /// `JSONEncoder` omits nil, which would make an unclassified photo and a
    /// photo written by some older version look identical to a reader — and
    /// "not judged yet" is precisely the state the desktop side works through.
    /// The kind-specific blocks below it are left to the default treatment,
    /// where absence really does mean "not that kind of photo".
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(file, forKey: .file)
        try container.encode(recordingID, forKey: .recordingID)
        try container.encode(fileName, forKey: .fileName)
        try container.encode(kind, forKey: .kind)
        try container.encode(caption, forKey: .caption)
        try container.encode(detail, forKey: .detail)
        try container.encode(observedAt, forKey: .observedAt)
        try container.encode(subjectLocation, forKey: .subjectLocation)
        try container.encode(cameraLocation, forKey: .cameraLocation)
        try container.encode(tag, forKey: .tag)
        try container.encodeIfPresent(approach, forKey: .approach)
        try container.encodeIfPresent(pavement, forKey: .pavement)
        try container.encodeIfPresent(asset, forKey: .asset)
        try container.encode(isMarkedUp, forKey: .isMarkedUp)
    }

    /// Spelled out because writing both halves of `Codable` by hand suppresses
    /// the synthesized keys. Every name matches its property, so the JSON is
    /// exactly what it was before this was written down.
    enum CodingKeys: String, CodingKey {
        case file, recordingID, fileName, kind, caption, detail, observedAt
        case subjectLocation, cameraLocation, tag, approach, pavement, asset
        case isMarkedUp
    }

    /// Hand-written for the same reason `PhotoBundleManifest`'s is: the
    /// synthesized decoder would demand `isMarkedUp`, and a manifest written by
    /// any earlier build has no such key. A bundle is a durable artefact people
    /// keep — it has to still read a year later.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        file = try container.decode(String.self, forKey: .file)
        recordingID = try container.decode(UUID.self, forKey: .recordingID)
        fileName = try container.decode(String.self, forKey: .fileName)
        kind = try container.decode(PhotoKind.self, forKey: .kind)
        caption = try container.decode(String.self, forKey: .caption)
        detail = try container.decode(String.self, forKey: .detail)
        observedAt = try container.decode(Date.self, forKey: .observedAt)
        subjectLocation = try container.decodeIfPresent(GeoPoint.self, forKey: .subjectLocation)
        cameraLocation = try container.decodeIfPresent(GeoPoint.self, forKey: .cameraLocation)
        tag = try container.decodeIfPresent(PhotoBundleTag.self, forKey: .tag)
        approach = try container.decodeIfPresent(PhotoBundleApproach.self, forKey: .approach)
        pavement = try container.decodeIfPresent(PhotoBundlePavement.self, forKey: .pavement)
        asset = try container.decodeIfPresent(PhotoBundleAsset.self, forKey: .asset)
        isMarkedUp = try container.decodeIfPresent(Bool.self, forKey: .isMarkedUp) ?? false
    }

    public init(
        file: String, recordingID: UUID, fileName: String, kind: PhotoKind,
        caption: String, detail: String, observedAt: Date,
        subjectLocation: GeoPoint? = nil, cameraLocation: GeoPoint? = nil,
        tag: PhotoBundleTag? = nil, approach: PhotoBundleApproach? = nil,
        pavement: PhotoBundlePavement? = nil, asset: PhotoBundleAsset? = nil,
        isMarkedUp: Bool = false
    ) {
        self.file = file
        self.recordingID = recordingID
        self.fileName = fileName
        self.kind = kind
        self.caption = caption
        self.detail = detail
        self.observedAt = observedAt
        self.subjectLocation = subjectLocation
        self.cameraLocation = cameraLocation
        self.tag = tag
        self.approach = approach
        self.pavement = pavement
        self.asset = asset
        self.isMarkedUp = isMarkedUp
    }
}

/// A classification, said twice over: the id to match on and the label and role
/// to read.
public struct PhotoBundleTag: Codable, Sendable, Hashable {
    public var id: TagID
    public var label: String
    /// `ok`, `problem` or `indeterminate` — what the tag *means*, which is the
    /// part that survives someone renaming it.
    public var role: TagRole
    public var reviewedAt: Date
    /// Set when the classification was corrected after the fact.
    public var amendedAt: Date?
    public var note: String?

    public init(
        id: TagID, label: String, role: TagRole,
        reviewedAt: Date, amendedAt: Date? = nil, note: String? = nil
    ) {
        self.id = id
        self.label = label
        self.role = role
        self.reviewedAt = reviewedAt
        self.amendedAt = amendedAt
        self.note = note
    }
}

/// The signal approach a sight-distance or close-up frame belongs to.
public struct PhotoBundleApproach: Codable, Sendable, Hashable {
    public var signalID: String
    public var signalNumber: Int
    public var leg: Int?
    public var legName: String?
    /// The agency's own approach identifier, where the feed supplies one.
    public var approachID: String?
    public var streetNames: [String]
    public var sightDistanceFeet: Double
    public var postedSpeedMph: Int?

    public init(
        signalID: String, signalNumber: Int, leg: Int? = nil, legName: String? = nil,
        approachID: String? = nil, streetNames: [String],
        sightDistanceFeet: Double, postedSpeedMph: Int? = nil
    ) {
        self.signalID = signalID
        self.signalNumber = signalNumber
        self.leg = leg
        self.legName = legName
        self.approachID = approachID
        self.streetNames = streetNames
        self.sightDistanceFeet = sightDistanceFeet
        self.postedSpeedMph = postedSpeedMph
    }
}

/// What the accelerometer measured, for a pavement frame. Not a judgement —
/// a person's judgement of it is the `tag`.
public struct PhotoBundlePavement: Codable, Sendable, Hashable {
    public var segmentID: String
    public var severity: PavementSeverity
    public var peakG: Double

    public init(segmentID: String, severity: PavementSeverity, peakG: Double) {
        self.segmentID = segmentID
        self.severity = severity
        self.peakG = peakG
    }
}

/// A roadside asset, named as its CSV named it.
public struct PhotoBundleAsset: Codable, Sendable, Hashable {
    public var name: String
    public var type: String?

    public init(name: String, type: String? = nil) {
        self.name = name
        self.type = type
    }
}

/// The bundle's index.
public struct PhotoBundleManifest: Codable, Sendable, Hashable {
    /// What this file is, so a reader can recognise it before trusting a field
    /// of it.
    public var format: String
    /// Bumped when a field changes meaning. A reader that does not know a
    /// version should say so rather than guess.
    public var version: Int
    public var exportedAt: Date
    /// Which build wrote it, for when a bundle turns up months later with
    /// something odd in it.
    public var application: String
    /// True when the images are re-encoded copies rather than the frames the
    /// phone cut from the video.
    public var photosAreResized: Bool
    /// How the images are arranged. Every entry's `file` says where its own
    /// image is either way; this is here so a reader can tell at a glance
    /// without walking them.
    public var layout: PhotoBundle.Layout
    public var photos: [PhotoBundleEntry]

    public init(
        format: String = PhotoBundle.format,
        version: Int = PhotoBundle.version,
        exportedAt: Date,
        application: String,
        photosAreResized: Bool,
        layout: PhotoBundle.Layout = .byDrive,
        photos: [PhotoBundleEntry]
    ) {
        self.format = format
        self.version = version
        self.exportedAt = exportedAt
        self.application = application
        self.photosAreResized = photosAreResized
        self.layout = layout
        self.photos = photos
    }

    /// Hand-written so a bundle from a build that predates the flat layout
    /// still decodes: it had no `layout`, and grouping by drive is what it did.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        format = try container.decode(String.self, forKey: .format)
        version = try container.decode(Int.self, forKey: .version)
        exportedAt = try container.decode(Date.self, forKey: .exportedAt)
        application = try container.decode(String.self, forKey: .application)
        photosAreResized = try container.decode(Bool.self, forKey: .photosAreResized)
        layout = try container.decodeIfPresent(
            PhotoBundle.Layout.self, forKey: .layout
        ) ?? .byDrive
        photos = try container.decode([PhotoBundleEntry].self, forKey: .photos)
    }
}

public enum PhotoBundle {

    public static let format = "openroad.photo-bundle"
    public static let version = 1

    public static let manifestPath = "manifest.json"
    public static let schemesPath = "tag-schemes.json"
    public static let readmePath = "README.txt"
    public static let photosDirectory = "photos"
    public static let imagesDirectory = "images"

    /// How the images are arranged inside the zip.
    public enum Layout: String, Codable, Sendable, CaseIterable {
        /// `photos/<drive>/<kind>/<the name the phone gave it>`. Grouped by
        /// drive and then by kind, which is what keeps a sight-distance frame
        /// and the close-up taken on the same pass — same drive, same second,
        /// different question — from colliding on a name.
        case byDrive
        /// `images/<signal>-<streets>-<direction>.jpg`, every photograph in one
        /// folder. Nothing has to be resolved against the manifest to know what
        /// a file is, which is what someone flicking through a folder or
        /// dropping the lot into a report actually wants.
        case flat
    }

    /// Where one photo goes inside the zip, grouped by drive.
    public static func path(
        recordingID: UUID, kind: PhotoKind, fileName: String
    ) -> String {
        "\(photosDirectory)/\(recordingID.uuidString)/\(kind.rawValue)/\(fileName)"
    }

    // MARK: - The flat layout

    /// A name that says what the photograph is of, without its extension.
    ///
    /// For the two kinds cut against a signal that is the signal number, the
    /// streets and the direction of travel — "4000023-California Blvd &
    /// Lacassie Ave-NB" — which is how the people who drive these approaches
    /// refer to them.
    ///
    /// A close-up carries `-closeup` and the distance it was taken from —
    /// there is one sight-distance frame per approach but several close-ups of
    /// it on the same pass, and "closeup-150ft" says which one where a bare
    /// number would only say it was not the first. Pavement and assets have no
    /// approach to be named after and fall back to what does identify them.
    public static func descriptiveName(for entry: PhotoBundleEntry) -> String {
        var parts: [String] = []

        if let approach = entry.approach {
            parts.append(String(approach.signalNumber))
            let streets = approach.streetNames
                .filter { !$0.isEmpty }
                .joined(separator: " & ")
            if !streets.isEmpty { parts.append(streets) }
            if let leg = approach.legName, !leg.isEmpty { parts.append(leg) }
            if entry.kind == .signal {
                let feet = Int(approach.sightDistanceFeet.rounded())
                // Zero feet is the closest point of approach, not a distance.
                parts.append(feet > 0 ? "closeup-\(feet)ft" : "closeup-at-signal")
            }
        } else if let asset = entry.asset {
            parts.append("asset")
            parts.append(asset.name)
        } else if let pavement = entry.pavement {
            parts.append("pavement")
            parts.append(pavement.severity.rawValue)
            parts.append(pavement.segmentID)
        }

        let name = parts.map(sanitised).filter { !$0.isEmpty }.joined(separator: "-")
        // Nothing identifying survived — a signal photo from a feed with no
        // street names, say. The name it has on the phone is still unique.
        return name.isEmpty ? sanitised((entry.fileName as NSString).deletingPathExtension) : name
    }

    /// Strip what a file name cannot carry.
    ///
    /// Slashes are the dangerous one — a street called "N/B Frontage" would
    /// otherwise write a directory — and the rest is housekeeping so the zip
    /// opens the same way on every system.
    static func sanitised(_ text: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<>")
            .union(.controlCharacters)
        return text
            .components(separatedBy: forbidden)
            .joined(separator: " ")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Where each entry's image goes under the flat layout, in the order given.
    ///
    /// Computed over the whole set rather than one at a time, because
    /// uniqueness is a property of the set: two drives over the same approach
    /// describe themselves identically, and the second one has to be told
    /// apart. The first keeps the plain name and later ones are numbered, so
    /// the common case — one photograph per approach — reads exactly as asked
    /// for and nothing is ever silently overwritten.
    public static func flatPaths(for entries: [PhotoBundleEntry]) -> [String] {
        var used: Set<String> = []
        var paths: [String] = []
        paths.reserveCapacity(entries.count)

        for entry in entries {
            let ext = (entry.fileName as NSString).pathExtension
            let base = descriptiveName(for: entry)

            var candidate = base
            var suffix = 2
            while used.contains(candidate.lowercased()) {
                candidate = "\(base)-\(suffix)"
                suffix += 1
            }
            used.insert(candidate.lowercased())

            paths.append(
                ext.isEmpty
                    ? "\(imagesDirectory)/\(candidate)"
                    : "\(imagesDirectory)/\(candidate).\(ext)"
            )
        }

        return paths
    }

    /// The note that travels with the bundle, for whoever opens it without
    /// having been told what it is.
    public static func readme(
        photoCount: Int, resized: Bool, layout: Layout = .byDrive
    ) -> String {
        let images: String
        switch layout {
        case .byDrive:
            images = """
                photos/<drive>/<kind>/<file>.jpg
                    The images, grouped by the drive that produced them.
                """
        case .flat:
            images = """
                images/<signal>-<streets>-<direction>.jpg
                    The images, all in one folder and named after what they show —
                    "4000023-California Blvd & Lacassie Ave-NB.jpg". Close-ups of
                    the same approach carry the distance they were taken from —
                    "-closeup-150ft", "-closeup-at-signal". Where two drives covered
                    one approach the second is numbered "-2", so nothing is
                    overwritten. Pavement and asset photographs have no approach to
                    be named after and are named for what does identify them.
                """
        }

        return readmeBody(photoCount: photoCount, resized: resized, images: images)
    }

    private static func readmeBody(
        photoCount: Int, resized: Bool, images: String
    ) -> String {
        """
        OpenRoad photo bundle
        =====================

        \(photoCount) photograph\(photoCount == 1 ? "" : "s") from a road survey, with
        everything known about \(photoCount == 1 ? "it" : "them").

        manifest.json
            format "\(format)", version \(version). One entry per photograph under
            "photos". Each carries the path of its image inside this zip, when it
            was taken, where the subject is ("subjectLocation") and where the
            vehicle was ("cameraLocation"), and what it has been classified as
            ("tag").

            A "tag" of null means nobody has classified that photograph yet. Those
            are the ones to work through — the images are all here, untouched.

        tag-schemes.json
            The vocabulary, one scheme per kind of photograph. Every tag has an
            id, a label and a role: "ok", "problem" or "indeterminate". Classify
            an untagged photograph by writing one of these ids into its entry.

        \(images)

            \(resized
                ? "Resized copies, made for sharing — the originals stay on the phone."
                : "The frames as the phone cut them from the video.")
            Where the phone recorded a position for a frame, it is in the image's
            EXIF as well as in the manifest.
        """
    }
}
