import Testing
import Foundation
@testable import SSOSSKit

/// What reading a bundle back depends on: tracks in the manifest, paths that
/// are safe to extract, and the script the web viewer loads.
@Suite("Photo bundle sharing")
struct PhotoBundleShareTests {

    private let drive = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    @Test("plain relative paths are safe; anything that could escape is not")
    func safePaths() {
        #expect(PhotoBundle.isSafeRelativePath("photos/A/sightDistance/one.jpg"))
        #expect(PhotoBundle.isSafeRelativePath("images/4000023-California Blvd & Lacassie Ave-NB.jpg"))
        #expect(PhotoBundle.isSafeRelativePath("tracks/\(drive.uuidString).gpx"))

        #expect(!PhotoBundle.isSafeRelativePath(""))
        #expect(!PhotoBundle.isSafeRelativePath("/etc/passwd"))
        #expect(!PhotoBundle.isSafeRelativePath("../outside.jpg"))
        #expect(!PhotoBundle.isSafeRelativePath("photos/../../outside.jpg"))
        #expect(!PhotoBundle.isSafeRelativePath("photos/./one.jpg"))
        #expect(!PhotoBundle.isSafeRelativePath("photos//one.jpg"))
        #expect(!PhotoBundle.isSafeRelativePath("photos\\..\\one.jpg"))
        #expect(!PhotoBundle.isSafeRelativePath("photos/"))
    }

    @Test("the bundle is found at the top of the zip or inside one wrapping folder")
    func rootPrefix() {
        #expect(PhotoBundle.rootPrefix(in: ["manifest.json", "photos/a.jpg"]) == "")
        #expect(
            PhotoBundle.rootPrefix(in: [
                "openroad-photos/photos/a.jpg",
                "openroad-photos/manifest.json",
                "__MACOSX/openroad-photos/manifest.json",
            ]) == "openroad-photos/"
        )
        #expect(PhotoBundle.rootPrefix(in: ["signals.txt", "phases.txt"]) == nil)
        // A file that merely ends in the same letters is not the manifest.
        #expect(PhotoBundle.rootPrefix(in: ["old-manifest.json"]) == nil)
    }

    @Test("drives round-trip, and a manifest from before tracks reads with none")
    func drives() throws {
        let manifest = PhotoBundleManifest(
            exportedAt: Date(timeIntervalSince1970: 1_786_460_419),
            application: "OpenRoad 1.0 (12)",
            photosAreResized: false,
            photos: [],
            drives: [
                PhotoBundleDrive(
                    recordingID: drive,
                    startedAt: Date(timeIntervalSince1970: 1_786_460_000),
                    duration: 600, distanceFeet: 15_000,
                    track: PhotoBundle.trackPath(recordingID: drive)
                ),
            ]
        )
        let data = try SSOSSCoding.makeEncoder().encode(manifest)
        let decoded = try SSOSSCoding.makeDecoder().decode(PhotoBundleManifest.self, from: data)
        #expect(decoded.drives == manifest.drives)
        #expect(decoded.drives.first?.track == "tracks/\(drive.uuidString).gpx")

        let old = """
            {"application":"OpenRoad 1.0 (9)","exportedAt":"2026-08-11T10:20:19.291Z",
             "format":"openroad.photo-bundle","photos":[],"photosAreResized":false,
             "version":1}
            """
        let legacy = try SSOSSCoding.makeDecoder()
            .decode(PhotoBundleManifest.self, from: Data(old.utf8))
        #expect(legacy.drives.isEmpty)
    }

    @Test("a viewer track drops points closer than the spacing but keeps both ends")
    func viewerTrack() {
        // Five points about 1.1 m apart, then one about 111 m on.
        var points: [TrackPoint] = (0..<5).map { i in
            TrackPoint(
                index: i, timestamp: Double(i),
                point: GeoPoint(latitude: 37.0 + Double(i) * 0.00001, longitude: -122.0),
                speedMps: 1
            )
        }
        points.append(
            TrackPoint(
                index: 5, timestamp: 5,
                point: GeoPoint(latitude: 37.001, longitude: -122.0), speedMps: 1
            )
        )

        let thinned = PhotoBundle.viewerTrack(points)
        #expect(thinned.first == [37.0, -122.0])
        #expect(thinned.last == [37.001, -122.0])
        // 0 m, 4.4 m (the first one past 3 m), then the end.
        #expect(thinned.count == 3)
        #expect(PhotoBundle.viewerTrack([]).isEmpty)
    }

    @Test("the viewer script is one assignment of JSON the viewer can parse")
    func viewerScript() throws {
        let manifest = PhotoBundleManifest(
            exportedAt: Date(timeIntervalSince1970: 1_786_460_419),
            application: "OpenRoad 1.0 (12)",
            photosAreResized: true,
            photos: []
        )
        let track = [
            TrackPoint(index: 0, timestamp: 0, point: GeoPoint(latitude: 37.1234567, longitude: -122.7654321), speedMps: 0),
        ]
        let script = try PhotoBundle.viewerScript(
            manifest: manifest, schemes: .default, tracks: [drive: track]
        )

        let prefix = "window.OPENROAD_BUNDLE = "
        #expect(script.hasPrefix(prefix))
        #expect(script.hasSuffix(";\n"))

        let json = script.dropFirst(prefix.count).dropLast(2)
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        let tracks = object?["tracks"] as? [String: [[Double]]]
        #expect(tracks?[drive.uuidString] == [[37.123457, -122.765432]])
        #expect((object?["manifest"] as? [String: Any])?["format"] as? String == PhotoBundle.format)
        #expect(object?["schemes"] is [String: Any])
    }

    @Test("an entry is read by its full path when basenames repeat across folders")
    func readByPath() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("bundle-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: url) }

        let writer = try MiniZipWriter(creating: url)
        try writer.add(Data("first".utf8), as: "photos/A/sightDistance/frame.jpg", compress: false)
        try writer.add(Data("second".utf8), as: "photos/B/sightDistance/frame.jpg", compress: true)
        try writer.finish()

        let zip = try MiniZip(contentsOf: url)
        #expect(zip.paths == ["photos/A/sightDistance/frame.jpg", "photos/B/sightDistance/frame.jpg"])
        #expect(try zip.data(atPath: "photos/B/sightDistance/frame.jpg") == Data("second".utf8))
        #expect(try zip.data(atPath: "photos/A/sightDistance/frame.jpg") == Data("first".utf8))
        #expect(try zip.data(atPath: "photos/C/sightDistance/frame.jpg") == nil)
    }
}
