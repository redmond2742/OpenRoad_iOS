//
//  Approaches.swift
//  SSOSSKit
//
//  The approach as a thing with a history, rather than a by-product of a drive.
//
//  Everything here is deliberately self-contained: an observation carries the
//  street names, leg and speed it was made against, so the record still reads
//  correctly after its photo is deleted, its recording is removed, or the GTSS
//  feed is replaced with a newer one. Keeping the evidence is nice; keeping the
//  finding is the requirement.
//

import Foundation

// MARK: - Identity

/// Stable identity for one approach of one signal.
///
/// `approachID` is the agency's own identifier and is preferred when present,
/// because it survives the leg reassignment that a re-imported feed can cause.
/// It is **opaque**: in the Walnut Creek export, approach `SIG_077-1` belongs to
/// signal 28, so the prefix is not the signal id. `signalID` always comes from
/// the explicit column, never from splitting this string.
public struct ApproachKey: Hashable, Codable, Sendable, CustomStringConvertible {
    public var signalID: String
    public var leg: Int
    public var approachID: String?

    public init(signalID: String, leg: Int, approachID: String? = nil) {
        self.signalID = signalID
        self.leg = leg
        self.approachID = approachID
    }

    public var legIndex: LegIndex? { LegIndex(rawValue: leg) }
    public var legName: String { legIndex?.name ?? "?" }

    /// A short human-readable form, e.g. `28 NB`.
    public var description: String { "\(signalID) \(legName)" }

    /// Two keys describe the same approach when the agency ids agree, or, when
    /// either lacks one, when the signal and leg agree.
    public func matches(_ other: ApproachKey) -> Bool {
        if let mine = approachID, let theirs = other.approachID {
            return mine == theirs
        }
        return signalID == other.signalID && leg == other.leg
    }
}

// MARK: - Observation

// What a status *is* now lives in `Tagging.swift`. This used to be a closed
// `clear / obstructed / unknown` enum, which stopped being adequate the moment
// the app also photographed road surface and roadside assets. `TagID` is the
// persisted form and `TagScheme` supplies the label, symbol, colour and — the
// part that matters here — the `TagRole` this fold counts by.

/// Where a finding came from.
///
/// Until now every observation was somebody's verdict on a photograph, so the
/// question never had to be asked. It does now: a crew that trims the branch
/// blocking a sight line has changed the approach, and that is worth recording
/// even though no camera was involved. Without this the two are
/// indistinguishable — a record with no photo would read as one whose photo had
/// been deleted, which is a different and far less trustworthy thing.
public enum ObservationSource: String, Codable, CaseIterable, Sendable {
    /// Somebody looked at a photograph and said what it showed.
    case photo
    /// Somebody reported work done on the ground. There is no photograph and
    /// there was never going to be one.
    case fieldWork

    public var title: String {
        switch self {
        case .photo: "From a photo"
        case .fieldWork: "Field work"
        }
    }
}

