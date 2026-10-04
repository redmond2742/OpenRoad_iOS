//
//  PhotoPDFExporter.swift
//  SSOSS
//

import UIKit
import SSOSSKit

/// The same selection as the bundle, as one document somebody can open.
///
/// A zip of JPEGs and a manifest is the right thing to hand a desktop tool and
/// the wrong thing to hand a person. A PDF is what goes into an email to a
/// maintenance supervisor, gets printed for a site visit, or is attached to a
/// work order — one file, in order, each picture captioned with what it is and
/// what was said about it.
///
/// Shares `PhotoBundleExporter.Item` rather than inventing its own input: both
/// outputs answer the same question about the same photographs, and a caption
/// that disagreed between the two would be a bug waiting to happen.
enum PhotoPDFExporter {

    struct Result: Sendable {
        var url: URL
        var photoCount: Int
        var byteCount: Int
    }

    /// US Letter at 72 dpi, which is what `UIGraphicsPDFRenderer` measures in.
    static let pageSize = CGSize(width: 612, height: 792)
    static let margin: CGFloat = 36

    /// How large a frame is decoded for a page.
    ///
    /// The image box is about 540 points wide, so this is roughly 2x for print
    /// without carrying a 4K frame per page into the document.
    static let imageMaxPixel: Double = 1400

    /// How much of the page the map under each photograph gets.
    ///
    /// Large enough to read a cross street off, small enough that the
    /// photograph above it is still the subject of the page. Fixed rather than
    /// proportional so every page in the document has the same shape.
    static let mapHeight: CGFloat = 208

    /// Write the document. Call off the main actor.
    static func write(
        items: [PhotoBundleExporter.Item],
        markups: [String: PhotoMarkup],
        application: String,
        to url: URL,
        progress: @Sendable @escaping (Int, Int) -> Void = { _, _ in }
    ) async throws -> Result {
        let manager = FileManager.default
        try manager.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )

        // Rendered before the document is opened, not during it: the PDF
        // renderer's closure is synchronous and map snapshots are not. Doing
        // them up front also means they can run several at a time rather than
        // one per page in series.
        // Highest priority first, so a reader who only gets through the first
        // few pages has seen the ones somebody wanted them to see. Ties keep
        // the order they arrived in, which is the order they were driven.
        let items = orderedByPriority(items, markups: markups)

