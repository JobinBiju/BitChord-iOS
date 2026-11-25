import Foundation

enum PlaybackVolume {
    static func decks(volume: Double, systemControlled: Bool, progress: Double) -> (incoming: Float, outgoing: Float) {
        // iOS already applies the user's system volume. A saved app-level gain
        // would attenuate it a second time, beyond the hardware buttons' reach.
        let level = systemControlled ? 1 : volume.isFinite ? min(1, max(0, volume)) : 1
        let fraction = progress.isFinite ? min(1, max(0, progress)) : 1
        let angle = fraction * .pi / 2
        return (Float(level * sin(angle)), fraction == 1 ? 0 : Float(level * cos(angle)))
    }
}
