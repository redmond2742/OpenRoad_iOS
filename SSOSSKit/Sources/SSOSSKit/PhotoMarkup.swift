//
//  PhotoMarkup.swift
//  SSOSSKit
//
//  Circling the thing in the picture.
//
//  A sight-distance frame is a whole street scene, and the branch blocking the
//  head is a small part of it. Handing that photograph to somebody who was not
//  there means also telling them where to look, and an arrow drawn round the
//  problem does that better than any caption.
//
//  Two rules shape this file:
//
//  Markup is kept *beside* the photograph, never burned into it. The frame cut
//  from the video is the evidence, and evidence that has been drawn on is worth
//  less than evidence that has not. The shapes are flattened onto a copy at the
//  moment of export and the original is never touched.
//
//  Shapes are stored in normalised coordinates, so the same annotation lands in
//  the same place on the 4K original, on a 1600-pixel export copy and on a PDF
//  page. A rectangle stored in pixels would have to be rewritten every time the
//  export settings changed.
//

import Foundation

/// What can be drawn round something.
///
/// Two shapes, no more. The question a marked-up photo answers is "which part of
/// this", and a box or a ring answers it; freehand, text and arrows are a
/// drawing tool, which is a different thing to build and a different thing to
/// maintain.
public enum MarkupShape: String, Codable, CaseIterable, Sendable {
    case rectangle
    case ellipse

    public var title: String {
        switch self {
        case .rectangle: "Rectangle"
        case .ellipse: "Circle"
        }
    }

    public var symbolName: String {
        switch self {
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        }
    }
}

/// One shape drawn on one photograph.
public struct MarkupAnnotation: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var shape: MarkupShape
    /// Where it sits, as fractions of the image's width and height.
    public var rect: NormalisedRect

    public init(id: UUID = UUID(), shape: MarkupShape, rect: NormalisedRect) {
        self.id = id
        self.shape = shape
        self.rect = rect.standardized
    }

    /// Too small to have been meant.
    ///
    /// A tap that moves three pixels is a tap, not a rectangle, and without this
    /// every stray touch leaves an invisible speck in the file.
    public var isNegligible: Bool {
        rect.width < Self.minimumSide && rect.height < Self.minimumSide
    }

    /// As a fraction of the image's edge — about a fingertip on a phone-sized
    /// preview.
    public static let minimumSide: Double = 0.01
}

/// How urgently somebody should look at what the photograph shows.
///
/// Deliberately not a tag. A tag says what the photograph *is* — obstructed,
/// clear, damaged — and lives forever on the record. This says what the person
/// assembling one handout wants done about it, which is a different judgement,
/// made later, by somebody who may not have been there. Two crews reading the
/// same obstruction can reasonably rank it differently.
public enum MarkupPriority: String, Codable, CaseIterable, Sendable {
    case low
    case normal
    case high

    public var title: String {
        switch self {
        case .low: "Low"
        case .normal: "Normal"
        case .high: "High"
        }
    }

    /// What the PDF prints. Nil for normal: every page would carry the word
    /// otherwise, and a label on all of them flags nothing.
    public var printedLabel: String? {
        switch self {
        case .low: "LOW PRIORITY"
        case .normal: nil
        case .high: "HIGH PRIORITY"
        }
    }

    public var symbolName: String {
        switch self {
        case .low: "flag"
        case .normal: "flag.slash"
        case .high: "flag.fill"
        }
    }

    /// Whether this is worth saying anything about at all.
    public var isDefault: Bool { self == .normal }
}

/// Every shape on one photograph.
///
/// Keyed by `TaggablePhoto.id` — `"<recordingID>/<fileName>"` — which is the
/// same key the observation store files a tag under. Re-processing a drive
/// rewrites the frames under those names, and markup drawn on the old frame no
/// longer describes the new one; `imageModifiedAt` is what lets that be
/// detected rather than silently misplaced.
public struct PhotoMarkup: Codable, Hashable, Sendable, Identifiable {
    public var photoID: String
    public var annotations: [MarkupAnnotation]

    /// A sentence to print under the picture in a PDF.
    ///
    /// A shape says *where* to look; this says *what about it*. Separate from
    /// `Observation.note`, which is a reviewer's remark about the finding and
    /// travels with the record forever — this is written for one handout, about
    /// one photograph, and is thrown away with the rest of the markup when a
    /// drive is re-processed.
    public var note: String?

    /// How urgently it wants attention. Normal unless somebody says otherwise.
    public var priority: MarkupPriority

    public var updatedAt: Date

    public var id: String { photoID }

    public init(
        photoID: String,
        annotations: [MarkupAnnotation] = [],
        note: String? = nil,
        priority: MarkupPriority = .normal,
        updatedAt: Date = Date()
    ) {
        self.photoID = photoID
        self.annotations = annotations
        self.note = note
        self.priority = priority
        self.updatedAt = updatedAt
    }

    /// Written before notes and priorities existed, so those keys can be absent.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        photoID = try container.decode(String.self, forKey: .photoID)
        annotations = try container.decodeIfPresent(
            [MarkupAnnotation].self, forKey: .annotations
        ) ?? []
        note = try container.decodeIfPresent(String.self, forKey: .note)
        priority = try container
            .decodeIfPresent(MarkupPriority.self, forKey: .priority) ?? .normal
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }

    /// Nothing has been added to this photograph at all.
    ///
    /// A raised or lowered priority counts, even with no shapes and no words:
    /// somebody deliberately said this one matters more than the rest, and
    /// throwing that away because the note was left blank would lose it.
    public var isEmpty: Bool {
        annotations.isEmpty && !hasNote && priority.isDefault
    }

    /// Whether anything was drawn on it, as distinct from written about it.
    ///
    /// The two are counted separately everywhere it matters: shapes change the
    /// exported image and are declared in the bundle manifest, a note changes
    /// only the PDF page around it.
    public var hasShapes: Bool { !annotations.isEmpty }

    public var hasNote: Bool {
        guard let note else { return false }
        return !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The stroke width to draw with, in pixels, for an image of this size.
    ///
    /// Scaled to the image rather than fixed, so a line that reads correctly on
    /// a 4K frame still reads correctly on the 1600-pixel copy in a bundle.
    /// Floored so a small thumbnail does not end up with a hairline.
    public static func lineWidth(forImageOfLongEdge pixels: Double) -> Double {
        max(2, pixels * 0.004)
    }
}

extension NormalisedRect {

    /// The same rectangle with a positive width and height.
    ///
    /// A drag runs in whichever direction the finger went, so three of the four
    /// possible gestures produce negative extents.
    public var standardized: NormalisedRect {
        NormalisedRect(
            x: width < 0 ? x + width : x,
            y: height < 0 ? y + height : y,
            width: abs(width),
            height: abs(height)
        )
    }

    /// Scaled onto an image or a page of this size.
    public func scaled(width: Double, height: Double) -> (
        x: Double, y: Double, width: Double, height: Double
    ) {
        (x * width, y * height, self.width * width, self.height * height)
    }
}
