//
//  MapCanvas.swift
//  SSOSS
//

import MapKit
import SwiftUI

/// The one map the app draws on.
///
/// SwiftUI's `Map` gained polylines, free-form annotations and camera control in
/// iOS 17. This app has to run on iOS 16, and on iOS 16 SwiftUI's map cannot
/// draw a line at all — which would cost the drive track and the driving route,
/// two of the more useful things on screen.
///
/// So every map is backed by `MKMapView` instead. That removes the version
/// split rather than forking the UI, and leaves one implementation to reason
/// about on both systems.
///
/// Pin artwork is still authored in SwiftUI and rendered to an image, so the
/// pins look exactly as they did.
struct MapCanvas: UIViewRepresentable {

    struct Pin: Identifiable, Equatable {
        let id: String
        let coordinate: CLLocationCoordinate2D
        let image: UIImage
        /// Title shown under the pin, as the SwiftUI maps used to.
        var subtitle: String?

        static func == (a: Pin, b: Pin) -> Bool {
            a.id == b.id
                && a.coordinate.latitude == b.coordinate.latitude
                && a.coordinate.longitude == b.coordinate.longitude
                && a.image === b.image
        }
    }

    struct Line: Identifiable, Equatable {
        let id: String
        let coordinates: [CLLocationCoordinate2D]
        var color: UIColor = .systemGreen
        var width: CGFloat = 4

        static func == (a: Line, b: Line) -> Bool {
            a.id == b.id && a.coordinates.count == b.coordinates.count && a.color == b.color
        }
    }

    var pins: [Pin] = []
    var lines: [Line] = []
    var showsUserLocation = true
    var isInteractive = true
    /// Set to move the camera. Applied only when it changes, so a new value does
    /// not fight the user's panning on every redraw.
    var region: MKCoordinateRegion?
    /// Bump to reapply `region` even though its value has not changed.
    ///
    /// Without this a "zoom to fit" control is dead the second time it is used:
    /// the fitted region equals the one already recorded, so the suppression
    /// that stops the camera fighting a pan also stops the deliberate move.
    var regionNonce: Int = 0
    var onTapPin: ((String) -> Void)?
    /// A tap on a drawn track, by `Line.id`. Only wired where a line stands for
    /// something openable — a run's track standing for its drive.
    var onTapLine: ((String) -> Void)?

