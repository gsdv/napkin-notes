import Foundation

// Self-contained like `CrumpleSynth` (which it borrows the WAV writer from).

/// Makes the soft "fffh" of a napkin sliding out over a desk, from scratch: tissue brushing
/// past (noise that gets a little brighter and louder the faster the sheet moves), the air
/// it pushes along, and a faint pat as it comes to rest. Kept dark and even on purpose:
/// fast flutter in the loudness sounds crinkly, and much above 2 kHz sounds harsh. Every
/// seed slides a little differently.
enum SlideSynth {
    /// How long the sheet moves, in seconds: about `NapkinTheme.opening`, and the corner
    /// napkin's `settle`.
    private static let slide = 0.3
    private static let length = 0.5

    /// A new slide every time, as a WAV file.
    static func file() -> Data {
        CrumpleSynth.wav(render(seed: .random(in: .min ... .max)))
    }

    /// Left and right samples, -1 ... 1.
    static func render(seed: UInt64) -> (left: [Float], right: [Float]) {
        var random = SplitMix64(seed: seed)
        func next(_ range: Range<Double>) -> Double { random.nextDouble(in: range) }
        let rate = CrumpleSynth.sampleRate
        let count = Int(length * rate)

        let pace = next(0.92..<1.1), brightness = next(0.88..<1.14)
        let landing = slide * pace * next(0.92..<1.0)
        // Each side hears its own noise (that's what makes it wide), but the same motion.
        var brush = [Sweep(), Sweep()], air = [Sweep(), Sweep()], pat = [Sweep(), Sweep()]
        // Paper is soft: the hiss gets lost (two gentle low-passes).
        let softness = 1 - exp(-2 * .pi * 1_700 / rate)
        var soft = [0.0, 0.0], softer = [0.0, 0.0]
        var sides = [[Double]](repeating: [Double](repeating: 0, count: count), count: 2)

        for index in 0..<count {
            let time = Double(index) / rate
            // Fast from the corner, gentle landing, like the slide itself; the start is
            // rounded so it swells instead of clicking.
            let left = max(0, 1 - time / (slide * pace * 1.4))
            let rise = min(1, time / 0.09)
            let speed = rise * rise * (3 - 2 * rise) * pow(left, 1.6)

            let since = time - landing
            let thud = since > 0 ? min(1, since / 0.01) * exp(-since / 0.022) : 0

            for side in 0..<2 {
                let noise = next(-1..<1)
                let paper = brush[side].filter(noise, frequency: (420 + 900 * speed) * brightness, quality: 0.6)
                let wind = air[side].filter(noise, frequency: 220 + 330 * speed, quality: 0.9)
                let touch = pat[side].filter(noise, frequency: 420, quality: 0.8)
                let sound = paper * speed + 0.9 * wind * pow(speed, 1.4) + 0.25 * touch * thud
                soft[side] += softness * (sound - soft[side])
                softer[side] += softness * (soft[side] - softer[side])
                sides[side][index] = softer[side]
            }
        }

        // The same level every time. Quieter than a crumple: it's heard far more often.
        let energy = sides.joined().reduce(0) { $0 + $1 * $1 }
        let gain = 0.026 / max((energy / Double(2 * count)).squareRoot(), 1e-9)
        let fade = 0.05 * rate
        let finished = sides.map { samples in
            samples.enumerated().map { index, sample in
                Float(0.5 * tanh(sample * gain / 0.5) * min(1, Double(count - index) / fade))
            }
        }
        return (finished[0], finished[1])
    }

    /// A band-pass filter whose pitch can move from sample to sample without clicking
    /// (a state-variable filter, peak gain 1).
    private struct Sweep {
        private var first = 0.0, second = 0.0

        mutating func filter(_ x: Double, frequency: Double, quality: Double) -> Double {
            let g = tan(.pi * frequency / CrumpleSynth.sampleRate), k = 1 / quality
            let band = (first + g * (x - second)) / (1 + g * (g + k))
            let low = second + g * band
            first = 2 * band - first
            second = 2 * low - second
            return k * band
        }
    }
}