/// One classification of one photo, written once and never rewritten.
public struct Observation: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID

    /// The approach this judges — `nil` for a photo that is not of an approach.
    ///
    /// Pavement photos have no approach at all: they are a stretch of road
    /// surface, identified by the rough segment that produced them. Assets have
    /// no *meaningful* one either — a CSV asset's `sourceID` is its name, so
    /// building a key from it produces something that looks like a signal id and
    /// is not, which is exactly the confusion `kind` now prevents.
    public var approach: ApproachKey?
    public var status: TagID

    /// Which pass produced the photo, and therefore which scheme's tags apply.
    ///
    /// Load-bearing beyond display: the approach fold filters on it, so an asset
    /// observation can never leak into a signal's obstruction rate.
    public var kind: PhotoKind

    /// Whether a photograph is behind this, or a person's report of work done.
    ///
    /// Defaulted rather than optional: every record written before this existed
    /// was a photo verdict, so `.photo` is the truth about them and not a
    /// placeholder for a missing value.
    public var source: ObservationSource

    /// The non-approach subject, when there is one: a `RoughSegment.id` for
    /// pavement, the CSV name for an asset. Provenance — lookup goes by
    /// `(recordingID, imageFileName)`.
    public var subjectID: String?

    /// Where the thing judged actually is.
    ///
    /// Copied in for the same reason the street names are: a finding has to
    /// outlive its evidence. Without it, mapping or exporting an observation
    /// means looking its subject up in the source feed — which fails the moment
    /// the feed is replaced, a CSV is swapped, or a transit agency renumbers its
    /// stops, and those are exactly the findings worth keeping.
    ///
    /// Optional because records written before this existed have no coordinate.
    /// Those can still be resolved through the feed while it is loaded.
    public var latitude: Double?
    public var longitude: Double?

    public var point: GeoPoint? {
        guard let latitude, let longitude else { return nil }
        return GeoPoint(latitude: latitude, longitude: longitude)
    }

    /// When the vehicle actually passed the approach.
    public var observedAt: Date
    /// When a person classified the photo.
    public var reviewedAt: Date
    /// Set when the classification was later corrected.
    ///
    /// A correction changes this record rather than adding another, because it
    /// is the same photo of the same moment: a mis-swipe should not become a
    /// second check, and should not move the obstruction rate that drives the
    /// priority ranking. Recording that it happened keeps the change visible.
    public var amendedAt: Date?

    /// Provenance. Either may dangle once a recording or its images are removed,
    /// which is expected and must not invalidate the record.
    public var recordingID: UUID?
    public var imageFileName: String?
    public var assignmentID: UUID?
    public var note: String?

    /// Who did the work, for a `fieldWork` record.
    ///
    /// Free text on purpose — the app has no notion of accounts or crews, and a
    /// scribbled "Crew 3" or a surname is the whole of what an agency needs to
    /// ask somebody about it later.
    public var recordedBy: String?

    // Copied in so the record stands alone.
    public var streetNames: [String]
    public var legName: String
    public var signalNumber: Int
    public var sightDistanceFeet: Double
    public var postedSpeedMph: Int?

    public init(
        id: UUID = UUID(),
        approach: ApproachKey?,
        status: TagID,
        kind: PhotoKind = .sightDistance,
        source: ObservationSource = .photo,
        subjectID: String? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        observedAt: Date,
        reviewedAt: Date = Date(),
        amendedAt: Date? = nil,
        recordingID: UUID? = nil,
        imageFileName: String? = nil,
        assignmentID: UUID? = nil,
        note: String? = nil,
        recordedBy: String? = nil,
        streetNames: [String] = [],
        legName: String = "",
        signalNumber: Int = 0,
        sightDistanceFeet: Double = 0,
        postedSpeedMph: Int? = nil
    ) {
        self.id = id
        self.approach = approach
        self.status = status
        self.kind = kind
        self.source = source
        self.subjectID = subjectID
        self.latitude = latitude
        self.longitude = longitude
        self.observedAt = observedAt
        self.reviewedAt = reviewedAt
        self.amendedAt = amendedAt
        self.recordingID = recordingID
        self.imageFileName = imageFileName
        self.assignmentID = assignmentID
        self.note = note
        self.recordedBy = recordedBy
        self.streetNames = streetNames
        self.legName = legName
        self.signalNumber = signalNumber
        self.sightDistanceFeet = sightDistanceFeet
        self.postedSpeedMph = postedSpeedMph
    }

    /// Hand-written so that adding a field cannot fail the decode of a file
    /// written before it existed.
    ///
    /// The synthesized decoder would *demand* `kind`, and an `observations.json`
    /// from any earlier build has no such key — which would throw, and take the
    /// user's entire review history with it. `AppSettings` and `Recording.Status`
    /// both learned this the hard way and both document it; this follows them.
    ///
    /// Only `init(from:)` is written. The synthesized `encode(to:)` and
    /// `CodingKeys` are correct as they stand, and `status` keeps its property
    /// name so the JSON key stays `"status"` — a `TagID` encodes as the same bare
    /// string the old enum did, which is what makes this a no-op migration.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        approach = try container.decodeIfPresent(ApproachKey.self, forKey: .approach)
        status = try container.decode(TagID.self, forKey: .status)
        kind = try container.decodeIfPresent(PhotoKind.self, forKey: .kind) ?? .sightDistance
        source = try container
            .decodeIfPresent(ObservationSource.self, forKey: .source) ?? .photo
        subjectID = try container.decodeIfPresent(String.self, forKey: .subjectID)
        latitude = try container.decodeIfPresent(Double.self, forKey: .latitude)
        longitude = try container.decodeIfPresent(Double.self, forKey: .longitude)
        observedAt = try container.decode(Date.self, forKey: .observedAt)
        reviewedAt = try container.decode(Date.self, forKey: .reviewedAt)
        amendedAt = try container.decodeIfPresent(Date.self, forKey: .amendedAt)
        recordingID = try container.decodeIfPresent(UUID.self, forKey: .recordingID)
        imageFileName = try container.decodeIfPresent(String.self, forKey: .imageFileName)
        assignmentID = try container.decodeIfPresent(UUID.self, forKey: .assignmentID)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        recordedBy = try container.decodeIfPresent(String.self, forKey: .recordedBy)
        streetNames = try container.decodeIfPresent([String].self, forKey: .streetNames) ?? []
        legName = try container.decodeIfPresent(String.self, forKey: .legName) ?? ""
        signalNumber = try container.decodeIfPresent(Int.self, forKey: .signalNumber) ?? 0
        sightDistanceFeet = try container
            .decodeIfPresent(Double.self, forKey: .sightDistanceFeet) ?? 0
        postedSpeedMph = try container.decodeIfPresent(Int.self, forKey: .postedSpeedMph)
    }

    public var streetsDescription: String {
        streetNames.filter { !$0.isEmpty }.joined(separator: " & ")
    }

    public var wasAmended: Bool { amendedAt != nil }

    /// True when this record is a report of work done rather than a verdict on
    /// a picture, so nothing should go looking for a photo behind it.
    public var isFieldWork: Bool { source == .fieldWork }

    /// The same record with a corrected status.
    ///
    /// `id` and `observedAt` are deliberately preserved: this is a correction
    /// to one look at one moment, not a new look.
    public func amended(to status: TagID, at date: Date = Date()) -> Observation {
        var copy = self
        copy.status = status
        copy.reviewedAt = date
        copy.amendedAt = date
        return copy
    }
}

