//
//  FeedFormatsView.swift
//  SSOSS
//

import SwiftUI
import SSOSSKit

/// What can be pasted or opened, for somebody who has a link and no idea
/// whether it will work.
///
/// This is the whole reason adding a feed is now one button rather than five:
/// the formats still need explaining, but explaining them by making the user
/// pick the right button first meant a wrong pick failed with a message about
/// the button rather than about the link.
struct FeedFormatsView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(
                        "Paste a link, or open a file, and OpenRoad works out what it is "
                            + "from the contents rather than the file name. Anything it "
                            + "recognises is added; anything else says so."
                    )
                    .font(.subheadline)
                }

                format(
                    "point.topleft.down.to.point.bottomright.curvepath",
                    "GTSS — traffic signals",
                    "A zip of an agency's signals and approaches. Each approach is "
                        + "photographed from the distance its posted speed demands, using the "
                        + "CA-MUTCD table.",
                    "A .zip containing signals.txt and approaches.txt."
                )
                format(
                    "bus",
                    "GTFS — transit stops",
                    "A transit agency's schedule zip. Every bus stop becomes something to "
                        + "photograph. GTFS records no direction, so OpenRoad works out which "
                        + "way traffic runs from the order buses call at stops, and only "
                        + "photographs a stop when you drive that way.",
                    "A .zip containing stops.txt — usually published as google_transit.zip."
                )
                format(
                    "bicycle",
                    "GBFS — bike share",
                    "A bike share system's live feed. Every docking station becomes a target. "
                        + "GBFS has no direction at all, so a station is photographed "
                        + "whichever way you drive past it.",
                    "A link to gbfs.json or station_information.json."
                )
                format(
                    "mappin.and.ellipse",
                    "CSV — your own list",
                    "Anything fixed at the roadside: signs, markings, poles. You say where "
                        + "each one is and which direction should photograph it.",
                    "Columns: name, latitude, longitude, bearing. "
                        + "Optional: distance_ft, type, notes."
                )

                Section {
                    Text(
                        "Several can be loaded at once and each can be switched off without "
                            + "being removed, so a drive along a boundary can be processed "
                            + "against two agencies.\n\n"
                            + "Google Drive and Dropbox share links work, as long as the file "
                            + "is shared with anyone who has the link."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Feeds you can add")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func format(
        _ symbol: String, _ title: String, _ detail: String, _ shape: String
    ) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Label(title, systemImage: symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.ssossAccent)
                Text(detail)
                    .font(.caption)
                Text(shape)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        }
    }
}
