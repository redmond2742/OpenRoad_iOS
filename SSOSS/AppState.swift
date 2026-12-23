//
//  AppState.swift
//  SSOSS
//

import Combine
import Foundation
import SwiftUI
import SSOSSKit

/// The app's shared services and settings.
@MainActor
final class AppState: ObservableObject {

    /// Approach summaries as last computed.
    ///
    /// Building them walks every intersection against every observation and asks
    /// the filesystem whether each photo is still there. `ApproachesView` reads
    /// them from `body`, so that ran on every render — every keystroke in the
    /// search field, every pan of the map. Now it runs when something that could
    /// change the answer changes.
    private var cachedSummaries: [ApproachSummary]?

    /// The same summaries folded up by signal, cached for the same reason: the
    /// inventory list reads them from `body`.
    private var cachedSignals: [SignalSummary]?

    /// One drive's galleries as last sorted, for the same reason.
    private var cachedGalleries: [UUID: [PhotoKind: [TaggablePhoto]]] = [:]

    /// Every drive's driving events, folded together. Cached for the same
    /// reason: the toolbar badge reads the count from `body`, and the
    /// underlying scan decodes a JSON file per recording.
    private var cachedDrivingEvents: [DrivingEventRecord]?

    /// Throw away everything derived from photos, observations or feeds.
    func invalidateDerived() {
        cachedSummaries = nil
        cachedSignals = nil
        cachedGalleries.removeAll()
        cachedDrivingEvents = nil
    }

    @Published var settings: AppSettings {
        didSet {
            settings.save()
            // Tag schemes decide what a summary says, so a scheme edit has to
            // reach them.
            invalidateDerived()
            // Switching a kind's tagging off has to drop it out of the badge,
            // and switching one on has to bring its backlog in.
            if oldValue.tagSchemes != settings.tagSchemes { refreshPendingCounts() }
        }
    }

    let store: RecordingStore
    let sources: SourceLibrary
    let capture: CaptureService
    let track: TrackRecorder
    let motion: MotionRecorder
    let processing: ProcessingService
    let history: ObservationStore
    let guide: RouteGuide
    let coverage: CoverageService
    let signalLogs: SignalLogStore
    let signalWatch: SignalWatchService
    let markup: MarkupStore
    let taps: TapMarkRecorder
    let reports: ReportStore
    let corridors: CorridorStore
    let timestamps: TimestampBurner
    /// Joins the footage of a drive filmed either side of a locked screen.
    let joiner: VideoJoiner
    /// Photo bundles received from other phones, unpacked to look at.
    let sharedBundles: SharedBundleStore

    /// Nested ObservableObjects do not republish through their parent on their
    /// own, so a view watching `AppState` would never see a service change —
    /// the speed readout would sit at zero and a finished process would not
    /// update the Library. Forwarding each child's `objectWillChange` fixes
    /// that in one place, rather than every view having to observe each
    /// service separately.
    private var subscriptions: Set<AnyCancellable> = []

    init() {
        let store = RecordingStore()
        self.settings = AppSettings.load()
        self.store = store
        self.sources = SourceLibrary()
        self.capture = CaptureService()
        self.track = TrackRecorder()
        self.motion = MotionRecorder()
        self.processing = ProcessingService(store: store)
        self.history = ObservationStore()
        self.guide = RouteGuide()
        self.coverage = CoverageService(store: store)
        let signalLogs = SignalLogStore()
        self.signalLogs = signalLogs
        self.signalWatch = SignalWatchService(store: signalLogs)
        self.markup = MarkupStore()
        self.taps = TapMarkRecorder()
        self.reports = ReportStore()
        self.corridors = CorridorStore()
        self.timestamps = TimestampBurner(store: store)
        self.joiner = VideoJoiner(store: store)
        self.sharedBundles = SharedBundleStore()

        // Coverage reads what processing writes, so it is recomputed when a
        // drive's pass is over rather than when one is asked for.
        processing.onFinished = { [weak self] id in
            guard let self, let recording = self.store.recording(id: id) else { return }
            self.coverage.compute(
                for: recording, intersections: self.signalIntersections
            )
            self.refreshCoverage()
        }

        for child in [
            store.objectWillChange.eraseToAnyPublisher(),
            sources.objectWillChange.eraseToAnyPublisher(),
            capture.objectWillChange.eraseToAnyPublisher(),
            track.objectWillChange.eraseToAnyPublisher(),
            motion.objectWillChange.eraseToAnyPublisher(),
            processing.objectWillChange.eraseToAnyPublisher(),
            history.objectWillChange.eraseToAnyPublisher(),
            guide.objectWillChange.eraseToAnyPublisher(),
            coverage.objectWillChange.eraseToAnyPublisher(),
            signalWatch.objectWillChange.eraseToAnyPublisher(),
            markup.objectWillChange.eraseToAnyPublisher(),
            taps.objectWillChange.eraseToAnyPublisher(),
            reports.objectWillChange.eraseToAnyPublisher(),
            corridors.objectWillChange.eraseToAnyPublisher(),
            timestamps.objectWillChange.eraseToAnyPublisher(),
            joiner.objectWillChange.eraseToAnyPublisher(),
            sharedBundles.objectWillChange.eraseToAnyPublisher(),
        ] {
            child
                .sink { [weak self] _ in self?.objectWillChange.send() }
                .store(in: &subscriptions)
        }

        // The three events that can change how many photos are waiting: the
        // recording list reloading, a process finishing, and any write to the
        // observation store. Nothing else needs to invalidate the counts, which
        // is what keeps them off the render path.
        for child in [
            store.objectWillChange.eraseToAnyPublisher(),
            processing.objectWillChange.eraseToAnyPublisher(),
            history.objectWillChange.eraseToAnyPublisher(),
            sources.objectWillChange.eraseToAnyPublisher(),
        ] {
            child
                .sink { [weak self] _ in
                    // After the publishing object has actually changed, not
                    // during its willChange.
                    Task { @MainActor in
                        // Same trigger list, same reasoning: what is derived
                        // from photos, findings and feeds is stale exactly when
                        // one of those changes, and at no other time.
                        self?.invalidateDerived()
                        self?.refreshPendingCounts()
                    }
                }
                .store(in: &subscriptions)
        }

        // Joins and timestamp passes cut short by a suspended app, or put off
        // for want of space, run again now — joins first, because a drive's
        // timestamp waits for its footage to be in one piece.
        joiner.resumePending { [weak self] id in
            guard let self, let recording = self.store.recording(id: id),
                  recording.pendingTimestamp != nil,
                  recording.pendingVideoParts.isEmpty,
                  self.store.hasVideo(for: id)
            else { return }
            self.timestamps.enqueue(id)
        }
        timestamps.resumePending()
    }

