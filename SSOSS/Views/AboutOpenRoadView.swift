//
//  AboutOpenRoadView.swift
//  SSOSS
//

import SwiftUI
import SSOSSKit

/// What OpenRoad is, for somebody who has just been handed a phone and a
/// windscreen mount.
///
/// Reachable from the version row in Settings, which is where people look when
/// they want to know what a thing is and who made it.
struct AboutOpenRoadView: View {
    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Image(systemName: "road.lanes")
                            .font(.system(size: 30))
                            .foregroundStyle(Color.ssossAccent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("OpenRoad")
                                .font(.title2.weight(.semibold))
                            Text(SettingsView.version)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Text(
                        "Turn any drive into a signal, sign and pavement survey.\n\n"
                            + "A phone in a windscreen mount records what the driver "
                            + "already sees. OpenRoad reads that footage against the GPS "
                            + "track, the accelerometer trace and the open data your "
                            + "agency already publishes, then pulls the exact frames that "
                            + "matter — so the work is a drive, not a "
                            + "stop-and-photograph round.\n\n"
                            + "No special vehicle, no second operator, no proprietary "
                            + "format. The findings outlive the footage: video can be "
                            + "deleted to reclaim the phone and the dated record of what "
                            + "was seen stays."
                    )
                    .font(.subheadline)
                }
                .padding(.vertical, 6)
            } footer: {
                Text(SignalWatchService.notADrivingAid)
                    .font(.footnote)
            }

            Section("What it looks for") {
                bullet(
                    "eye", "Signal sight distance",
                    "A photo of each signal from the distance a driver at the posted speed "
                        + "would need to see it, using the CA-MUTCD table."
                )
                bullet(
                    "road.lanes", "Rough pavement",
                    "The accelerometer watches for stretches that shake the car, and a "
                        + "photo is pulled from just before each one."
                )
                bullet(
                    "signpost.right", "Roadside assets",
                    "Signs, markings and anything else on a list you supply as a CSV, "
                        + "photographed from the direction you say to approach it."
                )
                bullet(
                    "bus", "Transit stops",
                    "Every stop in an agency's GTFS feed, photographed from the side a "
                        + "rider approaches it. A GBFS feed does the same for docked "
                        + "bike share."
                )
                bullet(
                    "hand.tap", "Street lighting, poles, anything unlisted",
                    "Tap the screen while driving. OpenRoad logs where you were and "
                        + "which way you were looking, and that log goes straight back "
                        + "in as the input file for the next pass."
                )
            }

            sightDistanceSection

            Section("How it works") {
                step(
                    1, "Load what to look for",
                    "A GTSS feed of an agency's signals, a transit feed, a CSV of assets, "
                        + "or all of them. They are stored on the device, so a drive is "
                        + "processed offline."
                )
                step(
                    2, "Drive and record",
                    "The camera, GPS and accelerometer run together against one clock. "
                        + "Nothing is analysed while driving — the phone's job is to "
                        + "capture cleanly."
                )
                step(
                    3, "Process",
                    "Afterwards the track is matched against everything loaded, and the "
                        + "frame at the right distance from each target is cut out of the "
                        + "video."
                )
                step(
                    4, "Tag and export",
                    "Swipe through what came back, tag it in your own vocabulary, and "
                        + "export the findings as GeoJSON for a GIS."
                )
            }

            Section {
                Text(
                    "The video is never modified: labels are drawn onto the extracted "
                        + "photos, not onto the footage, so the original stays the clean "
                        + "evidence everything was cut from.\n\n"
                        + "Nothing is uploaded. Feeds are downloaded when you add them and "
                        + "everything else stays on the device until you export it."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            } header: {
                Text("Your data")
            }

            Section {
                NavigationLink {
                    AboutGTSSView()
                } label: {
                    formatRow(
                        "light.beacon.max", "What is GTSS?",
                        "The open specification for traffic signal inventories."
                    )
                }
                NavigationLink {
                    AboutGTFSView()
                } label: {
                    formatRow(
                        "bus", "What is GTFS?",
                        "The open specification transit agencies already publish."
                    )
                }
            } header: {
                Text("The formats it reads")
            }
        }
        .navigationTitle("About OpenRoad")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// How sight distance is measured.
    ///
    /// Folded in here rather than sitting as its own row in Settings: it is not
    /// a separate topic, it is the answer to "what is the app actually doing
    /// when it picks a frame", which is the question this page exists for.
    private var sightDistanceSection: some View {
        Section {
            Text(
                "OpenRoad finds the moment a signal should first have been visible to "
                    + "a driver, and pulls that frame out of the video. Each approach "
                    + "has a posted speed, and the CA-MUTCD gives the distance a driver "
                    + "at that speed needs to see the signal from:"
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)

            VStack(spacing: 4) {
                ForEach(SightDistanceRow.all) { row in
                    HStack {
                        Text("\(row.speed) mph")
                        Spacer()
                        Text("\(row.feet) ft")
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout.monospacedDigit())
                }
            }
            .padding(.vertical, 2)

            Text(
                "Because the video and the GPS track are recorded together, the exact "
                    + "clock time of the first frame is known. Lining the two up needs "
                    + "no input from you — on the desktop tool that is a manual step and "
                    + "the largest source of error."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        } header: {
            Text("How sight distance is measured")
        }
    }

    private func formatRow(
        _ symbol: String, _ title: String, _ detail: String
    ) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: symbol).foregroundStyle(Color.ssossAccent)
        }
        .padding(.vertical, 2)
    }

    private func bullet(_ symbol: String, _ title: String, _ detail: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: symbol).foregroundStyle(Color.ssossAccent)
        }
        .padding(.vertical, 2)
    }

    private func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Color.ssossAccent, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// The transit half, for anyone who arrives without knowing.
