import CoreHaptics
import Foundation

/// Synthesised click feedback using the iPhone's Taptic Engine.
/// This is the one thing an iPad cannot do: a crisp transient when a tap is recognised.
final class Haptics {
    private var engine: CHHapticEngine?

    init() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        do {
            let engine = try CHHapticEngine()
            engine.isAutoShutdownEnabled = true
            engine.resetHandler = { [weak engine] in
                _ = try? engine?.start()
            }
            self.engine = engine
        } catch {
            self.engine = nil
        }
    }

    func start() {
        guard let engine = engine else { return }
        try? engine.start()
    }

    func playClick(intensity: Float = 0.8) {
        guard let engine = engine else { return }
        // Safe to call repeatedly; the engine may have auto-shutdown while idle.
        try? engine.start()
        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.85)
            ],
            relativeTime: 0
        )
        guard let pattern = try? CHHapticPattern(events: [event], parameters: []),
              let player = try? engine.makePlayer(with: pattern) else { return }
        try? player.start(atTime: CHHapticTimeImmediate)
    }
}
