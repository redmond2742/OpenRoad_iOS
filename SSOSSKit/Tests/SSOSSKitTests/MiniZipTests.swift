//
//  MiniZipTests.swift
//  SSOSSKitTests
//

import Testing
import Foundation
@testable import SSOSSKit

@Suite("MiniZip")
struct MiniZipTests {

    /// The real Walnut Creek export. Every member is Stored, which is what the
    /// agency's tooling produces.
    @Test("reads the real GTSS export")
    func readsTheRealExport() throws {
        let zip = try MiniZip(data: fixtureData("walnut-creek.zip"))

        #expect(zip.names.sorted() == [
            "agency.txt", "approaches.txt", "basic_timings.txt",
            "detectors.txt", "phases.txt", "signals.txt",
        ])
        #expect(zip.contains("signals.txt"))
        #expect(!zip.contains("nonexistent.txt"))
    }

    @Test("stored entries come back byte for byte")
    func storedEntriesAreExact() throws {
        let zip = try MiniZip(data: fixtureData("walnut-creek.zip"))
        let signals = try #require(try zip.data(named: "signals.txt"))

        // The uncompressed size the archive advertises.
        #expect(signals.count == 4748)

        let text = try #require(try zip.text(named: "signals.txt"))
        #expect(text.hasPrefix("signal_id,agency_id,latitude,longitude"))
        #expect(text.contains("2,WC-CA,37.90498527081952,-122.0657067492355"))
    }

    /// The path that actually exercises Compression. Apple's buffer API takes
    /// raw DEFLATE under COMPRESSION_ZLIB, which is exactly what ZIP stores.
    @Test("deflated entries inflate correctly")
    func deflatedEntriesInflate() throws {
        let stored = try MiniZip(data: fixtureData("walnut-creek.zip"))
        let deflated = try MiniZip(data: fixtureData("walnut-creek-deflated.zip"))

        for name in ["signals.txt", "approaches.txt", "agency.txt"] {
            let a = try #require(try stored.data(named: name))
            let b = try #require(try deflated.data(named: name))
            #expect(a == b, "\(name) differs between stored and deflated archives")
        }
    }

    /// Some exports wrap the files in a folder. Lookups are by basename so
    /// both layouts read identically.
    @Test("finds entries nested inside a folder")
    func findsNestedEntries() throws {
        let flat = try MiniZip(data: fixtureData("walnut-creek.zip"))
        let nested = try MiniZip(data: fixtureData("walnut-creek-nested.zip"))

        #expect(nested.contains("signals.txt"))
        let a = try #require(try flat.data(named: "signals.txt"))
        let b = try #require(try nested.data(named: "signals.txt"))
        #expect(a == b)
    }

    @Test("directory entries are not offered as files")
    func directoriesAreSkipped() throws {
        let nested = try MiniZip(data: fixtureData("walnut-creek-nested.zip"))
        #expect(!nested.names.contains { $0.isEmpty })
        #expect(nested.entries.contains { $0.isDirectory })
    }

    @Test("a missing entry is nil, not an error")
    func missingEntryIsNil() throws {
        let zip = try MiniZip(data: fixtureData("walnut-creek.zip"))
        let missingData = try zip.data(named: "not-in-here.txt")
        let missingText = try zip.text(named: "not-in-here.txt")
        #expect(missingData == nil)
        #expect(missingText == nil)
    }

    @Test("something that is not a zip is rejected")
    func rejectsNonZip() {
        let notAZip = Data("signal_id,latitude,longitude\n1,37.9,-122.0\n".utf8)
        #expect(throws: MiniZipError.notAZipArchive) {
            _ = try MiniZip(data: notAZip)
        }
    }

    @Test("an empty file is rejected")
    func rejectsEmptyData() {
        #expect(throws: MiniZipError.notAZipArchive) {
            _ = try MiniZip(data: Data())
        }
    }

    @Test("a truncated archive is rejected rather than misread")
    func rejectsTruncatedArchive() throws {
        let full = try fixtureData("walnut-creek.zip")
        let truncated = full.prefix(full.count / 2)
        #expect(throws: MiniZipError.self) {
            _ = try MiniZip(data: Data(truncated))
        }
    }

    @Test("a byte order mark is stripped from text")
    func stripsByteOrderMark() throws {
        // Build a tiny stored archive whose payload starts with a UTF-8 BOM.
        let zip = try MiniZip(data: fixtureData("bom.zip"))
        let text = try #require(try zip.text(named: "signals.txt"))
        #expect(text.hasPrefix("signal_id"), "leading BOM should be gone")
    }
}
