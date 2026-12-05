//
//  FloatingPanel.swift
//  SSOSS
//
//  A small card that can be dragged and pinched to size, over whatever is
//  behind it.
//
//  The gesture handling follows `SignalMapOverlay` on the Record screen, which
//  solved the same problem first. `SignalMapOverlay` is deliberately left
//  alone rather than rebuilt on this: changing the behaviour of the recording
//  screen to remove a duplication would be a trade in the wrong direction.
//

import SwiftUI
import AVFoundation

struct FloatingPanel<Content: View>: View {

    /// The committed size, persisted by the caller so a panel sized once stays
    /// that size.
    @Binding var scale: Double
    var baseWidth: CGFloat = 150
    /// Swap this panel with whatever is behind it. A double tap does it, which
    /// is the gesture already spent on nothing here — the panel's content is
    /// never interactive.
    var onFlip: (() -> Void)?
    /// Close the panel. Shown as a small corner button when offered.
    var onClose: (() -> Void)?
    @ViewBuilder var content: () -> Content

    @State private var offset: CGSize = .zero
    @State private var accumulated: CGSize = .zero
    /// The pinch in progress, as a multiple of the committed size.
    @State private var pinch: Double = 1

    private static var scaleRange: ClosedRange<Double> { 0.6...2.2 }

    private var effectiveScale: Double {
        min(max(scale * pinch, Self.scaleRange.lowerBound), Self.scaleRange.upperBound)
    }

    var body: some View {
        content()
            .frame(width: baseWidth * effectiveScale)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(5)
            .background(
                .regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .shadow(radius: 6, y: 2)
            .overlay(alignment: .topTrailing) {
                if let onClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 17))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .black.opacity(0.4))
                    }
                    .padding(2)
                }
            }
            .offset(x: offset.width, y: offset.height)
            .onTapGesture(count: 2) { onFlip?() }
            .gesture(
                DragGesture()
                    .onChanged {
                        // A two-finger pinch also reads as a drag of the first
                        // finger, which would send the panel wandering across
                        // the screen while being resized. Resizing wins.
                        guard pinch == 1 else { return }
                        offset = CGSize(
                            width: accumulated.width + $0.translation.width,
                            height: accumulated.height + $0.translation.height
                        )
                    }
                    .onEnded { _ in accumulated = offset }
            )
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { pinch = $0 }
                    .onEnded { _ in
                        scale = effectiveScale
                        pinch = 1
                        accumulated = offset
                    }
            )
            .accessibilityElement(children: .contain)
            .accessibilityAction(named: "Show full screen") { onFlip?() }
    }
}

/// A video surface with no controls of its own.
///
/// AVKit's `VideoPlayer` brings its own chrome, which swallows the drag that
/// moves the panel — and hiding it with `allowsHitTesting(false)` still leaves
/// it drawn over the picture. A plain player layer has neither problem.
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ uiView: PlayerView, context: Context) {
        if uiView.playerLayer.player !== player { uiView.playerLayer.player = player }
    }

    final class PlayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}
