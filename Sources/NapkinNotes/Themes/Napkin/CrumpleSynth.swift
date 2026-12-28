import Foundation

// Self-contained (Foundation and `SplitMix64`) so sounds can be written to a file outside the
// app for checking.

/// Makes the sound of paper being crumpled, from scratch. Crumpling paper is a storm of tiny
/// clicks: each time a facet of the sheet buckles, it snaps and rings for a few milliseconds.
/// Most snaps are faint, a few are loud (their energies follow a power law), and one fold
/// sets off others right after it. So that's what this adds up, over a little hiss of paper
/// sliding on paper. Every seed crumples differently.
enum CrumpleSynth {
    /// One squeeze of one sheet.
    struct Squeeze {
        /// When it starts, in seconds.
        var start: Double
        /// How long the hand keeps closing. Loose crackles go on a little after.
        var duration: Double
        /// -1 (left) ... 1 (right).
        var pan: Double = 0
    }

    static let sampleRate = 44_100.0

    /// A deleted note: it's a ball after about 0.25 s, then crackles as it flies off.
    static let toss = [Squeeze(start: 0, duration: 0.3)]

    /// Delete All: a short rustle per ball (at most five), from where on the screen it
    /// falls and as it starts to (`NapkinRainAway.fall`).
    static func rain(count: Int) -> [Squeeze] {
        let count = min(max(count, 1), 5)
        return (0..<count).map { index in
            let order = [0, 3, 1, 4, 2].filter { $0 < count }[index]
            return Squeeze(start: count > 1 ? 0.48 * Double(order) / Double(count - 1) : 0, duration: 0.2,
                           pan: 1.2 * ((Double(index) + 0.5) / Double(count) - 0.5))
        }
    }

    /// Left and right samples, -1 ... 1.
    static func render(_ squeezes: [Squeeze], seed: UInt64) -> (left: [Float], right: [Float]) {
        var random = SplitMix64(seed: seed)
        let tail = 0.5
        let length = (squeezes.map { $0.start + $0.duration }.max() ?? 0) + tail
        let count = Int(length * sampleRate)
        var left = [Double](repeating: 0, count: count)
        var right = left
        for squeeze in squeezes {
            add(squeeze, to: &left, &right, random: &random)
        }

        // Paper is soft: the higher the sound, the more of it gets lost.
        soften(&left)
        soften(&right)

        // Same level every time, whatever the snaps added up to; the loudest ones get
        // rounded off instead of setting the level for all the rest.
        let energy = zip(left, right).reduce(0) { $0 + $1.0 * $1.0 + $1.1 * $1.1 }
        let gain = 0.032 / max((energy / Double(2 * count)).squareRoot(), 1e-9)
        let fade = 0.08 * sampleRate
        func finish(_ samples: [Double]) -> [Float] {
            samples.enumerated().map { index, sample in
                Float(0.5 * tanh(sample * gain / 0.5) * min(1, Double(count - index) / fade))
            }
        }
        return (finish(left), finish(right))
    }

    /// A gentle low-pass (one pole at about 3.8 kHz).
    private static func soften(_ samples: inout [Double]) {
        let amount = 1 - exp(-2 * .pi * 3_800 / sampleRate)
        var level = 0.0
        for index in samples.indices {
            level += amount * (samples[index] - level)
            samples[index] = level
        }
    }