    /// Whether this drive's `video.mov` is about to change, so nothing should
    /// be cut from it yet.
    ///
    /// True while footage filmed after a locked screen is still to be joined
    /// on, and while a timestamp pass is about to replace the file.
    func videoIsSettling(_ id: UUID) -> Bool {
        joiner.isBusy(id)
            || store.recording(id: id).map { !$0.pendingVideoParts.isEmpty } == true
            || timestamps.blocksProcessing(id)
    }

    /// Whether a drive is being recorded right now.
    ///
    /// The track rather than the camera, because a drive need not be filming:
    /// GPS-only drives record a track and nothing else, and a filmed drive
    /// whose camera has stumbled is still a drive. `TrackRecorder` is started
    /// and stopped by every drive, which makes it the one honest answer.
    var isDriving: Bool { track.isRecording }

    /// Process a recording against the loaded feed, using current settings.
    func process(_ recording: Recording) {
        // A timestamp pass about to overwrite this video would swap the file
        // out from under the frames being cut from it. The Library disables
        // the button meanwhile; this is the backstop.
        guard !videoIsSettling(recording.id) else { return }
        // A re-run replaces the photos on disk, so a decision to stop being
        // asked about the old ones does not carry over to the new ones. This is
        // the way back from a dismissal.
        history.clearDismissals(for: recording.id)
        // Same reasoning as the dismissals: the frames are cut afresh, so a box
        // drawn round a branch in the old frame is not a claim about the new one.
        markup.clearAll(for: recording.id)
        // Coverage follows in `processing.onFinished` — see there for why it
        // cannot be worked out first.
        processing.process(
            recording,
            intersections: sources.intersections,
            feedName: sources.displayName,
            settings: settings
        )
    }

    /// Re-run every drive against the sources loaded right now.
    ///
    /// What makes footage worth keeping: a feed refreshed, an asset list
    /// corrected or a transit feed added months later can all be applied to
    /// drives already on the phone, without driving them again.
    func processAll() {
        for recording in store.recordings
        where store.hasVideo(for: recording.id) && store.hasTrack(for: recording.id)
            && !videoIsSettling(recording.id) {
            history.clearDismissals(for: recording.id)
            markup.clearAll(for: recording.id)
        }
        processing.processAll(
            // Only what can actually be re-processed. A drive missing either
            // half — footage freed or never filmed, or a track never kept —
            // would otherwise have its photos cleared in preparation for a
            // pass that then fails for want of them.
            store.recordings.filter {
                store.hasVideo(for: $0.id) && store.hasTrack(for: $0.id)
                    && !videoIsSettling($0.id)
            },
            intersections: sources.intersections,
            feedName: sources.displayName,
            settings: settings
        )
    }

    /// Point the signal watcher, from what is known about where we are.
    ///
    /// Called on the Record screen's existing quarter-second ticker rather than
    /// per frame: the vehicle's position updates about once a second, so
    /// recomputing the aim sixty times a second would be the same answer
    /// fifty-nine times over.
    func updateSignalWatch() {
        guard signalWatch.isRunning else { return }
        signalWatch.soundEnabled = settings.signalStateSound
        signalWatch.aim(
            at: sources.intersections,
            phaseMap: sources.phaseMap,
            position: track.currentLocation,
            courseDegrees: track.currentCourseDegrees,
            fieldOfView: capture.horizontalFieldOfView,
            aspect: capture.recordsLandscape ? 16.0 / 9.0 : 9.0 / 16.0,
            captureAngle: capture.captureRotationAngle
        )
    }

    /// Push the current position into route guidance.
    ///
    /// Called from the Record screen's location updates, so distance-to-stop
    /// and arrival work whether or not the route screen is on screen.
    func updateGuidance() {
        guard guide.isActive, let location = track.currentLocation else { return }
        guide.update(location: location)
    }

