//
//  TSDPlot.swift
//  SSOSS
//
//  The time space diagram itself: time across, distance up.
//
//  Drawn in a `Canvas` rather than as layered views. A ten-signal corridor over
//  ten minutes on a hundred-second cycle is around 180 rectangles, and in live
//  mode every one of them moves every second, so there is no diffing to be won
//  — immediate mode is simply the right shape for this. The signal labels are
//  real SwiftUI views beside the canvas, because canvas content is not in the
//  accessibility tree.
//

import SwiftUI
import SSOSSKit

struct TSDPlot: View {

    /// One signal's horizontal line and the bands along it.
    struct Row: Identifiable, Equatable {
        let id: String
        let label: String
        let stationFeet: Double
        let bands: [SignalBands.Band]
        /// False when no timing resolved for this signal — the line is still
        /// drawn, because the corridor passes through it either way, but
        /// nothing is asserted about its colour.
        let hasTiming: Bool
        /// True when there are no bands because nothing is being coordinated
        /// here: the pattern is free, or this signal sits this one out.
        ///
        /// Separate from `hasTiming`, which means the timing could not be
        /// worked out. Both leave the line bare, and they are not the same
        /// fact: one is the plan, the other is a hole in it.
        var isFree: Bool = false
    }

    let rows: [Row]
    let runs: [CorridorRun]
    /// Epoch seconds at the left and right edges.
    let window: ClosedRange<TimeInterval>
    let stationSpan: ClosedRange<Double>
    /// Where the video is up to, when something is playing.
    var playhead: TimeInterval?
    /// Set in review mode; nil while driving, where the diagram is read not
    /// touched.
    var onScrub: ((TimeInterval) -> Void)?
    var onTapRow: ((String) -> Void)?
    /// How much width the signal names get. A floating window cannot spare
    /// the full amount and is better off with cramped labels than with no
    /// diagram.
    ///
    /// In phone points; the screen's panel scale is applied here, once, so
    /// no caller has to remember to.
    var gutterWidth: CGFloat = 92
    /// Bands are a fixed thickness, never scaled to the gap between signals: a
    /// band is a duration, not a distance, and scaling it would make a close
    /// pair of signals unreadable while telling you nothing true.
    ///
    /// Fixed relative to the screen, though, not to the phone: seven points
    /// is a band on a phone and a hairline across a 13-inch iPad. The panel
    /// scale rather than the full one, because a band is read for its ends,
    /// and thick bands crowd a close pair of signals together on any screen.
    private var bandHalfHeight: CGFloat { 7 * layout.panelScale }

    @Environment(\.screenLayout) private var layout

    /// The gutter width actually drawn.
    private var scaledGutterWidth: CGFloat { gutterWidth * layout.panelScale }

    var body: some View {
        HStack(spacing: 0) {
            gutter
            plot
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: - Gutter

    private var gutter: some View {
        GeometryReader { proxy in
            let transform = self.transform(size: proxy.size)

            ZStack(alignment: .topLeading) {
                ForEach(rows) { row in
                    Button {
                        onTapRow?(row.id)
                    } label: {
                        HStack(spacing: 3) {
                            if !row.hasTiming, !row.isFree {
                                Image(systemName: "questionmark.circle")
                                    .font(.system(size: 9 * layout.panelScale))
                                    .foregroundStyle(.tertiary)
                            }
                            Text(row.label)
                                .font(layout.isRoomy ? .footnote : .caption2)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .foregroundStyle(row.hasTiming ? .primary : .secondary)
                        }
                        .frame(width: scaledGutterWidth - 6, alignment: .trailing)
                    }
                    .buttonStyle(.plain)
                    .position(
                        x: (scaledGutterWidth - 6) / 2,
                        y: transform.clampedY(ofStation: row.stationFeet)
                    )
                    .accessibilityLabel(accessibilityLabel(for: row))
                }
            }
        }
        .frame(width: scaledGutterWidth)
    }

    private func accessibilityLabel(for row: Row) -> String {
        if row.isFree { return "\(row.label), running free" }
        guard row.hasTiming else { return "\(row.label), no timing loaded" }
        let green = row.bands.filter { $0.indication == .green }.count
        return "\(row.label), \(green) green band\(green == 1 ? "" : "s") in view"
    }

    // MARK: - Plot

    private var plot: some View {
        GeometryReader { proxy in
            let transform = self.transform(size: proxy.size)

            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    draw(in: &context, size: size, transform: transform)
                }
                .accessibilityHidden(true)

                // A SwiftUI view rather than canvas content so it can move
                // smoothly as the video plays without redrawing every band.
                if let playhead, transform.isVisible(time: playhead) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.65))
                        .frame(width: 1.5)
                        .position(x: transform.clampedX(ofTime: playhead),
                                  y: proxy.size.height / 2)
                        .allowsHitTesting(false)
                }