    private static func add(_ squeeze: Squeeze, to left: inout [Double], _ right: inout [Double],
                            random: inout SplitMix64) {
        func next(_ range: Range<Double>) -> Double { random.nextDouble(in: range) }

        // The hand closes in a few uneven grabs, the first one right away.
        var grabs = [(time: 0.02, width: next(0.035..<0.06), force: 1.0)]
        for index in 1..<3 {
            grabs.append((time: squeeze.duration * (Double(index) / 2.6 + next(-0.1..<0.1)),
                          width: next(0.03..<0.07), force: next(0.5..<1.0)))
        }
        // How hard the paper is being worked at `time`: the grabs, then it settles.
        func force(_ time: Double) -> Double {
            let grabbing = grabs.reduce(0) { sum, grab in
                let x = (time - grab.time) / grab.width
                return sum + grab.force * exp(-x * x / 2)
            }
            let settling = time < squeeze.duration ? 0.25 : 0.25 * exp(-(time - squeeze.duration) / 0.16)
            return grabbing + settling
        }

        // Snaps, at random moments, more often the harder the squeeze.
        let end = squeeze.duration + 0.42
        var time = 0.0
        while time < end {
            time += -log(next(1e-9..<1)) / 1_500
            let force = force(time)
            guard next(0..<1.3) < force.squareRoot() else { continue }
            // Power law: many faint snaps, few loud ones. All fainter as the paper settles.
            let size = min(pow(next(1e-6..<1), -0.62), 22) * min(1, 0.15 + 1.2 * force)
            snap(at: squeeze.start + time, size: size, squeeze: squeeze, to: &left, &right, random: &random)
            // A big fold sets off smaller ones around it.
            if size > 5 {
                for _ in 0..<Int(next(2..<7)) {
                    snap(at: squeeze.start + time + 0.018 * -log(next(1e-9..<1)), size: size * next(0.1..<0.45),
                         squeeze: squeeze, to: &left, &right, random: &random)
                }
            }
        }

        // Paper sliding on paper: a soft hiss that follows the hand, and under it the dull
        // rustle of the whole sheet giving way.
        var low = 0.0, high = 0.0, flutter = 0.0
        var sheet = Resonator(frequency: next(260..<420), quality: 0.6)
        let first = Int(squeeze.start * sampleRate)
        for index in 0..<Int(end * sampleRate) where first + index < left.count {
            let noise = next(-1..<1)
            low += 0.55 * (noise - low)
            high += 0.12 * (low - high)
            flutter += 0.004 * (next(-1..<1) - flutter)
            let hiss = (low - high) * force(Double(index) / sampleRate) * (0.35 + 9 * abs(flutter))
            let rustle = sheet.filter(noise) * pow(force(Double(index) / sampleRate), 1.5) * (1 + 14 * abs(flutter))
            let sound = (0.5 * hiss + 1.3 * rustle)
            left[first + index] += sound * (1 - 0.5 * squeeze.pan)
            right[first + index] += sound * (1 + 0.5 * squeeze.pan)
        }
    }

    /// One facet buckling: a very short burst of noise ringing at the facet's own pitches.
    /// Bigger facets are louder, lower and ring longer.
    private static func snap(at time: Double, size: Double, squeeze: Squeeze,
                             to left: inout [Double], _ right: inout [Double], random: inout SplitMix64) {
        func next(_ range: Range<Double>) -> Double { random.nextDouble(in: range) }
        let decay = (0.0007 + 0.00022 * size) * next(0.6..<1.7)
        let base = min(max(4_200 * pow(size, -0.42) * exp(next(-0.7..<0.7)), 350), 11_000)
        var rings = [Resonator(frequency: base, quality: next(1.2..<3.5)),
                     Resonator(frequency: min(base * next(1.7..<2.9), 15_000), quality: next(1.2..<4))]
        let pan = min(max(squeeze.pan + next(-0.35..<0.35), -1), 1)
        let leftGain = size * (0.5 * (1 - pan)).squareRoot(), rightGain = size * (0.5 * (1 + pan)).squareRoot()

        let first = Int(time * sampleRate)
        for index in 0..<Int(decay * 7 * sampleRate) where first + index < left.count {
            let burst = next(-1..<1) * exp(-Double(index) / (decay * sampleRate))
            let sample = rings[0].filter(burst) + 0.5 * rings[1].filter(burst)
            left[first + index] += sample * leftGain
            right[first + index] += sample * rightGain
        }
    }

    /// A band-pass filter (RBJ biquad, peak gain 1).
    private struct Resonator {
        private let b0, a1, a2: Double
        private var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0

        init(frequency: Double, quality: Double) {
            let angle = 2 * .pi * frequency / sampleRate
            let alpha = sin(angle) / (2 * quality)
            b0 = alpha / (1 + alpha)
            a1 = -2 * cos(angle) / (1 + alpha)
            a2 = (1 - alpha) / (1 + alpha)
        }

        mutating func filter(_ x: Double) -> Double {
            let y = b0 * (x - x2) - a1 * y1 - a2 * y2
            x2 = x1; x1 = x
            y2 = y1; y1 = y
            return y
        }
    }

    /// A new crumple every time, as a WAV file. Unlike a note's looks, it isn't tied to the
    /// note's seed: no two crumples sound the same.
    static func file(_ squeezes: [Squeeze]) -> Data {
        wav(render(squeezes, seed: .random(in: .min ... .max)))
    }

    /// The sound as a 16-bit stereo WAV file.
    static func wav(_ sound: (left: [Float], right: [Float])) -> Data {
        var data = Data()
        func append(_ value: some FixedWidthInteger) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let bytes = UInt32(sound.left.count * 4), rate = UInt32(sampleRate)
        data.append(contentsOf: Array("RIFF".utf8)); append(36 + bytes)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16))
        append(UInt16(1)); append(UInt16(2)); append(rate); append(rate * 4); append(UInt16(4)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(bytes)
        for (left, right) in zip(sound.left, sound.right) {
            append(Int16(max(-1, min(1, left)) * 32_767))
            append(Int16(max(-1, min(1, right)) * 32_767))
        }
        return data
    }
}
