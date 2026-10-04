//
//  Coding.swift
//  SSOSSKit
//
//  One definition of how SSOSS reads and writes its own JSON.
//
//  Dates are the reason this exists. `JSONEncoder.DateEncodingStrategy.iso8601`
//  writes whole seconds only, which silently rounds every timestamp on the way
//  to disk. Sighting times carry milliseconds — the image filenames are built
//  from them — so a round trip through the plain strategy can reorder two
//  observations made within the same second, and make a reloaded record differ
//  from the one just written.
//
//  ISO-8601 is still the right format: it keeps the files readable and portable
//  if a history ever has to be exported or merged. It just has to include the
//  fractional part.
//

import Foundation

public enum SSOSSCoding {

    /// ISO-8601 with milliseconds, e.g. `2026-08-11T15:00:19.291Z`.
    public static func makeFormatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }

    // The formatters are built inside the strategy closures rather than
    // captured: ISO8601DateFormatter is not Sendable, and these closures cross
    // isolation boundaries. The cost is a formatter per date, which is
    // irrelevant at the scale of an inspection history and cheaper than the
    // locking the alternative would need.

    public static func makeEncoder(prettyPrinted: Bool = true) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = prettyPrinted ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(makeFormatter().string(from: date))
        }
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)

            if let date = makeFormatter().date(from: text) { return date }

            // Whole-second ISO-8601, so anything written before milliseconds
            // were kept still reads.
            let plain = ISO8601DateFormatter()
            plain.formatOptions = [.withInternetDateTime]
            if let date = plain.date(from: text) { return date }

            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "not an ISO-8601 date: \(text)"
            )
        }
        return decoder
    }
}
