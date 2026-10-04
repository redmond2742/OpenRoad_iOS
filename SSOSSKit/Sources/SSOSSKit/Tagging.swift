//
//  Tagging.swift
//  SSOSSKit
//
//  What a person is allowed to say about a photo, and how they say it.
//
//  This replaces a closed `clear / obstructed / unknown` enum, which was fine
//  while the app only photographed signal sight lines and wrong the moment it
//  also photographed road surface and roadside assets. Someone inspecting
//  striping wants Faded / Missing / Good; nobody inspecting a sign wants
//  "Obstructed".
//
//  Two things make user-defined tags safe to persist:
//
//  A tag's `id` is what lands in `Observation.status`, and it is frozen at
//  creation. Labels, symbols and colours are presentation and can be edited
//  freely — renaming "Obstructed" to "Blocked" retro-labels every observation
//  ever made without touching a byte on disk.
//
//  A tag's `role` is what the priority model reads. `ApproachInventory` counts
//  observations whose tag is `.problem`, not observations whose tag is spelled
//  "obstructed", so a custom taxonomy still ranks. This is also why tags are
//  retired rather than deleted: a deleted tag would take its role with it and
//  silently move every score that depended on it.
//

import Foundation

// MARK: - Tag identity

/// The persisted form of a tag: a bare string, wrapped for type safety.
///
/// Deliberately not `typealias TagID = String`. As a distinct type it can carry
/// the three legacy names as static members, which is what lets every existing
/// call site and test keep reading `.obstructed` unchanged, and what keeps the
/// map-pin cache keys built from `rawValue` correct without edits.
///
/// Encodes as a single string rather than an object, so `"status": "obstructed"`
/// in an `observations.json` written by an older build decodes — and re-encodes —
/// untouched. There is no migration because the default tag ids *are* the old
/// `ApproachStatus` raw values.
public struct TagID: Hashable, Codable, Sendable, RawRepresentable,
                     ExpressibleByStringLiteral, CustomStringConvertible {
    public var rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var description: String { rawValue }

    /// The three legacy statuses, kept as the default sight-distance tag ids.
    public static let clear: TagID = "clear"
    public static let obstructed: TagID = "obstructed"
    public static let unknown: TagID = "unknown"

    /// Characters allowed in an id, so it stays safe in a file name, a JSON key
    /// and a map-pin cache key.
    static let allowed = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"
    )

    var isWellFormed: Bool {
        !rawValue.isEmpty && CharacterSet(charactersIn: rawValue).isSubset(of: Self.allowed)
    }

    /// A frozen id derived from the label a tag was created with.
    ///
    /// Only ever called once per tag. Editing a label afterwards must not
    /// re-slug, or the tag would orphan its own history.
    public static func slug(from label: String, avoiding taken: Set<String> = []) -> TagID {
        let lowered = label.lowercased()
        var out = ""
        var lastWasSeparator = false
        for scalar in lowered.unicodeScalars {
            if CharacterSet(charactersIn: String(scalar)).isSubset(of: allowed), scalar != "-" {
                out.unicodeScalars.append(scalar)
                lastWasSeparator = false
            } else if !out.isEmpty, !lastWasSeparator {
                out.append("-")
                lastWasSeparator = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        if out.isEmpty { out = "tag" }

        guard taken.contains(out) else { return TagID(out) }
        var suffix = 2
        while taken.contains("\(out)-\(suffix)") { suffix += 1 }
        return TagID("\(out)-\(suffix)")
    }
}

// MARK: - Semantics

/// What a tag *means* to anything that counts observations.
///
/// The priority model needs to know which answers are bad news without knowing
/// what the user called them. `indeterminate` is a real third answer, not a
/// missing one: "couldn't tell" and "it's a speed hump, not a defect" are both
/// legitimate findings that should not read as problems.
public enum TagRole: String, Codable, CaseIterable, Sendable {
    case ok
    case problem
    case indeterminate

    public var title: String {
        switch self {
        case .ok: "Fine"
        case .problem: "Problem"
        case .indeterminate: "Inconclusive"
        }
    }

    /// What choosing this role does, for the editor to show inline.
    public var explanation: String {
        switch self {
        case .ok: "Counts as a clean check. Does not raise priority."
        case .problem: "Counts against the approach and raises its priority."
        case .indeterminate: "Recorded, but counts neither way."
        }
    }
}

/// A named palette, because `SSOSSKit` has no SwiftUI and should not gain it.
///
/// The first three map onto the `statusClear` / `statusObstructed` /
/// `statusUnknown` constants the app already defines, so the default schemes
/// render in exactly the colours they render in today.
public enum TagColor: String, Codable, CaseIterable, Sendable {
    case green
    case red
    case amber
    case grey
    case blue
    case purple
    case teal
    case orange

    public var title: String {
        switch self {
        case .green: "Green"
        case .red: "Red"
        case .amber: "Amber"
        case .grey: "Grey"
        case .blue: "Blue"
        case .purple: "Purple"
        case .teal: "Teal"
        case .orange: "Orange"
        }
    }
}

/// Which pass produced a photo, and therefore which scheme judges it.
///
/// Already existed informally, three times over: the `images/`, `pavement/` and
/// `assets/` directories, `SightingImage.isAsset`, and a private enum in the
/// runs map. This is that idea made explicit and persisted, because an
/// observation now has to say what it was judging.
public enum PhotoKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case sightDistance
    /// A close-up of a signal head, taken on the same pass as the sight-distance
    /// frame but from much nearer.
    ///
    /// Separate from `sightDistance` because it answers a different question and
    /// therefore wants different words. "Obstructed" is about a sight line; a
    /// photo taken fifty feet from the head is about the hardware — whether it
    /// is aimed, lit, damaged or missing a backplate — and none of the
    /// sight-distance vocabulary fits.
    case signal
    case pavement
    case asset

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .sightDistance: "Sight distance"
        case .signal: "Signal images"
        case .pavement: "Pavement"
        case .asset: "Assets"
        }
    }

    public var symbolName: String {
        switch self {
        case .sightDistance: "eye"
        // Not "trafficlight": there is no such SF Symbol, so every signal
        // heading, banner and pin drew a blank space where its icon should be.
        case .signal: "light.beacon.max"
        case .pavement: "road.lanes"
        case .asset: "signpost.right"
        }
    }

    /// The kind as an adjective, for "3 asset photos". `title` is the plural
    /// noun a settings list wants, which reads wrong in front of another noun.
    public var photoAdjective: String {
        switch self {
        case .sightDistance: "sight distance"
        case .signal: "signal"
        case .pavement: "pavement"
        case .asset: "asset"
        }
    }
}

