import CoreGraphics
import Foundation
import simd

// Self-contained (CoreGraphics only) so it can be rendered outside the app for checking.

/// The napkin's surface, computed pixel by pixel from height maps and lit from the top left,
/// the way light actually falls on tissue paper: soft rolling unevenness, cloudy fiber
/// mottling, fine crepe grain, and the pressed ribs of the border.
///
/// Every texture is a "shade" image drawn over the flat paper color: white where the paper
/// catches more light, warm gray where it's in shade, alpha for how much. They're computed
/// once (on first use; `prewarm()` starts that early) and tile seamlessly.
enum NapkinTexture {
    /// Width of the ribbed border along the right and bottom edges, in points.
    static let bandWidth: Double = 36
    /// Length of one band tile, in points; the band repeats along the edge every this much.
    static let bandTile: Double = 512
    /// Size of the large surface tile (rolling unevenness, mottling), in points.
    static let surfaceTile: Double = 1024
    /// Size of the fine grain tile, in points.
    static let grainTile: Double = 256

    /// Soft unevenness and cloudy mottling. Low resolution (2 points per pixel): it's all
    /// smooth, and drawn scaled up.
    static let surface: CGImage = renderSurface()
    static let surfaceScale: CGFloat = 0.5
    /// Fine crepe grain and specks, at retina resolution.
    static let grain: CGImage = renderGrain()
    static let grainScale: CGFloat = 2
    /// Ribbed border tiles; ribs run across the band.
    static let bottomBand: CGImage = renderBand(vertical: false)
    static let rightBand: CGImage = renderBand(vertical: true)
    static let bandScale: CGFloat = 2

    /// Computes every texture in the background, so the first napkin doesn't wait.
    static func prewarm() {
        DispatchQueue.global(qos: .userInitiated).async {
            _ = surface; _ = grain; _ = bottomBand; _ = rightBand
        }
    }

    // MARK: Lighting

    /// Toward the light: top left (y points down), fairly low so relief shows.
    private static let light = simd_normalize(SIMD3<Float>(-0.52, -0.6, 0.6))
    /// Shade color, a warm gray so shadows on the paper never look blue.
    private static let shade = SIMD3<Float>(0.40, 0.35, 0.28)

