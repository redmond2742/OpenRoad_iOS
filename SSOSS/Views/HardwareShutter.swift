//
//  HardwareShutter.swift
//  SSOSS
//

import AVKit
import SwiftUI

/// Lets the volume buttons stand in for a tap on the screen.
///
/// Marking a light pole at 35 mph should not require finding a target on a
/// screen in a windscreen mount. The volume rocker is where a thumb already
/// rests, it can be found without looking, and either button does the same
/// thing — which is the whole point when the alternative is taking your eyes
/// off the road.
///
/// Built on `AVCaptureEventInteraction`, which is Apple's own route for this:
/// the system hands the press to the app while it is capturing, with no volume
/// HUD, no change to what is playing, and no fight with the hardware. The
/// hand-rolled alternative — watching `AVAudioSession.outputVolume` and quietly
/// resetting it — flashes the HUD over the preview, interrupts whatever the
/// driver is listening to, and needs an audio session held open for the whole
/// drive. Not worth it for a convenience.
///
/// It arrived in iOS 17.2 and this app supports iOS 16, so the feature is
/// genuinely absent below that rather than half-working. `isSupported` says so,
/// and the Record screen only promises it where it is true.
struct HardwareShutter: UIViewRepresentable {

    /// Whether a press should do anything right now.
    ///
    /// Enabled only while a drive is being recorded with marking switched on.
    /// Holding the buttons any longer than that would take the volume rocker
    /// away from a driver who is only trying to turn the radio down.
    var isEnabled: Bool
    var onPress: () -> Void

    static var isSupported: Bool {
        if #available(iOS 17.2, *) { true } else { false }
    }

    func makeUIView(context: Context) -> UIView {
        // Zero-sized and untappable: it is in the hierarchy to be in the
        // responder chain, not to be seen or touched.
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false

        if #available(iOS 17.2, *) {
            let coordinator = context.coordinator
            let interaction = AVCaptureEventInteraction { event in
                // On release, not on press. A button held down while the phone
                // is picked up should not leave a mark behind.
                guard event.phase == .ended else { return }
                Task { @MainActor in coordinator.fire() }
            }
            interaction.isEnabled = isEnabled
            view.addInteraction(interaction)
            coordinator.interaction = interaction
        }

        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.onPress = onPress
        if #available(iOS 17.2, *) {
            (context.coordinator.interaction as? AVCaptureEventInteraction)?
                .isEnabled = isEnabled
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onPress: onPress) }

    /// Holds the interaction and the current closure.
    ///
    /// The closure is replaced on every update rather than captured once, so a
    /// press always runs against the state the view has now — otherwise the
    /// first render's `onPress` would keep marking against a drive that had
    /// already finished.
    @MainActor
    final class Coordinator {
        var onPress: () -> Void
        /// Typed loosely because a stored property cannot carry an availability
        /// annotation. Cast at every use.
        var interaction: AnyObject?

        init(onPress: @escaping () -> Void) { self.onPress = onPress }

        func fire() { onPress() }
    }
}
