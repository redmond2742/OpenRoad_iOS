//
//  ScreenLayout.swift
//  SSOSS
//
//  How big the space is, and which way round — measured rather than inferred.
//
//  The app used to ask the vertical size class whether it was in landscape.
//  That works on every iPhone, where a sideways phone has compact height, and
//  fails on every iPad, where a full-screen window is regular in both
//  directions. So an iPad held sideways drew the portrait layout, and the
//  Record screen's telemetry rail and control column never appeared on the
//  device with the most room for them.
//
//  Measuring the actual container answers both questions an adaptive layout
//  needs — which way round, and how much bigger than a phone — and keeps
//  answering correctly when an iPad window is resized in Split View or Stage
//  Manager, which no size class combination describes.
//

import SwiftUI

struct ScreenLayout: Equatable {
    /// The measured container, in points. Zero until the first layout pass.
    var size: CGSize
    /// What to assume before anything has been measured.
    ///
    /// The first frame is drawn before the size arrives, and guessing
    /// portrait on a sideways phone flashes the wrong chrome for a frame. The
    /// size classes are right on every iPhone, so they are the guess.
    var fallbackLandscape: Bool = false

    var isLandscape: Bool {
        guard size.width > 0, size.height > 0 else { return fallbackLandscape }
        return size.width > size.height
    }

    /// How much larger than a phone to draw fixed-size chrome.
    ///
    /// Exactly 1 on every iPhone — the largest is 440 points across its short
    /// side, under the 500 this divides by — so nothing on a phone moves.
    /// An iPad mini comes out near 1.4 and a 13-inch iPad at the ceiling.
    ///
    /// Taken from the short side so it barely changes on rotation: the rail
    /// and the record button should not visibly resize when the device turns.
    /// And because it is measured, an iPad window narrowed into Split View
    /// falls back towards 1 and gets the phone layout, which is the one that
    /// fits.
    var scale: CGFloat {
        let shortSide = min(size.width, size.height)
        guard shortSide > 0 else { return 1 }
        return min(max(shortSide / 500, 1), Self.maximumScale)
    }

    /// For columns of text and controls rather than targets and readouts.
    ///
    /// A side panel of buttons gains nothing from being 70% wider — it just
    /// takes room from the map or the photo beside it — so these grow less.
    var panelScale: CGFloat { min(scale, 1.3) }

    /// True when there is real room beyond a phone: an iPad, full screen or
    /// nearly so.
    var isRoomy: Bool { scale >= 1.25 }

    static let maximumScale: CGFloat = 1.7

    /// The value a view sees before any measurement has reached it.
    static let phone = ScreenLayout(size: .zero)
}

// MARK: - Environment

private struct ScreenLayoutKey: EnvironmentKey {
    static let defaultValue = ScreenLayout.phone
}

extension EnvironmentValues {
    var screenLayout: ScreenLayout {
        get { self[ScreenLayoutKey.self] }
        set { self[ScreenLayoutKey.self] = newValue }
    }
}

// MARK: - Measuring

/// A view's size, reported as it changes.
///
/// Read with `onAppear` and `onChange` inside a background geometry reader
/// rather than through a preference key. Preferences bubble up through every
/// ancestor, so two measurements sharing a key — the window at the root, a
/// toolbar deep inside — would each read the other's value, and the root
/// would end up laying the whole app out to the size of a telemetry bar.
private struct SizeReader: View {
    let action: (CGSize) -> Void

    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear { action(proxy.size) }
                .onChange(of: proxy.size) { action($0) }
        }
    }
}

/// Measure the content this is applied to and hand the result down.
///
/// Apply it at the root of anything that fills its own space — the tab view,
/// a full-screen cover — and every view inside reads `\.screenLayout`. A view
/// that ends up in a narrower container than its window, such as the detail
/// column of a split view, should apply it again at its own root, so it is
/// measuring the space it actually has.
private struct MeasuredLayout: ViewModifier {
    @State private var size: CGSize = .zero
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    func body(content: Content) -> some View {
        content
            .environment(
                \.screenLayout,
                ScreenLayout(size: size, fallbackLandscape: verticalSizeClass == .compact)
            )
            .background(
                SizeReader { newSize in
                    // Rounded, so sub-point jitter during a rotation animation
                    // does not churn every view that reads the layout.
                    let rounded = CGSize(
                        width: newSize.width.rounded(), height: newSize.height.rounded()
                    )
                    if rounded != size { size = rounded }
                }
                // The keyboard is not a reason to re-lay-out a screen as
                // landscape, which on a phone it very nearly could be.
                .ignoresSafeArea(.keyboard)
            )
    }
}

extension View {
    /// See `MeasuredLayout`.
    func measuresScreenLayout() -> some View {
        modifier(MeasuredLayout())
    }

    /// Report this view's own size, for chrome whose dimensions depend on
    /// text and so cannot be known in advance.
    func onSizeChange(_ action: @escaping (CGSize) -> Void) -> some View {
        background(SizeReader(action: action))
    }
}
