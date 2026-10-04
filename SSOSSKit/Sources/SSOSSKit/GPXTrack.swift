//
//  GPXTrack.swift
//  SSOSSKit
//
//  Reading and writing the GPX the desktop tool uses.
//
//  The app records its own tracks, so strictly it only needs the writer — but
//  writing real GPX is what lets a session be pulled onto a computer and run
//  through the Python tool on identical inputs. The reader exists so the parity
//  tests can load the same fixture files the Python reads.
//
//  GPX 1.0 puts <speed> directly in the trkpt; 1.1 moves it into an extension.
//  Both are accepted. A point with no speed gets one derived from its
//  neighbours, which is what ProcessRoadObjects does.
//

import Foundation

public enum GPXError: Error, CustomStringConvertible {
    case malformed(String)

    public var description: String {
        switch self {
        case .malformed(let detail): "could not read the GPX: \(detail)"
        }
    }
}

public enum GPXTrack {

    // MARK: - Reading

    public static func read(data: Data) throws -> [TrackPoint] {
        let parser = XMLParser(data: data)
        let delegate = TrackParser()
        parser.delegate = delegate

        guard parser.parse() else {
            throw GPXError.malformed(
                parser.parserError?.localizedDescription ?? "unparseable XML"
            )
        }
        guard !delegate.points.isEmpty else {
            throw GPXError.malformed("no track points found")
        }

        return finalize(delegate.points)
    }

    public static func read(contentsOf url: URL) throws -> [TrackPoint] {
        try read(data: try Data(contentsOf: url))
    }

    /// Number the points and fill in any missing speeds from the geometry.
    static func finalize(_ raw: [RawPoint]) -> [TrackPoint] {
        var points: [TrackPoint] = []
        points.reserveCapacity(raw.count)

        for (index, point) in raw.enumerated() {
            var speed = point.speedMps
            if speed == nil {
                // GPX 1.1 without a speed extension: derive it from the step
                // just taken, as the desktop loader does.
                if index > 0 {
                    let previous = raw[index - 1]
                    let seconds = point.timestamp - previous.timestamp
                    if seconds > 0 {
                        let metres = Geo.geodesicMeters(
                            previous.point.latitude, previous.point.longitude,
                            point.point.latitude, point.point.longitude
                        )
                        let derived = metres / seconds
                        // 50 m/s is the sanity threshold the Python uses.
                        speed = derived < 50 ? derived : 0
                    } else {
                        speed = 0
                    }
                } else {
                    speed = 0
                }
            }

            points.append(
                TrackPoint(
                    index: index,
                    timestamp: point.timestamp,
                    point: point.point,
                    speedMps: speed ?? 0
                )
            )
        }

        return points
    }

    struct RawPoint {
        var point: GeoPoint
        var timestamp: TimeInterval
        var speedMps: Double?
    }

    private final class TrackParser: NSObject, XMLParserDelegate {
        var points: [RawPoint] = []

        private var latitude: Double?
        private var longitude: Double?
        private var timestamp: TimeInterval?
        private var speed: Double?
        private var text = ""
        private var insideTrackPoint = false

        // Owned by the parser rather than shared statically: DateFormatter is
        // not Sendable, and a parser only ever runs on one thread anyway.
        private let isoFractional: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter
        }()

        private let iso: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            return formatter
        }()

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?,
            attributes: [String: String]
        ) {
            text = ""
            let name = elementName.localName

            if name == "trkpt" {
                insideTrackPoint = true
                latitude = attributes["lat"].flatMap(Double.init)
                longitude = attributes["lon"].flatMap(Double.init)
                timestamp = nil
                speed = nil
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            text += string
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?
        ) {
            let name = elementName.localName
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)

            switch name {
            case "time" where insideTrackPoint:
                timestamp = parseDate(value)?.timeIntervalSince1970
            case "speed":
                // GPX 1.0 <speed>, and the <gpxtpx:speed> extension in 1.1 —
                // localName makes both land here.
                speed = Double(value)
            case "trkpt":
                if let latitude, let longitude, let timestamp {
                    points.append(
                        RawPoint(
                            point: GeoPoint(latitude: latitude, longitude: longitude),
                            timestamp: timestamp,
                            speedMps: speed
                        )
                    )
                }
                insideTrackPoint = false
            default:
                break
            }
            text = ""
        }

        func parseDate(_ value: String) -> Date? {
            isoFractional.date(from: value) ?? iso.date(from: value)
        }
    }

    // MARK: - Writing

    /// A GPX 1.0 track, the dialect the desktop tool reads most directly.
    ///
    /// Speeds are written explicitly so nothing downstream has to re-derive
    /// them from the geometry.
    public static func write(
        _ points: [TrackPoint], name: String = "SSOSS recording", creator: String = "SSOSS iOS"
    ) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)

        var lines: [String] = [
            #"<?xml version="1.0" encoding="UTF-8"?>"#,
            #"<gpx version="1.0" creator="\#(escape(creator))" "#
                + #"xmlns="http://www.topografix.com/GPX/1/0">"#,
            "  <trk>",
            "    <name>\(escape(name))</name>",
            "    <trkseg>",
        ]

        for point in points {
            let time = formatter.string(from: Date(timeIntervalSince1970: point.timestamp))
            lines.append(
                "      <trkpt lat=\"\(coordinate(point.point.latitude))\" "
                    + "lon=\"\(coordinate(point.point.longitude))\">"
            )
            lines.append("        <time>\(time)</time>")
            lines.append("        <speed>\(String(format: "%.3f", point.speedMps))</speed>")
            lines.append("      </trkpt>")
        }

        lines.append(contentsOf: ["    </trkseg>", "  </trk>", "</gpx>", ""])
        return lines.joined(separator: "\n")
    }

    private static func coordinate(_ value: Double) -> String {
        String(format: "%.8f", value)
    }

    private static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

private extension String {
    /// The part of an element name after any namespace prefix.
    var localName: String {
        split(separator: ":").last.map(String.init) ?? self
    }
}
