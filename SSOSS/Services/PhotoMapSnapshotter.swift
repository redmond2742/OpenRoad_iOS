//
//  PhotoMapSnapshotter.swift
//  SSOSS
//

import CoreLocation
import MapKit
import UIKit
import SSOSSKit

/// Renders the little map that goes under each photograph in a PDF.
///
/// A street photograph on its own does not say where it was taken or which way
/// the camera was facing. Somebody reading a report at a desk needs both before
/// the picture means anything, and the caption — "NB approach of California Blvd
/// & Pringle Ave" — only helps if they already know the town.
///
/// So each page gets a map with the sight line drawn on it: where the vehicle
/// was, what it was looking at, and the streets around both.
///
/// Snapshots are cached across the document. A drive photographs one approach
/// several times over — the sight-distance frame and two or three close-ups —
/// and they all want the same map with a different camera dot on it, so the
/// base image is rendered once per approach and the overlay drawn per page.
enum PhotoMapSnapshotter {

    /// What one page's map has to show.
    struct Context: Sendable, Hashable {
        var subject: GeoPoint
        /// Where the vehicle was. Nil for a photo with no camera fix, which
        /// still gets a map — just without the sight line.
        var camera: GeoPoint?
        /// "NB", "EB" — drawn beside the subject so the approach is named on the
        /// map as well as in the caption.
        var legName: String?
    }

    /// Drawn at 2x and placed at half size, so the map is sharp in print rather
    /// than at the 72 dpi a PDF point implies.
    static let scale: CGFloat = 2

    // MARK: - Rendering the set

    /// Render every page's map, sharing the base image where pages sit on the
    /// same approach.
    ///
    /// - Parameter progress: called as each distinct base map completes, since
    ///   these are the slow part of a PDF export and a person watching a spinner
    ///   deserves to see it move.
    static func snapshots(
        for contexts: [String: Context],
        size: CGSize,
        progress: @Sendable @escaping (Int, Int) -> Void = { _, _ in }
    ) async -> [String: UIImage] {
        guard !contexts.isEmpty, size.width > 0, size.height > 0 else { return [:] }

        // One base map per distinct region, not per page.
        var regionsByKey: [String: MKCoordinateRegion] = [:]
        var baseKeyByPage: [String: String] = [:]
        for (page, context) in contexts {
            let region = self.region(for: context)
            let key = cacheKey(for: region)
            regionsByKey[key] = region
            baseKeyByPage[page] = key
        }

        let bases = await render(regionsByKey, size: size, progress: progress)

        var pages: [String: UIImage] = [:]
        for (page, context) in contexts {
            guard let key = baseKeyByPage[page],
                  let base = bases[key],
                  let region = regionsByKey[key]
            else { continue }
            pages[page] = annotate(base, region: region, context: context, size: size)
        }
        return pages
    }

    /// Snapshot each distinct region, a few at a time.
    ///
    /// Bounded because `MKMapSnapshotter` fetches tiles: firing thirty at once
    /// gets them throttled and returns a document full of blank maps.
    private static func render(
        _ regions: [String: MKCoordinateRegion],
        size: CGSize,
        progress: @Sendable @escaping (Int, Int) -> Void
    ) async -> [String: UIImage] {
        let total = regions.count
        let entries = Array(regions)
        var images: [String: UIImage] = [:]
        var done = 0

        // Four at a time: enough to hide the latency of each fetch, few enough
        // that the tile server does not start refusing.
        let width = 4
        var index = 0

        while index < entries.count {
            let slice = entries[index ..< min(index + width, entries.count)]
            index += width

            await withTaskGroup(of: (String, UIImage?).self) { group in
                for (key, region) in slice {
                    group.addTask {
                        (key, await snapshot(region: region, size: size))
                    }
                }
                for await (key, image) in group {
                    if let image { images[key] = image }
                    done += 1
                    progress(done, total)
                }
            }
        }

        return images
    }

    /// One map image, or nil.
    ///
    /// Nil is a normal outcome, not an error worth surfacing: a phone exporting
    /// on a job site may have no signal, and a PDF with the photographs and no
    /// maps is far better than no PDF.
    private static func snapshot(region: MKCoordinateRegion, size: CGSize) async -> UIImage? {
        let options = MKMapSnapshotter.Options()
        options.region = region
        options.size = size
        options.scale = scale
        // Streets, not shops. The point of the map is the road layout and the
        // names on it; a wall of restaurant pins buries both.
        options.pointOfInterestFilter = .excludingAll
        options.showsBuildings = false
        // A PDF is a light document whatever the phone's appearance is set to.
        options.traitCollection = UITraitCollection(userInterfaceStyle: .light)

        return try? await MKMapSnapshotter(options: options).start().image
    }

    // MARK: - What to look at

    /// A region holding the subject, the camera and enough street around them.
    ///
    /// Centred on the subject with a span wide enough to include wherever the
    /// vehicle was — a sight-distance frame is taken hundreds of feet back, and
    /// a map that cropped the camera out would lose the one thing it is for.
    private static func region(for context: Context) -> MKCoordinateRegion {
        let subject = CLLocationCoordinate2D(
            latitude: context.subject.latitude, longitude: context.subject.longitude
        )

        var metres = minimumSpanMetres
        if let camera = context.camera {
            // Two and a half times the sight line, so both ends sit well inside
            // the frame rather than on its edge.
            metres = max(metres, context.subject.distanceFeet(to: camera) / 3.281 * 2.5)
        }
        metres = min(metres, maximumSpanMetres)
        // Bucketed so approaches with similar geometry share one snapshot, and
        // so pages across the document are drawn at a handful of consistent
        // zooms rather than all slightly different.
        metres = (metres / spanBucketMetres).rounded(.up) * spanBucketMetres

        return MKCoordinateRegion(
            center: subject, latitudinalMeters: metres, longitudinalMeters: metres
        )
    }