    /// Lights a height map (in points) and adds `albedo` (brightness change, ± fraction),
    /// producing a shade image. `periodicX/Y` wrap the slope sampling for seamless tiles.
    private static func light(width: Int, height: Int, pointsPerPixel: Float,
                              periodicX: Bool, periodicY: Bool,
                              lighting: Float,
                              heightAt: (Float, Float) -> Float,
                              albedoAt: (Float, Float) -> Float) -> CGImage {
        var heights = [Float](repeating: 0, count: width * height)
        var albedo = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let px = (Float(x) + 0.5) * pointsPerPixel
                let py = (Float(y) + 0.5) * pointsPerPixel
                heights[y * width + x] = heightAt(px, py)
                albedo[y * width + x] = albedoAt(px, py)
            }
        }
        return shadeImage(heights: heights, albedo: albedo, width: width, height: height,
                          pointsPerPixel: pointsPerPixel, periodicX: periodicX, periodicY: periodicY,
                          lighting: lighting)
    }

    /// The lighting half of `light`, for a height map that's already computed.
    private static func shadeImage(heights: [Float], albedo: [Float]?, width: Int, height: Int,
                                   pointsPerPixel: Float, periodicX: Bool, periodicY: Bool,
                                   lighting: Float) -> CGImage {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        func index(_ x: Int, _ y: Int) -> Int {
            let xx = periodicX ? (x + width) % width : min(max(x, 0), width - 1)
            let yy = periodicY ? (y + height) % height : min(max(y, 0), height - 1)
            return yy * width + xx
        }
        let flat = light.z
        for y in 0..<height {
            for x in 0..<width {
                let dx = (heights[index(x + 1, y)] - heights[index(x - 1, y)]) / (2 * pointsPerPixel)
                let dy = (heights[index(x, y + 1)] - heights[index(x, y - 1)]) / (2 * pointsPerPixel)
                let normal = simd_normalize(SIMD3(-dx, -dy, 1))
                // Half ambient, half direct: relief reads, but shadows stay soft.
                let lit = lighting * (max(simd_dot(normal, light), 0) / flat - 1)
                let delta = lit + (albedo?[y * width + x] ?? 0)
                let i = (y * width + x) * 4
                if delta >= 0 {
                    let a = min(delta, 1)
                    let v = UInt8(a * 255)
                    pixels[i] = v; pixels[i + 1] = v; pixels[i + 2] = v; pixels[i + 3] = v
                } else {
                    let a = min(-delta, 1)
                    pixels[i] = UInt8(shade.x * a * 255)
                    pixels[i + 1] = UInt8(shade.y * a * 255)
                    pixels[i + 2] = UInt8(shade.z * a * 255)
                    pixels[i + 3] = UInt8(a * 255)
                }
            }
        }

        let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return context.makeImage()!
    }

    // MARK: Surface

    private static func renderSurface() -> CGImage {
        let tile = Float(surfaceTile)
        let pointsPerPixel: Float = 2
        let size = Int(tile / pointsPerPixel)
        let roll = TileNoise(seed: 21), cloud = TileNoise(seed: 24), streak = TileNoise(seed: 25)

        return light(width: size, height: size, pointsPerPixel: pointsPerPixel,
                     periodicX: true, periodicY: true, lighting: 0.75,
                     heightAt: { x, y in
                         let u = x / tile, v = y / tile
                         // Broad, gentle unevenness: the sheet never lies perfectly flat.
                         return roll.fbm(u, v, cells: 4, octaves: 3) * 7
                     },
                     albedoAt: { x, y in
                         let u = x / tile, v = y / tile
                         // Cloudy fiber "formation": soft blotches, slightly streaky across.
                         let blotch = cloud.fbm(u, v, cells: 24, octaves: 4)
                         let streaks = streak.fbm(u, v, cells: 14, cellsY: 40, octaves: 3)
                         return blotch * 0.03 + streaks * 0.016
                     })
    }

    // MARK: Creases

    /// Size of a crease tile, in points (drawn at 2 points per pixel, like the surface).
    static let creaseTile: Double = 1024
    static let creaseScale: CGFloat = 0.5

    private static let creaseLock = NSLock()
    private static var creaseCache: [UInt64: CGImage] = [:]

    /// Creases from handling, different for every `seed` (one per note): paper bends along
    /// straight lines that fade out at their ends. Takes a few milliseconds; cached.
    static func creases(seed: UInt64) -> CGImage {
        creaseLock.lock()
        defer { creaseLock.unlock() }
        if let image = creaseCache[seed] { return image }

        let tile = Float(creaseTile)
        let pointsPerPixel: Float = 2
        let size = Int(tile / pointsPerPixel)
        var heights = [Float](repeating: 0, count: size * size)
        // Only the pixels near each crease, so this stays fast enough to do per note.
        for crease in Crease.scatter(grid: 8, tile: tile, seed: seed) {
            let reach = SIMD2(abs(crease.direction.x), abs(crease.direction.y)) * crease.halfLength
                + SIMD2(repeating: crease.width * 3)
            let low = (crease.center - reach) / pointsPerPixel
            let high = (crease.center + reach) / pointsPerPixel
            for py in Int(low.y.rounded(.down))...Int(high.y.rounded(.up)) {
                for px in Int(low.x.rounded(.down))...Int(high.x.rounded(.up)) {
                    let point = (SIMD2(Float(px), Float(py)) + 0.5) * pointsPerPixel
                    let h = crease.height(at: point - crease.center)
                    guard h != 0 else { continue }
                    let x = ((px % size) + size) % size, y = ((py % size) + size) % size
                    heights[y * size + x] += h
                }
            }
        }
        let image = shadeImage(heights: heights, albedo: nil, width: size, height: size,
                               pointsPerPixel: pointsPerPixel, periodicX: true, periodicY: true,
                               lighting: 0.75)
        if creaseCache.count > 64 { creaseCache.removeAll() }
        creaseCache[seed] = image
        return image
    }

    /// One soft crease: a rounded ridge (or valley) along a straight line, strongest in the
    /// middle and fading out toward both ends.
    private struct Crease {
        var center: SIMD2<Float>
        var direction: SIMD2<Float>
        var halfLength: Float
        var width: Float
        var depth: Float

        /// One crease in each cell of a `grid` × `grid` split of the tile, so they spread
        /// evenly instead of bunching up.
        static func scatter(grid: Int, tile: Float, seed: UInt64) -> [Crease] {
            var rng = SplitMix64(seed: seed ^ 0xC4EA5E)
            // Some napkins got handled more than others.
            let handled = Float(rng.nextDouble(in: 0.75..<1.25))
            let majorShare = Float(rng.nextDouble(in: 0.2..<0.4))
            func next(_ range: Range<Float>) -> Float {
                Float(rng.nextDouble(in: Double(range.lowerBound)..<Double(range.upperBound)))
            }
            let cell = tile / Float(grid)
            return (0..<grid * grid).map { index in
                let angle = next(0..<Float.pi)
                let major = next(0..<1) < majorShare
                let corner = SIMD2(Float(index % grid), Float(index / grid)) * cell
                return Crease(center: corner + SIMD2(next(0..<cell), next(0..<cell)),
                              direction: SIMD2(cos(angle), sin(angle)),
                              halfLength: major ? next(120..<260) : next(35..<120),
                              width: major ? next(4..<9) : next(2.5..<5),
                              depth: (next(0..<1) < 0.55 ? 1 : -1) * (major ? next(0.5..<0.95) : next(0.3..<0.6)) * handled)
            }
        }

        /// Height at `d`, the offset from the crease's center.
        func height(at d: SIMD2<Float>) -> Float {
            let along = simd_dot(d, direction)
            guard abs(along) < halfLength else { return 0 }
            let across = d.x * direction.y - d.y * direction.x
            guard abs(across) < width * 3 else { return 0 }
            let t = along / halfLength
            let fade = (1 - t * t) * (1 - t * t)
            return depth * fade * exp(-(across * across) / (width * width))
        }
    }

    // MARK: Grain

    private static func renderGrain() -> CGImage {
        let tile = Float(grainTile)
        let pointsPerPixel: Float = 0.5
        let size = Int(tile / pointsPerPixel)
        let crepe = TileNoise(seed: 31), fine = TileNoise(seed: 32), speck = TileNoise(seed: 33)

        return light(width: size, height: size, pointsPerPixel: pointsPerPixel,
                     periodicX: true, periodicY: true, lighting: 0.5,
                     heightAt: { x, y in
                         let u = x / tile, v = y / tile
                         // Crepe: tiny crinkles from the paper machine, running across.
                         let crinkle = crepe.fbm(u, v, cells: 40, cellsY: 200, octaves: 2) * 0.035
                         let bumps = fine.fbm(u, v, cells: 110, octaves: 2) * 0.03
                         return crinkle + bumps
                     },
                     albedoAt: { x, y in
                         speck.fbm(x / tile, y / tile, cells: 150, octaves: 2) * 0.012
                     })
    }

    // MARK: Ribbed band

    /// One tile of the band. `vertical` is the right edge (ribs run left-right, band tile
    /// repeats downward); otherwise the bottom edge (ribs run up-down, repeats rightward).
    /// The band's inner edge is at the tile's left (vertical) or top (horizontal).
    private static func renderBand(vertical: Bool) -> CGImage {
        let length = Float(bandTile), across = Float(bandWidth)
        let pointsPerPixel: Float = 0.5
        let long = Int(length / pointsPerPixel), short = Int(across / pointsPerPixel)
        let wobble = TileNoise(seed: 41), strength = TileNoise(seed: 42), breaks = TileNoise(seed: 43)
        let mottle = TileNoise(seed: 44)

        let spacing: Float = 4.6
        let ribsPerTile = (length / spacing).rounded()
        let pitch = length / ribsPerTile

        // `along` runs the length of the band, `depth` from its inner edge to the napkin's edge.
        func height(along: Float, depth: Float) -> Float {
            let u = along / length
            let d = depth / across
            // Ribs aren't pressed perfectly straight or evenly.
            let offset = wobble.fbm(u, d, cells: 24, cellsY: 3, octaves: 2) * 0.45
            let phase = (along + offset) / pitch
            let f = phase - floor(phase)
            let profile = pow(sin(Float.pi * f), 1.6)
            let firm = 0.72 + 0.28 * strength.fbm(u, d, cells: 64, cellsY: 2, octaves: 2)
            let gap = smoothstep(-0.55, -0.25, breaks.fbm(u, d, cells: 40, cellsY: 6, octaves: 2))
            // Ribs start a little in from the pressed line.
            let start = smoothstep(2.4, 4.4, depth)
            var h = 0.2 * profile * firm * (0.35 + 0.65 * gap) * start

            // The pressed line at the inner edge: a shallow groove with a row of short dashes.
            let line: Float = 1.3
            let groove = exp(-pow((depth - line) / 0.55, 2))
            let dashPhase = along / 3.2 - floor(along / 3.2)
            let dash = smoothstep(0.08, 0.2, dashPhase) * (1 - smoothstep(0.62, 0.74, dashPhase))
            h -= groove * (0.06 + 0.12 * dash)
            return h
        }

        func albedo(along: Float, depth: Float) -> Float {
            // Pressed paper is a touch denser and grayer.
            -0.012 + mottle.fbm(along / length, depth / across, cells: 48, cellsY: 3, octaves: 2) * 0.01
        }

        if vertical {
            return light(width: short, height: long, pointsPerPixel: pointsPerPixel,
                         periodicX: false, periodicY: true, lighting: 0.55,
                         heightAt: { x, y in height(along: y, depth: x) },
                         albedoAt: { x, y in albedo(along: y, depth: x) })
        } else {
            return light(width: long, height: short, pointsPerPixel: pointsPerPixel,
                         periodicX: true, periodicY: false, lighting: 0.55,
                         heightAt: { x, y in height(along: x, depth: y) },
                         albedoAt: { x, y in albedo(along: x, depth: y) })
        }
    }

    private static func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }
}

