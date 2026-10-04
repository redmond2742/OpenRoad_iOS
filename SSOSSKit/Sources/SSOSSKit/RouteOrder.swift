//
//  RouteOrder.swift
//  SSOSSKit
//
//  What order to visit an assignment's approaches in.
//

import Foundation

public enum RouteOrder {

    /// Order stops by repeatedly taking the nearest unvisited one.
    ///
    /// This is a greedy nearest-neighbour sweep, not an optimal tour. Solving
    /// the travelling salesman properly for fifteen stops is possible but
    /// pointless here: the driver will deviate for one-way streets, turn
    /// restrictions and traffic within the first mile. Greedy gives a sensible
    /// loop instantly, is stable between launches, and stays understandable
    /// when someone asks why a stop came up when it did.
    ///
    /// Straight-line distance is what orders them; actual driving directions
    /// are fetched per leg once the order is settled.
    ///
    /// With no origin the stops are returned unchanged, which preserves the
    /// priority order an assignment was built in.
    public static func nearestFirst(
        from origin: GeoPoint?, stops: [ApproachSummary]
    ) -> [ApproachSummary] {
        guard let origin, stops.count > 1 else { return stops }

        var remaining = stops
        var ordered: [ApproachSummary] = []
        ordered.reserveCapacity(stops.count)
        var current = origin

        while !remaining.isEmpty {
            var bestIndex = 0
            var bestDistance = Double.infinity

            for (index, stop) in remaining.enumerated() {
                let distance = current.distanceFeet(to: stop.center)
                // Strictly less, so equal distances keep their incoming order
                // and the result does not depend on iteration luck.
                if distance < bestDistance {
                    bestDistance = distance
                    bestIndex = index
                }
            }

            let next = remaining.remove(at: bestIndex)
            current = next.center
            ordered.append(next)
        }

        return ordered
    }

    /// Straight-line length of a route, in feet. Useful for showing roughly how
    /// far an assignment is before committing to it.
    public static func totalDistanceFeet(
        from origin: GeoPoint?, stops: [ApproachSummary]
    ) -> Double {
        guard var current = origin ?? stops.first?.center, !stops.isEmpty else { return 0 }

        var total = 0.0
        let sequence = origin == nil ? Array(stops.dropFirst()) : stops
        for stop in sequence {
            total += current.distanceFeet(to: stop.center)
            current = stop.center
        }
        return total
    }
}