///
/// Written to the same shape as `AboutGTSSView`: what the format is, why it
/// happens to carry exactly what this app needs, and where to read it.
struct AboutGTFSView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(
                    "GTFS — the General Transit Feed Specification — is how nearly every "
                        + "transit agency in the world publishes its network. One .zip "
                        + "holds a handful of plain comma-separated files: the stops, the "
                        + "routes, the trips and the times they run."
                )

                Text("Why it makes this easy").font(.headline)
                Text(
                    "The file OpenRoad reads is stops.txt, and it is already public. "
                        + "Every stop carries a name, an id and a coordinate, which is "
                        + "everything needed to photograph it — so surveying a thousand "
                        + "bus stops takes no new inventory, no data entry and no "
                        + "permission. The feed the agency publishes for its riders is "
                        + "the feed that plans the drive."
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 10) {
                    row(
                        "Every stop, already located",
                        "stops.txt gives a coordinate for each one. OpenRoad photographs "
                            + "it from the side a rider approaches from."
                    )
                    row(
                        "Shelters, poles and pads",
                        "What a stop looks like — whether the pad is cracked, the shelter "
                            + "damaged, the flag missing — is exactly what a feed cannot "
                            + "tell you and a photograph can."
                    )
                    row(
                        "Bike share too",
                        "GBFS, the docked bike-share equivalent, works the same way: "
                            + "station coordinates in, photographs out."
                    )
                }
                .card()

                Text(
                    "A transit feed is large — a single agency can list well over a "
                        + "thousand stops — so the layer is switched off on the Map by "
                        + "default. It is still loaded and still processed; it simply "
                        + "does not bury the approaches until you ask for it."
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                Link(destination: URL(string: "https://gtfs.org")!) {
                    Label(
                        "Read the specification at gtfs.org",
                        systemImage: "arrow.up.right.square"
                    )
                    .font(.subheadline.weight(.medium))
                }
                .padding(.top, 4)
            }
            .padding(16)
        }
        .navigationTitle("GTFS")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.ssossAccent)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The CA-MUTCD table, as rows to list.
struct SightDistanceRow: Identifiable {
    let speed: Int
    let feet: Int
    var id: Int { speed }

    static let all: [SightDistanceRow] = SightDistance.table
        .sorted { $0.key < $1.key }
        .map { SightDistanceRow(speed: $0.key, feet: $0.value) }
}