    /// Called when a recording finishes; honours the automatic/manual setting.
    ///
    /// Coverage is worked out either way, before the processing decision. It
    /// needs the track and the feed and never the video, so it costs almost
    /// nothing — and it is what stops the map asking for a leg that was driven
    /// on the trip that just ended, whether or not the photographs from it have
    /// been looked at, or even extracted.
    func recordingFinished(_ recording: Recording) {
        // Footage filmed after the screen was locked is joined on before
        // anything else reads the video.
        if !recording.pendingVideoParts.isEmpty {
            joiner.enqueue(recording.id) { [weak self] _ in
                guard let self else { return }
                self.afterJoin(self.store.recording(id: recording.id) ?? recording)
            }
            return
        }
        afterJoin(recording)
    }

    private func afterJoin(_ recording: Recording) {
        // The timestamp goes on first, so that every photo processing cuts
        // from this drive — now or on any later re-run — comes from the same
        // stamped footage. Whether or not it succeeds, the drive then carries
        // on exactly as it would have without one.
        if recording.pendingTimestamp != nil, store.hasVideo(for: recording.id) {
            timestamps.enqueue(recording.id) { [weak self] _ in
                guard let self else { return }
                self.continueAfterRecording(self.store.recording(id: recording.id) ?? recording)
            }
            return
        }
        continueAfterRecording(recording)
    }

    /// Stamp an existing drive's video with the corner and size in Settings.
    ///
    /// Saved as the drive's pending job before it starts, so a pass the
    /// system cuts short runs again on the next launch like any other.
    /// Processing is not started: a drive already processed keeps its photos,
    /// and a re-run later picks up the stamp.
    func stampVideo(_ recording: Recording, replacingOriginal: Bool) {
        guard store.hasVideo(for: recording.id), !timestamps.isBusy(recording.id),
              !joiner.isBusy(recording.id),
              var latest = store.recording(id: recording.id),
              latest.pendingVideoParts.isEmpty
        else { return }
        latest.pendingTimestamp = settings.timestampJob(replacingOriginal: replacingOriginal)
        do {
            try store.saveMetadata(latest)
        } catch {
            timestamps.lastError = "Could not start the timestamp: \(error.localizedDescription)"
            return
        }
        timestamps.enqueue(recording.id)
    }

    private func continueAfterRecording(_ recording: Recording) {
        // `process` works coverage out for itself, so the manual path is the
        // only one that has to.
        // Every pass cuts frames out of the movie, so a GPS-only drive has
        // nothing for it to do. Without this the automatic run would mark the
        // drive Failed the moment it stopped, for having done exactly what it
        // was asked to.
        // A join put off for want of space leaves the video unfinished; the
        // drive is processed by hand once it is whole, and coverage is worked
        // out now either way.
        if settings.processingMode == .automatic, sources.hasAnySource,
           store.hasVideo(for: recording.id), store.hasTrack(for: recording.id),
           !videoIsSettling(recording.id) {
            process(recording)
            return
        }
        coverage.compute(for: recording, intersections: signalIntersections)
        refreshCoverage()
    }

    /// Rebuild the coverage fold and the drive tracks, off the render path.
    func refreshCoverage() {
        Task { [weak self] in
            guard let self else { return }
            await self.coverage.refresh(
                recordings: self.store.recordings, intersections: self.signalIntersections
            )
            self.invalidateDerived()
        }
    }

    // MARK: - The approach inventory

    /// Every approach in the loaded feed, with whatever history it has.
    ///
    /// Recomputed on demand rather than cached: it is a fold over a few hundred
    /// approaches and a few thousand observations, and caching it would mean
    /// invalidating on every review.
    /// Only the signalised intersections. CSV assets share the detection
    /// pipeline but are not approaches: no posted speed, no leg geometry and
    /// nothing for the priority model to weigh.
    var signalIntersections: [IntersectionSpec] {
        sources.intersections.filter { $0.kind == .signal }
    }

    /// The fixed roadside assets, for the map and the asset gallery.
    var assetIntersections: [IntersectionSpec] {
        sources.intersections.filter { $0.kind == .asset }
    }

    func approachSummaries(now: Date = Date()) -> [ApproachSummary] {
        if let cachedSummaries { return cachedSummaries }

        let summaries = ApproachInventory.summaries(
            intersections: signalIntersections,
            observations: history.observations,
            scheme: scheme(for: .sightDistance),
            imageExists: { [weak self] observation in
                self?.imageURL(for: observation) != nil
            },
            coverage: coverage.coverage,
            reports: reports.reports,
            now: now
        )
        cachedSummaries = summaries
        return summaries
    }

    /// The inventory a junction at a time.
    ///
    /// The list and the signal page both read this, and both read it from
    /// `body` — hence the cache, thrown away by `invalidateDerived` alongside
    /// the approach summaries it is folded from.
    func signalSummaries(now: Date = Date()) -> [SignalSummary] {
        if let cachedSignals { return cachedSignals }

        let signals = ApproachInventory.signals(
            from: approachSummaries(now: now), scheme: scheme(for: .sightDistance)
        )
        cachedSignals = signals
        return signals
    }

    // MARK: - Tag schemes

    /// The tags that apply to one kind of photo.
    ///
    /// The single place anything reads a scheme from, so the editor only has to
    /// write to `settings.tagSchemes` and every screen follows.
    func scheme(for kind: PhotoKind) -> TagScheme {
        settings.tagSchemes[kind]
    }

    /// Resolve a stored tag id for display, against the scheme that owns it.
    ///
    /// Returns nil for an unrecognised id as well as for no id at all — both
    /// render as "Never checked", which is the honest answer when the tag a
    /// record was made against no longer exists.
    func tag(for id: TagID?, kind: PhotoKind = .sightDistance) -> SSOSSKit.Tag? {
        scheme(for: kind).tag(for: id)
    }

