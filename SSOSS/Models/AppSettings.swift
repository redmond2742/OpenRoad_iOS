//
//  AppSettings.swift
//  SSOSS
//

import Foundation
import SSOSSKit

/// When a recording turns into sight-distance images.
enum ProcessingMode: String, CaseIterable, Identifiable, Codable {
    case automatic
    case manual

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .manual: "Manual"
        }
    }

    var explanation: String {
        switch self {
        case .automatic: "Process as soon as a recording stops."
        case .manual: "Process from the Library when you choose to."
        }
    }
}

/// Capture resolution. Higher is better for reading a signal head at distance,
/// at the cost of storage.
/// What fills the Record screen behind the controls.
///
/// The camera, the time space diagram, or the map — any of the three can be
/// the thing you are looking at, with the other two available as floating
/// windows. The capture session runs regardless of which is on top: recording
/// does not depend on the preview being visible.
enum RecordSurface: String, CaseIterable, Identifiable, Codable {
    case camera
    case diagram
    case map

    var id: String { rawValue }

    var title: String {
        switch self {
        case .camera: "Camera"
        case .diagram: "Time-space diagram"
        case .map: "Map"
        }
    }

    var symbolName: String {
        switch self {
        case .camera: "camera"
        case .diagram: "chart.xyaxis.line"
        case .map: "map"
        }
    }
}

enum CaptureQuality: String, CaseIterable, Identifiable, Codable {
    case hd1080
    case uhd4k

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hd1080: "1080p"
        case .uhd4k: "4K"
        }
    }

    var detail: String {
        switch self {
        case .hd1080: "Smaller files. Enough for most signal checks."
        case .uhd4k: "Sharpest detail at distance. About four times the storage."
        }
    }

    /// The long and short edge of the frame, in pixels.
    var dimensions: (long: Int, short: Int) {
        switch self {
        case .hd1080: (1920, 1080)
        case .uhd4k: (3840, 2160)
        }
    }

    /// Written the way the file will actually be, which depends on how the
    /// phone is held: the same preset gives 3840 × 2160 in a landscape cradle
    /// and 2160 × 3840 in a portrait one.
    func dimensionText(landscape: Bool) -> String {
        let size = dimensions
        return landscape
            ? "\(size.long) × \(size.short)"
            : "\(size.short) × \(size.long)"
    }
}

enum CaptureFrameRate: Int, CaseIterable, Identifiable, Codable {
    case fps30 = 30
    case fps60 = 60

    var id: Int { rawValue }
    var title: String { "\(rawValue) fps" }

    var detail: String {
        switch self {
        case .fps30: "Half the storage."
        case .fps60: "Lands closer to the exact sight-distance moment."
        }
    }
}

/// How readily a stretch of road counts as rough.
enum PavementSensitivity: String, CaseIterable, Identifiable, Codable {
    case low, normal, high

    var id: String { rawValue }

    var title: String {
        switch self {
        case .low: "Low"
        case .normal: "Normal"
        case .high: "High"
        }
    }

    /// Multiplier on the detection threshold. Higher sensitivity means a lower
    /// bar, so the multiplier runs the other way.
    var thresholdMultiplier: Double {
        switch self {
        case .low: 1.6
        case .normal: 1.0
        case .high: 0.65
        }
    }

    var detail: String {
        switch self {
        case .low: "Only badly broken pavement."
        case .normal: "Stretches a driver would notice."
        case .high: "More flagged, including minor unevenness."
        }
    }
}

/// How readily a stop or a launch counts as harsh.
enum DrivingEventSensitivity: String, CaseIterable, Identifiable, Codable {
    case low, normal, high

    var id: String { rawValue }

    var title: String {
        switch self {
        case .low: "Low"
        case .normal: "Normal"
        case .high: "High"
        }
    }

