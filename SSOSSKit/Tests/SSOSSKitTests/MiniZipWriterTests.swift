import Testing
import Foundation
@testable import SSOSSKit

/// The writer is checked by reading what it wrote back with `MiniZip`.
///
/// Nothing else would prove much: an archive is only correct if an unzipper can
/// open it, and the reader in this package is one — the same one that opens the
/// agency feeds, so it is not a lenient judge of its own sibling's output.
@Suite("MiniZip writing")
struct MiniZipWriterTests {

    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("minizip-\(UUID().uuidString).zip")
    }

    @Test("bytes survive a round trip, stored and deflated")
    func roundTrip() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }

        // Compressible, so the deflated path is genuinely exercised.
        let text = Data(String(repeating: "sight distance\n", count: 500).utf8)
        // Incompressible, standing in for a JPEG.
        var noise = Data(count: 40_000)
        for index in noise.indices { noise[index] = UInt8.random(in: 0...255) }

        let writer = try MiniZipWriter(creating: url)
        try writer.add(text, as: "manifest.json", compress: true)
        try writer.add(noise, as: "photos/drive/one.jpg", compress: false)
        try writer.finish()

        let zip = try MiniZip(contentsOf: url)
        // Full paths are what is stored; the reader indexes by basename, which
        // is how it copes with feeds nested inside a folder.
        #expect(zip.entries.map(\.path).sorted() == ["manifest.json", "photos/drive/one.jpg"])
        #expect(try zip.data(named: "manifest.json") == text)
        #expect(try zip.data(named: "one.jpg") == noise)
    }

    @Test("a file on disk is copied in whole")
    func copiesAFile() throws {
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent("minizip-source-\(UUID().uuidString).bin")
        let url = temporaryURL()
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: url)
        }

        // Larger than the copy buffer, so the chunked read is exercised rather
        // than a single lucky pass.
        var payload = Data(count: 3 * (1 << 20) + 17)
        for index in stride(from: 0, to: payload.count, by: 997) {
            payload[index] = UInt8(index % 251)
        }
        try payload.write(to: source)

        let writer = try MiniZipWriter(creating: url)
        try writer.add(fileAt: source, as: "photos/big.jpg")
        try writer.finish()

        #expect(try MiniZip(contentsOf: url).data(named: "big.jpg") == payload)
    }

    /// Street names carry accents and the archive says so in the flags, so an
    /// unzipper does not have to guess at a code page.
    @Test("unicode paths come back as written")
    func unicodePaths() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }

        let name = "photos/Cañada Way & Ygnacio — NB.jpg"
        let writer = try MiniZipWriter(creating: url)
        try writer.add(Data("x".utf8), as: name, compress: false)
        try writer.finish()

        let zip = try MiniZip(contentsOf: url)
        #expect(zip.entries.map(\.path) == [name])
        #expect(try zip.data(named: "Cañada Way & Ygnacio — NB.jpg") == Data("x".utf8))
    }

    @Test("an empty archive is still a readable archive")
    func emptyArchive() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }

        let writer = try MiniZipWriter(creating: url)
        try writer.finish()

        #expect(try MiniZip(contentsOf: url).names.isEmpty)
    }

    /// An entry that does not shrink is stored rather than deflated: an archive
    /// whose members got bigger is a worse archive.
    @Test("incompressible data is not deflated")
    func incompressibleStaysStored() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }

        var noise = Data(count: 20_000)
        for index in noise.indices { noise[index] = UInt8.random(in: 0...255) }

        let writer = try MiniZipWriter(creating: url)
        try writer.add(noise, as: "noise.bin", compress: true)
        try writer.finish()

        let size = try #require(
            FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber
        ).intValue
        #expect(size < noise.count + 500, "no deflate overhead was added")
        #expect(try MiniZip(contentsOf: url).data(named: "noise.bin") == noise)
    }
}