    /// Wide enough that the cross street and its name are on the map.
    ///
    /// Apple's snapshotter thins its labels as it zooms in, and at much under
    /// this the side streets lose their names — which is most of what makes the
    /// map worth printing.
    private static let minimumSpanMetres: Double = 420
    private static let maximumSpanMetres: Double = 1_200
    private static let spanBucketMetres: Double = 160

    private static func cacheKey(for region: MKCoordinateRegion) -> String {
        // Four decimal places is about eleven metres, which is finer than the
        // rounding above and coarse enough that two photos of one approach land
        // on the same key.
        String(
            format: "%.4f,%.4f,%.0f",
            region.center.latitude, region.center.longitude,
            region.span.latitudeDelta * 111_000
        )
    }

    // MARK: - Drawing on it

    /// The sight line, its two ends, and the approach's name.
    private static func annotate(
        _ base: UIImage, region: MKCoordinateRegion, context: Context, size: CGSize
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = scale
        format.opaque = true

        return UIGraphicsImageRenderer(size: size, format: format).image { rendererContext in
            base.draw(in: CGRect(origin: .zero, size: size))
            let cg = rendererContext.cgContext

            let subject = point(for: context.subject, in: region, size: size)
            let camera = context.camera.map { point(for: $0, in: region, size: size) }

            if let camera {
                // Dashed, so it reads as a line of sight rather than as a road.
                cg.saveGState()
                cg.setStrokeColor(UIColor.systemRed.withAlphaComponent(0.9).cgColor)
                cg.setLineWidth(2.5)
                cg.setLineDash(phase: 0, lengths: [6, 4])
                cg.move(to: camera)
                cg.addLine(to: subject)
                cg.strokePath()
                cg.restoreGState()

                arrowHead(cg, from: camera, to: subject)

                // Where the vehicle was: hollow, so it reads as secondary to the
                // thing being looked at.
                cg.setFillColor(UIColor.white.cgColor)
                cg.setStrokeColor(UIColor.systemRed.cgColor)
                cg.setLineWidth(2.5)
                let dot = CGRect(x: camera.x - 5, y: camera.y - 5, width: 10, height: 10)
                cg.fillEllipse(in: dot)
                cg.strokeEllipse(in: dot)
            }

            // The approach itself: solid, and the only filled mark on the map.
            cg.setFillColor(UIColor.systemRed.cgColor)
            cg.setStrokeColor(UIColor.white.cgColor)
            cg.setLineWidth(3)
            let pin = CGRect(x: subject.x - 8, y: subject.y - 8, width: 16, height: 16)
            cg.fillEllipse(in: pin)
            cg.strokeEllipse(in: pin)

            if let leg = context.legName, !leg.isEmpty {
                label(leg, at: CGPoint(x: subject.x + 13, y: subject.y - 9), in: cg)
            }
        }
    }

    /// A filled triangle at the subject end, so the line has a direction.
    private static func arrowHead(_ cg: CGContext, from: CGPoint, to: CGPoint) {
        let angle = atan2(to.y - from.y, to.x - from.x)
        // Pulled back so the head sits against the marker rather than under it.
        let tip = CGPoint(x: to.x - cos(angle) * 10, y: to.y - sin(angle) * 10)
        let length: CGFloat = 11
        let spread: CGFloat = .pi / 7

        cg.setFillColor(UIColor.systemRed.cgColor)
        cg.beginPath()
        cg.move(to: tip)
        cg.addLine(to: CGPoint(
            x: tip.x - cos(angle - spread) * length, y: tip.y - sin(angle - spread) * length
        ))
        cg.addLine(to: CGPoint(
            x: tip.x - cos(angle + spread) * length, y: tip.y - sin(angle + spread) * length
        ))
        cg.closePath()
        cg.fillPath()
    }

    /// White on red, because a bare word gets lost against a street map.
    private static func label(_ text: String, at origin: CGPoint, in cg: CGContext) {
        let font = UIFont.systemFont(ofSize: 12, weight: .bold)
        let string = NSAttributedString(
            string: text, attributes: [.font: font, .foregroundColor: UIColor.white]
        )
        let size = string.size()
        let box = CGRect(
            x: origin.x, y: origin.y, width: size.width + 10, height: size.height + 4
        )

        cg.setFillColor(UIColor.systemRed.cgColor)
        UIBezierPath(roundedRect: box, cornerRadius: 4).fill()
        string.draw(at: CGPoint(x: box.minX + 5, y: box.minY + 2))
    }

    /// Where a coordinate lands in the snapshot.
    ///
    /// Computed from the region rather than asked of `MKMapSnapshotter`, because
    /// the base image is shared between pages and the snapshotter that produced
    /// it is long gone by the time each page is drawn. A linear mapping is exact
    /// enough over a few hundred metres of Mercator.
    private static func point(
        for location: GeoPoint, in region: MKCoordinateRegion, size: CGSize
    ) -> CGPoint {
        let west = region.center.longitude - region.span.longitudeDelta / 2
        let north = region.center.latitude + region.span.latitudeDelta / 2

        let x = (location.longitude - west) / region.span.longitudeDelta * size.width
        let y = (north - location.latitude) / region.span.latitudeDelta * size.height
        return CGPoint(x: x, y: y)
    }
}