    /// Multiplier on the detection thresholds, on the same inverted convention
    /// as `PavementSensitivity`: higher sensitivity, lower bar.
    var thresholdMultiplier: Double {
        switch self {
        case .low: 1.4
        case .normal: 1.0
        case .high: 0.65
        }
    }

    var detail: String {
        switch self {
        case .low: "Only emergency stops and hard launches."
        case .normal: "What a passenger would brace for."
        case .high: "More flagged, including firm everyday braking."
        }
    }
}

struct AppSettings: Codable, Equatable {
    var processingMode: ProcessingMode = .automatic
    var captureQuality: CaptureQuality = .hd1080
    var frameRate: CaptureFrameRate = .fps60

    /// Draw the date and time into each drive's video once recording stops.
    ///
    /// Not drawn live: the camera keeps writing the clean, fragmented movie
    /// that survives a phone dying mid-drive, and the stamp is added
    /// afterwards by re-encoding it (`TimestampBurner`). Off by default — the
    /// pass takes minutes per drive, and processing waits for it.
    var timestampVideo: Bool = false
    /// A top corner by default, because the labels on extracted photos run
    /// along the bottom.
    var timestampCorner: TimestampCorner = .topLeft
    var timestampSize: TimestampSize = .small
    /// Whether the automatic pass overwrites the drive's video or writes a
    /// stamped copy beside it. Overwriting keeps storage where it was; a copy
    /// keeps the untouched original, at roughly double the video storage.
    var timestampReplacesOriginal: Bool = true

    var timestampStyle: VideoTimestampStyle {
        VideoTimestampStyle(corner: timestampCorner, size: timestampSize)
    }

    /// A pass to run with today's settings, in the phone's current time zone.
    func timestampJob(replacingOriginal: Bool) -> VideoTimestampJob {
        VideoTimestampJob(
            style: timestampStyle,
            timeZoneIdentifier: TimeZone.current.identifier,
            replacesOriginal: replacingOriginal
        )
    }

    /// Whether a drive films anything at all.
    ///
    /// Off is GPS only: the track, the marks and the time space diagram, with
    /// the camera neither previewed nor started — so no preview is drawn, no
    /// camera permission is asked for, and no `video.mov` is written. Checking
    /// signal coordination needs none of it; the trace against the bands is
    /// the whole answer, and an hour of 4K to delete afterwards is most of
    /// what a drive costs.
    ///
    /// Set from the Record screen rather than from Settings, for the reason
    /// `showRecordMap` gives below: it is decided at the kerb, one drive at a
    /// time. On by default, because the sight-distance work the app is named
    /// for cannot happen without frames.
    var recordsVideo: Bool = true

    /// Whether a drive keeps its GPS track.
    ///
    /// Off leaves a drive with footage and nothing else — a dashcam run. It
    /// does not stop the location updates themselves: those are what keep the
    /// app alive behind a locked screen, and they feed the speed and distance
    /// readouts either way. It decides only whether `track.gpx` is written.
    ///
    /// On by default, and the more consequential of the two switches: the
    /// track is what every later pass is built on, so a drive without one can
    /// never be processed, however good its video.
    var recordsTrack: Bool = true

    /// Float a small map over the camera preview showing where you are and the
    /// signals around you, whether or not guidance is running.
    ///
    /// Also governs the route card while an assignment is being driven: the
    /// Record screen's map button is one switch for every map over the preview,
    /// because wanting the picture clear is a single decision.
    ///
    /// Set only from that button. It has no row in Settings — the moment a map
    /// is in the way is the moment both hands are on the wheel, so the switch
    /// belongs on the screen it affects and nowhere else.
    ///
    /// Off by default: it covers part of the preview, and someone driving a
    /// route they know does not need it. Both are drawn on screen only and
    /// never touch the recorded file.
    var showRecordMap: Bool = false

    /// Sample the accelerometer while recording, to find rough pavement.
    var recordMotion: Bool = false
    var pavementSensitivity: PavementSensitivity = .normal
    /// How far short of the rough patch the photo is taken from.
    var pavementLookAheadFeet: Double = 75

