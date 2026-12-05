//
//  Corridor.swift
//  SSOSSKit
//
//  An ordered run of signals down one street, in one direction.
//
//  Nothing in GTSS says which signals belong together or what order they come
//  in — the feed is a bag of intersections. A time space diagram needs that
//  order, because order is what the distance axis is. So a corridor is built by
//  hand, in the app, and stored here.
//

import Foundation

/// One stop on a corridor.
public struct CorridorSignal: Codable, Hashable, Sendable, Identifiable {
    public var signalID: String
    /// `LegIndex.rawValue`: the approach a driver on this corridor uses *here*.
    ///
    /// Per-signal rather than one direction for the whole corridor, because
    /// arterials bend. A single direction would be right at one end and would
    /// silently name the cross-street's phase at the other, which is the kind
    /// of wrong that draws a perfectly plausible diagram.
    public var leg: Int
    /// Distance in feet from the start of the corridor. Derived, cached here
    /// so a view does not recompute it per frame.
    public var stationFeet: Double
    public var center: GeoPoint

    public var id: String { signalID }
    public var legIndex: LegIndex { LegIndex(rawValue: leg) ?? .northbound }

    public init(signalID: String, leg: Int, stationFeet: Double, center: GeoPoint) {
        self.signalID = signalID
        self.leg = leg
        self.stationFeet = stationFeet
        self.center = center
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        signalID = try container.decode(String.self, forKey: .signalID)
        leg = try container.decode(Int.self, forKey: .leg)
        stationFeet = try container.decodeIfPresent(Double.self, forKey: .stationFeet) ?? 0
        center = try container.decode(GeoPoint.self, forKey: .center)
    }
}

public struct Corridor: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public var createdAt: Date
    /// In travel order. The order *is* the data — reordering changes the
    /// diagram, so nothing here sorts it.
    public var signals: [CorridorSignal]
    /// Which system's timing schedule applies, when a feed carries more than
    /// one.
    public var systemID: String?
    public var notes: String?

    public init(
        id: UUID = UUID(),
        name: String,
        createdAt: Date = Date(),
        signals: [CorridorSignal],
        systemID: String? = nil,
        notes: String? = nil
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.signals = signals
        self.systemID = systemID
        self.notes = notes
    }

    /// Hand-written so a field added later cannot fail the decode of a file
    /// written before it existed, and lose somebody's corridors.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        signals = try container.decode([CorridorSignal].self, forKey: .signals)
        systemID = try container.decodeIfPresent(String.self, forKey: .systemID)
        notes = try container.decodeIfPresent(String.self, forKey: .notes)
    }

    /// The reference line: the signal centres, in order.
    ///
    /// Chorded rather than following the road, which puts each signal's station
    /// exactly right — a signal is a vertex — and only compresses station
    /// mid-block where the street curves. A diagram needs the trace to cross a
    /// signal's line at the moment the vehicle crosses that signal, and that is
    /// precisely what chording gets right.
    public var chain: [GeoPoint] { signals.map(\.center) }

    public var lengthFeet: Double { signals.last?.stationFeet ?? 0 }

    /// The direction the corridor runs overall, for a label.
    public var direction: LegIndex {
        guard let first = signals.first, let last = signals.last, signals.count > 1 else {
            return signals.first?.legIndex ?? .northbound
        }
        return LegIndex.nearest(
            to: Geo.courseDegrees(
                first.center.latitude, first.center.longitude,
                last.center.latitude, last.center.longitude
            )
        )
    }

    public func signal(id signalID: String) -> CorridorSignal? {
        signals.first { $0.signalID == signalID }
    }

    /// The same street driven the other way.
    ///
    /// A corridor is surveyed in both directions on one trip, so building it
    /// twice by hand would be a pointless chore. Reversing flips each leg to
    /// its opposite and re-bases station from the new start, which is what
    /// makes the returning diagram read up-and-to-the-right like the outbound
    /// one.
    public func reversed(name: String? = nil) -> Corridor {
        let flipped: [CorridorSignal] = signals.reversed().map { signal in
            var copy = signal
            copy.leg = (signal.leg + 2) % 4
            return copy
        }
        let total = lengthFeet
        let rebased = flipped.map { signal -> CorridorSignal in
            var copy = signal
            copy.stationFeet = total - signal.stationFeet
            return copy
        }

        return Corridor(
            name: name ?? Self.reversedName(self.name, direction: direction),
            signals: rebased,
            systemID: systemID,
            notes: notes
        )
    }

    /// Swap a trailing direction in the name, or append the new one.
    static func reversedName(_ name: String, direction: LegIndex) -> String {
        let opposite = LegIndex(rawValue: (direction.rawValue + 2) % 4) ?? direction
        if name.hasSuffix(" \(direction.name)") {
            return String(name.dropLast(direction.name.count)) + opposite.name
        }
        return "\(name) \(opposite.name)"
    }
}

