//
//  MiniZip.swift
//  SSOSSKit
//
//  Just enough ZIP to read a GTSS feed. Foundation has no public unzip, and a
//  GTSS export is about as simple as archives get: a handful of small text
//  files, no encryption, no spanning, stored or deflated. Rather than take a
//  dependency for that, this reads the central directory and inflates with
//  Apple's Compression framework.
//
//  It is deliberately not a general-purpose ZIP library. Anything it does not
//  understand it reports rather than guesses at.
//

import Foundation
import Compression

public enum MiniZipError: Error, CustomStringConvertible, Equatable {
    case notAZipArchive
    case unsupportedCompression(method: UInt16, entry: String)
    case corruptEntry(String)
    case entryTooLarge(String)

    public var description: String {
        switch self {
        case .notAZipArchive:
            "not a zip archive (no end-of-central-directory record)"
        case .unsupportedCompression(let method, let entry):
            "\(entry) uses unsupported compression method \(method)"
        case .corruptEntry(let name):
            "\(name) could not be read; the archive may be damaged"
        case .entryTooLarge(let name):
            "\(name) is too large to read into memory"
        }
    }
}

/// A reader for small, simple ZIP archives.
public struct MiniZip: Sendable {

    public struct Entry: Sendable {
        /// The full path as stored, e.g. `gtss-export/signals.txt`.
        public let path: String
        /// The last path component, which is how feed members are looked up.
        public var name: String { path.split(separator: "/").last.map(String.init) ?? path }

        let compressionMethod: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int

        public var isDirectory: Bool { path.hasSuffix("/") }
    }

    private let data: Data
    public let entries: [Entry]

    /// Entries indexed by last path component. Some exports nest the feed
    /// inside a folder, so lookups are by basename and both layouts read alike.
    private let byName: [String: Entry]

    // Signatures, little-endian.
    private static let endOfCentralDirectory: UInt32 = 0x0605_4B50
    private static let centralFileHeader: UInt32 = 0x0201_4B50

    /// Anything bigger than this is not a GTSS feed; refuse rather than
    /// allocate on a hostile or malformed size field.
    private static let maxEntryBytes = 64 * 1024 * 1024

    public init(data: Data) throws {
        self.data = data
        self.entries = try Self.readCentralDirectory(data)

        // Keyed in lower case. Zip member names are case sensitive, but the
        // tools that write these archives are not consistent about it —
        // `Patterns.txt` and `patterns.txt` are the same table from two
        // exporters — and a feed that fails to load over a capital letter
        // fails in a way nobody can diagnose from the app.
        var index: [String: Entry] = [:]
        for entry in entries where !entry.isDirectory {
            // First wins, so a top-level file beats a nested duplicate.
            let key = entry.name.lowercased()
            if index[key] == nil { index[key] = entry }
        }
        self.byName = index
    }

    public init(contentsOf url: URL) throws {
        // Mapped rather than read: a photo bundle runs to hundreds of
        // megabytes, and only the entries asked for need to be paged in.
        try self.init(data: try Data(contentsOf: url, options: .mappedIfSafe))
    }

    // MARK: - Lookup

    public func contains(_ name: String) -> Bool {
        byName[name.lowercased()] != nil
    }

    public var names: [String] {
        entries.filter { !$0.isDirectory }.map(\.name)
    }

    /// Every file's full path as stored, in archive order.
    public var paths: [String] {
        entries.filter { !$0.isDirectory }.map(\.path)
    }

    /// The decompressed contents of the entry stored at exactly this path.
    ///
    /// For archives where the same basename appears in several folders — a
    /// photo bundle holds a `frame.jpg` per drive — which `data(named:)`
    /// cannot tell apart.
    public func data(atPath path: String) throws -> Data? {
        guard let entry = entries.first(where: { $0.path == path && !$0.isDirectory })
        else { return nil }
        return try read(entry)
    }

    /// The decompressed contents of a feed member, by basename.
    public func data(named name: String) throws -> Data? {
        guard let entry = byName[name.lowercased()] else { return nil }
        return try read(entry)
    }