// MARK: - Tag

public struct Tag: Identifiable, Codable, Hashable, Sendable {
    /// Frozen at creation. This is the value that persists in every
    /// `Observation` made against this tag, so changing it would orphan history.
    public let id: TagID
    public var label: String
    public var symbolName: String
    public var color: TagColor
    public var role: TagRole

    /// Retired tags vanish from pickers but still resolve for display and, more
    /// importantly, still resolve their `role` — so retiring a `.problem` tag
    /// does not quietly re-score every approach that carries it.
    public var isRetired: Bool

    public init(
        id: TagID,
        label: String,
        symbolName: String,
        color: TagColor,
        role: TagRole,
        isRetired: Bool = false
    ) {
        self.id = id
        self.label = label
        self.symbolName = symbolName
        self.color = color
        self.role = role
        self.isRetired = isRetired
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(TagID.self, forKey: .id)
        label = try container.decode(String.self, forKey: .label)
        symbolName = try container.decodeIfPresent(String.self, forKey: .symbolName)
            ?? "circle"
        color = try container.decodeIfPresent(TagColor.self, forKey: .color) ?? .grey
        role = try container.decodeIfPresent(TagRole.self, forKey: .role) ?? .indeterminate
        isRetired = try container.decodeIfPresent(Bool.self, forKey: .isRetired) ?? false
    }
}

// MARK: - Scheme

/// Validation result. Reuses `GTSSIssue.Severity` rather than inventing a third
/// error/warning enum for the same two cases.
public struct TagSchemeIssue: Hashable, Sendable, CustomStringConvertible {
    public var severity: GTSSIssue.Severity
    public var message: String

    public init(_ severity: GTSSIssue.Severity, _ message: String) {
        self.severity = severity
        self.message = message
    }

    public var description: String { "\(severity.rawValue): \(message)" }
}

/// One photo kind's tags, and how the reviewer reaches them.
///
/// Gestures store tag **ids**, not indices into `tags`. Reordering or retiring
/// one tag can therefore never silently rebind a gesture to a different one —
/// which it would, constantly, with indices.
public struct TagScheme: Codable, Hashable, Sendable {
    public var kind: PhotoKind
    public var tags: [Tag]