// MARK: - Rollup

/// One approach with everything known about it, ready to list, map or rank.
public struct ApproachSummary: Identifiable, Sendable {
    public var key: ApproachKey
    public var signalNumber: Int
    public var streetNames: [String]
    public var legIndex: LegIndex
    public var center: GeoPoint
    public var bearing: Double
    public var postedSpeedMph: Int?
    public var sightDistanceFeet: Double

    public var latestStatus: TagID?
    public var lastObservedAt: Date?
    public var observationCount: Int

    /// When a drive last covered this approach, judged or not.
    ///
    /// Kept apart from `lastObservedAt` because they answer different
    /// questions. Having *been* there is a fact about the vehicle; having
    /// *checked* it is a fact about a person. An approach driven this morning
    /// whose photographs are still in the review queue has one and not the
    /// other, and it is the one that decides whether to drive it again.
    public var lastDrivenAt: Date?
    /// How many separate visits a drive has made to it.
    public var drivenCount: Int
    /// Observations whose tag has the `.problem` role. Named for what it counts
    /// in the sight-distance case, which is still the only case that ranks.
    public var obstructedCount: Int
    /// When this approach last went out in a document, and how many times it
    /// has. Nil means nobody outside the app has been told about it.
    public var lastReportedAt: Date?
    /// Defaulted so a summary built by hand — a test fixture, a preview — need
    /// not know about reporting to be constructible.
    public var reportCount: Int = 0