// MARK: - Building

public enum CorridorBuilder {

    /// Resolve signal ids against the loaded inventory and work out the
    /// geometry.
    ///
    /// Nil when fewer than two of the ids resolve: one signal is not a
    /// corridor, and neither is a list of ids that match nothing.
    public static func build(
        name: String,
        signalIDs: [String],
        specs: [IntersectionSpec],
        systemID: String? = nil
    ) -> Corridor? {
        let byID = Self.index(specs)
        let found = signalIDs.compactMap { id in byID[id].map { (id, $0.center) } }
        guard found.count >= 2 else { return nil }

        let stations = Polyline.stations(of: found.map(\.1))
        let signals = found.enumerated().map { offset, entry in
            CorridorSignal(
                signalID: entry.0,
                leg: Self.leg(at: offset, among: found.map(\.1)).rawValue,
                stationFeet: stations[offset],
                center: entry.1
            )
        }

        return Corridor(name: name, signals: signals, systemID: systemID)
    }

    /// Recompute stations and seeded legs after the chain has been edited.
    ///
    /// Legs the user has overridden are preserved; only the geometry is
    /// redone. Pass `reseedLegs: true` to throw those overrides away.
    public static func restation(
        _ corridor: Corridor, specs: [IntersectionSpec], reseedLegs: Bool = false
    ) -> Corridor {
        let byID = Self.index(specs)
        var updated = corridor

        // Take fresh centres where the inventory has them; a signal that has
        // left the feed keeps the centre it was built with rather than
        // vanishing out of somebody's corridor.
        updated.signals = corridor.signals.map { signal in
            var copy = signal
            if let spec = byID[signal.signalID] { copy.center = spec.center }
            return copy
        }

        let centres = updated.signals.map(\.center)
        let stations = Polyline.stations(of: centres)
        updated.signals = updated.signals.enumerated().map { offset, signal in
            var copy = signal
            copy.stationFeet = stations[offset]
            if reseedLegs {
                copy.leg = Self.leg(at: offset, among: centres).rawValue
            }
            return copy
        }

        return updated
    }

    /// Signals whose place in the chain disagrees with where they are on the
    /// ground.
    ///
    /// The order in a corridor file is somebody's list, and lists get typed.
    /// Measured along the straight line from the first signal to the last, a
    /// corridor driven in one direction has every signal further along than
    /// the one before it; anything that goes backwards is either a
    /// transcription slip or a signal on a different street. Either way the
    /// distance axis it produces is wrong, and the diagram built on it is
    /// wrong in a way that looks entirely reasonable.
    ///
    /// Reported rather than corrected: reordering somebody's corridor on a
    /// hunch about geometry is a worse answer than telling them which two
    /// signals to look at.
    public static func backtracking(_ signals: [CorridorSignal]) -> [String] {
        guard let first = signals.first?.center, let last = signals.last?.center,
              signals.count > 2
        else { return [] }

        var flagged: [String] = []
        var furthest = -Double.greatestFiniteMagnitude
        for signal in signals {
            let along = Geo.alongTrackFeet(first, last, signal.center)
            // A tolerance, because two signals at the same cross street and a
            // corridor that bends both produce small reversals that mean
            // nothing.
            if along < furthest - Self.backtrackToleranceFeet {
                flagged.append(signal.signalID)
            } else {
                furthest = max(furthest, along)
            }
        }
        return flagged
    }