    func makeUIView(context: Context) -> MKMapView {
        let mapView = MKMapView()
        mapView.delegate = context.coordinator

        // Lines are overlays, and overlays are drawn, not tapped — so hit
        // testing one is our own job.
        let tap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTap(_:))
        )
        // The map's own recognisers keep working: this one only looks.
        tap.cancelsTouchesInView = false
        mapView.addGestureRecognizer(tap)
        mapView.showsUserLocation = showsUserLocation
        mapView.pointOfInterestFilter = .excludingAll
        mapView.isZoomEnabled = isInteractive
        mapView.isScrollEnabled = isInteractive
        // North is up, and stays up. A map that turns with the vehicle suits
        // turn-by-turn navigation, where the question is "which way now"; it is
        // wrong for every map in this app, where the question is which of these
        // dots is which — and on the Record screen a card that spins at every
        // bend cannot be read in the half-second a driver has for it.
        mapView.isRotateEnabled = false
        mapView.isPitchEnabled = false
        return mapView
    }

    func updateUIView(_ mapView: MKMapView, context: Context) {
        context.coordinator.onTapPin = onTapPin
        context.coordinator.onTapLine = onTapLine
        mapView.showsUserLocation = showsUserLocation
        mapView.isZoomEnabled = isInteractive
        mapView.isScrollEnabled = isInteractive

        context.coordinator.sync(pins: pins, lines: lines, on: mapView)

        let forced = regionNonce != context.coordinator.lastRegionNonce
        if let region, forced || !context.coordinator.matchesLastRegion(region) {
            context.coordinator.lastRegion = region
            context.coordinator.lastRegionNonce = regionNonce
            mapView.setRegion(region, animated: forced)
        }

        // The north-up guarantee, made explicit rather than left to follow from
        // rotation being off and `setRegion` producing a north-up camera. It
        // costs one comparison per redraw and it cannot silently stop being
        // true.
        if mapView.camera.heading != 0 {
            mapView.setCamera(
                MKMapCamera(
                    lookingAtCenter: mapView.camera.centerCoordinate,
                    fromDistance: mapView.camera.centerCoordinateDistance,
                    pitch: 0,
                    heading: 0
                ),
                animated: false
            )
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var onTapPin: ((String) -> Void)?
        var onTapLine: ((String) -> Void)?
        var lastRegion: MKCoordinateRegion?
        var lastRegionNonce = 0

        private var pins: [Pin] = []
        private var lines: [Line] = []

        func matchesLastRegion(_ region: MKCoordinateRegion) -> Bool {
            guard let last = lastRegion else { return false }
            return abs(last.center.latitude - region.center.latitude) < 1e-9
                && abs(last.center.longitude - region.center.longitude) < 1e-9
                && abs(last.span.latitudeDelta - region.span.latitudeDelta) < 1e-9
        }

        /// Replace only what actually changed. Rebuilding every annotation on
        /// each redraw makes the pins flicker while panning.
        func sync(pins newPins: [Pin], lines newLines: [Line], on mapView: MKMapView) {
            if newPins != pins {
                pins = newPins
                let existing = mapView.annotations.filter { !($0 is MKUserLocation) }
                mapView.removeAnnotations(existing)
                mapView.addAnnotations(newPins.map(PinAnnotation.init))
            }
            if newLines != lines {
                lines = newLines
                mapView.removeOverlays(mapView.overlays)
                for line in newLines where line.coordinates.count > 1 {
                    let overlay = LineOverlay(
                        coordinates: line.coordinates, count: line.coordinates.count
                    )
                    overlay.id = line.id
                    overlay.color = line.color
                    overlay.width = line.width
                    mapView.addOverlay(overlay)
                }
            }
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let pin = annotation as? PinAnnotation else { return nil }

            let identifier = "pin"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier)
                as? MKAnnotationView
                ?? MKAnnotationView(annotation: annotation, reuseIdentifier: identifier)

            view.annotation = annotation
            view.image = pin.image
            view.canShowCallout = false
            view.centerOffset = .zero
            // Nothing is ever grouped into a count, and nothing is ever hidden
            // to make room: a pin the map decided not to draw is a finding the
            // reader has no way to know exists.
            view.clusteringIdentifier = nil
            view.displayPriority = .required
            return view
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let line = overlay as? LineOverlay else {
                return MKOverlayRenderer(overlay: overlay)
            }
            let renderer = MKPolylineRenderer(polyline: line)
            renderer.strokeColor = line.color
            renderer.lineWidth = line.width
            renderer.lineCap = .round
            return renderer
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            guard let pin = view.annotation as? PinAnnotation else { return }
            // Deselect immediately: these behave as buttons, not as callouts, so
            // a lingering selection would block a second tap.
            mapView.deselectAnnotation(view.annotation, animated: false)
            onTapPin?(pin.id)
        }

        /// Which drawn line, if any, the tap landed on.
        ///
        /// Overlays have no selection of their own, so the tap is matched
        /// against the drawn geometry in screen points — a fixed tolerance in
        /// points means the target stays the same size on the screen whatever
        /// the zoom, which is what a finger needs.
        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard let onTapLine, let mapView = recognizer.view as? MKMapView else { return }
            let point = recognizer.location(in: mapView)

            // A tap on a pin belongs to the pin, which reports itself through
            // `didSelect`. Without this, tapping a finding sitting on its own
            // track would do both things at once.
            if let hit = mapView.hitTest(point, with: nil), Self.isAnnotation(hit) { return }

            var best: (id: String, distance: CGFloat)?
            for overlay in mapView.overlays.compactMap({ $0 as? LineOverlay }) {
                let distance = Self.distance(from: point, to: overlay, in: mapView)
                guard let distance else { continue }
                if best == nil || distance < best!.distance {
                    best = (overlay.id, distance)
                }
            }

            guard let best, best.distance <= Self.tapTolerance else { return }
            onTapLine(best.id)
        }

        /// How close a finger has to land, in points.
        private static let tapTolerance: CGFloat = 22

        private static func isAnnotation(_ view: UIView) -> Bool {
            var current: UIView? = view
            while let candidate = current {
                if candidate is MKAnnotationView { return true }
                current = candidate.superview
            }
            return false
        }

        /// Distance in points from a tap to the nearest segment of a polyline.
        ///
        /// Nil when the line is nowhere near — the bounding box is checked first
        /// so a tap does not walk every point of every track on the map.
        private static func distance(
            from point: CGPoint, to line: LineOverlay, in mapView: MKMapView
        ) -> CGFloat? {
            let box = mapView
                .convert(MKCoordinateRegion(line.boundingMapRect), toRectTo: mapView)
                .insetBy(dx: -tapTolerance, dy: -tapTolerance)
            guard box.contains(point) else { return nil }

            let points = line.points()
            var nearest = CGFloat.greatestFiniteMagnitude
            var previous = mapView.convert(
                points[0].coordinate, toPointTo: mapView
            )
            for index in 1..<line.pointCount {
                let current = mapView.convert(points[index].coordinate, toPointTo: mapView)
                nearest = min(nearest, distance(from: point, toSegment: previous, current))
                previous = current
            }
            return nearest
        }

        private static func distance(
            from point: CGPoint, toSegment a: CGPoint, _ b: CGPoint
        ) -> CGFloat {
            let dx = b.x - a.x, dy = b.y - a.y
            let lengthSquared = dx * dx + dy * dy
            guard lengthSquared > 0 else { return hypot(point.x - a.x, point.y - a.y) }

            // Where the tap falls along the segment, clamped to its ends.
            var t = ((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared
            t = max(0, min(1, t))
            return hypot(point.x - (a.x + t * dx), point.y - (a.y + t * dy))
        }
    }

    // MARK: - Backing types

    final class PinAnnotation: NSObject, MKAnnotation {
        let id: String
        let coordinate: CLLocationCoordinate2D
        let image: UIImage
        let title: String?

        init(_ pin: Pin) {
            id = pin.id
            coordinate = pin.coordinate
            image = pin.image
            title = pin.subtitle
        }
    }

    final class LineOverlay: MKPolyline {
        var id: String = ""
        var color: UIColor = .systemGreen
        var width: CGFloat = 4
    }
}