    /// Whether the latest verdict carries the `.problem` role.
    ///
    /// Folded here rather than left to callers because the scheme is what
    /// decides it, and the scheme is only in scope during the fold — a filter
    /// or an export screen holding a bare summary has no way to ask.
    public var isProblem: Bool = false

    /// True when at least one observation still has its photo on disk.
    public var hasImage: Bool
    public var priority: PriorityScore

    public var id: ApproachKey { key }

    public var isObserved: Bool { observationCount > 0 }

    /// Whether any drive has covered this approach.
    public var isDriven: Bool { lastDrivenAt != nil }

    /// Driven, and still waiting on somebody. The state the inventory could not
    /// express before: there is no reason to drive it again, and no answer yet.
    public var isDrivenUnjudged: Bool { isDriven && latestStatus == nil }

    /// Somebody outside the app has been told about this one.
    public var isReported: Bool { lastReportedAt != nil }

    /// A problem nobody has been told about — the list worth exporting.
    ///
    /// The two halves are both necessary. An approach nobody has reported but
    /// which reads Clear needs no letter, and one reported last month does not
    /// need another.
    public var needsReporting: Bool { isProblem && !isReported }

    /// The most recent time anything happened here at all, which is what a date
    /// window has to filter on once coverage counts.
    public var lastActivityAt: Date? {
        switch (lastObservedAt, lastDrivenAt) {
        case let (observed?, driven?): max(observed, driven)
        case let (observed?, nil): observed
        case let (nil, driven?): driven
        case (nil, nil): nil
        }
    }

    public var streetsDescription: String {
        streetNames.filter { !$0.isEmpty }.joined(separator: " & ")
    }

    /// "NB approach of California Blvd & Ygnacio Valley Road"
    public var title: String {
        "\(legIndex.name) approach of \(streetsDescription)"
    }

    public var obstructionRate: Double? {
        guard observationCount > 0 else { return nil }
        return Double(obstructedCount) / Double(observationCount)
    }

    /// Where to draw this approach on a map.
    ///
    /// The four legs of a signal share one coordinate, so each is pushed out
    /// from the centre. They fan out, stay individually tappable, and the
    /// arrangement reads as the intersection's geometry.
    ///
    /// The offset runs *against* the bearing. `bearing` is the direction of
    /// travel, and the leg a driver is on lies behind them: the northbound
    /// approach is the southern arm of the junction. Pushing along the bearing
    /// put every pin on the far side from the tarmac it describes.
    public func markerLocation(offsetMeters: Double = 25) -> GeoPoint {
        Geo.destination(
            from: center,
            bearingDegrees: (bearing + 180).truncatingRemainder(dividingBy: 360),
            meters: offsetMeters
        )
    }
}

// MARK: - The signal

/// Every approach of one signal, with the roll-ups a list row needs.
///
/// Deliberately not a replacement for `ApproachSummary`: an approach is still
/// the thing that gets driven, photographed and judged, and it is still what an
/// assignment is a list of. This is the junction those approaches belong to,
/// which is how the inventory is read and how a page about one is laid out.
public struct SignalSummary: Identifiable, Sendable {
    public var signalID: String
    public var signalNumber: Int
    public var streetNames: [String]
    public var center: GeoPoint

    /// The legs that exist, in `LegIndex` order.
    public var approaches: [ApproachSummary]

    /// Legs whose latest judgement carries the `.problem` role — the blocked
    /// directions.
    public var problemLegs: [LegIndex]
    /// Legs nobody has ever checked. The coverage gap, kept apart from the
    /// judgements because "not known" is not a finding.
    public var uncheckedLegs: [LegIndex]
    /// Legs no drive has covered. The narrower gap, and the one that decides
    /// where to go next: an unchecked leg may already have been driven, and
    /// driving it again would collect nothing new.
    public var undrivenLegs: [LegIndex]

    public var lastObservedAt: Date?
    /// Observations across every leg.
    public var observationCount: Int
    public var lastDrivenAt: Date?

    public var id: String { signalID }

    public var isObserved: Bool { observationCount > 0 }

    public var streetsDescription: String {
        streetNames.filter { !$0.isEmpty }.joined(separator: " & ")
    }

