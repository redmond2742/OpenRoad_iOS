//
//  PhotoMarkupTests.swift
//  SSOSSKitTests
//
//  Shapes drawn on a photograph, and the coordinates that keep them there.
//

import Testing
import Foundation
@testable import SSOSSKit

@Suite("Photo markup")
struct PhotoMarkupTests {

    // MARK: - Coordinates

    /// A drag runs whichever way the finger went. Three of the four directions
    /// produce a negative extent, and a rectangle with a negative width strokes
    /// nothing at all.
    @Test("a rectangle dragged backwards still describes the same region")
    func backwardsDragIsStandardized() {
        let forwards = NormalisedRect(x: 0.2, y: 0.3, width: 0.4, height: 0.2)
        let backwards = NormalisedRect(x: 0.6, y: 0.5, width: -0.4, height: -0.2)

        // Within floating-point noise rather than exactly: standardizing runs
        // `x + width`, and 0.6 + (-0.4) is not bit-identical to 0.2.
        let flipped = backwards.standardized
        #expect(abs(flipped.x - forwards.x) < 1e-12)
        #expect(abs(flipped.y - forwards.y) < 1e-12)
        #expect(abs(flipped.width - forwards.width) < 1e-12)
        #expect(abs(flipped.height - forwards.height) < 1e-12)

        #expect(forwards.standardized == forwards, "already forwards, unchanged")
    }

    @Test("an annotation standardizes the rect it is built with")
    func annotationStandardizesOnInit() {
        let annotation = MarkupAnnotation(
            shape: .ellipse,
            rect: NormalisedRect(x: 0.9, y: 0.9, width: -0.5, height: -0.5)
        )

        #expect(annotation.rect.x == 0.4)
        #expect(annotation.rect.y == 0.4)
        #expect(annotation.rect.width == 0.5)
        #expect(annotation.rect.height == 0.5)
    }

    /// The whole reason coordinates are normalised: the same shape has to land
    /// in the same place on the 4K original and on the 1600-pixel export copy.
    @Test("the same shape lands proportionally on any size of image")
    func shapeScalesWithTheImage() {
        let rect = NormalisedRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25)

        let full = rect.scaled(width: 3840, height: 2160)
        #expect(full.x == 960)
        #expect(full.y == 1080)
        #expect(full.width == 1920)
        #expect(full.height == 540)

