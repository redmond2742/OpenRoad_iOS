//
//  MiniZipWriter.swift
//  SSOSSKit
//
//  The other half of MiniZip. Foundation has no public zip *writer* either, and
//  a photo bundle is the same shape of archive the reader already understands:
//  a manifest and a pile of files, no encryption, no spanning, stored or
//  deflated.
//
//  It writes to a file handle as it goes rather than building an archive in
//  memory. A survey bundle is hundreds of photographs — assembling one as a
//  `Data` would be measured in gigabytes, on a phone, for a file that is going
//  straight to disk anyway.
//

import Foundation
import Compression

public enum MiniZipWriterError: Error, CustomStringConvertible, Equatable {
    case cannotCreate(String)
    case tooLarge(String)
    case unreadable(String)

    public var description: String {
        switch self {
        case .cannotCreate(let path): "Could not create the archive at \(path)."
        case .tooLarge(let name):
            // Zip64 is what lifts this, and nothing here needs it: the bundle is
            // photographs, and a single photograph is never four gigabytes.
            "\(name) is too large for a plain ZIP archive."
        case .unreadable(let name): "Could not read \(name)."
        }
    }
}

/// Writes a ZIP archive one entry at a time.
///
/// Call `add` for each member and `finish` once at the end — the central
/// directory is what makes the file an archive rather than a pile of bytes, and
/// it can only be written when the members are known.
public final class MiniZipWriter {

    private struct Member {
        let path: String
        let method: UInt16
        let crc: UInt32
        let compressedSize: UInt32
        let uncompressedSize: UInt32
        let localHeaderOffset: UInt32
        let dosTime: UInt16
        let dosDate: UInt16
    }

    private let handle: FileHandle
    private let url: URL
    private var members: [Member] = []
    private var offset: UInt64 = 0
    private var isFinished = false

    /// How much of a file is held in memory at once while it is copied in.
    private static let chunkBytes = 1 << 20

    // Signatures, little-endian, matching the reader's.
    private static let localFileHeader: UInt32 = 0x0403_4B50
    private static let centralFileHeader: UInt32 = 0x0201_4B50
    private static let endOfCentralDirectory: UInt32 = 0x0605_4B50

    /// Names are UTF-8. Bit 11 says so, which is what stops an unzipper
    /// guessing at a legacy code page for a street name with an accent in it.
    private static let utf8NameFlag: UInt16 = 0x0800

    public init(creating url: URL) throws {
        let manager = FileManager.default
        try? manager.removeItem(at: url)
        guard manager.createFile(atPath: url.path, contents: nil) else {
            throw MiniZipWriterError.cannotCreate(url.path)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else {
            throw MiniZipWriterError.cannotCreate(url.path)
        }
        self.handle = handle
        self.url = url
    }

    // MARK: - Adding

    /// Copy a file into the archive.
    ///
    /// Stored entries are streamed a megabyte at a time: their compressed size
    /// is their real size, so the header can be written before the payload and
    /// the file never has to be held whole. Compressed entries cannot work that
    /// way — the size is not known until the deflate is done — so they are read
    /// in full first, which is why `compress` should be false for anything
    /// large. A JPEG is already deflated as tightly as it will go; running it
    /// through again costs seconds and saves nothing.
    public func add(fileAt url: URL, as path: String, compress: Bool = false) throws {
        if compress {
            guard let data = try? Data(contentsOf: url) else {
                throw MiniZipWriterError.unreadable(path)
            }
            try add(data, as: path, compress: true)
            return
        }

        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size])
            .flatMap { ($0 as? NSNumber)?.uint64Value }
        guard let size else { throw MiniZipWriterError.unreadable(path) }
        guard size <= UInt32.max else { throw MiniZipWriterError.tooLarge(path) }

        guard let reader = try? FileHandle(forReadingFrom: url) else {
            throw MiniZipWriterError.unreadable(path)
        }
        defer { try? reader.close() }

