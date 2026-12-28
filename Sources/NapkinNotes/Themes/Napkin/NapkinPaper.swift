import SwiftUI

// Self-contained (SwiftUI only) so it can be rendered to PNG outside the app for checking.

enum NapkinPalette {
    /// Warm off-white paper.
    static let paper = Color(red: 0.976, green: 0.968, blue: 0.945)
    /// Brownish gray used for every shadow on the paper, so nothing looks cold or blue.
    static let shadow = Color(red: 0.40, green: 0.34, blue: 0.26)
    /// Ballpoint pen blue: caret, links, copy button.
    static let ink = Color(red: 0.16, green: 0.27, blue: 0.47)
    /// Pencil gray for toolbar icons.
    static let pencil = Color(red: 0.33, green: 0.32, blue: 0.30)
    /// Red pencil for the delete button.
    static let redPencil = Color(red: 0.78, green: 0.22, blue: 0.2)
    /// Highlighter yellow for selected text.
    static let highlighter = Color(red: 1.0, green: 0.92, blue: 0.50)
}

extension EnvironmentValues {
    @Entry var drawsCreases = true
}

/// A plain white paper napkin, folded in four as it comes out of the pack: soft tissue with
/// cloudy fibers and fine grain, and a ribbed border pressed along its right and bottom
/// edges. The surface is precomputed relief (`NapkinTexture`), lit from the top left.
///
/// Every note gets its own napkin (`noteSeed`): its own creases, edges and crinkles, and a
/// different patch of the paper texture and ribs. A note looks the same each time it opens.
struct NapkinPaper: View {
    @Environment(\.noteSeed) private var seed

    @Environment(\.drawsCreases) private var drawsCreases

    static func creaseOrigin(seed: UInt64) -> CGPoint { Variation(seed: seed).creaseOrigin }

    var body: some View {
        Canvas { [seed, drawsCreases] context, size in
            Self.draw(in: &context, size: size, seed: seed, drawsCreases: drawsCreases)
        }
    }

    /// What's different about one note's napkin, all derived from its seed.
    private struct Variation {
        /// Where each texture tile starts, so every note shows a different patch.
        var surfaceOrigin: CGPoint
        var creaseOrigin: CGPoint
        var grainOrigin: CGPoint
        var bandOffset: CGFloat
        /// Phase of each side's waviness (top, right, bottom, left) and how wavy they are.
        var sidePhases: [CGFloat]
        var foldWaviness: CGFloat
        var cutWaviness: CGFloat

        init(seed: UInt64) {
            var rng = SplitMix64(seed: seed ^ 0x9A9E_4D)
            func next(_ range: Range<Double>) -> CGFloat { CGFloat(rng.nextDouble(in: range)) }
            surfaceOrigin = CGPoint(x: -next(0..<NapkinTexture.surfaceTile), y: -next(0..<NapkinTexture.surfaceTile))
            creaseOrigin = CGPoint(x: -next(0..<NapkinTexture.creaseTile), y: -next(0..<NapkinTexture.creaseTile))
            grainOrigin = CGPoint(x: -next(0..<NapkinTexture.grainTile), y: -next(0..<NapkinTexture.grainTile))
            bandOffset = -next(0..<NapkinTexture.bandTile)
            sidePhases = (0..<4).map { _ in next(0..<100) }
            foldWaviness = next(1.5..<2.8)
            cutWaviness = next(3.0..<5.0)
        }
    }

    static func draw(in context: inout GraphicsContext, size: CGSize, seed: UInt64 = 0,
                     drawsCreases: Bool = true) {
        let variation = Variation(seed: seed)
        let bounds = CGRect(origin: .zero, size: size)
        let outline = outline(in: size, variation: variation)
        context.clip(to: outline)
        context.fill(Path(bounds), with: .color(NapkinPalette.paper))

        // Light falls across the whole sheet from the top left.
        context.fill(Path(bounds), with: .linearGradient(
            Gradient(stops: [.init(color: .white.opacity(0.5), location: 0),
                             .init(color: .white.opacity(0), location: 0.45),
                             .init(color: NapkinPalette.shadow.opacity(0.07), location: 1)]),
            startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)))

        tile(NapkinTexture.surface, scale: NapkinTexture.surfaceScale, in: bounds,
             from: variation.surfaceOrigin, in: &context)
        if drawsCreases {
            tile(NapkinTexture.creases(seed: seed), scale: NapkinTexture.creaseScale, in: bounds,
                 from: variation.creaseOrigin, in: &context)
        }
        tile(NapkinTexture.grain, scale: NapkinTexture.grainScale, in: bounds,
             from: variation.grainOrigin, in: &context)

