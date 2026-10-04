//
//  MapLayer.swift
//  SSOSS
//

import CoreLocation
import Foundation
import SSOSSKit

/// What the Map can draw at once.
///
/// Until now it drew signal approaches and nothing else, which left the other
/// three passes with nowhere to appear: pavement findings were reachable only
/// through the Runs view, asset photos only through a drive's detail, and a
/// transit feed's stops — 1,203 of them for a single agency — had no
/// representation at all. They are all points with a judgement attached, so they
/// all belong on the same map, switchable.
enum MapLayer: String, CaseIterable, Identifiable, Codable, Sendable {
    case approaches
    case pavement
    case drivingEvents
    case assets
    case transitStops

    var id: String { rawValue }

    var title: String {
        switch self {
        case .approaches: "Approaches"
        case .pavement: "Pavement"
        case .drivingEvents: "Driving events"
        case .assets: "Assets"
        case .transitStops: "Transit stops"
        }
    }

    var symbolName: String {
        switch self {
        case .approaches: "eye"
        case .pavement: "road.lanes"
        case .drivingEvents: "exclamationmark.brakesignal"
        case .assets: "signpost.right"
        case .transitStops: "bus"
        }
    }

    /// Which tag scheme judges the things in this layer, where one does.
    ///
    /// Nil for driving events: a hard stop is a measurement, not something
    /// anyone marks off, so the layer carries no queue and no badge.
    var photoKind: PhotoKind? {
        switch self {
        case .approaches: .sightDistance
        case .pavement: .pavement
        case .assets, .transitStops: .asset
        case .drivingEvents: nil
        }
    }

    /// The `IntersectionSpec.source` a layer's targets come from, for the two
    /// layers that split the single `.asset` spec kind between them.
    ///
    /// Both a CSV list and a transit feed produce `.asset` specs — that is what
    /// lets them share the detection pipeline — but three signs and a thousand
    /// bus stops are not one layer anyone wants to toggle together.
    var sourceName: String? {
        switch self {
        case .assets: "csv"
        case .transitStops: "gtfs"
        case .approaches, .pavement, .drivingEvents: nil
        }
    }

    /// Shown by default.
    ///
    /// Everything except transit stops, which arrive in the thousands and would
    /// bury the approaches this app is mostly about. The layer menu shows its
    /// count, so it is switched off but not hidden.
    var isOnByDefault: Bool { self != .transitStops }

    static var defaultEnabled: Set<MapLayer> {
        Set(allCases.filter(\.isOnByDefault))
    }
}

/// One thing drawn on the Map, whichever layer it came from.
///
/// Flattening the four into a single shape is what lets one map, one pin
/// builder and one callout serve them, rather than four parallel
/// implementations of "a coloured dot with a label".
struct MapFinding: Identifiable, Hashable {
    let id: String
    let layer: MapLayer
    let latitude: Double
    let longitude: Double

    let title: String
    let detail: String

    /// The judgement, when there is one. Nil reads as never checked.
    let tag: SSOSSKit.Tag?
    /// Pavement's measured severity, which is not a judgement and coexists with
    /// one.
    let severity: PavementSeverity?

    /// The driving event behind this pin, for the one layer that has them.
    ///
    /// Carried whole rather than flattened into `detail`, because the callout
    /// wants to say how hard and how much speed went, and the detail page wants
    /// to reach the clip.
    let event: DrivingEvent?

    /// Set for approaches, so tapping one can push its detail screen.
    let approach: ApproachSummary?

    /// The photo behind this finding, when one still exists on disk.
    ///
    /// A pin marks somewhere that was looked at, and the obvious next question
    /// is what it looked like. Carrying the photo here is what lets the callout
    /// open it rather than merely describing it.
    let photo: TaggablePhoto?

    /// A still to show when there is no `TaggablePhoto` — the poster frame of a
    /// driving event. Kept separate so an event does not have to pretend to be
    /// something taggable just to put a picture in a callout.
    let imageURL: URL?

    var coordinate: GeoPoint { GeoPoint(latitude: latitude, longitude: longitude) }

    var coordinate2D: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    static func == (a: MapFinding, b: MapFinding) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