        // The CRC is only known once the bytes have been read, and the header
        // has to carry it — so the header is written with the size known and the
        // checksum filled in afterwards, in place.
        let headerOffset = offset
        let stamp = Self.dosStamp(for: modificationDate(of: url))
        try writeLocalHeader(
            path: path, method: 0, crc: 0,
            compressedSize: UInt32(size), uncompressedSize: UInt32(size), stamp: stamp
        )
        let crcOffset = headerOffset + 14

        var crc = CRC32()
        var remaining = size
        while remaining > 0 {
            let wanted = Int(min(remaining, UInt64(Self.chunkBytes)))
            guard let chunk = try? reader.read(upToCount: wanted), !chunk.isEmpty else {
                throw MiniZipWriterError.unreadable(path)
            }
            crc.update(chunk)
            try write(chunk)
            remaining -= UInt64(chunk.count)
        }

        let checksum = crc.value
        try handle.seek(toOffset: crcOffset)
        try handle.write(contentsOf: Self.uint32(checksum))
        _ = try handle.seekToEnd()

        members.append(
            Member(
                path: path, method: 0, crc: checksum,
                compressedSize: UInt32(size), uncompressedSize: UInt32(size),
                localHeaderOffset: UInt32(headerOffset),
                dosTime: stamp.time, dosDate: stamp.date
            )
        )
    }

    /// Add bytes already in hand — a manifest, a scheme, a readme.
    public func add(_ data: Data, as path: String, compress: Bool = true) throws {
        guard data.count <= UInt32.max else { throw MiniZipWriterError.tooLarge(path) }

        var payload = data
        var method: UInt16 = 0
        // Only if it actually helps. Deflate can grow incompressible input, and
        // an entry that got bigger is a worse archive and a slower one.
        if compress, let deflated = Self.deflate(data), deflated.count < data.count {
            payload = deflated
            method = 8
        }

        var crc = CRC32()
        crc.update(data)

        let headerOffset = offset
        let stamp = Self.dosStamp(for: Date())
        try writeLocalHeader(
            path: path, method: method, crc: crc.value,
            compressedSize: UInt32(payload.count),
            uncompressedSize: UInt32(data.count), stamp: stamp
        )
        try write(payload)

        members.append(
            Member(
                path: path, method: method, crc: crc.value,
                compressedSize: UInt32(payload.count),
                uncompressedSize: UInt32(data.count),
                localHeaderOffset: UInt32(headerOffset),
                dosTime: stamp.time, dosDate: stamp.date
            )
        )
    }

    // MARK: - Finishing

    /// Write the central directory and close the file.
    ///
    /// Until this runs the file on disk is a run of members with nothing tying
    /// them together, and no unzipper will open it.
    public func finish() throws {
        guard !isFinished else { return }
        isFinished = true

        let directoryOffset = offset
        for member in members {
            var header = Data()
            header.append(Self.uint32(Self.centralFileHeader))
            header.append(Self.uint16(20))  // version made by
            header.append(Self.uint16(20))  // version needed
            header.append(Self.uint16(Self.utf8NameFlag))
            header.append(Self.uint16(member.method))
            header.append(Self.uint16(member.dosTime))
            header.append(Self.uint16(member.dosDate))
            header.append(Self.uint32(member.crc))
            header.append(Self.uint32(member.compressedSize))
            header.append(Self.uint32(member.uncompressedSize))

            let name = Array(member.path.utf8)
            header.append(Self.uint16(UInt16(name.count)))
            header.append(Self.uint16(0))  // extra length
            header.append(Self.uint16(0))  // comment length
            header.append(Self.uint16(0))  // disk number
            header.append(Self.uint16(0))  // internal attributes
            header.append(Self.uint32(0))  // external attributes
            header.append(Self.uint32(member.localHeaderOffset))
            header.append(contentsOf: name)
            try write(header)
        }
        let directorySize = offset - directoryOffset

        var end = Data()
        end.append(Self.uint32(Self.endOfCentralDirectory))
        end.append(Self.uint16(0))  // this disk
        end.append(Self.uint16(0))  // disk with the directory
        end.append(Self.uint16(UInt16(members.count)))
        end.append(Self.uint16(UInt16(members.count)))
        end.append(Self.uint32(UInt32(directorySize)))
        end.append(Self.uint32(UInt32(directoryOffset)))
        end.append(Self.uint16(0))  // comment length
        try write(end)

        try? handle.close()
    }

    deinit {
        if !isFinished { try? handle.close() }
    }

    // MARK: - Bytes

    private func writeLocalHeader(
        path: String, method: UInt16, crc: UInt32,
        compressedSize: UInt32, uncompressedSize: UInt32,
        stamp: (time: UInt16, date: UInt16)
    ) throws {
        let name = Array(path.utf8)
        guard name.count <= UInt16.max else { throw MiniZipWriterError.tooLarge(path) }

        var header = Data()
        header.append(Self.uint32(Self.localFileHeader))
        header.append(Self.uint16(20))  // version needed
        header.append(Self.uint16(Self.utf8NameFlag))
        header.append(Self.uint16(method))
        header.append(Self.uint16(stamp.time))
        header.append(Self.uint16(stamp.date))
        header.append(Self.uint32(crc))
        header.append(Self.uint32(compressedSize))
        header.append(Self.uint32(uncompressedSize))
        header.append(Self.uint16(UInt16(name.count)))
        header.append(Self.uint16(0))  // extra length
        header.append(contentsOf: name)
        try write(header)
    }

    private func write(_ data: Data) throws {
        do {
            try handle.write(contentsOf: data)
        } catch {
            throw MiniZipWriterError.cannotCreate(url.path)
        }
        offset += UInt64(data.count)
    }

    private func modificationDate(of url: URL) -> Date {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate])
            .flatMap { $0 as? Date } ?? Date()
    }

    private static func uint16(_ value: UInt16) -> Data {
        Data([UInt8(value & 0xFF), UInt8(value >> 8)])
    }

    private static func uint32(_ value: UInt32) -> Data {
        Data([
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 24) & 0xFF),
        ])
    }

    /// MS-DOS time and date, which is what ZIP has carried since 1989: two
    /// seconds of resolution and no year before 1980.
    static func dosStamp(for date: Date) -> (time: UInt16, date: UInt16) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: date
        )
        let year = UInt16(max(parts.year ?? 1980, 1980) - 1980)
        let month = UInt16(parts.month ?? 1)
        let day = UInt16(parts.day ?? 1)
        let hour = UInt16(parts.hour ?? 0)
        let minute = UInt16(parts.minute ?? 0)
        let second = UInt16((parts.second ?? 0) / 2)

        let time = (hour << 11) | (minute << 5) | second
        let date = ((year & 0x7F) << 9) | (month << 5) | day
        return (time, date)
    }

    /// Raw deflate — no zlib wrapper — which is what ZIP method 8 stores, and
    /// the exact counterpart of the reader's `compression_decode_buffer` call.
    static func deflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }

        // Deflate can grow its input. The slack is what keeps a small
        // incompressible entry from overflowing the buffer and reporting
        // failure when it merely did not shrink.
        let capacity = data.count + 1024
        var output = Data(count: capacity)
        let written = output.withUnsafeMutableBytes { destination -> Int in
            data.withUnsafeBytes { source -> Int in
                guard let dst = destination.bindMemory(to: UInt8.self).baseAddress,
                      let src = source.bindMemory(to: UInt8.self).baseAddress
                else { return 0 }
                return compression_encode_buffer(
                    dst, capacity, src, data.count, nil, COMPRESSION_ZLIB
                )
            }
        }

        guard written > 0 else { return nil }
        return Data(output.prefix(written))
    }
}

/// The checksum every ZIP entry carries, table-driven over the standard
/// polynomial.
struct CRC32 {
    private var current: UInt32 = 0xFFFF_FFFF

    private static let table: [UInt32] = (0..<256).map { index -> UInt32 in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = (value & 1) == 1 ? (value >> 1) ^ 0xEDB8_8320 : value >> 1
        }
        return value
    }

    mutating func update(_ data: Data) {
        var value = current
        data.withUnsafeBytes { raw in
            for byte in raw.bindMemory(to: UInt8.self) {
                value = Self.table[Int((value ^ UInt32(byte)) & 0xFF)] ^ (value >> 8)
            }
        }
        current = value
    }

    var value: UInt32 { current ^ 0xFFFF_FFFF }
}
