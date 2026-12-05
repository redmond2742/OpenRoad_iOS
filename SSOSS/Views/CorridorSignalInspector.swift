//
//  CorridorSignalInspector.swift
//  SSOSS
//
//  Which numbers produced the band on this signal's line.
//
//  This is where verifying timing inputs actually happens. When a band
//  disagrees with what went past the windscreen, the next question is never
//  "is the diagram wrong" but "which number drew that" — the offset, the
//  reference it is measured from, the split, or the clearance. So all of them
//  are shown, including the ones that were assumed.
//

import SwiftUI
import SSOSSKit

struct CorridorSignalInspector: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    let corridor: Corridor
    let signalID: String
    let patternID: String?
    /// The instant the bands were resolved for — offsets are referenced to
    /// local midnight, so the answer is dated.
    let at: TimeInterval

    var body: some View {
        NavigationStack {
            Form {
                whereSection
                if let patternID {
                    timingSection(patternID: patternID)
                } else {
                    Section {
                        Text("No timing pattern is selected.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(spec?.name ?? "Signal \(signalID)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    // MARK: - Pieces

    private var spec: IntersectionSpec? {
        app.sources.intersections.first { CorridorBuilderView.id(of: $0) == signalID }
    }

    private var corridorSignal: CorridorSignal? { corridor.signal(id: signalID) }

    private var assignment: CoordinatedPhase? {
        corridor.coordinatedPhase(
            at: signalID, patternID: patternID,
            plan: app.sources.coordinationPlan,
            specs: app.sources.intersections,
            phaseMap: app.sources.phaseMap
        )
    }

    private var whereSection: some View {
        Section {
            LabeledContent("Signal", value: signalID)
            if let corridorSignal {
                LabeledContent("Direction here", value: corridorSignal.legIndex.name)
                LabeledContent(
                    "Station",
                    value: CorridorListView.miles(corridorSignal.stationFeet)
                )
            }
            if let assignment {
                LabeledContent("Phase", value: "\(assignment.phase)")
                LabeledContent(
                    "Phase from",
                    value: assignment.source == .declared
                        ? "the timing files"
                        : "the direction driven here"
                )
                if let movement = assignment.movementType {
                    LabeledContent("Movement", value: movement)
                }
            } else {
                Text("No through phase is mapped for this approach, so no band is drawn.")
                    .font(.caption)
                    .foregroundStyle(Color.ssossWarning)
            }
        } header: {
            Text("On this corridor")
        } footer: {
            Text(
                assignment?.source == .declared
                    ? "The timing files name the coordinated phase for this pattern, so "
                        + "that is what is drawn. It can differ between patterns at the "
                        + "same signal, because the ring sequence does."
                    : "The timing files do not name a coordinated phase here, so it is "
                        + "derived from the direction the corridor is driven — which "
                        + "follows whatever numbering the agency uses."
            )
        }
    }

    @ViewBuilder
    private func timingSection(patternID: String) -> some View {
        let plan = app.sources.coordinationPlan
        let resolution = assignment.map { assignment in
            SignalBands.resolve(
                plan: plan, patternID: patternID, signalID: signalID,
                phase: assignment.phase, timing: assignment.timing,
                at: Date(timeIntervalSince1970: at)
            )
        }

        Section("Pattern") {
            if let pattern = plan.pattern(id: patternID) {
                LabeledContent("Plan", value: pattern.displayName)
                LabeledContent(
                    "System cycle",
                    value: pattern.isFree ? "free" : "\(Int(pattern.cycleLengthSeconds)) s"
                )
                if let summary = pattern.summary, summary != pattern.displayName {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let offset = plan.offset(patternID: patternID, signalID: signalID) {
                LabeledContent("Offset", value: "\(Self.seconds(offset.offsetSeconds))")
                if let override = offset.cycleLengthSeconds {
                    LabeledContent("Cycle here", value: "\(Self.seconds(override))")
                }
                if let reference = offset.referenceSignalID, reference != signalID {
                    // The intersection whose clock everything else is measured
                    // against. Worth naming: an offset is meaningless without
                    // it, and when a corridor looks uniformly shifted this is
                    // the first thing to check.
                    LabeledContent("Measured against", value: reference)
                }
                if offset.runsFree {
                    Text("This signal runs free under this pattern — no bands are drawn.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let note = offset.note, !note.isEmpty {
                    LabeledContent("Note", value: note)
                }
            } else {
                Text("This signal has no offset under this pattern.")
                    .foregroundStyle(Color.ssossWarning)
            }
        }

        if let resolution, resolution.isFree {
            Section {
                Text(resolution.freeReason ?? "Nothing is coordinated here right now.")
                    .foregroundStyle(.secondary)
            } header: {
                Text("How the band was drawn")
            } footer: {
                Text(
                    "Free operation is what the timing sheet says should be happening, "
                        + "not a gap in it. Each signal serves its own detection."
                )
            }
        } else if let resolution {
            Section {
                // Named explicitly, because choosing this wrongly slides every
                // band by up to a whole green while the diagram still looks
                // entirely plausible. It is the first thing to doubt.
                LabeledContent(
                    "Offset measured from",
                    value: resolution.reference?.label ?? "—"
                )
                if let inputs = resolution.inputs {
                    LabeledContent("Green", value: Self.seconds(inputs.greenSeconds))
                    LabeledContent("Yellow", value: Self.seconds(inputs.yellowSeconds))
                    LabeledContent("All-red", value: Self.seconds(inputs.allRedSeconds))
                    LabeledContent("Red", value: Self.seconds(inputs.redSeconds))
                    LabeledContent(
                        "Green begins",
                        value: Date(timeIntervalSince1970: inputs.greenStartEpoch)
                            .formatted(date: .omitted, time: .standard)
                    )
                }
                if let assignment, let split = app.sources.coordinationPlan.split(
                    patternID: patternID, signalID: signalID, phase: assignment.phase
                ) {
                    LabeledContent("Split", value: Self.seconds(split.splitSeconds))
                }
            } header: {
                Text("How the band was drawn")
            } footer: {
                Text(
                    "Split includes yellow and all-red, so green is what is left of it. "
                        + "These are the programmed intervals: on an actuated corridor "
                        + "green arrives early whenever the side streets gap out, which "
                        + "is why a band's start edge is drawn dashed and its end solid."
                )
            }

            if !resolution.warnings.isEmpty {
                Section("Warnings") {
                    ForEach(Array(resolution.warnings.enumerated()), id: \.offset) { _, text in
                        Text(text)
                            .font(.caption)
                            .foregroundStyle(Color.ssossWarning)
                    }
                }
            }
        }
    }

    static func seconds(_ value: Double) -> String {
        value == value.rounded()
            ? "\(Int(value)) s"
            : String(format: "%.1f s", value)
    }
}
