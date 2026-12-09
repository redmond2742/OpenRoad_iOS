//
//  VideoRecordingSettingsView.swift
//  SSOSS
//
//  Everything about how a drive's video is written, on one screen: the
//  capture format, and the date and time stamp added once a drive stops.
//

import SwiftUI
import SSOSSKit

struct VideoRecordingSettingsView: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        Form {
            captureSection
            timestampSection
        }
        .navigationTitle("Video recording")
        .navigationBarTitleDisplayMode(.inline)
        .animation(.default, value: app.settings.timestampVideo)
    }

    // MARK: - Capture

    private var captureSection: some View {
        Section {
            Picker("Resolution", selection: $app.settings.captureQuality) {
                ForEach(CaptureQuality.allCases) { quality in
                    Text(quality.title).tag(quality)
                }
            }
            Text(app.settings.captureQuality.detail)
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("Frame rate", selection: $app.settings.frameRate) {
                ForEach(CaptureFrameRate.allCases) { rate in
                    Text(rate.title).tag(rate)
                }
            }
            Text(app.settings.frameRate.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("Capture")
        } footer: {
            Text("Changes take effect the next time the Record screen opens.")
        }
    }

    // MARK: - Timestamp

    private var timestampSection: some View {
        Section {
            Toggle("Stamp date and time on video", isOn: $app.settings.timestampVideo)

            if app.settings.timestampVideo {
                Picker("Corner", selection: $app.settings.timestampCorner) {
                    ForEach(TimestampCorner.allCases) { corner in
                        Text(corner.title).tag(corner)
                    }
                }
                .pickerStyle(.menu)

                LabeledContent("Size") {
                    Picker("Size", selection: $app.settings.timestampSize) {
                        ForEach(TimestampSize.allCases) { size in
                            Text(size.title).tag(size)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }

                // Capped, or on an iPad a 16:9 frame the width of the form
                // fills most of the screen.
                TimestampPreview(style: app.settings.timestampStyle)
                    .frame(maxWidth: 360)
                    .frame(maxWidth: .infinity)
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))

                Toggle("Replace original video", isOn: $app.settings.timestampReplacesOriginal)
                Text(
                    app.settings.timestampReplacesOriginal
                        ? "One video per drive, with the stamp. The unstamped original can't be restored."
                        : "Each drive keeps its original video and gets a stamped copy beside it, which roughly doubles video storage."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        } header: {
            Text("Timestamp")
        } footer: {
            Text(
                "Added after each drive stops, which takes a few minutes; the drive is "
                    + "processed when it's done. Older drives can be stamped from the "
                    + "Library with these same settings. The time comes from the phone's clock."
            )
        }
    }

    /// One line for the row that leads here, e.g. "1080p · 60 fps · Top left, S".
    static func summary(of settings: AppSettings) -> String {
        let stamp = settings.timestampVideo
            ? "\(settings.timestampCorner.title), \(settings.timestampSize.title)"
            : "No timestamp"
        return "\(settings.captureQuality.title) · \(settings.frameRate.title) · \(stamp)"
    }
}

/// The stamp on a stand-in 1080p frame, at true proportions.
///
/// Drawn at the size it will have in the video rather than enlarged to be
/// legible here, because the point of the preview is to show how little of
/// the frame it takes.
struct TimestampPreview: View {
    let style: VideoTimestampStyle

    private static let reference = CGSize(width: 1920, height: 1080)

    var body: some View {
        GeometryReader { proxy in
            let scale = proxy.size.width / Self.reference.width
            let height = VideoTimestamp.textHeight(for: style.size, canvas: Self.reference) * scale
            let margin = min(Self.reference.width, Self.reference.height)
                * VideoTimestamp.marginFraction * scale

            ZStack(alignment: alignment) {
                frame
                Text(VideoTimestamp.text(for: Date(), timeZone: .current))
                    .font(.system(size: height, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, height * 0.45)
                    .padding(.vertical, height * 0.2)
                    .background(
                        Color.black.opacity(0.55),
                        in: RoundedRectangle(cornerRadius: height * 0.25)
                    )
                    .padding(margin)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "Preview: timestamp in the \(style.corner.title.lowercased()) corner, size \(style.size.title)"
        )
    }

    /// A road under a sky, so the stamp is seen against something like video.
    private var frame: some View {
        ZStack {
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [Color(red: 0.55, green: 0.70, blue: 0.86),
                             Color(red: 0.80, green: 0.86, blue: 0.92)],
                    startPoint: .top, endPoint: .bottom
                )
                Color(red: 0.42, green: 0.55, blue: 0.36)
            }
            GeometryReader { proxy in
                Path { path in
                    let w = proxy.size.width, h = proxy.size.height
                    path.move(to: CGPoint(x: w * 0.44, y: h * 0.5))
                    path.addLine(to: CGPoint(x: w * 0.56, y: h * 0.5))
                    path.addLine(to: CGPoint(x: w * 0.95, y: h))
                    path.addLine(to: CGPoint(x: w * 0.05, y: h))
                    path.closeSubpath()
                }
                .fill(Color(white: 0.35))
            }
        }
    }

    private var alignment: Alignment {
        switch style.corner {
        case .topLeft: .topLeading
        case .topRight: .topTrailing
        case .bottomLeft: .bottomLeading
        case .bottomRight: .bottomTrailing
        }
    }
}
