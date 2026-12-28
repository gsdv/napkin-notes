import AVFoundation

/// One sound for one theme animation. It's made while the animation is being set up, then
/// started with it, all off the main thread so neither can make the animation stutter.
final class ThemeSound: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "NapkinNotes.sound", qos: .userInteractive)

    /// Only touched on `queue`.
    private var player: AVAudioPlayer?

    /// `make` returns an audio file's contents.
    init(_ make: @escaping () -> Data) {
        Self.queue.async {
            self.player = try? AVAudioPlayer(data: make())
            self.player?.prepareToPlay()
        }
    }

    func play() {
        Self.queue.async {
            guard let player = self.player, player.play() else { return }
            // Holds on to the player until it's done.
            Self.queue.asyncAfter(deadline: .now() + player.duration + 0.5) { self.player = nil }
        }
    }
}