        let contexts = mapContexts(for: items)
        let maps = await PhotoMapSnapshotter.snapshots(
            for: contexts,
            size: CGSize(
                width: pageSize.width - margin * 2, height: mapHeight
            ),
            progress: progress
        )
        try Task.checkCancellation()

        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: "OpenRoad photos",
            kCGPDFContextCreator as String: application,
        ]

        let renderer = UIGraphicsPDFRenderer(
            bounds: CGRect(origin: .zero, size: pageSize), format: format
        )

        // `CancellationError` cannot escape the renderer's closure, so it is
        // caught and rethrown after — otherwise a cancelled export would finish
        // writing the whole document anyway.
        var cancelled = false

        let flagged = items.count { item in
            markups["\(item.entry.recordingID)/\(item.entry.fileName)"]?
                .priority.isDefault == false
        }

        let data = renderer.pdfData { context in
            cover(
                context, count: items.count, flagged: flagged, application: application
            )

            for (index, item) in items.enumerated() {
                if Task.isCancelled { cancelled = true; return }

                let key = "\(item.entry.recordingID)/\(item.entry.fileName)"
                page(
                    context,
                    item: item,
                    markup: markups[key],
                    map: maps[key],
                    // Whether the map actually got a sight line drawn on it,
                    // rather than whether the entry happens to carry a camera
                    // position — the two differ, because the PDF resolves that
                    // position itself.
                    hasSightLine: contexts[key]?.camera != nil,
                    number: index + 1,
                    of: items.count
                )
                progress(index + 1, items.count)
            }
        }

        if cancelled { throw CancellationError() }

        try data.write(to: url, options: .atomic)
        return Result(url: url, photoCount: items.count, byteCount: data.count)
    }

    /// Sort the pages by priority, keeping capture order within each rank.
    ///
    /// Explicitly stable — paired with the original index rather than relying on
    /// `sorted` to preserve equal elements, which it does not promise. Without
    /// that, a document of thirty normal-priority pages would come out in a
    /// different order every time it was exported.
    private static func orderedByPriority(
        _ items: [PhotoBundleExporter.Item], markups: [String: PhotoMarkup]
    ) -> [PhotoBundleExporter.Item] {
        func rank(_ item: PhotoBundleExporter.Item) -> Int {
            let key = "\(item.entry.recordingID)/\(item.entry.fileName)"
            switch markups[key]?.priority ?? .normal {
            case .high: return 0
            case .normal: return 1
            case .low: return 2
            }
        }

        return items.enumerated()
            .sorted { a, b in
                let left = rank(a.element)
                let right = rank(b.element)
                return left == right ? a.offset < b.offset : left < right
            }
            .map(\.element)
    }

    /// What each page's map has to show, keyed the way the pages are.
    ///
    /// A photo with no subject location gets no entry and therefore no map —
    /// the page still renders, one element shorter.
    private static func mapContexts(
        for items: [PhotoBundleExporter.Item]
    ) -> [String: PhotoMapSnapshotter.Context] {
        // Resolved here rather than taken from the entry: `cameraLocation` is
        // filled in by the bundle writer as it walks its own loop, and the PDF
        // does not go through that writer. Without this every map would draw
        // the subject alone, which is the half that needs no explaining.
        let cameras = cameraLocations(for: items)

        var contexts: [String: PhotoMapSnapshotter.Context] = [:]
        for item in items {
            guard let subject = item.entry.subjectLocation else { continue }
            let key = "\(item.entry.recordingID)/\(item.entry.fileName)"
            contexts[key] = PhotoMapSnapshotter.Context(
                subject: subject,
                camera: item.entry.cameraLocation ?? cameras[key],
                legName: item.entry.approach?.legName
            )
        }
        return contexts
    }

    /// Where the vehicle was when each frame was taken.
    ///
    /// One track parsed per drive, not per photo: a drive contributes dozens of
    /// pages and its GPX does not change between them.
    private static func cameraLocations(
        for items: [PhotoBundleExporter.Item]
    ) -> [String: GeoPoint] {
        var tracks: [URL: [TrackPoint]] = [:]
        var located: [String: GeoPoint] = [:]

        for item in items {
            guard let trackURL = item.trackURL else { continue }
            let track: [TrackPoint]
            if let cached = tracks[trackURL] {
                track = cached
            } else {
                track = (try? GPXTrack.read(contentsOf: trackURL)) ?? []
                tracks[trackURL] = track
            }
            guard let point = SightingEngine.location(
                at: item.trackTimestamp, in: track
            ) else { continue }
            located["\(item.entry.recordingID)/\(item.entry.fileName)"] = point
        }
        return located
    }

    // MARK: - Pages

    /// The specification that makes the signal half of this work.
    static let gtssURL = URL(string: "https://www.gtss.dev")!
    /// The transit one.
    static let gtfsURL = URL(string: "https://gtfs.org")!

    /// A title page that argues for the app, not just names it.
    ///
    /// This document is the thing that gets forwarded. It lands in front of a
    /// city engineer who has never heard of OpenRoad, attached to an email about
    /// one blocked sight line, and the first page is the only chance to explain
    /// why the other thirty exist and how they were produced for the cost of a
    /// drive somebody was making anyway.
    private static func cover(
        _ context: UIGraphicsPDFRendererContext,
        count: Int,
        flagged: Int,
        application: String
    ) {
        context.beginPage()
        let width = pageSize.width - margin * 2
        var y = margin + 40

        y += draw(
            "OpenRoad", at: CGPoint(x: margin, y: y),
            font: .systemFont(ofSize: 36, weight: .bold)
        )
        y += 2
        y += draw(
            "Turn any drive into a signal, sign and pavement survey.",
            at: CGPoint(x: margin, y: y),
            font: .systemFont(ofSize: 15, weight: .medium), color: .darkGray, width: width
        )
        y += 18

        UIColor.separator.setFill()
        UIBezierPath(rect: CGRect(x: margin, y: y, width: width, height: 1)).fill()
        y += 18

        y += draw(
            "A phone in a windscreen mount records what the driver already sees. "
                + "OpenRoad reads that footage against the GPS track, the "
                + "accelerometer trace and the open data your agency already "
                + "publishes — turning one ordinary pass down a street into a dated, "
                + "located, photographic record of everything on it.",
            at: CGPoint(x: margin, y: y),
            font: .systemFont(ofSize: 11), width: width
        )
        y += 16

        y += draw(
            "What one drive produces", at: CGPoint(x: margin, y: y),
            font: .systemFont(ofSize: 12, weight: .bold)
        )
        y += 8

        let points: [(String, String, URL?)] = [
            (
                "Signal sight distance.",
                "Load a GTSS feed — the open specification for traffic signal "
                    + "inventories, at gtss.dev — and every approach is photographed "
                    + "from the exact distance its posted speed demands, with "
                    + "close-ups of the head itself.",
                gtssURL
            ),
            (
                "Transit and bike share.",
                "A GTFS feed at gtfs.org puts every bus stop on the route. A GBFS "
                    + "feed does the same for docked bike share. Both are files you "
                    + "already publish.",
                gtfsURL
            ),
            (
                "Signs and pavement markings.",
                "Any CSV with a position and a heading becomes a target. No new "
                    + "format to learn and nothing to license — a column of "
                    + "coordinates is an inventory.",
                nil
            ),
            (
                "Pavement condition.",
                "The accelerometer flags the stretches that shook the car, and a "
                    + "frame is cut from the road ahead of each one. Ride quality "
                    + "and a photograph of the surface that caused it, together.",
                nil
            ),
            (
                "Street lighting, poles, anything unlisted.",
                "Tap the screen while driving. OpenRoad logs where you were and "
                    + "which way you were looking, and that log goes straight back "
                    + "in as the input file for the next pass.",
                nil
            ),
        ]

        for (lead, body, url) in points {
            y += bullet(lead, body, at: CGPoint(x: margin, y: y), width: width,
                        link: url, in: context)
            y += 7
        }

        y += 10
        y += draw(
            "No special vehicle, no second operator, no proprietary format. The "
                + "findings outlive the footage: video can be deleted to reclaim the "
                + "phone and the dated record of what was seen stays. Open source, "
                + "running on the handset already in the cab.",
            at: CGPoint(x: margin, y: y),
            font: .systemFont(ofSize: 11), width: width
        )

        // Pinned to the bottom, so the page reads as a pitch with a colophon
        // rather than a pitch that trails off.
        var footer = pageSize.height - margin - 46
        UIColor.separator.setFill()
        UIBezierPath(rect: CGRect(x: margin, y: footer, width: width, height: 1)).fill()
        footer += 8

        var summary = "\(count) photograph\(count == 1 ? "" : "s")"
        if flagged > 0 {
            summary += " · ordered by priority, highest first"
        }
        footer += draw(
            summary, at: CGPoint(x: margin, y: footer),
            font: .systemFont(ofSize: 11, weight: .semibold), color: .darkGray
        )
        footer += 2
        _ = draw(
            Date().formatted(date: .long, time: .shortened) + "  ·  \(application)",
            at: CGPoint(x: margin, y: footer),
            font: .systemFont(ofSize: 10), color: .gray
        )
    }

    /// One selling point: a bold lead-in and a sentence, wrapped as one block so
    /// the second line lines up under the first rather than under the bullet.
    @discardableResult
    private static func bullet(
        _ lead: String, _ body: String, at point: CGPoint, width: CGFloat,
        link: URL?, in context: UIGraphicsPDFRendererContext
    ) -> CGFloat {
        let indent: CGFloat = 14
        _ = draw(
            "\u{2022}", at: point, font: .systemFont(ofSize: 11), color: .darkGray
        )

        let text = NSMutableAttributedString(
            string: lead + " ",
            attributes: [
                .font: UIFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: UIColor.black,
            ]
        )
        text.append(NSAttributedString(
            string: body,
            attributes: [
                .font: UIFont.systemFont(ofSize: 11),
                .foregroundColor: UIColor.black,
            ]
        ))

        let bounds = CGRect(
            x: point.x + indent, y: point.y, width: width - indent,
            height: .greatestFiniteMagnitude
        )
        let height = ceil(
            text.boundingRect(
                with: bounds.size,
                options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil
            ).height
        )
        text.draw(
            with: CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: height),
            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil
        )

        // The whole point is tappable rather than just the domain: hunting for a
        // hyperlink inside a justified paragraph is worse than a generous target.
        if let link {
            context.setURL(
                link,
                for: CGRect(
                    x: bounds.minX, y: bounds.minY, width: bounds.width, height: height
                )
            )
        }

        return height
    }

    private static let noteFont = UIFont.systemFont(ofSize: 12)

    private static func page(
        _ context: UIGraphicsPDFRendererContext,
        item: PhotoBundleExporter.Item,
        markup: PhotoMarkup?,
        map: UIImage?,
        hasSightLine: Bool,
        number: Int,
        of total: Int
    ) {
        context.beginPage()
        let entry = item.entry
        let contentWidth = pageSize.width - margin * 2
        var y = margin

        y += draw(
            entry.caption, at: CGPoint(x: margin, y: y),
            font: .systemFont(ofSize: 15, weight: .semibold),
            width: contentWidth
        )
        y += 2
        y += draw(
            entry.detail, at: CGPoint(x: margin, y: y),
            font: .systemFont(ofSize: 11), color: .darkGray,
            width: contentWidth
        )
        y += 10

        // The note is measured before the picture is placed rather than after,
        // because it is what decides how much room the picture gets. Measured
        // rather than assumed: a three-line note would otherwise run off the
        // bottom of the page or over the tag line.
        let note = markup?.hasNote == true
            ? markup?.note?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        let noteHeight = note.map { measure($0, font: noteFont, width: contentWidth) + 14 } ?? 0

        // The flag takes a line of its own above the note, so it is claimed
        // before the picture is placed for the same reason the note is.
        let flag = markup?.priority.printedLabel
        let flagHeight: CGFloat = flag == nil ? 0 : 18

        // The map's band is claimed before the photograph is placed, so the
        // two always fit together on one page rather than the picture pushing
        // the map onto a second one.
        let mapBand: CGFloat = map == nil ? 0 : mapHeight + 24

        // The image box is whatever is left once the caption above, the map
        // below, and the note, tag and date under that have taken theirs.
        let footerHeight: CGFloat = 76 + noteHeight + flagHeight
        let box = CGRect(
            x: margin, y: y,
            width: contentWidth,
            height: pageSize.height - y - margin - footerHeight - mapBand
        )

        if let image = MarkupRenderer.render(
            contentsOf: item.sourceURL,
            annotations: markup?.annotations ?? [],
            maxPixel: imageMaxPixel
        ) {
            image.draw(in: fit(image.size, into: box))
        } else {
            // A frame that will not decode still gets its page: the caption and
            // the tag are the part a reader is checking against, and a silent
            // gap in the numbering would be worse than an empty box.
            UIColor.systemGray5.setFill()
            UIBezierPath(rect: box).fill()
            _ = draw(
                "Image unavailable",
                at: CGPoint(x: box.midX - 50, y: box.midY - 8),
                font: .systemFont(ofSize: 12), color: .gray
            )
        }

        var footer = box.maxY + 12

        if let map {
            let frame = CGRect(
                x: margin, y: footer, width: contentWidth, height: mapHeight
            )
            map.draw(in: frame)
            // A hairline, so the map reads as a figure rather than as the page
            // running out of white.
            UIColor.separator.setStroke()
            let border = UIBezierPath(rect: frame)
            border.lineWidth = 0.5
            border.stroke()

            footer = frame.maxY + 4
            footer += draw(
                hasSightLine
                    ? "Filled dot: the approach. Ring: where the vehicle was. "
                        + "The arrow is the direction the camera was looking."
                    : "Filled dot: the location of the subject.",
                at: CGPoint(x: margin, y: footer),
                font: .systemFont(ofSize: 8), color: .gray
            )
            footer += 8
        }

        // Above the note and the tag both: it is the one thing on the page that
        // says whether to act, and a reader skimming a forty-page document
        // should be able to find it without reading anything else.
        if let flag, let priority = markup?.priority {
            footer += draw(
                flag, at: CGPoint(x: margin, y: footer),
                font: .systemFont(ofSize: 13, weight: .heavy),
                color: colour(for: priority)
            )
            footer += 4
        }

        // Directly under the picture, before the tag: it is the sentence a
        // person wrote about this photograph, and it should be read before the
        // machinery of tags and timestamps.
        if let note {
            footer += draw(
                note, at: CGPoint(x: margin, y: footer),
                font: noteFont, width: contentWidth
            )
            footer += 8
        }

        if let tag = entry.tag {
            footer += draw(
                tag.label.uppercased(), at: CGPoint(x: margin, y: footer),
                font: .systemFont(ofSize: 12, weight: .bold), color: colour(for: tag.role)
            )
            if let note = tag.note, !note.isEmpty {
                footer += draw(
                    note, at: CGPoint(x: margin, y: footer),
                    font: .systemFont(ofSize: 11), color: .darkGray,
                    width: pageSize.width - margin * 2
                )
            }
        } else {
            footer += draw(
                "NOT YET TAGGED", at: CGPoint(x: margin, y: footer),
                font: .systemFont(ofSize: 12, weight: .bold), color: .gray
            )
        }

        footer += 2
        _ = draw(
            entry.observedAt.formatted(date: .abbreviated, time: .shortened)
                + (markup?.hasShapes == true ? "  ·  marked up" : ""),
            at: CGPoint(x: margin, y: footer),
            font: .systemFont(ofSize: 10), color: .gray
        )

        _ = draw(
            "\(number) of \(total)",
            at: CGPoint(x: pageSize.width - margin - 60, y: pageSize.height - margin - 12),
            font: .systemFont(ofSize: 10), color: .gray
        )
    }

    // MARK: - Drawing helpers

    /// Aspect-fit, centred. Returns the height drawn so callers can stack.
    private static func fit(_ size: CGSize, into box: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return box }
        let scale = min(box.width / size.width, box.height / size.height)
        let width = size.width * scale
        let height = size.height * scale
        return CGRect(
            x: box.midX - width / 2, y: box.midY - height / 2,
            width: width, height: height
        )
    }

    /// How tall a run of text will be once wrapped to `width`.
    private static func measure(_ text: String, font: UIFont, width: CGFloat) -> CGFloat {
        let string = NSAttributedString(string: text, attributes: [.font: font])
        return ceil(
            string.boundingRect(
                with: CGSize(width: width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            ).height
        )
    }

    @discardableResult
    private static func draw(
        _ text: String, at point: CGPoint, font: UIFont,
        color: UIColor = .black, width: CGFloat? = nil
    ) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: color,
        ]
        let string = NSAttributedString(string: text, attributes: attributes)

        guard let width else {
            string.draw(at: point)
            return string.size().height
        }

        let bounds = string.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        string.draw(
            with: CGRect(x: point.x, y: point.y, width: width, height: bounds.height),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        return ceil(bounds.height)
    }

    private static func colour(for priority: MarkupPriority) -> UIColor {
        switch priority {
        case .high: UIColor.systemRed
        case .normal: UIColor.darkGray
        case .low: UIColor.systemBlue
        }
    }

    private static func colour(for role: TagRole) -> UIColor {
        switch role {
        case .ok: UIColor.systemGreen
        case .problem: UIColor.systemRed
        case .indeterminate: UIColor.systemGray
        }
    }
}
