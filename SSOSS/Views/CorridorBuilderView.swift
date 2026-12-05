//
//  CorridorBuilderView.swift
//  SSOSS
//
//  Building a corridor by tapping signals in the order you drive them.
//
//  Order is the whole point: it is what the diagram's distance axis is made
//  of, and nothing in a feed knows it. So the map is a numbered picker rather
//  than a selector — tapping adds the next stop, tapping again removes it.
//

import SwiftUI
import MapKit
import SSOSSKit

struct CorridorBuilderView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    /// Set when editing an existing corridor rather than making one.
    var editing: Corridor?

    @State private var name = ""
    @State private var chosen: [String] = []
    /// Leg overrides, by signal id. Empty means "use the seeded one", which is
    /// derived from the local heading of the chain.
    @State private var legOverrides: [String: Int] = [:]
    @State private var region: MKCoordinateRegion?
    @State private var regionNonce = 0
    @State private var didSeed = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                map
                    .frame(height: 300)
                picked
            }
            .navigationTitle(editing == nil ? "New corridor" : "Edit corridor")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(chosen.count < 2 || trimmedName.isEmpty)
                }
            }
            .onAppear(perform: seedOnce)
        }
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func seedOnce() {
        guard !didSeed else { return }
        didSeed = true

        if let editing {
            name = editing.name
            chosen = editing.signals.map(\.signalID)
            legOverrides = Dictionary(
                uniqueKeysWithValues: editing.signals.map { ($0.signalID, $0.leg) }
            )
        }
        region = MKCoordinateRegion.framing(
            (chosen.isEmpty ? app.sources.intersections.map(\.center) : chainPoints)
                .map {
                    CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                }
        )
    }

    // MARK: - Map

    private var map: some View {
        MapCanvas(
            pins: pins,
            lines: chainPoints.count >= 2
                ? [
                    MapCanvas.Line(
                        id: "chain",
                        coordinates: chainPoints.map {
                            CLLocationCoordinate2D(
                                latitude: $0.latitude, longitude: $0.longitude
                            )
                        },
                        color: UIColor(Color.ssossBlue),
                        width: 4
                    )
                ]
                : [],
            showsUserLocation: false,
            region: region,
            regionNonce: regionNonce,
            onTapPin: toggle
        )
    }

    private var signals: [IntersectionSpec] {
        app.sources.intersections.filter { $0.kind == .signal }
    }

    private var chainPoints: [GeoPoint] {
        chosen.compactMap { id in signals.first { Self.id(of: $0) == id }?.center }
    }

    private var pins: [MapCanvas.Pin] {
        signals.compactMap { spec in
            let id = Self.id(of: spec)
            let order = chosen.firstIndex(of: id).map { $0 + 1 }

            // The appearance string is the image cache key, so every ordinal
            // gets its own entry and a tap re-rasterises nothing.
            return MapCanvas.Pin.make(
                id: id,
                coordinate: CLLocationCoordinate2D(
                    latitude: spec.center.latitude, longitude: spec.center.longitude
                ),
                appearance: order.map { "corridor-\($0)" } ?? "corridor-none",
                subtitle: spec.name
            ) {
                if let order {
                    Text("\(order)")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Color.ssossBlue, in: Circle())
                        .overlay { Circle().strokeBorder(.white, lineWidth: 1.5) }
                } else {
                    Circle()
                        .fill(Color.secondary.opacity(0.55))
                        .frame(width: 11, height: 11)
                        .overlay { Circle().strokeBorder(.white, lineWidth: 1) }
                }
            }
        }
    }

    private func toggle(_ id: String) {
        if let index = chosen.firstIndex(of: id) {
            chosen.remove(at: index)
            legOverrides[id] = nil
        } else {
            chosen.append(id)
        }
    }

    // MARK: - The chain so far

    private var picked: some View {
        Form {
            Section {
                TextField("Name", text: $name)
                    .textInputAutocapitalization(.words)
            } footer: {
                if chosen.count >= 2, trimmedName.isEmpty {
                    Text("Give it a name — \"\(suggestedName)\", say.")
                }
            }

            if chosen.isEmpty {
                Section {
                    Text("Tap signals on the map in the order you drive them.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    ForEach(Array(chosen.enumerated()), id: \.element) { order, id in
                        stopRow(order: order, id: id)
                    }
                    .onMove { source, destination in
                        chosen.move(fromOffsets: source, toOffset: destination)
                    }
                    .onDelete { offsets in
                        for index in offsets { legOverrides[chosen[index]] = nil }
                        chosen.remove(atOffsets: offsets)
                    }
                } header: {
                    Text("In travel order")
                } footer: {
                    Text(
                        "The direction at each signal decides which phase the diagram "
                            + "draws, so a corridor that bends gets a different one at "
                            + "each end. Change it if a seeded direction is wrong."
                    )
                }
            }
        }
        .environment(\.editMode, .constant(.active))
    }

    private func stopRow(order: Int, id: String) -> some View {
        let spec = signals.first { Self.id(of: $0) == id }
        let leg = resolvedLeg(at: order, id: id)

        return HStack {
            Text("\(order + 1)")
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Color.ssossBlue, in: Circle())

            VStack(alignment: .leading, spacing: 1) {
                Text(spec?.name ?? id)
                    .font(.subheadline)
                    .lineLimit(1)
                Text("Signal \(id)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Picker("", selection: legBinding(at: order, id: id)) {
                ForEach(LegIndex.allCases, id: \.self) { candidate in
                    Text(candidate.name).tag(candidate.rawValue)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .accessibilityLabel("Direction at \(spec?.name ?? id), currently \(leg.name)")
        }
    }

    private func legBinding(at order: Int, id: String) -> Binding<Int> {
        Binding(
            get: { resolvedLeg(at: order, id: id).rawValue },
            set: { legOverrides[id] = $0 }
        )
    }

    /// The override if there is one, otherwise what the chain's own heading
    /// implies here.
    private func resolvedLeg(at order: Int, id: String) -> LegIndex {
        if let override = legOverrides[id], let leg = LegIndex(rawValue: override) {
            return leg
        }
        return CorridorBuilder.leg(at: order, among: chainPoints)
    }

    private var suggestedName: String {
        guard let first = signals.first(where: { Self.id(of: $0) == chosen.first }) else {
            return "New corridor"
        }
        let leg = resolvedLeg(at: 0, id: chosen[0])
        let street = first.streetName(leg: leg)
        return street.isEmpty ? "New corridor" : "\(street) \(leg.name)"
    }

    // MARK: - Saving

    private func save() {
        guard
            var corridor = CorridorBuilder.build(
                name: trimmedName, signalIDs: chosen, specs: signals
            )
        else { return }

        // Apply the overrides on top of the seeded legs.
        corridor.signals = corridor.signals.map { signal in
            var copy = signal
            if let override = legOverrides[signal.signalID] { copy.leg = override }
            return copy
        }

        if let editing {
            corridor = Corridor(
                id: editing.id,
                name: corridor.name,
                createdAt: editing.createdAt,
                signals: corridor.signals,
                systemID: editing.systemID,
                notes: editing.notes
            )
            app.corridors.update(corridor)
        } else {
            app.corridors.add(corridor)
        }
        dismiss()
    }

    /// The id the feed knows a signal by, which is what a corridor stores.
    static func id(of spec: IntersectionSpec) -> String {
        spec.sourceID.isEmpty ? String(spec.idNum) : spec.sourceID
    }
}
