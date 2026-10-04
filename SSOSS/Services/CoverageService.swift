//
//  CoverageService.swift
//  SSOSS
//

import CoreLocation
import Foundation
import SSOSSKit

/// Which approaches have been driven, folded across every drive on the phone.
///
/// The inventory has always been able to say whether an approach was *judged*.
/// This is the other half — whether anybody has actually been there — and the
/// two only look the same until a drive comes home with photographs nobody has
/// looked at yet. At that point the map used to send the next drive straight
/// back to a leg that had just been covered.
///
/// Coverage itself is computed by `CoverageAnalyzer` and written per drive by
/// whatever produced it. This class only reads those files, folds them, and
/// holds the tracks the map draws.
@MainActor
final class CoverageService: ObservableObject {

    /// Every approach that has been driven, keyed under every form of its key.
    @Published private(set) var coverage: [String: ApproachCoverage] = [:]

    /// One drive's track, for drawing.
    struct DriveTrack: Identifiable, Equatable {
        let id: UUID
        let recordedAt: Date
        let coordinates: [CLLocationCoordinate2D]

        static func == (a: DriveTrack, b: DriveTrack) -> Bool {
            a.id == b.id && a.coordinates.count == b.coordinates.count
        }
    }

    @Published private(set) var tracks: [DriveTrack] = []

    @Published private(set) var isRefreshing = false

    private let store: RecordingStore

    /// What the last refresh was built from, so an unchanged set is not redone.
    private var signature: String?

    init(store: RecordingStore) {
        self.store = store
    }

    // MARK: - Refreshing

    /// Rebuild the fold and the tracks.
    ///
    /// Reading a GPX is an XML parse of a couple of hundred kilobytes, and this
    /// feeds the Map tab, so the parsing happens off the main actor and only
    /// when the set of drives or the feed actually changes.
    func refresh(recordings: [Recording], intersections: [IntersectionSpec]) async {
        let fingerprint = DriveCoverage.fingerprint(of: intersections)
        let next = recordings.map(\.id.uuidString).joined(separator: ",") + "|" + fingerprint
        guard next != signature, !isRefreshing else { return }

        isRefreshing = true
        defer { isRefreshing = false }

        var passes: [ApproachPass] = []
        var wanted: [(id: UUID, recordedAt: Date, url: URL)] = []

        for recording in recordings {
            passes.append(
                contentsOf: store.coverage(for: recording.id, feedFingerprint: fingerprint)
            )
            wanted.append(
                (recording.id, recording.startedAt, store.trackURL(for: recording.id))
            )
        }

        let folded = CoverageAnalyzer.fold(passes)

        // The parse, off the main actor. `GPXTrack.read` touches nothing but its
        // argument, so there is nothing to hop back for until the results land.
        let loaded = await Task.detached(priority: .utility) {
            wanted.compactMap { drive -> DriveTrack? in
                guard let points = try? GPXTrack.read(contentsOf: drive.url),
                      points.count > 1
                else { return nil }
                return DriveTrack(
                    id: drive.id,
                    recordedAt: drive.recordedAt,
                    coordinates: points.map {
                        CLLocationCoordinate2D(
                            latitude: $0.point.latitude, longitude: $0.point.longitude
                        )
                    }
                )
            }
        }.value

        coverage = folded
        tracks = loaded
        signature = next
    }

    /// Throw away what was folded, so the next refresh rebuilds it.
    func invalidate() {
        signature = nil
    }

    // MARK: - Reading

    func coverage(for key: ApproachKey) -> ApproachCoverage? {
        CoverageAnalyzer.coverage(for: key, in: coverage)
    }

    // MARK: - Computing

    /// Work out and store one drive's coverage.
    ///
    /// Needs the track and the feed, and never the video — so it is cheap
    /// enough to run the moment a drive ends, which is what lets a leg driven
    /// on the trip you just finished stop asking to be driven again.
    @discardableResult
    func compute(
        for recording: Recording, intersections: [IntersectionSpec]
    ) -> [ApproachPass] {
        guard !intersections.isEmpty else { return [] }
        guard let track = try? store.track(for: recording.id), track.count > 1
        else { return [] }

        var passes = CoverageAnalyzer.passes(track: track, intersections: intersections)

        // A photograph of an approach is coverage too, and survives a track too
        // coarse to have matched. Only for approaches the track did not already
        // account for — see `ApproachPass.Source` for why the two are not
        // equally trustworthy.
        let fromTrack = Set(passes.flatMap { ApproachInventory.indexKeys($0.key) })
        let photographed = CoverageAnalyzer.passes(
            sightings: store.sightings(for: recording.id), intersections: intersections
        )
        passes.append(
            contentsOf: photographed.filter { pass in
                !ApproachInventory.indexKeys(pass.key).contains(where: fromTrack.contains)
            }
        )

        try? store.saveCoverage(
            passes,
            for: recording.id,
            feedFingerprint: DriveCoverage.fingerprint(of: intersections)
        )
        invalidate()
        return passes
    }
}
