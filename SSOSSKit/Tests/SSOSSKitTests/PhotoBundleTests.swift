import Testing
import Foundation
@testable import SSOSSKit

/// The manifest is a contract with a program that is not this one, so what it
/// writes matters as much as what it can read back.
@Suite("Photo bundle manifest")
struct PhotoBundleTests {

    private func manifest(photos: [PhotoBundleEntry]) -> PhotoBundleManifest {
        PhotoBundleManifest(
            exportedAt: Date(timeIntervalSince1970: 1_786_460_419.291),
            application: "OpenRoad 1.0 (12)",
            photosAreResized: false,
            photos: photos
        )
    }

    private func entry(tag: PhotoBundleTag?) -> PhotoBundleEntry {
        PhotoBundleEntry(
            file: "photos/DRIVE/sightDistance/one.jpg",
            recordingID: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
            fileName: "one.jpg",
            kind: .sightDistance,
            caption: "NB approach of California Blvd & Lacassie Ave",
            detail: "#4000023 · 325 ft",
            observedAt: Date(timeIntervalSince1970: 1_786_460_409.163),
            subjectLocation: GeoPoint(latitude: 37.9015, longitude: -122.0643),
            cameraLocation: GeoPoint(latitude: 37.9002, longitude: -122.0640),
            tag: tag,
            approach: PhotoBundleApproach(
                signalID: "23", signalNumber: 4_000_023, leg: 0, legName: "NB",
                approachID: "23-4", streetNames: ["California Blvd", "Lacassie Ave"],
                sightDistanceFeet: 325, postedSpeedMph: 35
            )
        )
    }

    @Test("a manifest round-trips, milliseconds and all")
    func roundTrip() throws {
        let original = manifest(photos: [
            entry(
                tag: PhotoBundleTag(
                    id: .obstructed, label: "Obstructed", role: .problem,
                    reviewedAt: Date(timeIntervalSince1970: 1_786_470_000.5)
                )
            )
        ])

        let data = try SSOSSCoding.makeEncoder().encode(original)
        let decoded = try SSOSSCoding.makeDecoder().decode(PhotoBundleManifest.self, from: data)

        #expect(decoded == original)
        // The image filenames are built from these timestamps, so a rounded
        // second would put a manifest entry out of step with its own photo.
        #expect(
            decoded.photos[0].observedAt.timeIntervalSince1970
                == original.photos[0].observedAt.timeIntervalSince1970
        )
    }

    /// The field the desktop side keys its whole workflow off: null means "not
    /// judged yet", and it has to survive as null rather than becoming an empty
    /// object or vanishing.
    @Test("an unclassified photo says so explicitly")
    func untaggedStaysNull() throws {
        let data = try SSOSSCoding.makeEncoder().encode(manifest(photos: [entry(tag: nil)]))
        let text = try #require(String(data: data, encoding: .utf8))

        #expect(text.contains("\"tag\" : null"))

        let decoded = try SSOSSCoding.makeDecoder().decode(PhotoBundleManifest.self, from: data)
        #expect(decoded.photos[0].tag == nil)
    }

    @Test("the format and version are stated, so a reader can check them")
    func formatIsDeclared() throws {
        let data = try SSOSSCoding.makeEncoder().encode(manifest(photos: []))
        let object = try #require(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        #expect(object["format"] as? String == "openroad.photo-bundle")
        #expect(object["version"] as? Int == 1)
    }

    @Test("photos are filed by drive and kind")
    func photoPaths() {
        let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        #expect(
            PhotoBundle.path(recordingID: id, kind: .signal, fileName: "a.jpg")
                == "photos/11111111-2222-3333-4444-555555555555/signal/a.jpg"
        )
        // The same frame time can produce both a sight-distance photo and a
        // close-up; the kind is what keeps them apart.
        #expect(
            PhotoBundle.path(recordingID: id, kind: .sightDistance, fileName: "a.jpg")
                != PhotoBundle.path(recordingID: id, kind: .signal, fileName: "a.jpg")
        )
    }
}

/// The flat layout is what someone gets when they open the folder rather than
/// the manifest, so the names have to stand on their own.
@Suite("Photo bundle flat layout")
struct PhotoBundleFlatLayoutTests {

    static func approachEntry(
        signal: Int = 4_000_023,
        streets: [String] = ["California Blvd", "Lacassie Ave"],
        leg: String? = "NB",
        kind: PhotoKind = .sightDistance,
        fileName: String = "one.jpg",
        distanceFeet: Double = 325
    ) -> PhotoBundleEntry {
        PhotoBundleEntry(
            file: "photos/DRIVE/\(kind.rawValue)/\(fileName)",
            recordingID: UUID(),
            fileName: fileName,
            kind: kind,
            caption: "caption",
            detail: "detail",
            observedAt: Date(timeIntervalSince1970: 1_786_460_409),
            approach: PhotoBundleApproach(
                signalID: "23", signalNumber: signal, leg: 0, legName: leg,
                streetNames: streets, sightDistanceFeet: distanceFeet
            )
        )
    }