    /// Read the signal head from the camera while driving, and log what it
    /// showed against the GTSS phase it belongs to.
    ///
    /// Off by default. It is a second tap on the camera and a file that grows
    /// per junction, and it is only meaningful with a feed that carries
    /// `phases.txt` — so it is asked for rather than assumed.
    var watchSignalState: Bool = false
    /// Chime on red-to-green and green-to-yellow.
    var signalStateSound: Bool = false

    /// Tap the preview while recording to log where you are and which way you
    /// are pointing.
    ///
    /// Off by default: with it on, every touch on the picture writes a row, and
    /// somebody who wanted to adjust the map would be surprised to find they had
    /// marked a lamp post.
    var photoTap: Bool = false

    /// Watch for harsh braking and harsh acceleration, and cut a clip of each.
    ///
    /// Reads the same accelerometer trace `recordMotion` collects, so it can
    /// only find anything on a drive that recorded one.
    var detectDrivingEvents: Bool = false
    var drivingEventSensitivity: DrivingEventSensitivity = .normal

    /// Draw the intersection, approach and sight distance onto each image.
    var labelImages: Bool = true
    /// Write the vehicle's position into each image's EXIF.
    var writeGPSExif: Bool = true

    /// What a person may say about each kind of photo, and which gesture says it.
    ///
    /// Lives here rather than in its own store because it is configuration, it is
    /// small, and `AppState.settings` already persists on every mutation. The
    /// defaults reproduce the old fixed Clear/Obstructed/Unknown behaviour
    /// exactly, so an existing install notices nothing until it is edited.
    var tagSchemes: TagSchemes = .default

    /// How large the Record screen's signal map is drawn, as a multiple of its
    /// default size.
    ///
    /// Set by pinching the map itself rather than by a control in here: the
    /// moment the size is wrong is the moment it is on the windscreen, and the
    /// size that suits one mount and one pair of eyes suits no other. Persisted
    /// because a size chosen once should not have to be chosen again.
    var recordMapScale: Double = 1

    /// Sizes of the floating panels on the time space diagram, kept so a panel
    /// sized once stays that size across launches.
    var corridorVideoScale: Double = 1
    var corridorMapScale: Double = 1

    /// What the Record screen shows full-bleed. The other two surfaces are
    /// available as windows over it.
    var recordSurface: RecordSurface = .camera
    /// Whether the time space diagram is drawn as a window on the Record
    /// screen. Off by default: it is worth nothing until a corridor exists.
    var recordShowsDiagram: Bool = false
    /// Whether the camera is drawn as a window when it is not the main view.
    /// On by default, because losing sight of what is being filmed while
    /// filming it is the one thing nobody wants.
    var recordShowsCamera: Bool = true
    var recordDiagramScale: Double = 1
    var recordCameraScale: Double = 1

    /// Seconds across the live diagram, set by pinching it.
    ///
    /// Four minutes by default: long enough to hold two or three signals'
    /// worth of cycle at a typical corridor spacing, short enough that the
    /// trace's slope still reads as speed.
    var recordDiagramSpanSeconds: Double = 240

    /// Which layers the Map draws. Persisted so the choice survives a relaunch.
    var mapLayers: Set<MapLayer> = MapLayer.defaultEnabled

    /// Which build's defaults `mapLayers` was last reconciled against.
    ///
    /// A saved set cannot grow a layer that did not exist when it was written,
    /// so adding one to `MapLayer` leaves every existing install with it
    /// switched off and no reason to suspect there is anything to switch on. A
    /// stored version says which additions this file has already been offered,
    /// which is the one thing "is this layer missing on purpose?" cannot be
    /// answered without.
    var mapLayersVersion: Int = Self.currentMapLayersVersion