    public func approach(leg: LegIndex) -> ApproachSummary? {
        approaches.first { $0.legIndex == leg }
    }

    public init(
        signalID: String,
        signalNumber: Int,
        streetNames: [String],
        center: GeoPoint,
        approaches: [ApproachSummary],
        problemLegs: [LegIndex],
        uncheckedLegs: [LegIndex],
        undrivenLegs: [LegIndex],
        lastObservedAt: Date?,
        observationCount: Int,
        lastDrivenAt: Date? = nil
    ) {
        self.signalID = signalID
        self.signalNumber = signalNumber
        self.streetNames = streetNames
        self.center = center
        self.approaches = approaches
        self.problemLegs = problemLegs
        self.uncheckedLegs = uncheckedLegs
        self.undrivenLegs = undrivenLegs
        self.lastObservedAt = lastObservedAt
        self.observationCount = observationCount
        self.lastDrivenAt = lastDrivenAt
    }
}

// MARK: - Building summaries

public enum ApproachInventory {

    /// Fold observations over the feed's approaches to produce one summary each.
    ///
    /// Every existing approach appears, observed or not — an approach nobody has
    /// looked at is precisely what the inventory is for.
    /// - Parameter scheme: supplies the `TagRole` for each observation's tag, so
    ///   the obstruction count follows what a tag *means* rather than what it is
    ///   called. Defaulted, so existing callers and tests are unaffected.
    public static func summaries(
        intersections: [IntersectionSpec],
        observations: [Observation],
        scheme: TagScheme = TagSchemes.defaultSightDistance,
        imageExists: (Observation) -> Bool = { _ in false },
        coverage: [String: ApproachCoverage] = [:],
        reports: [ApproachReport] = [],
        now: Date = Date(),
        model: PriorityModel = PriorityModel()
    ) -> [ApproachSummary] {
        // The scheme names the problem tag, so the explanations read in the
        // user's own vocabulary — "Damaged every time", not "Obstructed every
        // time". An explicitly customised label on the passed model still wins.
        var model = model
        if model.problemLabel == PriorityModel.defaultProblemLabel,
           let label = scheme.problemLabel {
            model.problemLabel = label
        }

        // Indexed under every form a key can take, because two records of the
        // same approach need not carry the same identifiers. An observation
        // written before approach ids were threaded through has only signal and
        // leg; a summary built from today's feed has both. Filing each under all
        // of its forms is what lets those meet.
        //
        // Only sight-distance observations are indexed. Anything else is a
        // judgement about a different kind of thing, and an asset's key is built
        // from its name — so without this filter an asset called the same as a
        // signal's id would inject its tags into that approach's history.
        var byKey: [String: [Observation]] = [:]
        for observation in observations where observation.kind == .sightDistance {
            guard let approach = observation.approach else { continue }
            for key in indexKeys(approach) {
                byKey[key, default: []].append(observation)
            }
        }

        // Reports are filed the same way and for the same reason: a report
        // written against an approach id has to meet a summary built from a
        // feed that only knows signal and leg.
        var reportsByKey: [String: [ApproachReport]] = [:]
        for report in reports {
            for key in indexKeys(report.approach) {
                reportsByKey[key, default: []].append(report)
            }
        }

        var summaries: [ApproachSummary] = []

        for spec in intersections {
            // Every leg that exists, including any whose posted speed the feed
            // leaves blank — those cannot be analysed, but they are still real
            // approaches and belong in the inventory.
            for leg in LegIndex.allCases where spec.hasApproach(leg) {
                let key = spec.key(leg: leg)
                // Gather from every bucket this key could be filed under,
                // deduplicating: an observation carrying both identifiers
                // appears in two of them.
                var seen = Set<UUID>()
                let history = indexKeys(key)
                    .flatMap { byKey[$0] ?? [] }
                    .filter { seen.insert($0.id).inserted }
                    .sorted { $0.observedAt > $1.observedAt }

                let obstructed = history.count { scheme.role(of: $0.status) == .problem }

                var seenReports = Set<UUID>()
                let sent = indexKeys(key)
                    .flatMap { reportsByKey[$0] ?? [] }
                    .filter { seenReports.insert($0.id).inserted }
                    .sorted { $0.reportedAt > $1.reportedAt }
                let sightDistance = Double(spec.sightDistanceFeet(leg: leg))
                let driven = CoverageAnalyzer.coverage(for: key, in: coverage)

                let priority = model.score(
                    sightDistanceFeet: sightDistance,
                    observationCount: history.count,
                    obstructedCount: obstructed,
                    lastObservedAt: history.first?.observedAt,
                    lastDrivenAt: driven?.lastDrivenAt,
                    now: now
                )

                summaries.append(
                    ApproachSummary(
                        key: key,
                        signalNumber: spec.idNum,
                        streetNames: spec.streetNames,
                        legIndex: leg,
                        center: spec.center,
                        bearing: spec.bearing(leg: leg),
                        postedSpeedMph: spec.postedSpeed(leg: leg),
                        sightDistanceFeet: sightDistance,
                        latestStatus: history.first?.status,
                        lastObservedAt: history.first?.observedAt,
                        observationCount: history.count,
                        lastDrivenAt: driven?.lastDrivenAt,
                        drivenCount: driven?.passCount ?? 0,
                        obstructedCount: obstructed,
                        lastReportedAt: sent.first?.reportedAt,
                        reportCount: sent.count,
                        isProblem: scheme.role(of: history.first?.status) == .problem,
                        hasImage: history.contains(where: imageExists),
                        priority: priority
                    )
                )
            }
        }

        return summaries
    }

