//
//  StatusMenu.swift
//  SSOSS
//

import SwiftUI
import SSOSSKit

/// Change a photo's tag.
///
/// One component used everywhere a tagged photo appears, so correcting a call
/// behaves the same whether you found the photo in an approach's history, in its
/// full-screen viewer, or in the Results grid.
///
/// The tags offered come from the scheme for the observation's own `kind`, so a
/// pavement photo offers pavement tags and an asset photo offers asset tags.
// The generic is named Trigger, not Label: naming it Label would shadow
// SwiftUI's Label inside this type.
struct StatusMenu<Trigger: View>: View {
    @EnvironmentObject var app: AppState

    let observation: Observation
    @ViewBuilder var trigger: () -> Trigger

    // Split into small, explicitly typed pieces. Written as one expression the
    // nested Menu/Section/ForEach/Label chain exceeds the type checker's budget.
    var body: some View {
        Menu {
            menuContent
        } label: {
            trigger()
        }
    }

    private var scheme: TagScheme { app.scheme(for: observation.kind) }

    @ViewBuilder
    private var menuContent: some View {
        // Active tags only: a retired tag still displays on the records that
        // already carry it, but must not be offered as a new answer.
        ForEach(scheme.activeTags) { tag in
            tagButton(tag)
        }
        if let amendedAt = observation.amendedAt {
            Divider()
            Text("Corrected \(amendedAt.formatted(date: .abbreviated, time: .shortened))")
        }
    }

    private func tagButton(_ tag: SSOSSKit.Tag) -> some View {
        let isCurrent: Bool = observation.status == tag.id
        let symbol: String = isCurrent ? "checkmark" : tag.symbolName

        return Button {
            app.history.amend(observation, to: tag.id)
        } label: {
            Label(tag.label, systemImage: symbol)
        }
        .disabled(isCurrent)
    }
}

/// The status pill, tappable to correct it.
struct EditableStatusPill: View {
    @EnvironmentObject var app: AppState
    let observation: Observation

    var body: some View {
        StatusMenu(observation: observation) {
            HStack(spacing: 4) {
                StatusPill(tag: app.tag(for: observation))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// `PhotoStatusControl` used to live here: a second implementation of "tag or
// amend this photo" that was never instantiated, because `ImageViewer` does the
// same job inline in its review bar. Deleted rather than converted — one of the
// two had to go, and the live one is the one that had to stay.