    /// `nil` means the gesture does nothing: the card springs back and no
    /// observation is written. A deliberate, supported configuration, not an
    /// unset value waiting to be filled in.
    public var swipeRight: TagID?
    public var swipeLeft: TagID?
    public var swipeUp: TagID?
    public var swipeDown: TagID?

    /// Ordered subset of `tags` shown as buttons in the reviewer. The viewer
    /// always shows the full row; this is only about the swipe screen, where
    /// space is scarce and the gestures already cover the common answers.
    public var buttonTagIDs: [TagID]

    /// When off, this kind contributes nothing to the review queue or the tab
    /// badge. The escape valve for someone who collects pavement photos but
    /// does not want to be nagged to judge them.
    public var isEnabled: Bool

    public init(
        kind: PhotoKind,
        tags: [Tag],
        swipeRight: TagID? = nil,
        swipeLeft: TagID? = nil,
        swipeUp: TagID? = nil,
        swipeDown: TagID? = nil,
        buttonTagIDs: [TagID] = [],
        isEnabled: Bool = true
    ) {
        self.kind = kind
        self.tags = tags
        self.swipeRight = swipeRight
        self.swipeLeft = swipeLeft
        self.swipeUp = swipeUp
        self.swipeDown = swipeDown
        self.buttonTagIDs = buttonTagIDs
        self.isEnabled = isEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(PhotoKind.self, forKey: .kind)
        tags = try container.decodeIfPresent([Tag].self, forKey: .tags) ?? []
        swipeRight = try container.decodeIfPresent(TagID.self, forKey: .swipeRight)
        swipeLeft = try container.decodeIfPresent(TagID.self, forKey: .swipeLeft)
        swipeUp = try container.decodeIfPresent(TagID.self, forKey: .swipeUp)
        swipeDown = try container.decodeIfPresent(TagID.self, forKey: .swipeDown)
        buttonTagIDs = try container.decodeIfPresent([TagID].self, forKey: .buttonTagIDs) ?? []
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
    }

    // MARK: Lookup

    /// Resolves retired tags too, on purpose: an observation made against a tag
    /// that has since been retired must still display and still report its role.
    public func tag(for id: TagID?) -> Tag? {
        guard let id else { return nil }
        return tags.first { $0.id == id }
    }

    /// An id this scheme has never heard of counts neither way. That happens to
    /// an observation whose tag was hard-deleted by an older build, or to a
    /// scheme edited on another device.
    public func role(of id: TagID?) -> TagRole {
        tag(for: id)?.role ?? .indeterminate
    }

    /// The tags a person can pick right now.
    public var activeTags: [Tag] { tags.filter { !$0.isRetired } }

    /// The tag that means "nothing wrong here", for a finding recorded without a
    /// photograph to swipe at.
    ///
    /// Prefers the default `clear` id so the common case lands on the tag a
    /// person expects, but falls back to whatever this scheme's first `.ok` tag
    /// is — a taxonomy that renamed or replaced "Clear" should still be able to
    /// say an obstruction was cleared. Nil when the scheme has no `.ok` tag at
    /// all, which is a legitimate configuration and simply means the action
    /// cannot be offered.
    public var clearedTag: Tag? {
        if let tag = tag(for: .clear), !tag.isRetired, tag.role == .ok { return tag }
        return activeTags.first { $0.role == .ok }
    }

    /// Buttons in their configured order, skipping any that no longer resolve.
    public var buttonTags: [Tag] { buttonTagIDs.compactMap { tag(for: $0) } }

    /// The label to use for the problem count in priority reasons — "Obstructed
    /// every time" reads wrong for someone whose problem tag is "Damaged".
    public var problemLabel: String? {
        tags.first { $0.role == .problem }?.label
    }

    public var gestureBindings: [TagID?] { [swipeRight, swipeLeft, swipeUp, swipeDown] }

    /// Whether any gesture or button can write an observation at all.
    public var canCommit: Bool {
        !buttonTags.isEmpty || gestureBindings.contains { $0 != nil }
    }

    // MARK: Validation