    @Test("an approach photo is named for its signal, streets and direction")
    func approachName() {
        let paths = PhotoBundle.flatPaths(for: [Self.approachEntry()])
        #expect(paths == ["images/4000023-California Blvd & Lacassie Ave-NB.jpg"])
    }

    @Test("everything lands in one folder, however many drives it came from")
    func oneFolder() {
        let paths = PhotoBundle.flatPaths(for: [
            Self.approachEntry(signal: 4_000_001),
            Self.approachEntry(signal: 4_000_002, streets: ["Oak Rd", "Ygnacio Valley Rd"]),
        ])
        #expect(paths.allSatisfy { $0.hasPrefix("images/") })
        // One slash each: the folder, and nothing nested under it.
        #expect(paths.allSatisfy { $0.filter { $0 == "/" }.count == 1 })
    }

    @Test("close-ups are told apart by the distance they were taken from")
    func closeUpsAreDistinct() {
        // One drive photographs an approach at the sight distance and then
        // three times more on the way in. Numbering those "-2, -3, -4" would
        // say only that they were not the first.
        let paths = PhotoBundle.flatPaths(for: [
            Self.approachEntry(kind: .sightDistance, fileName: "a.jpg"),
            Self.approachEntry(kind: .signal, fileName: "b.jpg", distanceFeet: 150),
            Self.approachEntry(kind: .signal, fileName: "c.jpg", distanceFeet: 100),
            Self.approachEntry(kind: .signal, fileName: "d.jpg", distanceFeet: 0),
        ])
        let base = "images/4000023-California Blvd & Lacassie Ave-NB"
        #expect(paths[0] == "\(base).jpg")
        #expect(paths[1] == "\(base)-closeup-150ft.jpg")
        #expect(paths[2] == "\(base)-closeup-100ft.jpg")
        #expect(paths[3] == "\(base)-closeup-at-signal.jpg")
    }

    @Test("a second drive over one approach is numbered, never overwritten")
    func repeatVisitsAreNumbered() {
        let paths = PhotoBundle.flatPaths(for: [
            Self.approachEntry(fileName: "a.jpg"),
            Self.approachEntry(fileName: "b.jpg"),
            Self.approachEntry(fileName: "c.jpg"),
        ])
        #expect(Set(paths).count == 3, "every photograph keeps its own file")
        #expect(paths[0] == "images/4000023-California Blvd & Lacassie Ave-NB.jpg")
        #expect(paths[1] == "images/4000023-California Blvd & Lacassie Ave-NB-2.jpg")
        #expect(paths[2] == "images/4000023-California Blvd & Lacassie Ave-NB-3.jpg")
    }

    @Test("a street name with a slash cannot write a directory")
    func slashesAreStripped() {
        let paths = PhotoBundle.flatPaths(for: [
            Self.approachEntry(streets: ["N/B Frontage Rd", "Main St"])
        ])
        let path = try! #require(paths.first)
        #expect(path.filter { $0 == "/" }.count == 1, "\(path)")
        #expect(!path.contains("N/B"))
    }

    @Test("pavement and asset photos are named for what identifies them")
    func nonApproachNames() {
        var pavement = Self.approachEntry(fileName: "rough.jpg")
        pavement.approach = nil
        pavement.kind = .pavement
        pavement.pavement = PhotoBundlePavement(
            segmentID: "1786460409.163", severity: .severe, peakG: 0.42
        )

        var asset = Self.approachEntry(fileName: "sign.jpg")
        asset.approach = nil
        asset.kind = .asset
        asset.asset = PhotoBundleAsset(name: "Stop sign 12", type: "sign")

        let paths = PhotoBundle.flatPaths(for: [pavement, asset])
        #expect(paths[0] == "images/pavement-severe-1786460409.163.jpg")
        #expect(paths[1] == "images/asset-Stop sign 12.jpg")
    }

    @Test("an entry describing nothing still gets a file of its own")
    func namelessEntriesSurvive() {
        var bare = Self.approachEntry(fileName: "mystery.jpg")
        bare.approach = nil
        let paths = PhotoBundle.flatPaths(for: [bare])
        #expect(paths == ["images/mystery.jpg"])
    }

    @Test("a manifest written before the flat layout existed still reads")
    func manifestWithoutLayoutDecodes() throws {
        // The field is new; a bundle exported by an earlier build has no
        // "layout" key at all, and grouping by drive is what it did.
        let json = """
            {
              "format": "\(PhotoBundle.format)",
              "version": \(PhotoBundle.version),
              "exportedAt": "2026-08-11T15:00:00.000Z",
              "application": "OpenRoad 1.0 (1)",
              "photosAreResized": false,
              "photos": []
            }
            """
        let decoded = try SSOSSCoding.makeDecoder()
            .decode(PhotoBundleManifest.self, from: Data(json.utf8))
        #expect(decoded.layout == .byDrive)
    }
}