    /// Fold approach summaries up into one per signal.
    ///
    /// The inventory is driven one junction at a time, and read the same way:
    /// "what shape is this intersection in" is four separate questions when the
    /// only unit is the approach. This is that roll-up — the legs stay whole
    /// inside it, so nothing is lost, and the counts that matter at a glance are
    /// pulled out.
    /// - Parameter scheme: supplies the `TagRole` behind `problemLegs`. Which
    ///   tags mean trouble is a property of the active scheme, not a fixed list,
    ///   for the same reason `summaries(intersections:observations:)` takes one.
    public static func signals(
        from summaries: [ApproachSummary], scheme: TagScheme = TagSchemes.defaultSightDistance
    ) -> [SignalSummary] {
        // Grouped by signal id rather than by street names: two junctions can
        // share a pair of street names in a big enough city, and the id is what
        // every key, observation and export already agrees on.
        var order: [String] = []
        var grouped: [String: [ApproachSummary]] = [:]
        for summary in summaries {
            let id = summary.key.signalID
            if grouped[id] == nil { order.append(id) }
            grouped[id, default: []].append(summary)
        }

        return order.compactMap { id in
            guard let approaches = grouped[id], let first = approaches.first else { return nil }
            let legs = approaches.sorted { $0.legIndex.rawValue < $1.legIndex.rawValue }

            return SignalSummary(
                signalID: id,
                signalNumber: first.signalNumber,
                streetNames: first.streetNames,
                center: first.center,
                approaches: legs,
                problemLegs: legs
                    .filter { scheme.role(of: $0.latestStatus) == .problem }
                    .map(\.legIndex),
                uncheckedLegs: legs.filter { !$0.isObserved }.map(\.legIndex),
                undrivenLegs: legs.filter { !$0.isDriven }.map(\.legIndex),
                lastObservedAt: legs.compactMap(\.lastObservedAt).max(),
                observationCount: legs.reduce(0) { $0 + $1.observationCount },
                lastDrivenAt: legs.compactMap(\.lastDrivenAt).max()
            )
        }
    }

    /// The primary dictionary key for an approach.
    ///
    /// Agency id when there is one, signal+leg otherwise — the same precedence
    /// `ApproachKey.matches` uses.
    public static func indexKey(_ key: ApproachKey) -> String {
        indexKeys(key)[0]
    }