        let small = rect.scaled(width: 1600, height: 900)
        // Same fractions of the frame, so the shape covers the same part of it.
        #expect(small.x / 1600 == full.x / 3840)
        #expect(small.height / 900 == full.height / 2160)
    }

    // MARK: - Stray taps

    @Test("a tap is not a rectangle")
    func tapIsNegligible() {
        let tap = MarkupAnnotation(
            shape: .rectangle,
            rect: NormalisedRect(x: 0.5, y: 0.5, width: 0.001, height: 0.001)
        )
        #expect(tap.isNegligible)
    }

    /// A long thin box round a mast arm is deliberate, however narrow it is.
    @Test("a thin but long shape is kept")
    func thinShapeIsKept() {
        let sliver = MarkupAnnotation(
            shape: .rectangle,
            rect: NormalisedRect(x: 0.1, y: 0.1, width: 0.002, height: 0.6)
        )
        #expect(!sliver.isNegligible)
    }

    // MARK: - Line width

    /// A fixed pixel width would be a hairline on a 4K frame and a fat band on
    /// a thumbnail. Scaling to the image keeps it looking the same.
    @Test("the stroke scales with the image but never vanishes")
    func lineWidthScales() {
        #expect(PhotoMarkup.lineWidth(forImageOfLongEdge: 3840) > 
                PhotoMarkup.lineWidth(forImageOfLongEdge: 1600))
        #expect(PhotoMarkup.lineWidth(forImageOfLongEdge: 100) >= 2, "never a hairline")
        #expect(PhotoMarkup.lineWidth(forImageOfLongEdge: 0) >= 2)
    }

    // MARK: - Persistence

    @Test("markup survives a round trip through the store's encoding")
    func markupRoundTrips() throws {
        let original = PhotoMarkup(
            photoID: "6B29FC40-CA47-1067-B31D-00DD010662DA/frame-0001.jpg",
            annotations: [
                MarkupAnnotation(
                    shape: .rectangle,
                    rect: NormalisedRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4)
                ),
                MarkupAnnotation(
                    shape: .ellipse,
                    rect: NormalisedRect(x: 0.5, y: 0.5, width: 0.2, height: 0.2)
                )
            ],
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )

        let data = try SSOSSCoding.makeEncoder().encode([original])
        let decoded = try SSOSSCoding.makeDecoder().decode([PhotoMarkup].self, from: data)

        #expect(decoded == [original])
        #expect(decoded.first?.annotations.count == 2)
        #expect(decoded.first?.annotations.last?.shape == .ellipse)
    }

    @Test("an empty markup reads as empty")
    func emptyMarkup() {
        #expect(PhotoMarkup(photoID: "a/b.jpg").isEmpty)
        #expect(
            !PhotoMarkup(
                photoID: "a/b.jpg",
                annotations: [
                    MarkupAnnotation(
                        shape: .rectangle,
                        rect: NormalisedRect(x: 0, y: 0, width: 0.5, height: 0.5)
                    )
                ]
            ).isEmpty
        )
    }

    // MARK: - Notes

    /// A note and a shape are different claims. Shapes change the exported
    /// image and get declared in the manifest; a note changes only the page
    /// around it — so nothing may count one as the other.
    @Test("a note is not a shape")
    func noteIsNotAShape() {
        let noted = PhotoMarkup(photoID: "a/b.jpg", note: "Branch on the SE corner")
        #expect(noted.hasNote)
        #expect(!noted.hasShapes)
        #expect(!noted.isEmpty, "a photo with only a note still carries markup")

        let drawn = PhotoMarkup(
            photoID: "a/b.jpg",
            annotations: [
                MarkupAnnotation(
                    shape: .rectangle,
                    rect: NormalisedRect(x: 0, y: 0, width: 0.5, height: 0.5)
                )
            ]
        )
        #expect(drawn.hasShapes)
        #expect(!drawn.hasNote)
    }

    @Test("whitespace is not a note")
    func blankNoteIsNoNote() {
        #expect(!PhotoMarkup(photoID: "a/b.jpg", note: "   \n ").hasNote)
        #expect(PhotoMarkup(photoID: "a/b.jpg", note: "   ").isEmpty)
        #expect(!PhotoMarkup(photoID: "a/b.jpg", note: nil).hasNote)
    }

    @Test("a note survives a round trip")
    func noteRoundTrips() throws {
        let original = PhotoMarkup(
            photoID: "6B29FC40-CA47-1067-B31D-00DD010662DA/frame-0001.jpg",
            annotations: [
                MarkupAnnotation(
                    shape: .ellipse,
                    rect: NormalisedRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2)
                )
            ],
            note: "Sight line blocked by the oak",
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )

        let data = try SSOSSCoding.makeEncoder().encode([original])
        let decoded = try SSOSSCoding.makeDecoder().decode([PhotoMarkup].self, from: data)

        #expect(decoded == [original])
        #expect(decoded.first?.note == "Sight line blocked by the oak")
    }

    /// Markup written before notes existed has no such key.
    @Test("markup written before notes existed still decodes")
    func oldMarkupDecodes() throws {
        let json = """
        [{
          "photoID": "a/b.jpg",
          "annotations": [],
          "updatedAt": "2026-01-02T03:04:05.000Z"
        }]
        """

        let decoded = try SSOSSCoding.makeDecoder()
            .decode([PhotoMarkup].self, from: Data(json.utf8))

        let markup = try #require(decoded.first)
        #expect(markup.note == nil)
        #expect(!markup.hasNote)
        #expect(markup.isEmpty)
    }

    // MARK: - Priority

    /// Normal is the default and prints nothing. A flag on every page of a
    /// forty-page document flags nothing.
    @Test("only a raised or lowered priority is printed")
    func normalPrintsNothing() {
        #expect(MarkupPriority.normal.printedLabel == nil)
        #expect(MarkupPriority.high.printedLabel == "HIGH PRIORITY")
        #expect(MarkupPriority.low.printedLabel == "LOW PRIORITY")
        #expect(MarkupPriority.normal.isDefault)
        #expect(!MarkupPriority.high.isDefault)
    }

    /// Somebody deliberately said this one matters more than the rest. Throwing
    /// that away because they left the note blank would lose the decision.
    @Test("a priority on its own is markup worth keeping")
    func priorityAloneIsNotEmpty() {
        #expect(!PhotoMarkup(photoID: "a/b.jpg", priority: .high).isEmpty)
        #expect(!PhotoMarkup(photoID: "a/b.jpg", priority: .low).isEmpty)
        #expect(PhotoMarkup(photoID: "a/b.jpg", priority: .normal).isEmpty)
    }

    /// A priority is not a tag: it does not draw on the image and does not say
    /// what the photo shows.
    @Test("a priority is neither a shape nor a note")
    func priorityIsItsOwnThing() {
        let flagged = PhotoMarkup(photoID: "a/b.jpg", priority: .high)
        #expect(!flagged.hasShapes)
        #expect(!flagged.hasNote)
        #expect(flagged.priority == .high)
    }

    @Test("priority survives a round trip")
    func priorityRoundTrips() throws {
        let original = PhotoMarkup(
            photoID: "a/b.jpg",
            note: "Blocking the whole head",
            priority: .high,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )

        let data = try SSOSSCoding.makeEncoder().encode([original])
        let decoded = try SSOSSCoding.makeDecoder().decode([PhotoMarkup].self, from: data)

        #expect(decoded == [original])
        #expect(decoded.first?.priority == .high)
    }

    /// Markup written before priorities existed has no such key, and every one
    /// of those records was made without ranking anything.
    @Test("markup written before priorities existed reads as normal")
    func oldMarkupIsNormal() throws {
        let json = """
        [{
          "photoID": "a/b.jpg",
          "annotations": [],
          "note": "Trimmed since",
          "updatedAt": "2026-01-02T03:04:05.000Z"
        }]
        """

        let markup = try #require(
            try SSOSSCoding.makeDecoder()
                .decode([PhotoMarkup].self, from: Data(json.utf8)).first
        )
        #expect(markup.priority == .normal)
        #expect(markup.hasNote)
        #expect(!markup.isEmpty)
    }

    // MARK: - The bundle manifest

    /// The exported copy is no longer the untouched frame, and a reader must be
    /// able to tell. The flag is always written, never omitted.
    @Test("the manifest always states whether an image was drawn on")
    func manifestStatesMarkup() throws {
        let entry = PhotoBundleEntry(
            file: "images/a.jpg",
            recordingID: UUID(),
            fileName: "a.jpg",
            kind: .sightDistance,
            caption: "NB approach",
            detail: "#2 · 325 ft",
            observedAt: Date(timeIntervalSince1970: 1_700_000_000),
            isMarkedUp: true
        )

        let data = try SSOSSCoding.makeEncoder().encode(entry)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(json.contains("\"isMarkedUp\""))

        let decoded = try SSOSSCoding.makeDecoder().decode(PhotoBundleEntry.self, from: data)
        #expect(decoded.isMarkedUp)
    }

    /// A bundle is a durable artefact somebody keeps. One written before markup
    /// existed has no such key, and must still read.
    @Test("a manifest written before markup existed still decodes")
    func oldManifestDecodes() throws {
        let json = """
        {
          "file": "images/a.jpg",
          "recordingID": "6B29FC40-CA47-1067-B31D-00DD010662DA",
          "fileName": "a.jpg",
          "kind": "sightDistance",
          "caption": "NB approach",
          "detail": "#2",
          "observedAt": "2026-01-02T03:04:05.000Z",
          "subjectLocation": null,
          "cameraLocation": null,
          "tag": null
        }
        """

        let decoded = try SSOSSCoding.makeDecoder()
            .decode(PhotoBundleEntry.self, from: Data(json.utf8))

        #expect(!decoded.isMarkedUp)
        #expect(decoded.fileName == "a.jpg")
        #expect(decoded.tag == nil)
    }
}