    /// Bump this, and add a case to `reconcileMapLayers`, whenever a layer that
    /// should be on by default is added to `MapLayer`.
    static let currentMapLayersVersion = 1

    /// Extra distances, in feet, to photograph each signal approach from.
    ///
    /// The sight-distance frame is taken hundreds of feet back — far enough that
    /// the signal head is a few pixels and nothing about its condition can be
    /// read. These are the same approach on the same pass, closer.
    ///
    /// Empty by default: extra frames are extra storage and extra review, and
    /// should be asked for.
    var extraSignalDistancesFeet: Set<Double> = []

    static let signalDistanceChoices: [Double] = [0, 50, 75, 100, 150]

    /// How far back along the route, in feet, a Photo-Tap photo is cut from.
    ///
    /// A tap is made beside the thing, or just short of it, so the frame from
    /// that instant has it at the edge of the picture or already out of it.
    /// 150 ft back matches what a tap file imported as an asset list was
    /// always photographed from, so switching to the direct route changes no
    /// picture anybody is used to.
    var tapPhotoDistanceFeet: Double = 150

    static let tapDistanceChoices: [Double] = [0, 50, 100, 150, 200, 300]

    /// Who a clearance is attributed to when nobody says otherwise.
    ///
    /// Not a stored setting. The app has no accounts, and the crew that trims a
    /// branch is rarely the person holding the phone, so the field is offered
    /// pre-filled and editable on every clearance rather than remembered — a
    /// remembered name would quietly sign somebody else's work.
    static let defaultClearedBy = "Crew"

    static let storageKey = "SSOSS.settings"

    init() {}

    /// Every field is decoded optionally, falling back to its default.
    ///
    /// The synthesised decoder requires every key to be present, so adding a
    /// single new setting made the whole decode throw — and `load` swallowed
    /// that and handed back a fresh `AppSettings`, silently resetting the
    /// user's capture quality, processing mode and everything else. A settings
    /// file written by any older build has to keep working.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings()