    /// The decompressed contents of a feed member as text.
    ///
    /// Strips a UTF-8 byte order mark, which these exports often carry, and
    /// falls back to Latin-1 so a stray non-UTF-8 byte in a street name does
    /// not lose the whole file.
    public func text(named name: String) throws -> String? {
        guard let raw = try data(named: name) else { return nil }
        var bytes = raw
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            bytes = bytes.dropFirst(3)
        }
        return String(data: bytes, encoding: .utf8)
            ?? String(data: bytes, encoding: .isoLatin1)
    }

    // MARK: - Reading entries

    func read(_ entry: Entry) throws -> Data {
        guard entry.uncompressedSize <= Self.maxEntryBytes,
              entry.compressedSize <= Self.maxEntryBytes
        else { throw MiniZipError.entryTooLarge(entry.path) }

        // The local header repeats the name and extra field, and its lengths
        // are the authoritative ones for locating the payload.
        let headerStart = entry.localHeaderOffset
        guard headerStart + 30 <= data.count else {
            throw MiniZipError.corruptEntry(entry.path)
        }
        let nameLength = Int(readUInt16(at: headerStart + 26))
        let extraLength = Int(readUInt16(at: headerStart + 28))
        let payloadStart = headerStart + 30 + nameLength + extraLength

        guard payloadStart + entry.compressedSize <= data.count else {
            throw MiniZipError.corruptEntry(entry.path)
        }
        let payload = data.subdata(in: payloadStart..<(payloadStart + entry.compressedSize))

        switch entry.compressionMethod {
        case 0:  // stored
            return payload
        case 8:  // deflate
            return try inflate(payload, expectedSize: entry.uncompressedSize, name: entry.path)
        default:
            throw MiniZipError.unsupportedCompression(
                method: entry.compressionMethod, entry: entry.path
            )
        }
    }

    private func inflate(_ payload: Data, expectedSize: Int, name: String) throws -> Data {
        guard expectedSize > 0 else { return Data() }

        // Raw deflate, which is what ZIP stores — no zlib wrapper.
        var result = Data(count: expectedSize)
        let written = result.withUnsafeMutableBytes { destination -> Int in
            payload.withUnsafeBytes { source -> Int in
                guard let dst = destination.bindMemory(to: UInt8.self).baseAddress,
                      let src = source.bindMemory(to: UInt8.self).baseAddress
                else { return 0 }
                return compression_decode_buffer(
                    dst, expectedSize, src, payload.count, nil, COMPRESSION_ZLIB
                )
            }
        }

        guard written == expectedSize else {
            throw MiniZipError.corruptEntry(name)
        }
        return result
    }

    // MARK: - Central directory

    private static func readCentralDirectory(_ data: Data) throws -> [Entry] {
        guard let eocd = findEndOfCentralDirectory(data) else {
            throw MiniZipError.notAZipArchive
        }

        let entryCount = Int(data.readUInt16(at: eocd + 10))
        var offset = Int(data.readUInt32(at: eocd + 16))
        var entries: [Entry] = []
        entries.reserveCapacity(entryCount)

        for _ in 0..<entryCount {
            guard offset + 46 <= data.count,
                  data.readUInt32(at: offset) == centralFileHeader
            else { break }

            let method = data.readUInt16(at: offset + 10)
            let compressedSize = Int(data.readUInt32(at: offset + 20))
            let uncompressedSize = Int(data.readUInt32(at: offset + 24))
            let nameLength = Int(data.readUInt16(at: offset + 28))
            let extraLength = Int(data.readUInt16(at: offset + 30))
            let commentLength = Int(data.readUInt16(at: offset + 32))
            let localOffset = Int(data.readUInt32(at: offset + 42))

            let nameStart = offset + 46
            guard nameStart + nameLength <= data.count else { break }
            let nameData = data.subdata(in: nameStart..<(nameStart + nameLength))
            let path = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? ""

            entries.append(
                Entry(
                    path: path,
                    compressionMethod: method,
                    compressedSize: compressedSize,
                    uncompressedSize: uncompressedSize,
                    localHeaderOffset: localOffset
                )
            )

            offset = nameStart + nameLength + extraLength + commentLength
        }

        return entries
    }

    /// The EOCD record is at the end, but a trailing comment can push it back
    /// by up to 64 KB, so scan backwards for its signature.
    private static func findEndOfCentralDirectory(_ data: Data) -> Int? {
        let minimumSize = 22
        guard data.count >= minimumSize else { return nil }

        let searchLimit = min(data.count, minimumSize + 0xFFFF)
        let lowest = data.count - searchLimit

        var candidate = data.count - minimumSize
        while candidate >= lowest {
            if data.readUInt32(at: candidate) == endOfCentralDirectory {
                return candidate
            }
            candidate -= 1
        }
        return nil
    }

    private func readUInt16(at offset: Int) -> UInt16 { data.readUInt16(at: offset) }
}

// MARK: - Little-endian reads

private extension Data {
    func readUInt16(at offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= count else { return 0 }
        let base = startIndex + offset
        return UInt16(self[base]) | (UInt16(self[base + 1]) << 8)
    }

    func readUInt32(at offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= count else { return 0 }
        let base = startIndex + offset
        return UInt32(self[base])
            | (UInt32(self[base + 1]) << 8)
            | (UInt32(self[base + 2]) << 16)
            | (UInt32(self[base + 3]) << 24)
    }
}