    /// Half a short block: enough that a bend or a pair of closely spaced
    /// signals does not register, little enough that a genuinely misplaced
    /// one does.
    public static let backtrackToleranceFeet: Double = 250

    /// The direction of travel at one stop on the chain.
    ///
    /// Taken from the local heading — the segment leading into this signal, or
    /// out of it at the first one — so a corridor that turns a corner gets the
    /// right leg at each end instead of one direction imposed on the whole run.
    public static func leg(at index: Int, among centres: [GeoPoint]) -> LegIndex {
        guard centres.count > 1 else { return .northbound }

        let (from, to): (GeoPoint, GeoPoint) =
            index == 0
            ? (centres[0], centres[1])
            : (centres[index - 1], centres[index])

        return LegIndex.nearest(
            to: Geo.courseDegrees(from.latitude, from.longitude, to.latitude, to.longitude)
        )
    }

    /// Specs by the id a timing file might call them.
    ///
    /// Both the exact id and its canonical form, because the two sides of
    /// this join are written by different tools: the inventory says `22` and
    /// the timing sheets say `SIG-022`. Exact wins — it is inserted last.
    private static func index(_ specs: [IntersectionSpec]) -> [String: IntersectionSpec] {
        var result: [String: IntersectionSpec] = [:]
        for spec in specs {
            let key = spec.sourceID.isEmpty ? String(spec.idNum) : spec.sourceID
            let canonical = SignalID.canonical(key)
            if result[canonical] == nil { result[canonical] = spec }
        }
        for spec in specs {
            let key = spec.sourceID.isEmpty ? String(spec.idNum) : spec.sourceID
            result[key] = spec
        }
        return result
    }

    /// The id the loaded inventory knows a signal by.
    public static func inventoryID(of spec: IntersectionSpec) -> String {
        spec.sourceID.isEmpty ? String(spec.idNum) : spec.sourceID
    }

    /// How much of a declared corridor the loaded inventory can actually
    /// place.
    ///
    /// Worth asking before offering to import one: a corridor of signals that
    /// resolve to nothing has no coordinates, so no stations, so no distance
    /// axis — and the honest thing to say is which feed is missing, not to
    /// build an empty diagram.
    public static func resolvable(
        _ feedCorridor: FeedCorridor, specs: [IntersectionSpec]
    ) -> (found: [String], missing: [String]) {
        let byID = Self.index(specs)
        var found: [String] = []
        var missing: [String] = []
        for signal in feedCorridor.signals {
            if byID[signal.signalID] != nil
                || byID[SignalID.canonical(signal.signalID)] != nil {
                found.append(signal.signalID)
            } else {
                missing.append(signal.signalID)
            }
        }
        return (found, missing)
    }