                if let onScrub {
                    Rectangle()
                        .fill(.clear)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { onScrub(transform.time(atX: $0.location.x)) }
                        )
                }
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
    }

    private func transform(size: CGSize) -> TSDTransform {
        TSDTransform(
            timeStart: window.lowerBound,
            timeSpan: window.upperBound - window.lowerBound,
            stationStart: stationSpan.lowerBound,
            stationSpan: max(stationSpan.upperBound - stationSpan.lowerBound, 1),
            width: size.width,
            height: size.height
        )
    }

    // MARK: - Drawing

    private func draw(
        in context: inout GraphicsContext, size: CGSize, transform: TSDTransform
    ) {
        drawTimeGrid(in: &context, size: size, transform: transform)
        drawStationLines(in: &context, size: size, transform: transform)
        drawBands(in: &context, transform: transform)
        drawRuns(in: &context, transform: transform)
    }

    private func drawTimeGrid(
        in context: inout GraphicsContext, size: CGSize, transform: TSDTransform
    ) {
        for tick in transform.timeTicks() {
            let x = transform.x(ofTime: tick)
            var line = Path()
            line.move(to: CGPoint(x: x, y: 0))
            line.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(line, with: .color(.gray.opacity(0.18)), lineWidth: 0.5)
        }
    }

    private func drawStationLines(
        in context: inout GraphicsContext, size: CGSize, transform: TSDTransform
    ) {
        for row in rows {
            let y = transform.y(ofStation: row.stationFeet)
            var line = Path()
            line.move(to: CGPoint(x: 0, y: y))
            line.addLine(to: CGPoint(x: size.width, y: y))
            context.stroke(line, with: .color(.gray.opacity(0.35)), lineWidth: 0.5)
        }
    }

    private func drawBands(in context: inout GraphicsContext, transform: TSDTransform) {
        for row in rows where row.hasTiming {
            let y = transform.y(ofStation: row.stationFeet)

            for band in row.bands {
                guard transform.intersects(from: band.start, to: band.end) else { continue }

                let left = transform.clampedX(ofTime: band.start)
                let right = transform.clampedX(ofTime: band.end)
                guard right > left else { continue }

                let rect = CGRect(
                    x: left, y: y - bandHalfHeight,
                    width: right - left, height: bandHalfHeight * 2
                )
                context.fill(Path(rect), with: .color(Self.colour(band.indication)))

                // Green's leading edge is drawn as a dashed tick because it is
                // the one edge the timing sheet cannot promise: under
                // coordination the force-off is fixed, but green arrives early
                // whenever the side streets gap out. Saying so in the drawing
                // is more honest than a crisp edge that implies precision.
                if !band.isStartFirm, transform.isVisible(time: band.start) {
                    var edge = Path()
                    edge.move(to: CGPoint(x: left, y: rect.minY))
                    edge.addLine(to: CGPoint(x: left, y: rect.maxY))
                    context.stroke(
                        edge,
                        with: .color(Color.ssossAccent.opacity(0.9)),
                        style: StrokeStyle(
                            lineWidth: 1.5 * layout.panelScale,
                            dash: [2 * layout.panelScale, 2 * layout.panelScale]
                        )
                    )
                }
            }
        }
    }

    private func drawRuns(in context: inout GraphicsContext, transform: TSDTransform) {
        for run in runs {
            var path = Path()
            var started = false

            for point in run.points {
                let position = CGPoint(
                    x: transform.x(ofTime: point.time),
                    y: transform.y(ofStation: point.stationFeet)
                )
                if started {
                    path.addLine(to: position)
                } else {
                    path.move(to: position)
                    started = true
                }
            }
            guard started else { continue }

            context.stroke(
                path,
                with: .color(Color.ssossBlue),
                style: StrokeStyle(
                    lineWidth: 2.5 * layout.panelScale, lineCap: .round, lineJoin: .round
                )
            )
        }
    }

    /// Red is a thin rail rather than a solid bar. What a reader is looking
    /// for on a time space diagram is the green — the thing you can drive
    /// through — and a wall of saturated red inverts the figure and the ground.
    static func colour(_ indication: SignalBands.Indication) -> Color {
        switch indication {
        case .green: Color.statusClear
        case .yellow: Color.ssossWarning
        case .red: Color.statusObstructed.opacity(0.28)
        }
    }
}