    /// Every form this key can be filed or found under, most specific first.
    ///
    /// Using only the preferred form is not enough. `matches` deliberately
    /// falls back to signal and leg when either side lacks an agency id, so a
    /// single-key index can miss pairs that `matches` would call equal — which
    /// is exactly what happens to observations recorded before approach ids
    /// were carried on sightings. Filing and looking up under both forms keeps
    /// the index and the comparison in agreement.
    public static func indexKeys(_ key: ApproachKey) -> [String] {
        let bySignal = "sig:\(key.signalID)#\(key.leg)"
        guard let approachID = key.approachID, !approachID.isEmpty else {
            return [bySignal]
        }
        return ["aid:\(approachID)", bySignal]
    }
}

// MARK: - Ordering

public enum ApproachSort: String, CaseIterable, Sendable {
    case priority
    case lastObserved
    case obstructionRate
    case name

    public var title: String {
        switch self {
        case .priority: "Priority"
        case .lastObserved: "Last checked"
        case .obstructionRate: "Obstruction rate"
        case .name: "Name"
        }
    }
}

/// How the per-signal inventory list is ordered.
///
/// No priority case. Ranking one junction above another is a judgement the app
/// no longer shows, and a sort option is a place it would leak back in.
public enum SignalSort: String, CaseIterable, Sendable {
    case lastChecked
    case streets
    case signalNumber

    public var title: String {
        switch self {
        case .lastChecked: "Last checked"
        case .streets: "Street"
        case .signalNumber: "Signal #"
        }
    }
}

public extension Array where Element == SignalSummary {

    /// Sorted, with the same deterministic tiebreak the approach ordering uses:
    /// a great many signals are never-checked and score identically, so without
    /// one the list reshuffles between launches.
    func sorted(by sort: SignalSort) -> [SignalSummary] {
        sorted { a, b in
            switch sort {
            case .lastChecked:
                // Never checked sorts first: it is the biggest gap.
                switch (a.lastObservedAt, b.lastObservedAt) {
                case (nil, .some): return true
                case (.some, nil): return false
                case let (.some(x), .some(y)) where x != y: return x < y
                default: break
                }
            case .streets:
                if a.streetsDescription != b.streetsDescription {
                    return a.streetsDescription
                        .localizedCaseInsensitiveCompare(b.streetsDescription) == .orderedAscending
                }
            case .signalNumber:
                break
            }
            return a.signalNumber < b.signalNumber
        }
    }
}

public extension Array where Element == ApproachSummary {

    /// Sorted, with a deterministic tiebreak so the order never shuffles between
    /// launches. With speed and history as the only priority inputs, a great
    /// many never-observed approaches score identically, which makes the
    /// tiebreak load-bearing rather than cosmetic.
    func sorted(by sort: ApproachSort) -> [ApproachSummary] {
        func tiebreak(_ a: ApproachSummary, _ b: ApproachSummary) -> Bool {
            if a.sightDistanceFeet != b.sightDistanceFeet {
                return a.sightDistanceFeet > b.sightDistanceFeet
            }
            if a.signalNumber != b.signalNumber { return a.signalNumber < b.signalNumber }
            return a.legIndex.rawValue < b.legIndex.rawValue
        }

        return sorted { a, b in
            switch sort {
            case .priority:
                if a.priority.total != b.priority.total {
                    return a.priority.total > b.priority.total
                }
            case .lastObserved:
                // Never checked sorts first: it is the biggest gap.
                switch (a.lastObservedAt, b.lastObservedAt) {
                case (nil, .some): return true
                case (.some, nil): return false
                case let (.some(x), .some(y)) where x != y: return x < y
                default: break
                }
            case .obstructionRate:
                let x = a.obstructionRate ?? -1
                let y = b.obstructionRate ?? -1
                if x != y { return x > y }
            case .name:
                let x = a.streetsDescription, y = b.streetsDescription
                if x != y { return x.localizedCaseInsensitiveCompare(y) == .orderedAscending }
            }
            return tiebreak(a, b)
        }
    }
}