    /// An observation carries its own kind, so this is always the right scheme.
    func tag(for observation: Observation) -> SSOSSKit.Tag? {
        tag(for: observation.status, kind: observation.kind)
    }

    /// Where an observation's photo lives, if it still does.
    func imageURL(for observation: Observation) -> URL? {
        guard let recordingID = observation.recordingID,
              let fileName = observation.imageFileName
        else { return nil }

        let url = store.imagesDirectory(for: recordingID).appendingPathComponent(fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The GTSS signal id behind a sighting's numeric display id.
    ///
    /// A sighting carries `objectID`, which may be a surrogate for a
    /// non-numeric agency id, so the feed is the only thing that can resolve it.
    func signalID(forObjectID objectID: Int) -> String? {
        sources.intersections.first { $0.idNum == objectID }?.sourceID
    }

    /// Turn a sighting into the approach it belongs to.
    ///
    /// Resolves against signals only. Searching every intersection is what let a
    /// CSV asset produce a plausible-looking signal key.
    func approachKey(for sighting: Sighting) -> ApproachKey? {
        guard let spec = signalIntersections.first(where: { $0.idNum == sighting.objectID })
        else { return nil }
        let signalID = spec.sourceID.isEmpty ? String(spec.idNum) : spec.sourceID
        return sighting.approachKey(signalID: signalID)
    }

    /// Convenience for the callers that still hold an image.
    func approachKey(for image: SightingImage) -> ApproachKey? {
        guard !image.isAsset else { return nil }
        return approachKey(for: image.sighting)
    }

    // MARK: - Map layers

    /// Everything one layer contributes to the Map.
    ///
    /// Built from the loaded sources plus the observation history, so an
    /// untagged target still appears — the point of the map is as much what has
    /// not been looked at as what has.
    ///
    /// - Parameter approaches: already filtered by the Map's status and date
    ///   controls, which apply to that layer alone.
    func findings(for layer: MapLayer, approaches: [ApproachSummary]) -> [MapFinding] {
        switch layer {
        case .approaches:
            // The newest observation of each approach that still has its photo,
            // indexed once rather than searched per approach.
            var photoByKey: [String: Observation] = [:]
            for observation in history.observations
            where observation.kind == .sightDistance && observation.imageFileName != nil {
                guard let approach = observation.approach else { continue }
                for key in ApproachInventory.indexKeys(approach) {
                    let existing = photoByKey[key]
                    if existing == nil || existing!.observedAt < observation.observedAt {
                        photoByKey[key] = observation
                    }
                }
            }

            return approaches.map { summary in
                let point = summary.markerLocation()
                let observation = ApproachInventory.indexKeys(summary.key)
                    .compactMap { photoByKey[$0] }
                    .max { $0.observedAt < $1.observedAt }
                return MapFinding(
                    id: "approach:\(summary.key.description)",
                    layer: .approaches,
                    latitude: point.latitude,
                    longitude: point.longitude,
                    title: summary.streetsDescription,
                    detail: "\(summary.legIndex.name) · #\(summary.signalNumber)",
                    tag: tag(for: summary.latestStatus),
                    severity: nil,
                    event: nil,
                    approach: summary,
                    photo: observation.flatMap { photo(for: $0) },
                    imageURL: nil
                )
            }

        case .pavement:
            return store.recordings.flatMap { recording in
                store.allPhotos(for: recording.id).pavement.map { image in
                    let observation = history.observation(
                        recordingID: image.recordingID, imageFileName: image.fileName
                    )
                    return MapFinding(
                        id: "pavement:\(image.id)",
                        layer: .pavement,
                        latitude: image.segment.peakPoint.latitude,
                        longitude: image.segment.peakPoint.longitude,
                        title: image.caption,
                        detail: image.detail,
                        tag: observation.flatMap { tag(for: $0) },
                        severity: image.segment.severity,
                        event: nil,
                        approach: nil,
                        // Every pavement pin has a photo, judged or not.
                        photo: TaggablePhoto(image, url: store.pavementImageURL(image)),
                        imageURL: nil
                    )
                }
            }

        case .drivingEvents:
            return store.allEvents().map { record in
                let poster = store.eventPosterURL(record)
                return MapFinding(
                    id: "event:\(record.id)",
                    layer: .drivingEvents,
                    latitude: record.event.point.latitude,
                    longitude: record.event.point.longitude,
                    title: record.caption,
                    detail: record.detail,
                    // Nobody judges an event, so there is never a tag and never
                    // a severity in the pavement sense — the event carries its
                    // own.
                    tag: nil,
                    severity: nil,
                    event: record.event,
                    approach: nil,
                    photo: nil,
                    imageURL: FileManager.default.fileExists(atPath: poster.path)
                        ? poster : nil
                )
            }

        case .assets, .transitStops:
            // Both layers are `.asset` specs; the source they came from is what
            // separates a hand-written sign list from a transit agency's stops.
            let specs = sources.intersections.filter {
                $0.kind == .asset && $0.source == layer.sourceName
            }
            // One pass over the history rather than a scan per target: with a
            // thousand stops the nested version is a million comparisons.
            var latestBySpec: [Int: Observation] = [:]
            for observation in history.observations where observation.kind == .asset {
                let existing = latestBySpec[observation.signalNumber]
                if existing == nil || existing!.observedAt < observation.observedAt {
                    latestBySpec[observation.signalNumber] = observation
                }
            }

            return specs.map { spec in
                let observation = latestBySpec[spec.idNum]
                return MapFinding(
                    id: "\(layer.rawValue):\(spec.idNum)",
                    layer: layer,
                    latitude: spec.center.latitude,
                    longitude: spec.center.longitude,
                    title: spec.streetNames.first ?? "Asset",
                    detail: spec.streetNames.count > 1 && !spec.streetNames[1].isEmpty
                        ? spec.streetNames[1]
                        : layer.title,
                    tag: observation.flatMap { tag(for: $0) },
                    severity: nil,
                    event: nil,
                    approach: nil,
                    photo: observation.flatMap { photo(for: $0) },
                    imageURL: nil
                )
            }
        }
    }

    /// The photo an observation was made against, if it is still on disk.
    ///
    /// Rebuilt from the recording rather than stored, because a photo can be
    /// deleted while the finding it produced stays — which is the whole point of
    /// an observation carrying its own copy of what it saw.
    func photo(for observation: Observation) -> TaggablePhoto? {
        guard let recordingID = observation.recordingID,
              let fileName = observation.imageFileName
        else { return nil }

        return galleries(in: recordingID)[observation.kind]?
            .first { $0.fileName == fileName }
    }

    /// How many things a layer would draw, for the layer menu.
    ///
    /// Deliberately cheap: the two asset layers are a filter over a list already
    /// in memory, and pavement counts files rather than building findings.
    func layerCount(_ layer: MapLayer, approaches: [ApproachSummary]) -> Int {
        switch layer {
        case .approaches:
            return approaches.count
        case .pavement:
            return store.recordings.reduce(0) {
                $0 + store.allPhotos(for: $1.id).pavement.count
            }
        case .drivingEvents:
            return drivingEvents.count
        case .assets, .transitStops:
            return sources.intersections.count {
                $0.kind == .asset && $0.source == layer.sourceName
            }
        }
    }

    // MARK: - Driving events

    /// Every harsh stop and hard launch across every drive, most recent first.
    ///
    /// Deliberately outside the tagging and review machinery: an event is a
    /// measurement with a clip attached, not something waiting on a person, so
    /// it stays out of `pendingCounts` and out of every queue.
    var drivingEvents: [DrivingEventRecord] {
        if let cachedDrivingEvents { return cachedDrivingEvents }
        let events = store.allEvents()
        cachedDrivingEvents = events
        return events
    }

    var drivingEventCount: Int { drivingEvents.count }

    /// The events one drive produced.
    func drivingEvents(in recordingID: UUID) -> [DrivingEventRecord] {
        drivingEvents.filter { $0.recordingID == recordingID }
    }

    /// Throw away one event: its clip, its poster and its entry in the drive's
    /// `events.json`.
    func deleteDrivingEvent(_ record: DrivingEventRecord) {
        store.deleteEvent(record)
        cachedDrivingEvents = nil
        objectWillChange.send()
    }

    // MARK: - Deleting a photo

    /// Throw one photo away.
    ///
    /// Any judgement already made about it is deliberately left alone. An
    /// `Observation` carries its own copy of what it saw precisely so that a
    /// finding outlives the photograph behind it — see `photo(for:)` — and a
    /// frame deleted for being unusable should not also erase the record of an
    /// obstruction somebody found in it.
    ///
    /// Returns the bytes, so the caller can offer to undo.
    @discardableResult
    func deletePhoto(_ photo: TaggablePhoto) -> Data? {
        let data = store.deletePhoto(photo)
        invalidateDerived()
        refreshPendingCounts()
        return data
    }

    func restorePhoto(_ photo: TaggablePhoto, data: Data) {
        store.restorePhoto(photo, data: data)
        invalidateDerived()
        refreshPendingCounts()
    }

    // MARK: - Review queues

    /// Photos of one kind that have not been tagged yet, oldest first.
    ///
    /// A kind whose scheme is switched off has no queue at all — that is the
    /// whole point of the switch, and it is what keeps someone who collects
    /// pavement photos without judging them from being nagged forever.
    func reviewQueue(_ kind: PhotoKind = .sightDistance) -> [TaggablePhoto] {
        guard scheme(for: kind).isEnabled else { return [] }

        return photos(kind)
            .filter(needsReview)
            .sorted { $0.observedAt < $1.observedAt }
    }

    /// Whether a photo is still waiting on a person.
    ///
    /// Two ways to stop waiting: tag it, or wave it off. The queue and the badge
    /// both ask this one question, so a photo cannot be dismissed from the
    /// banner and still counted by it.
    func needsReview(_ photo: TaggablePhoto) -> Bool {
        !history.hasReviewed(recordingID: photo.recordingID, imageFileName: photo.fileName)
            && !history.isDismissed(
                recordingID: photo.recordingID, imageFileName: photo.fileName
            )
    }

    /// Wave off the whole queue for one kind of photo.
    ///
    /// Keeping photos and being asked about them are separate things: a drive
    /// full of signal close-ups is worth having on file without anyone judging
    /// every frame. The photos, their tags and their findings are untouched —
    /// only the asking stops, and re-processing the drive starts it again.
    func dismissReviews(for kind: PhotoKind) {
        let waiting = reviewQueue(kind)
        guard !waiting.isEmpty else { return }
        history.dismiss(waiting.map { (recordingID: $0.recordingID, fileName: $0.fileName) })
        refreshPendingCounts()
    }

    /// Put every waved-off photo back in its queue, without re-processing.
    func restoreDismissedReviews() {
        history.clearAllDismissals()
        refreshPendingCounts()
    }

    /// How many photos are currently waved off, for the offer to undo it.
    var dismissedCount: Int { history.dismissedPhotos.count }

    /// Untag everything, in every gallery.
    ///
    /// Destructive and deliberately unqualified: it is the way back from a run
    /// of tags applied to the wrong scheme, and the photos, drives and feeds are
    /// all untouched by it.
    func clearAllTags() {
        history.removeAllObservations()
        history.clearAllDismissals()
        refreshPendingCounts()
    }

    /// Every photo of one kind, as something taggable.
    func photos(_ kind: PhotoKind) -> [TaggablePhoto] {
        store.recordings.flatMap { galleries(in: $0.id)[kind] ?? [] }
    }

    /// One drive's photos, sorted into the gallery each belongs in.
    ///
    /// The sight-distance folder holds two different things. A drive with extra
    /// signal distances switched on writes a second, closer frame of the same
    /// approach on the same pass, and older builds filed those frames alongside
    /// the sight-distance ones. Only the frame taken at the distance the CA-MUTCD
    /// table demands answers the sight-distance question; a frame taken at 50 ft,
    /// or at the closest point of approach, is a photo of the hardware and
    /// belongs with the signal close-ups.
    ///
    /// Every consumer goes through here — the galleries, the review queues and
    /// the pending badge — so a photo cannot be counted in one place and shown in
    /// another.
    func galleries(in recordingID: UUID) -> [PhotoKind: [TaggablePhoto]] {
        if let cached = cachedGalleries[recordingID] { return cached }

        let all = store.allPhotos(for: recordingID)
        let (sight, closeUps) = all.sight.reduce(
            into: ([SightingImage](), [SightingImage]())
        ) { result, image in
            if isSightDistanceFrame(image.sighting) {
                result.0.append(image)
            } else {
                // Kept where it is on disk; only which gallery it belongs to
                // changes, so no file has to move for this to come right.
                var reclassified = image
                reclassified.kind = .signal
                result.1.append(reclassified)
            }
        }

        let galleries: [PhotoKind: [TaggablePhoto]] = [
            .sightDistance: sight.map { TaggablePhoto($0, url: store.imageURL($0)) },
            .signal: all.signals.map { TaggablePhoto($0, url: store.signalImageURL($0)) }
                + closeUps.map { TaggablePhoto($0, url: store.imageURL($0)) },
            .asset: all.assets.map { TaggablePhoto($0, url: store.assetImageURL($0)) },
            .pavement: all.pavement.map { TaggablePhoto($0, url: store.pavementImageURL($0)) },
        ]
        cachedGalleries[recordingID] = galleries
        return galleries
    }

    /// Whether a frame was taken at the sight distance the approach demands.
    ///
    /// Newer frames say so themselves — the engine stamps a close-up with its
    /// own `objectType`. Older ones do not, so the distance is checked against
    /// the CA-MUTCD table for that approach. A frame at zero feet is never a
    /// sight-distance frame: that is the closest-point-of-approach photo, taken
    /// when the vehicle draws level with the signal.
    func isSightDistanceFrame(_ sighting: Sighting) -> Bool {
        guard sighting.objectType != SightingEngine.signalCloseUpType else { return false }
        guard sighting.sightDistanceFeet > 0 else { return false }
        guard let raw = sighting.leg, let leg = LegIndex(rawValue: raw),
              let spec = sources.intersections.first(where: { $0.idNum == sighting.objectID })
        else {
            // No feed loaded to check against. Everything that is not obviously
            // a close-up stays where it is rather than vanishing from both
            // galleries.
            return true
        }
        return Int(sighting.sightDistanceFeet.rounded()) == spec.sightDistanceFeet(leg: leg)
    }

    /// How many photos of each kind are waiting, computed once rather than per
    /// render.
    ///
    /// `RootView` puts this on the tab badge, so it is evaluated on every render
    /// of the root view — and the underlying scan reads a directory and decodes a
    /// JSON file per recording. Recomputing it there was already too much work
    /// for one number; doing it for three kinds would have tripled it. Instead it
    /// is recomputed only when something that could change it changes.
    struct PendingCounts: Equatable {
        var sightDistance = 0
        var signal = 0
        var pavement = 0
        var asset = 0

        var total: Int { sightDistance + signal + pavement + asset }

        subscript(kind: PhotoKind) -> Int {
            switch kind {
            case .sightDistance: sightDistance
            case .signal: signal
            case .pavement: pavement
            case .asset: asset
            }
        }
    }

    @Published private(set) var pendingCounts = PendingCounts()

    /// Rebuild the pending counts.
    ///
    /// Called from the three events that can change them — a recording list
    /// reload, a finished process, and any write to the observation store — and
    /// nowhere else.
    func refreshPendingCounts() {
        var counts = PendingCounts()
        for recording in store.recordings {
            let galleries = galleries(in: recording.id)
            func waiting(_ kind: PhotoKind) -> Int {
                (galleries[kind] ?? []).count(where: needsReview)
            }
            counts.sightDistance += waiting(.sightDistance)
            counts.signal += waiting(.signal)
            counts.asset += waiting(.asset)
            counts.pavement += waiting(.pavement)
        }

        // A disabled kind contributes nothing, so switching one off drops the
        // badge immediately without touching a single file.
        if !scheme(for: .sightDistance).isEnabled { counts.sightDistance = 0 }
        if !scheme(for: .signal).isEnabled { counts.signal = 0 }
        if !scheme(for: .pavement).isEnabled { counts.pavement = 0 }
        if !scheme(for: .asset).isEnabled { counts.asset = 0 }

        if counts != pendingCounts { pendingCounts = counts }
    }

    /// Write a tag for any kind of photo.
    ///
    /// Only a sight-distance photo gets an `ApproachKey`. An asset used to get
    /// one too — `signalID(forObjectID:)` searches every intersection, and a CSV
    /// asset's `sourceID` is its *name*, so tagging an asset wrote an observation
    /// that looked like a check of a signal approach, filed it in the approach
    /// index, and closed out assignments. Assets and pavement now carry
    /// `approach: nil` and identify themselves through `kind` and `subjectID`.
    /// Where a photo's subject is, resolved against the loaded sources.
    ///
    /// Called once, when the tag is written, so the coordinate is copied onto the
    /// record and survives the feed being replaced or removed.
    ///
    /// Approaches are offset from the intersection centre by the same 25 m the
    /// map uses, so four legs of one junction export as four distinct points
    /// rather than a stack, and an exported layer lines up with what was on
    /// screen when the call was made.
    func subjectLocation(of photo: TaggablePhoto) -> GeoPoint? {
        switch photo.kind {
        case .pavement:
            guard let recordingID = photo.recordingID as UUID? else { return nil }
            return store.segments(for: recordingID)
                .first { $0.id == photo.subjectID }?
                .peakPoint

        case .sightDistance, .signal:
            guard let sighting = photo.sighting,
                  let spec = signalIntersections.first(where: { $0.idNum == sighting.objectID }),
                  let leg = sighting.leg.flatMap({ LegIndex(rawValue: $0) })
            else { return nil }
            return Geo.destination(
                from: spec.center,
                bearingDegrees: (spec.bearing(leg: leg) + 180)
                    .truncatingRemainder(dividingBy: 360),
                meters: 25
            )

        case .asset:
            guard let sighting = photo.sighting else { return nil }
            // A tap has no entry in any source: where it was made is in the
            // drive's own tap file.
            if TapPhoto.isTap(sighting) {
                let number = TapPhoto.tapNumber(of: sighting)
                return store.tapMarks(for: photo.recordingID)
                    .first { $0.index == number }?
                    .point
            }
            return sources.intersections.first { $0.idNum == sighting.objectID }?.center
        }
    }

    /// Where an observation happened, for a record written before observations
    /// carried their own coordinate.
    ///
    /// Resolved through whatever sources are loaded now, which is why the
    /// coordinate is copied onto new records: this returns nil the moment the
    /// feed that described the subject is replaced or switched off.
    func location(for observation: Observation) -> GeoPoint? {
        if let point = observation.point { return point }

        switch observation.kind {
        case .pavement:
            guard let recordingID = observation.recordingID else { return nil }
            return store.segments(for: recordingID)
                .first { $0.id == observation.subjectID }?
                .peakPoint

        case .asset:
            return sources.intersections
                .first { $0.kind == .asset && $0.sourceID == observation.subjectID }?
                .center

        case .sightDistance, .signal:
            guard let approach = observation.approach,
                  let leg = approach.legIndex,
                  let spec = signalIntersections.first(where: {
                      $0.sourceID == approach.signalID
                          || String($0.idNum) == approach.signalID
                  })
            else { return nil }
            return Geo.destination(
                from: spec.center,
                bearingDegrees: (spec.bearing(leg: leg) + 180)
                    .truncatingRemainder(dividingBy: 360),
                meters: 25
            )
        }
    }

    @discardableResult
    func tag(
        _ photo: TaggablePhoto, as status: TagID, assignmentID: UUID? = nil
    ) -> Observation? {
        let observation: Observation
        let location = subjectLocation(of: photo)

        switch photo.kind {
        case .sightDistance, .signal:
            guard let sighting = photo.sighting, let key = approachKey(for: sighting)
            else { return nil }
            observation = Observation(
                approach: key,
                status: status,
                kind: photo.kind,
                latitude: location?.latitude,
                longitude: location?.longitude,
                observedAt: photo.observedAt,
                recordingID: photo.recordingID,
                imageFileName: photo.fileName,
                assignmentID: assignmentID,
                streetNames: sighting.streetNames,
                legName: sighting.legName ?? key.legName,
                signalNumber: sighting.objectID,
                sightDistanceFeet: sighting.sightDistanceFeet,
                postedSpeedMph: postedSpeed(for: key)
            )

        case .asset:
            // The asset's own name and type are already denormalised into the
            // sighting's street names by the CSV reader, so the record still
            // reads correctly after the asset list is replaced.
            observation = Observation(
                approach: nil,
                status: status,
                kind: .asset,
                subjectID: photo.subjectID,
                latitude: location?.latitude,
                longitude: location?.longitude,
                observedAt: photo.observedAt,
                recordingID: photo.recordingID,
                imageFileName: photo.fileName,
                assignmentID: assignmentID,
                streetNames: photo.sighting?.streetNames ?? [],
                legName: photo.sighting?.legName ?? "",
                signalNumber: photo.sighting?.objectID ?? 0,
                sightDistanceFeet: photo.sighting?.sightDistanceFeet ?? 0
            )

        case .pavement:
            observation = Observation(
                approach: nil,
                status: status,
                kind: .pavement,
                subjectID: photo.subjectID,
                latitude: location?.latitude,
                longitude: location?.longitude,
                observedAt: photo.observedAt,
                recordingID: photo.recordingID,
                imageFileName: photo.fileName,
                assignmentID: assignmentID
            )
        }

        history.record(observation)
        refreshPendingCounts()
        return observation
    }

    /// Log that a crew cleared an approach on the ground.
    ///
    /// Writes a new observation rather than amending the last one, because
    /// nothing about the old finding was wrong: the approach *was* obstructed,
    /// and then somebody trimmed it. Amending would erase the obstruction from
    /// the history and with it the reason the crew was ever sent, which is
    /// exactly the record an agency wants to keep.
    ///
    /// `observedAt` carries the clearance time, so the approach's current status
    /// follows from the same "newest first" rule everything else uses. Backdating
    /// to before the last photo therefore leaves that photo's verdict standing,
    /// which is correct — the picture is the later evidence.
    @discardableResult
    func recordClearance(
        for approach: ApproachSummary,
        at date: Date = Date(),
        by who: String,
        note: String? = nil
    ) -> Observation? {
        guard let tag = scheme(for: .sightDistance).clearedTag else { return nil }

        let who = who.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let point = approach.markerLocation()

        let observation = Observation(
            approach: approach.key,
            status: tag.id,
            kind: .sightDistance,
            source: .fieldWork,
            latitude: point.latitude,
            longitude: point.longitude,
            observedAt: date,
            note: note?.isEmpty == false ? note : nil,
            recordedBy: who.isEmpty ? AppSettings.defaultClearedBy : who,
            streetNames: approach.streetNames,
            legName: approach.legIndex.name,
            signalNumber: approach.signalNumber,
            sightDistanceFeet: approach.sightDistanceFeet,
            postedSpeedMph: approach.postedSpeedMph
        )

        history.record(observation)
        // Synchronously, not via the store's publisher: that path invalidates on
        // a `Task`, which lands after SwiftUI has already re-rendered from the
        // same change — leaving the page showing the status it had a moment ago.
        invalidateDerived()
        refreshPendingCounts()
        return observation
    }

    /// Log that these approaches went out in a document.
    ///
    /// Recorded against the approach rather than the photo: a PDF may carry
    /// four frames of one corner, and the agency was told about the corner once.
    ///
    /// The status is copied in as it stands right now, so the log says what the
    /// document said even after somebody re-tags the approach.
    @discardableResult
    func recordReports(
        for photos: [TaggablePhoto], documentName: String?, at date: Date = Date()
    ) -> Int {
        var keys: [ApproachKey] = []
        var statuses: [String: TagID] = [:]
        var seen = Set<String>()

        for photo in photos where photo.kind == .sightDistance {
            guard let sighting = photo.sighting,
                  let key = approachKey(for: sighting),
                  seen.insert(key.description).inserted
            else { continue }
            keys.append(key)
            statuses[key.description] = history.latestStatus(for: key)
        }

        guard !keys.isEmpty else { return 0 }
        reports.record(keys, statuses: statuses, documentName: documentName, at: date)
        invalidateDerived()
        return keys.count
    }

    /// How many distinct approaches a selection would mark as reported.
    func reportableApproachCount(in photos: [TaggablePhoto]) -> Int {
        var seen = Set<String>()
        for photo in photos where photo.kind == .sightDistance {
            guard let sighting = photo.sighting,
                  let key = approachKey(for: sighting)
            else { continue }
            seen.insert(key.description)
        }
        return seen.count
    }

    /// Remove a drive and everything derived from it.
    ///
    /// The folder goes whole — video, photos, track, motion trace, sightings,
    /// pavement, events, coverage and tap marks. What does not go is the
    /// findings: observations live in Application Support precisely so that a
    /// drive can be tidied away once its photographs have been judged, and the
    /// dated record of what was seen survives the evidence.
    ///
    /// The two side tables keyed by photo are cleared here rather than left to
    /// rot. Neither is reachable once the images are gone, and a markup entry
    /// pointing at a deleted frame would come back to life if a future drive
    /// ever reused the id.
    func deleteRecording(_ recording: Recording) {
        joiner.cancel(id: recording.id)
        timestamps.cancel(id: recording.id)
        history.clearDismissals(for: recording.id)
        markup.clearAll(for: recording.id)
        store.delete(recording)
        invalidateDerived()
        refreshPendingCounts()
        refreshCoverage()
    }

    /// Kept so the many `classify(image, as:)` call sites need not all change at
    /// once. Routes to `tag`, which is where the kind logic lives.
    @discardableResult
    func classify(
        _ image: SightingImage, as status: TagID, assignmentID: UUID? = nil
    ) -> Observation? {
        let url: URL
        switch image.kind {
        case .asset: url = store.assetImageURL(image)
        case .signal: url = store.signalImageURL(image)
        case .sightDistance, .pavement: url = store.imageURL(image)
        }
        return tag(TaggablePhoto(image, url: url), as: status, assignmentID: assignmentID)
    }

    private func postedSpeed(for key: ApproachKey) -> Int? {
        guard let leg = key.legIndex,
              let spec = signalIntersections.first(where: { $0.sourceID == key.signalID })
        else { return nil }
        return spec.postedSpeed(leg: leg)
    }
}