    /// Errors block saving; warnings are shown and do not.
    ///
    /// The line between them: an error means the scheme cannot function or would
    /// lose data. A warning means it will work but will surprise someone — and a
    /// purely descriptive taxonomy with no `.problem` tag is a legitimate thing
    /// to want, so it warns rather than refuses.
    public func validate() -> [TagSchemeIssue] {
        var issues: [TagSchemeIssue] = []

        if tags.isEmpty {
            issues.append(TagSchemeIssue(.error, "Add at least one tag."))
        }

        var seen: Set<TagID> = []
        for tag in tags {
            if !tag.id.isWellFormed {
                issues.append(TagSchemeIssue(.error, "“\(tag.id)” is not a usable tag id."))
            }
            if !seen.insert(tag.id).inserted {
                issues.append(TagSchemeIssue(.error, "Two tags share the id “\(tag.id)”."))
            }
            if tag.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                issues.append(TagSchemeIssue(.error, "A tag has no name."))
            }
        }

        // A binding to a missing or retired tag is an error rather than a
        // warning: the gesture would look bound in the editor and do nothing in
        // the reviewer, which is the worst of both.
        for (binding, name) in zip(
            gestureBindings, ["Swipe right", "Swipe left", "Swipe up", "Swipe down"]
        ) {
            guard let binding else { continue }
            guard let tag = tag(for: binding) else {
                issues.append(TagSchemeIssue(.error, "\(name) is bound to a tag that no longer exists."))
                continue
            }
            if tag.isRetired {
                issues.append(TagSchemeIssue(.error, "\(name) is bound to “\(tag.label)”, which is retired."))
            }
        }

        for id in buttonTagIDs {
            guard let tag = tag(for: id) else {
                issues.append(TagSchemeIssue(.error, "A button is bound to a tag that no longer exists."))
                continue
            }
            if tag.isRetired {
                issues.append(TagSchemeIssue(.error, "“\(tag.label)” is retired and cannot be a button."))
            }
        }

        if !canCommit {
            issues.append(
                TagSchemeIssue(.error, "Nothing can be tagged: no gesture is bound and no buttons are shown.")
            )
        }

        // See the header — with no problem tag, the history term of the priority
        // score falls as observations accumulate, so checking an approach more
        // often would lower its rank.
        if kind == .sightDistance, !activeTags.contains(where: { $0.role == .problem }) {
            issues.append(
                TagSchemeIssue(.warning, "No tag is marked as a problem, so nothing will raise an approach's priority.")
            )
        }

        if let right = swipeRight, right == swipeLeft {
            issues.append(TagSchemeIssue(.warning, "Both swipe directions apply the same tag."))
        }

        let reachable = Set(buttonTagIDs).union(gestureBindings.compactMap { $0 })
        for tag in activeTags where !reachable.contains(tag.id) {
            issues.append(
                TagSchemeIssue(.warning, "“\(tag.label)” has no gesture or button, so it is only reachable from the photo viewer.")
            )
        }

        return issues
    }

    public var errors: [TagSchemeIssue] { validate().filter { $0.severity == .error } }
    public var isValid: Bool { errors.isEmpty }
}

// MARK: - The three schemes

/// One scheme per photo kind.
///
/// Three named members rather than `[PhotoKind: TagScheme]` so each can be
/// defaulted independently when an older settings payload is missing it — the
/// same discipline `AppSettings` follows, and for the same reason: one added
/// field should never fail the whole decode.
public struct TagSchemes: Codable, Hashable, Sendable {
    public var sightDistance: TagScheme
    public var signal: TagScheme
    public var pavement: TagScheme
    public var asset: TagScheme

    public init(
        sightDistance: TagScheme,
        signal: TagScheme,
        pavement: TagScheme,
        asset: TagScheme
    ) {
        self.sightDistance = sightDistance
        self.signal = signal
        self.pavement = pavement
        self.asset = asset
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sightDistance = try container.decodeIfPresent(TagScheme.self, forKey: .sightDistance)
            ?? Self.defaultSightDistance
        signal = try container.decodeIfPresent(TagScheme.self, forKey: .signal)
            ?? Self.defaultSignal
        pavement = try container.decodeIfPresent(TagScheme.self, forKey: .pavement)
            ?? Self.defaultPavement
        asset = try container.decodeIfPresent(TagScheme.self, forKey: .asset)
            ?? Self.defaultAsset
    }