        processingMode = try container.decodeIfPresent(
            ProcessingMode.self, forKey: .processingMode) ?? defaults.processingMode
        captureQuality = try container.decodeIfPresent(
            CaptureQuality.self, forKey: .captureQuality) ?? defaults.captureQuality
        frameRate = try container.decodeIfPresent(
            CaptureFrameRate.self, forKey: .frameRate) ?? defaults.frameRate
        recordsVideo = try container.decodeIfPresent(
            Bool.self, forKey: .recordsVideo) ?? defaults.recordsVideo
        recordsTrack = try container.decodeIfPresent(
            Bool.self, forKey: .recordsTrack) ?? defaults.recordsTrack
        showRecordMap = try container.decodeIfPresent(
            Bool.self, forKey: .showRecordMap) ?? defaults.showRecordMap
        recordMotion = try container.decodeIfPresent(
            Bool.self, forKey: .recordMotion) ?? defaults.recordMotion
        pavementSensitivity = try container.decodeIfPresent(
            PavementSensitivity.self, forKey: .pavementSensitivity)
            ?? defaults.pavementSensitivity
        pavementLookAheadFeet = try container.decodeIfPresent(
            Double.self, forKey: .pavementLookAheadFeet) ?? defaults.pavementLookAheadFeet
        watchSignalState = try container.decodeIfPresent(
            Bool.self, forKey: .watchSignalState) ?? defaults.watchSignalState
        signalStateSound = try container.decodeIfPresent(
            Bool.self, forKey: .signalStateSound) ?? defaults.signalStateSound
        photoTap = try container.decodeIfPresent(
            Bool.self, forKey: .photoTap) ?? defaults.photoTap
        detectDrivingEvents = try container.decodeIfPresent(
            Bool.self, forKey: .detectDrivingEvents) ?? defaults.detectDrivingEvents
        drivingEventSensitivity = try container.decodeIfPresent(
            DrivingEventSensitivity.self, forKey: .drivingEventSensitivity)
            ?? defaults.drivingEventSensitivity
        labelImages = try container.decodeIfPresent(
            Bool.self, forKey: .labelImages) ?? defaults.labelImages
        writeGPSExif = try container.decodeIfPresent(
            Bool.self, forKey: .writeGPSExif) ?? defaults.writeGPSExif
        tagSchemes = try container.decodeIfPresent(
            TagSchemes.self, forKey: .tagSchemes) ?? defaults.tagSchemes
        mapLayers = try container.decodeIfPresent(
            Set<MapLayer>.self, forKey: .mapLayers) ?? defaults.mapLayers
        // Absent on anything written before the version existed, which is
        // exactly the case that needs reconciling.
        mapLayersVersion = try container.decodeIfPresent(
            Int.self, forKey: .mapLayersVersion) ?? 0
        Self.reconcileMapLayers(&mapLayers, from: &mapLayersVersion)
        recordMapScale = try container.decodeIfPresent(
            Double.self, forKey: .recordMapScale) ?? defaults.recordMapScale
        corridorVideoScale = try container.decodeIfPresent(
            Double.self, forKey: .corridorVideoScale) ?? defaults.corridorVideoScale
        corridorMapScale = try container.decodeIfPresent(
            Double.self, forKey: .corridorMapScale) ?? defaults.corridorMapScale
        recordSurface = try container.decodeIfPresent(
            RecordSurface.self, forKey: .recordSurface) ?? defaults.recordSurface
        recordShowsDiagram = try container.decodeIfPresent(
            Bool.self, forKey: .recordShowsDiagram) ?? defaults.recordShowsDiagram
        recordShowsCamera = try container.decodeIfPresent(
            Bool.self, forKey: .recordShowsCamera) ?? defaults.recordShowsCamera
        recordDiagramScale = try container.decodeIfPresent(
            Double.self, forKey: .recordDiagramScale) ?? defaults.recordDiagramScale
        recordCameraScale = try container.decodeIfPresent(
            Double.self, forKey: .recordCameraScale) ?? defaults.recordCameraScale
        recordDiagramSpanSeconds = try container.decodeIfPresent(
            Double.self, forKey: .recordDiagramSpanSeconds)
            ?? defaults.recordDiagramSpanSeconds
        extraSignalDistancesFeet = try container.decodeIfPresent(
            Set<Double>.self, forKey: .extraSignalDistancesFeet)
            ?? defaults.extraSignalDistancesFeet
        tapPhotoDistanceFeet = try container.decodeIfPresent(
            Double.self, forKey: .tapPhotoDistanceFeet) ?? defaults.tapPhotoDistanceFeet
        timestampVideo = try container.decodeIfPresent(
            Bool.self, forKey: .timestampVideo) ?? defaults.timestampVideo
        timestampCorner = try container.decodeIfPresent(
            TimestampCorner.self, forKey: .timestampCorner) ?? defaults.timestampCorner
        timestampSize = try container.decodeIfPresent(
            TimestampSize.self, forKey: .timestampSize) ?? defaults.timestampSize
        timestampReplacesOriginal = try container.decodeIfPresent(
            Bool.self, forKey: .timestampReplacesOriginal)
            ?? defaults.timestampReplacesOriginal
    }

    /// Switch on layers added since this file was written.
    ///
    /// Only ever adds, and only once per addition: a layer the reader has since
    /// turned off stays off, because the version has already moved past it.
    static func reconcileMapLayers(_ layers: inout Set<MapLayer>, from version: inout Int) {
        if version < 1 { layers.insert(.drivingEvents) }
        version = currentMapLayersVersion
    }

    static func load(from defaults: UserDefaults = .standard) -> AppSettings {
        guard let data = defaults.data(forKey: storageKey),
              let settings = try? JSONDecoder().decode(AppSettings.self, from: data)
        else { return AppSettings() }
        return settings
    }

    func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}