    /// Turn a corridor the timing files declared into one the app can draw.
    ///
    /// The files give the order and the direction at each signal; the
    /// inventory gives the coordinates. Both halves are needed, and the
    /// direction is taken from the file rather than from the local heading of
    /// the chain — the sheet states which approach is coordinated, and a
    /// bending arterial is exactly where a guess goes wrong.
    public static func build(
        _ feedCorridor: FeedCorridor, specs: [IntersectionSpec]
    ) -> Corridor? {
        let byID = Self.index(specs)
        let resolved: [(id: String, spec: IntersectionSpec, leg: LegIndex?)] =
            feedCorridor.signals.compactMap { signal in
                guard let spec = byID[signal.signalID]
                    ?? byID[SignalID.canonical(signal.signalID)]
                else { return nil }
                return (
                    id: Self.inventoryID(of: spec),
                    spec: spec,
                    leg: signal.leg ?? feedCorridor.primaryDirection.flatMap {
                        FeedCorridorSignal(
                            corridorID: feedCorridor.corridorID, sequence: 0,
                            signalID: signal.signalID, direction: $0
                        ).leg
                    }
                )
            }
        guard resolved.count >= 2 else { return nil }

        let centres = resolved.map(\.spec.center)
        let stations = Polyline.stations(of: centres)

        let signals = resolved.enumerated().map { offset, entry in
            CorridorSignal(
                signalID: entry.id,
                // The file's direction where it gave one, the chain's own
                // heading where it did not.
                leg: (entry.leg ?? Self.leg(at: offset, among: centres)).rawValue,
                stationFeet: stations[offset],
                center: entry.spec.center
            )
        }

        return Corridor(
            name: feedCorridor.name,
            signals: signals,
            systemID: feedCorridor.corridorID,
            notes: feedCorridor.notes
        )
    }
}

// MARK: - Joining to timing

/// The phase a corridor's band is drawn for, and where that number came from.
public struct CoordinatedPhase: Hashable, Sendable {
    public enum Source: String, Hashable, Sendable {
        /// Stated by the timing files for this pattern and signal.
        case declared
        /// Worked out from the direction the corridor is driven here.
        case derived
    }

    public var phase: Int
    public var timing: GTSSTiming?
    public var source: Source
    /// The movement code from `phases.txt`, when the phase was derived.
    public var movementType: String?

    public init(
        phase: Int, timing: GTSSTiming?, source: Source, movementType: String? = nil
    ) {
        self.phase = phase
        self.timing = timing
        self.source = source
        self.movementType = movementType
    }
}

extension Corridor {

    /// The phase serving this corridor at one of its signals.
    ///
    /// The whole join, and the reason the timing files need not restate which
    /// phase is coordinated: the corridor knows which way it is driven here,
    /// the spec knows which approach that is, and `phases.txt` knows which
    /// phase serves it.
    public func phase(
        at signalID: String, specs: [IntersectionSpec], phaseMap: SignalPhaseMap
    ) -> PhaseAssignment? {
        guard let signal = signal(id: signalID) else { return nil }

        let spec = specs.first {
            (($0.sourceID.isEmpty ? String($0.idNum) : $0.sourceID)) == signalID
        }
        guard let approachID = spec?.approachIDs[signal.leg] else { return nil }

        return phaseMap.throughPhase(forApproachID: approachID)
    }

    /// Which phase to draw at one signal under one pattern.
    ///
    /// The timing files win where they state it. That is a reversal of the
    /// original design, and the data forced it: the same signal coordinates
    /// on phase 4 in the morning plan and phase 8 in the afternoon one,
    /// because the ring sequence differs between them. Direction of travel
    /// cannot produce a number that changes with the time of day, so where
    /// the sheet states the coordinated phase, the sheet is right.
    ///
    /// Deriving it from the approach remains the fallback, and remains worth
    /// having: it needs nothing typed, so it still covers every feed whose
    /// timing files predate the coordinated-phase column.
    public func coordinatedPhase(
        at signalID: String,
        patternID: String?,
        plan: CoordinationPlan,
        specs: [IntersectionSpec],
        phaseMap: SignalPhaseMap
    ) -> CoordinatedPhase? {
        if let patternID,
           let declared = plan.coordinatedPhase(patternID: patternID, signalID: signalID) {
            return CoordinatedPhase(
                phase: declared,
                timing: phaseMap.timing(signalID: signalID, phase: declared),
                source: .declared
            )
        }

        guard let assignment = phase(at: signalID, specs: specs, phaseMap: phaseMap)
        else { return nil }

        return CoordinatedPhase(
            phase: assignment.phase,
            timing: assignment.timing,
            source: .derived,
            movementType: assignment.movementType
        )
    }
}