    public subscript(kind: PhotoKind) -> TagScheme {
        get {
            switch kind {
            case .sightDistance: sightDistance
            case .signal: signal
            case .pavement: pavement
            case .asset: asset
            }
        }
        set {
            switch kind {
            case .sightDistance: sightDistance = newValue
            case .signal: signal = newValue
            case .pavement: pavement = newValue
            case .asset: asset = newValue
            }
        }
    }

    public var all: [TagScheme] { [sightDistance, signal, pavement, asset] }

    public static let `default` = TagSchemes(
        sightDistance: defaultSightDistance,
        signal: defaultSignal,
        pavement: defaultPavement,
        asset: defaultAsset
    )

    /// About the hardware, not the sight line.
    ///
    /// A starting point rather than a prescription — the whole scheme is
    /// editable, and an agency checking backplates wants different words from
    /// one checking LED failures.
    public static let defaultSignal = TagScheme(
        kind: .signal,
        tags: [
            Tag(id: "good", label: "Good", symbolName: "checkmark.circle.fill",
                color: .green, role: .ok),
            Tag(id: "misaimed", label: "Misaimed", symbolName: "arrow.triangle.turn.up.right.diamond",
                color: .amber, role: .problem),
            Tag(id: "damaged", label: "Damaged", symbolName: "exclamationmark.triangle.fill",
                color: .red, role: .problem),
            Tag(id: "lamp-out", label: "Lamp out", symbolName: "lightbulb.slash",
                color: .red, role: .problem),
            Tag(id: "cannot-tell", label: "Can't tell", symbolName: "questionmark.circle.fill",
                color: .grey, role: .indeterminate)
        ],
        swipeRight: "good",
        swipeLeft: "damaged",
        buttonTagIDs: ["good", "misaimed", "damaged", "lamp-out", "cannot-tell"]
    )

    /// Reproduces the old `ApproachStatus` exactly: same ids, same labels, same
    /// symbols, same swipe directions, and the button row in the same
    /// obstructed / unknown / clear order the reviewer used. Anything else here
    /// would show up as a behaviour change on upgrade.
    public static let defaultSightDistance = TagScheme(
        kind: .sightDistance,
        tags: [
            Tag(id: .clear, label: "Clear", symbolName: "checkmark.circle.fill",
                color: .green, role: .ok),
            Tag(id: .obstructed, label: "Obstructed", symbolName: "eye.slash.fill",
                color: .red, role: .problem),
            Tag(id: .unknown, label: "Unknown", symbolName: "questionmark.circle.fill",
                color: .grey, role: .indeterminate)
        ],
        swipeRight: .clear,
        swipeLeft: .obstructed,
        buttonTagIDs: [.obstructed, .unknown, .clear]
    )

    /// The human answer to the automatic score, not a replacement for it.
    ///
    /// The pavement gallery already tells the user that speed humps and level
    /// crossings score as severe every time. `featureNotDefect` is that
    /// footnote turned into something they can actually record.
    public static let defaultPavement = TagScheme(
        kind: .pavement,
        tags: [
            Tag(id: "confirmed", label: "Confirmed rough", symbolName: "checkmark.seal.fill",
                color: .red, role: .problem),
            Tag(id: "feature-not-defect", label: "Speed hump / crossing",
                symbolName: "arrow.up.and.down.circle", color: .grey, role: .indeterminate),
            Tag(id: "not-rough", label: "Not actually rough", symbolName: "hand.thumbsdown",
                color: .green, role: .ok)
        ],
        swipeRight: "confirmed",
        swipeLeft: "feature-not-defect",
        buttonTagIDs: ["confirmed", "feature-not-defect", "not-rough"]
    )

    /// Present / Damaged is what the code already said assets needed, in a
    /// comment, while offering Clear / Obstructed instead.
    public static let defaultAsset = TagScheme(
        kind: .asset,
        tags: [
            Tag(id: "present", label: "Present", symbolName: "checkmark.circle.fill",
                color: .green, role: .ok),
            Tag(id: "damaged", label: "Damaged", symbolName: "exclamationmark.triangle.fill",
                color: .red, role: .problem),
            Tag(id: "missing", label: "Missing", symbolName: "xmark.circle.fill",
                color: .red, role: .problem),
            Tag(id: "obscured", label: "Obscured", symbolName: "eye.slash.fill",
                color: .amber, role: .problem)
        ],
        swipeRight: "present",
        swipeLeft: "damaged",
        buttonTagIDs: ["present", "damaged", "missing", "obscured"]
    )
}