        let band = CGFloat(NapkinTexture.bandWidth)
        if size.width > band * 3, size.height > band * 3 {
            // The bottom band runs the full width; the right one stops where it meets it.
            let right = CGRect(x: size.width - band, y: 0, width: band, height: size.height - band)
            let bottom = CGRect(x: 0, y: size.height - band, width: size.width, height: band)
            tile(NapkinTexture.rightBand, scale: NapkinTexture.bandScale, in: right,
                 from: CGPoint(x: right.minX, y: variation.bandOffset), in: &context)
            tile(NapkinTexture.bottomBand, scale: NapkinTexture.bandScale, in: bottom,
                 from: CGPoint(x: variation.bandOffset, y: bottom.minY), in: &context)
        }

        drawEdges(in: &context, size: size)
        drawRims(outline, in: &context, size: size, variation: variation, seed: seed)
    }

    // MARK: Outline

    /// One side of the napkin, as the points along it (clockwise) and which way is inward.
    private struct Side {
        var points: [CGPoint]
        var inward: CGVector
        /// The cut edges of the tissue (right, bottom) rather than folds (top, left).
        var isCut: Bool
    }

    /// The four sides, never quite straight: each wanders inward a little along its length,
    /// the corners are a touch soft, and the cut edges are wavier (and a hair frayed) than
    /// the folds. Measured from the top-left, so resizing extends the edges rather than
    /// stretching them. Everything stays inside `size`.
    private static func sides(in size: CGSize, variation: Variation) -> [Side] {
        let w = size.width, h = size.height
        func inset(_ t: CGFloat, length: CGFloat, seed: CGFloat, cut: Bool) -> CGFloat {
            let gentle = (0.35 * (1 + sin(t / 83 + seed)) + 0.25 * (1 + sin(t / 37 + seed * 2.3))
                + 0.15 * (1 + sin(t / 15 + seed * 4.1))) / 1.5
            let fray = cut ? 0.35 * max(sin(t / 2.3 + seed * 5.7), 0) * max(sin(t / 9.1 + seed), 0) : 0
            let fromCorner = min(t, length - t)
            let corner = 1.8 * pow(max(1 - fromCorner / 16, 0), 2)
            return (cut ? variation.cutWaviness : variation.foldWaviness) * gentle + fray + corner
        }
        // Each side stops a few points short of the corner, so corners are cut softly
        // instead of poking out where two sides meet.
        func run(_ length: CGFloat, _ point: (CGFloat) -> CGPoint) -> [CGPoint] {
            stride(from: 3, through: length - 3, by: 2).map(point)
        }
        return [
            Side(points: run(w) { CGPoint(x: $0, y: inset($0, length: w, seed: variation.sidePhases[0], cut: false)) },
                 inward: CGVector(dx: 0, dy: 1), isCut: false),
            Side(points: run(h) { CGPoint(x: w - inset($0, length: h, seed: variation.sidePhases[1], cut: true), y: $0) },
                 inward: CGVector(dx: -1, dy: 0), isCut: true),
            Side(points: run(w) { CGPoint(x: w - $0, y: h - inset(w - $0, length: w, seed: variation.sidePhases[2], cut: true)) },
                 inward: CGVector(dx: 0, dy: -1), isCut: true),
            Side(points: run(h) { CGPoint(x: inset(h - $0, length: h, seed: variation.sidePhases[3], cut: false), y: h - $0) },
                 inward: CGVector(dx: 1, dy: 0), isCut: false),
        ]
    }

    private static func outline(in size: CGSize, variation: Variation) -> Path {
        Path { path in
            path.addLines(sides(in: size, variation: variation).flatMap(\.points))
            path.closeSubpath()
        }
    }

    /// What the edges look like up close: the folds along the top and left are rounded and
    /// catch the light; the cut edges on the right and bottom are a touch translucent; and
    /// both have small crinkles running in from the edge.
    private static func drawRims(_ outline: Path, in context: inout GraphicsContext, size: CGSize,
                                 variation: Variation, seed: UInt64) {
        let shadow = NapkinPalette.shadow
        for side in sides(in: size, variation: variation) {
            let line = Path { $0.addLines(side.points) }
            func inside(_ amount: CGFloat) -> Path {
                line.offsetBy(dx: side.inward.dx * amount, dy: side.inward.dy * amount)
            }
            if side.isCut {
                // Thin tissue, a touch translucent right at the edge.
                context.stroke(line, with: .color(shadow.opacity(0.05)), lineWidth: 3)
            } else {
                // A fold: a bright rounded lip with a soft shade just inside.
                context.stroke(inside(1.2), with: .color(.white.opacity(0.9)), lineWidth: 1.4)
                context.stroke(inside(3), with: .color(shadow.opacity(0.035)), lineWidth: 2.5)
            }
        }
        drawCrinkles(in: &context, size: size, variation: variation, seed: seed)

        // The very edge, so the napkin reads against light backgrounds too.
        context.stroke(outline, with: .color(shadow.opacity(0.16)), lineWidth: 0.8)
    }

    /// Short creases running in from the edges, where the tissue has crinkled: fading out
    /// as they go in, lit on the side toward the light (top left). More, and longer, on the
    /// cut edges than on the folds.
    private static func drawCrinkles(in context: inout GraphicsContext, size: CGSize,
                                     variation: Variation, seed: UInt64) {
        let shadow = NapkinPalette.shadow
        let allSides = sides(in: size, variation: variation)
        context.drawLayer { (layer: inout GraphicsContext) in
            layer.addFilter(.blur(radius: 0.7))
            for (index, side) in allSides.enumerated() {
                var rng = SplitMix64(seed: seed &+ 0xED6E &+ UInt64(index))
                let inward = side.inward
                // Across the crinkle, toward the light: left on top/bottom, up on the sides.
                let lit = inward.dx == 0 ? CGVector(dx: -1.3, dy: 0) : CGVector(dx: 0, dy: -1.3)
                var i = Int(rng.nextDouble(in: 4..<12))
                while i < side.points.count - 4 {
                    let start = side.points[i]
                    let length = side.isCut ? rng.nextDouble(in: 10..<34) : rng.nextDouble(in: 6..<18)
                    let tilt = rng.nextDouble(in: -0.4..<0.4)
                    let c: CGFloat = cos(tilt)
                    let s: CGFloat = sin(tilt)
                    let dirX: CGFloat = inward.dx * c - inward.dy * s
                    let dirY: CGFloat = inward.dx * s + inward.dy * c
                    let end = CGPoint(x: start.x + dirX * length, y: start.y + dirY * length)
                    let strength = rng.nextDouble(in: 0.5..<1) * (side.isCut ? 1 : 0.55)

                    var crease = Path()
                    crease.move(to: start)
                    crease.addLine(to: end)
                    let creaseColors: [Color] = [shadow.opacity(0.2 * strength), shadow.opacity(0)]
                    let creaseShading = GraphicsContext.Shading.linearGradient(
                        Gradient(colors: creaseColors), startPoint: start, endPoint: end)
                    layer.stroke(crease, with: creaseShading, lineWidth: 1.6)

                    let ridge: Path = crease.offsetBy(dx: lit.dx, dy: lit.dy)
                    let ridgeStart = CGPoint(x: start.x + lit.dx, y: start.y + lit.dy)
                    let ridgeEnd = CGPoint(x: end.x + lit.dx, y: end.y + lit.dy)
                    let ridgeColors: [Color] = [Color.white.opacity(strength), Color.white.opacity(0)]
                    let ridgeShading = GraphicsContext.Shading.linearGradient(
                        Gradient(colors: ridgeColors), startPoint: ridgeStart, endPoint: ridgeEnd)
                    layer.stroke(ridge, with: ridgeShading, lineWidth: 1.2)

                    // Points are 2 apart: a crinkle every 12-40 points on cut edges.
                    i += side.isCut ? Int(rng.nextDouble(in: 6..<20)) : Int(rng.nextDouble(in: 8..<45))
                }
            }
        }
    }

    /// Fills `rect` with `image` repeated, with one copy's top-left corner at `origin`.
    private static func tile(_ image: CGImage, scale: CGFloat, in rect: CGRect, from origin: CGPoint,
                             in context: inout GraphicsContext) {
        context.fill(Path(rect), with: .tiledImage(Image(decorative: image, scale: scale), origin: origin))
    }

    // MARK: Edges

    /// A whisper of shade along the edges so the sheet doesn't look like flat color.
    private static func drawEdges(in context: inout GraphicsContext, size: CGSize) {
        let depth: CGFloat = 28
        let shade = Gradient(colors: [NapkinPalette.shadow.opacity(0.05), NapkinPalette.shadow.opacity(0)])
        let edges: [(CGRect, CGPoint, CGPoint)] = [
            (CGRect(x: 0, y: 0, width: size.width, height: depth), CGPoint(x: 0, y: 0), CGPoint(x: 0, y: depth)),
            (CGRect(x: 0, y: size.height - depth, width: size.width, height: depth),
             CGPoint(x: 0, y: size.height), CGPoint(x: 0, y: size.height - depth)),
            (CGRect(x: 0, y: 0, width: depth, height: size.height), CGPoint(x: 0, y: 0), CGPoint(x: depth, y: 0)),
            (CGRect(x: size.width - depth, y: 0, width: depth, height: size.height),
             CGPoint(x: size.width, y: 0), CGPoint(x: size.width - depth, y: 0)),
        ]
        for (rect, from, to) in edges {
            context.fill(Path(rect), with: .linearGradient(shade, startPoint: from, endPoint: to))
        }
    }
}