// MARK: - Noise

/// Gradient noise that tiles: over 0...1 it wraps around seamlessly in both directions.
/// Values are roughly -1...1.
struct TileNoise {
    let seed: UInt32

    /// Fractal noise: `cells` lattice cells across the tile (and `cellsY` down, if different),
    /// each octave twice as fine and half as strong.
    func fbm(_ u: Float, _ v: Float, cells: Int, cellsY: Int? = nil, octaves: Int) -> Float {
        var total: Float = 0, amplitude: Float = 1, norm: Float = 0
        var cx = cells, cy = cellsY ?? cells
        for octave in 0..<octaves {
            total += amplitude * gradient(u * Float(cx), v * Float(cy), periodX: cx, periodY: cy,
                                          salt: UInt32(octave))
            norm += amplitude
            amplitude *= 0.5
            cx *= 2; cy *= 2
        }
        return total / norm * 1.6
    }

    private func gradient(_ x: Float, _ y: Float, periodX: Int, periodY: Int, salt: UInt32) -> Float {
        let x0 = Int(floor(x)), y0 = Int(floor(y))
        let fx = x - Float(x0), fy = y - Float(y0)
        func dot(_ ix: Int, _ iy: Int, _ dx: Float, _ dy: Float) -> Float {
            let angle = hash(((ix % periodX) + periodX) % periodX, ((iy % periodY) + periodY) % periodY, salt)
            return cos(angle) * dx + sin(angle) * dy
        }
        let sx = fx * fx * fx * (fx * (fx * 6 - 15) + 10)
        let sy = fy * fy * fy * (fy * (fy * 6 - 15) + 10)
        let a = dot(x0, y0, fx, fy), b = dot(x0 + 1, y0, fx - 1, fy)
        let c = dot(x0, y0 + 1, fx, fy - 1), d = dot(x0 + 1, y0 + 1, fx - 1, fy - 1)
        let top = a + (b - a) * sx, bottom = c + (d - c) * sx
        return top + (bottom - top) * sy
    }

    private func hash(_ x: Int, _ y: Int, _ salt: UInt32) -> Float {
        var h = UInt32(truncatingIfNeeded: x) &* 0x8DA6_B343
        h ^= UInt32(truncatingIfNeeded: y) &* 0xD816_3841
        h ^= (seed &* 0xCB1A_B31F) ^ (salt &* 0x1656_67B1)
        h = (h ^ (h >> 15)) &* 0x2C1B_3C6D
        h = (h ^ (h >> 12)) &* 0x297A_2D39
        h ^= h >> 15
        return Float(h) / Float(UInt32.max) * 2 * .pi
    }
}

/// Small deterministic random generator, so the texture is the same on every launch.
struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func nextDouble(in range: Range<Double>) -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return range.lowerBound + Double(z >> 11) / Double(1 << 53) * (range.upperBound - range.lowerBound)
    }
}
