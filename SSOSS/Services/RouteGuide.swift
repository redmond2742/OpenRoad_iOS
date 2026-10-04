//
//  RouteGuide.swift
//  SSOSS
//

import CoreLocation
import Foundation
import MapKit
import SSOSSKit

/// Directions to the approaches in an assignment.
///
/// Lives on `AppState` rather than in a view because the Record screen shows it
/// too: the whole point is to be given directions while the camera is running,
/// so guidance has to outlive the route screen.
///
/// Only the **current leg** is ever requested from `MKDirections`. Asking for
/// all fourteen legs of a fifteen-stop assignment up front would be throttled,
/// and would be stale the moment the driver took a different turn.
@MainActor
final class RouteGuide: ObservableObject {

    @Published private(set) var assignmentID: UUID?
    @Published private(set) var assignmentTitle: String = ""
    @Published private(set) var stops: [ApproachSummary] = []
    @Published private(set) var currentIndex: Int = 0

    @Published private(set) var route: MKRoute?
    @Published private(set) var currentStep: MKRoute.Step?
    @Published private(set) var distanceToStopFeet: Double?
    @Published private(set) var isRouting = false
    @Published var lastError: String?

    /// Close enough to count as arrived and move on.
    static let arrivalRadiusFeet: Double = 150
    /// How far off the requested route before it is worth asking again.
    private static let rerouteThresholdFeet: Double = 300

    private var lastRouteOrigin: GeoPoint?
    private var directionsTask: Task<Void, Never>?

    var isActive: Bool { assignmentID != nil && !remainingStops.isEmpty }

    var currentStop: ApproachSummary? {
        stops.indices.contains(currentIndex) ? stops[currentIndex] : nil
    }

    var remainingStops: [ApproachSummary] {
        Array(stops.dropFirst(currentIndex))
    }

    var progressText: String {
        guard !stops.isEmpty else { return "" }
        return "Stop \(min(currentIndex + 1, stops.count)) of \(stops.count)"
    }

    // MARK: - Lifecycle

    func start(assignment: Assignment, summaries: [ApproachSummary], from origin: GeoPoint?) {
        let wanted = Set(assignment.remaining.map(ApproachInventory.indexKey))
        let pending = summaries.filter { wanted.contains(ApproachInventory.indexKey($0.key)) }

        assignmentID = assignment.id
        assignmentTitle = assignment.title
        stops = RouteOrder.nearestFirst (from: origin, stops: pending)
        currentIndex = 0
        route = nil
        currentStep = nil
        lastRouteOrigin = nil

        requestDirections(from: origin)
    }

    func stop() {
        directionsTask?.cancel()
        directionsTask = nil
        assignmentID = nil
        assignmentTitle = ""
        stops = []
        currentIndex = 0
        route = nil
        currentStep = nil
        distanceToStopFeet = nil
        lastRouteOrigin = nil
    }

    /// Move to the next stop, whether it was reached or skipped.
    func advance(from origin: GeoPoint? = nil) {
        guard currentIndex < stops.count else { return stop() }
        currentIndex += 1
        route = nil
        currentStep = nil
        lastRouteOrigin = nil

        if currentIndex >= stops.count {
            stop()
        } else {
            requestDirections(from: origin)
        }
    }

    // MARK: - Position updates

    /// Called as the vehicle moves. Updates the distance readout, advances on
    /// arrival, and re-requests directions after a significant deviation.
    func update(location: GeoPoint) {
        guard let currentStop else { return }

        let distance = location.distanceFeet(to: currentStop.center)
        distanceToStopFeet = distance

        if distance <= Self.arrivalRadiusFeet {
            advance(from: location)
            return
        }

        currentStep = nearestStep(to: location)

        // Re-route only when the driver has actually gone somewhere else, not
        // on every GPS sample.
        if let lastRouteOrigin,
           location.distanceFeet(to: lastRouteOrigin) > Self.rerouteThresholdFeet,
           !isRouting {
            requestDirections(from: location)
        }
    }

    /// The step whose end the vehicle has not yet passed — a cheap stand-in for
    /// real step tracking, which needs map-matching this app does not do.
    private func nearestStep(to location: GeoPoint) -> MKRoute.Step? {
        guard let route else { return nil }
        return route.steps.first { step in
            guard step.polyline.pointCount > 0 else { return false }
            let end = step.polyline.points()[step.polyline.pointCount - 1].coordinate
            let endPoint = GeoPoint(latitude: end.latitude, longitude: end.longitude)
            return location.distanceFeet(to: endPoint) > Self.arrivalRadiusFeet
        } ?? route.steps.last
    }

    // MARK: - Directions

    func requestDirections(from origin: GeoPoint?) {
        guard let origin, let destination = currentStop else { return }

        directionsTask?.cancel()
        lastRouteOrigin = origin
        isRouting = true

        directionsTask = Task { [weak self] in
            let request = MKDirections.Request()
            request.source = MKMapItem(
                placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(
                    latitude: origin.latitude, longitude: origin.longitude
                ))
            )
            // Route to the marker, which sits on the approach itself rather
            // than the middle of the junction — that is the side you drive in on.
            let target = destination.markerLocation()
            request.destination = MKMapItem(
                placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(
                    latitude: target.latitude, longitude: target.longitude
                ))
            )
            request.transportType = .automobile

            do {
                let response = try await MKDirections(request: request).calculate()
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self else { return }
                    self.route = response.routes.first
                    self.currentStep = response.routes.first?.steps.first
                    self.isRouting = false
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self else { return }
                    self.isRouting = false
                    // Not fatal: the stop list and the map still work, there is
                    // just no turn guidance for this leg.
                    self.lastError = "Could not get directions: \(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - Handoff

    /// Open this stop in Apple Maps, for anyone who wants full turn-by-turn and
    /// is not trying to film at the same time.
    func openInMaps(_ stop: ApproachSummary) {
        let target = stop.markerLocation()
        let item = MKMapItem(
            placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(
                latitude: target.latitude, longitude: target.longitude
            ))
        )
        item.name = stop.title
        item.openInMaps(launchOptions: [
            MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving
        ])
    }
}