// MARK: - Rendering pins

extension MapCanvas.Pin {

    /// Rendered pin artwork, keyed by appearance rather than by pin.
    ///
    /// This cache is not an optimisation, it is a correctness fix. `pins` is a
    /// computed property read from `body`, so without it every keystroke in the
    /// search field re-rendered all 375 approach pins through `ImageRenderer`,
    /// synchronously, on the main thread — which froze the app.
    ///
    /// There are only a handful of distinct appearances (four legs times four
    /// statuses, and so on), so keying on what the pin *looks like* collapses
    /// hundreds of renders into a dozen, once.
    @MainActor
    private static var imageCache: [String: UIImage] = [:]

    /// Build a pin from a SwiftUI view, so the artwork stays where it was.
    ///
    /// `ImageRenderer` is iOS 16, which is the point — the pins keep their
    /// existing SwiftUI definitions instead of being redrawn in UIKit.
    ///
    /// `appearance` must capture everything that changes how the pin looks, and
    /// nothing that does not: two pins sharing an appearance share one image.
    @MainActor
    static func make(
        id: String,
        coordinate: CLLocationCoordinate2D,
        appearance: String,
        subtitle: String? = nil,
        @ViewBuilder content: () -> some View
    ) -> MapCanvas.Pin? {
        if let cached = imageCache[appearance] {
            return MapCanvas.Pin(
                id: id, coordinate: coordinate, image: cached, subtitle: subtitle
            )
        }

        let renderer = ImageRenderer(content: content())
        renderer.scale = UIScreen.main.scale
        guard let image = renderer.uiImage else { return nil }
        imageCache[appearance] = image

        return MapCanvas.Pin(
            id: id, coordinate: coordinate, image: image, subtitle: subtitle
        )
    }
}

extension MKCoordinateRegion {
    /// A region framing every coordinate given, with a little room around it.
    static func framing(
        _ coordinates: [CLLocationCoordinate2D],
        padding: Double = 1.4,
        minimumSpan: Double = 0.006
    ) -> MKCoordinateRegion? {
        guard !coordinates.isEmpty else { return nil }
        let latitudes = coordinates.map(\.latitude)
        let longitudes = coordinates.map(\.longitude)

        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(
                latitude: (latitudes.min()! + latitudes.max()!) / 2,
                longitude: (longitudes.min()! + longitudes.max()!) / 2
            ),
            span: MKCoordinateSpan(
                latitudeDelta: max((latitudes.max()! - latitudes.min()!) * padding, minimumSpan),
                longitudeDelta: max((longitudes.max()! - longitudes.min()!) * padding, minimumSpan)
            )
        )
    }
}


extension MKPolyline {
    /// The polyline's points as coordinates.
    ///
    /// `MKRoute.polyline` is the only source of the driving line, and MapKit
    /// hands it over as a C buffer rather than an array.
    var coordinates: [CLLocationCoordinate2D] {
        var result = [CLLocationCoordinate2D](
            repeating: kCLLocationCoordinate2DInvalid, count: pointCount
        )
        getCoordinates(&result, range: NSRange(location: 0, length: pointCount))
        return result
    }
}
