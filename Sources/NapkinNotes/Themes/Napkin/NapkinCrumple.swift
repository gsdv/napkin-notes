import SwiftUI
import simd

// Self-contained (SwiftUI only) so frames can be rendered to PNG outside the app for checking.

// MARK: - Mesh

/// The napkin cut into irregular triangles, and where each of their corners sits when the
/// napkin is scrunched into a ball. Every seed scrunches differently: how tight, how lumpy,
/// which way the folds run.
struct NapkinMesh {
    struct Vertex {
        /// Position on the flat sheet, 0...1 each way.
        var uv: SIMD2<Double>
        /// Position in the ball, in ball radii, relative to the ball's center: the smooth
        /// lumpy ball, plus the folds and roughness that scrunch it (which relax faster).
        var ball: SIMD3<Double>
        var folds: SIMD3<Double>
        /// Extra bend while it opens or closes (strongest halfway), in ball radii.
        var wrinkle: SIMD3<Double>
        /// How deep inside the ball this point is: 0 on the surface, 1 buried.
        var occlusion: Double
        /// When this point moves, 0 (first: the middle) ... 1 (last: edges and corners).
        var delay: Double
    }

    let vertices: [Vertex]
    let triangles: [SIMD3<Int>]
    /// For each vertex, the triangles it's a corner of (for smooth shading).
    let trianglesAt: [[Int]]

    static let columns = 34
    static let rows = 27

    private static let lock = NSLock()
    private static var cache: [UInt64: NapkinMesh] = [:]

    static func mesh(seed: UInt64) -> NapkinMesh {
        lock.lock()
        defer { lock.unlock() }
        if let mesh = cache[seed] { return mesh }
        let mesh = NapkinMesh(seed: seed)
        if cache.count > 32 { cache.removeAll() }
        cache[seed] = mesh
        return mesh
    }

    private init(seed: UInt64) {
        var rng = SplitMix64(seed: seed ^ 0xBA11_0F7A)
        func next(_ range: Range<Double>) -> Double { rng.nextDouble(in: range) }
        func noise(_ salt: UInt64) -> TileNoise {
            TileNoise(seed: UInt32(truncatingIfNeeded: (seed &* 0x9E37_79B9_7F4A_7C15) >> 32 &+ salt))
        }
        let fold = (noise(11), noise(12), noise(13)), lump = noise(14)
        let crinkle = (noise(15), noise(16), noise(17))
        // This napkin's character.
        let tightness = next(0.85..<1.15)
        let lumpiness = next(0.1..<0.22)
        let folding = next(0.3..<0.46)
        let twist = next(-0.5..<0.5)

        var vertices: [Vertex] = []
        for row in 0...Self.rows {
            for column in 0...Self.columns {
                // Jitter the grid so creases don't line up. Edge points only slide along
                // their edge, so the outline stays put.
                var u = Double(column) / Double(Self.columns)
                var v = Double(row) / Double(Self.rows)
                let jitterU = next(-0.3..<0.3) / Double(Self.columns)
                let jitterV = next(-0.3..<0.3) / Double(Self.rows)
                if column > 0 && column < Self.columns { u += jitterU }
                if row > 0 && row < Self.rows { v += jitterV }

                // Wrap the sheet around a ball: its middle faces you, its edges and corners
                // are gathered behind. Then fold it up with noise so it reads as scrunched.
                let centered = SIMD2(2 * u - 1, 2 * v - 1)
                let rho = min(simd_length(centered) / 2.0.squareRoot(), 1)
                let theta = atan2(centered.y, centered.x) + twist
                let phi = Double.pi * 0.94 * pow(rho, 0.8)
                var position = SIMD3(sin(phi) * cos(theta), sin(phi) * sin(theta), cos(phi))
                let fu = Float(u), fv = Float(v)
                let folds = SIMD3(Double(fold.0.fbm(fu, fv, cells: 5, octaves: 2)),
                                  Double(fold.1.fbm(fu, fv, cells: 5, octaves: 2)),
                                  Double(fold.2.fbm(fu, fv, cells: 5, octaves: 2)))
                // Small crinkles all over: tissue never folds in just a few big planes.
                let crinkles = SIMD3(Double(crinkle.0.fbm(fu, fv, cells: 13, octaves: 2)),
                                     Double(crinkle.1.fbm(fu, fv, cells: 13, octaves: 2)),
                                     Double(crinkle.2.fbm(fu, fv, cells: 13, octaves: 2)))
                let roughness = SIMD3(next(-1..<1), next(-1..<1), next(-1..<1))
                position *= tightness * (1 + lumpiness * Double(lump.fbm(fu, fv, cells: 3, octaves: 2)))
                let scrunch = folds * folding + crinkles * 0.13 + roughness * 0.04

                vertices.append(Vertex(
                    uv: SIMD2(u, v),
                    ball: position,
                    folds: scrunch,
                    wrinkle: SIMD3(folds.x * 0.14, folds.y * 0.14, folds.z * 0.55 + roughness.z * 0.12),
                    occlusion: max(min((1.12 - simd_length(position + scrunch)) / 0.55, 1), 0),
                    delay: min(rho * 0.85 + next(0..<0.15), 1)
                ))
            }
        }

        var triangles: [SIMD3<Int>] = []
        let stride = Self.columns + 1
        func length(_ i: Int, _ j: Int) -> Double {
            simd_length((vertices[i].uv - vertices[j].uv) * SIMD2(Double(Self.columns), Double(Self.rows)))
        }
        for row in 0..<Self.rows {
            for column in 0..<Self.columns {
                let a = row * stride + column, b = a + 1, c = a + stride, d = c + 1
                // Split along the shorter diagonal, so no facet is a thin sliver.
                if length(a, d) < length(b, c) {
                    triangles += [SIMD3(a, b, d), SIMD3(a, d, c)]
                } else {
                    triangles += [SIMD3(a, b, c), SIMD3(b, d, c)]
                }
            }
        }
        var trianglesAt = [[Int]](repeating: [], count: vertices.count)
        for (index, triangle) in triangles.enumerated() {
            trianglesAt[triangle.x].append(index)
            trianglesAt[triangle.y].append(index)
            trianglesAt[triangle.z].append(index)
        }
        self.vertices = vertices
        self.triangles = triangles
        self.trianglesAt = trianglesAt
    }
}

// MARK: - Drawing

/// Draws the napkin somewhere between flat and scrunched into a ball. Each facet shows its
/// own piece of the flat napkin (a picture of exactly what the note looks like), so when
/// everything is flat it's identical to the note itself.
enum NapkinCrumple {
    /// One moment of the animation.
    struct Pose {
        /// Per point, 0 (in the ball) ... 1 (flat).
        var openness: (NapkinMesh.Vertex) -> Double
        /// Ball radius, in points.
        var radius: Double
        /// How far the ball has moved from the napkin's center.
        var offset: CGVector = .zero
        var rotation = simd_quatd(angle: 0, axis: SIMD3(0, 0, 1))
        var scale: Double = 1
        var opacity: Double = 1
    }

    /// Toward the light: top left (y points down), a little in front.
    private static let light = simd_normalize(SIMD3<Double>(-0.45, -0.62, 0.95))
    /// Shade on white tissue: light and warm (it's thin, and light gets through).
    private static let shadeColor = Color(red: 0.46, green: 0.42, blue: 0.37)
    /// Facets meeting at a sharper angle than this keep a crisp crease between them; gentler
    /// bends are shaded smoothly across.
    private static let creaseAngle = cos(48 * Double.pi / 180)

    /// `paper` is the flat napkin, drawn at `sheet.size`; `sheet` is where it lies when flat.
    static func draw(_ mesh: NapkinMesh, paper: GraphicsContext.ResolvedImage, sheet: CGRect,
                     pose: Pose, in context: inout GraphicsContext) {
        guard sheet.width > 1, sheet.height > 1 else { return }
        let width = Double(sheet.width), height = Double(sheet.height)
        let radius = pose.radius
        let focal = 3.2 * max(width, height)
        let ball = CGPoint(x: sheet.midX + pose.offset.dx, y: sheet.midY + pose.offset.dy)

        var points: [SIMD3<Double>] = []
        var openness: [Double] = []
        points.reserveCapacity(mesh.vertices.count)
        openness.reserveCapacity(mesh.vertices.count)
        for vertex in mesh.vertices {
            let open = pose.openness(vertex)
            let flat = SIMD3(vertex.uv.x * width - width / 2, vertex.uv.y * height - height / 2, 0)
            // The ball's shape gives way to the flat sheet; the sharp folds relax sooner, so
            // a half-open napkin is wavy paper, not shards.
            var point = simd_mix(vertex.ball * radius, flat, SIMD3(repeating: open))
            point += vertex.folds * radius * (1 - open) * (1 - open)
            point += vertex.wrinkle * radius * sin(.pi * open)
            points.append(pose.rotation.act(point) * pose.scale)
            openness.append(open)
        }
        // Perspective fades out as each point lands flat, so the flat napkin isn't shifted by
        // a fraction of a pixel against the real one.
        let projected = points.indices.map { i -> CGPoint in
            let k = focal / (focal - points[i].z * (1 - openness[i]))
            return CGPoint(x: ball.x + points[i].x * k, y: ball.y + points[i].y * k)
        }

        var layer = context
        layer.opacity = pose.opacity

        // Back to front.
        let depth = mesh.triangles.map { points[$0.x].z + points[$0.y].z + points[$0.z].z }
        let order = mesh.triangles.indices.sorted { depth[$0] < depth[$1] }
        let source = mesh.vertices.map { CGPoint(x: $0.uv.x * width, y: $0.uv.y * height) }
        let paperBounds = CGRect(origin: .zero, size: sheet.size)

        // Facet normals (consistently wound, so neighbors can be compared), then the light
        // at each corner of each facet from the normals around that corner: smooth across
        // gentle bends, a crisp line along real creases.
        let normals = mesh.triangles.map { t -> SIMD3<Double> in
            let n = simd_cross(points[t.y] - points[t.x], points[t.z] - points[t.x])
            let length = simd_length(n)
            return length > 1e-9 ? n / length : SIMD3(0, 0, 1)
        }
        func shade(at vertex: Int, of facet: Int) -> Double {
            let own = normals[facet]
            var sum = SIMD3<Double>(repeating: 0)
            for other in mesh.trianglesAt[vertex] where simd_dot(normals[other], own) > creaseAngle {
                sum += normals[other]
            }
            var normal = simd_length(sum) > 1e-9 ? simd_normalize(sum) : own
            if own.z < 0 { normal = -normal } // paper looks the same from both sides
            let lit = simd_dot(normal, light) - light.z
            let open = openness[vertex]
            let buried = mesh.vertices[vertex].occlusion * (1 - open) * (1 - open)
            return lit * 0.85 - buried * 0.35
        }

        layer.drawLayer { layer in
            for index in order {
                let triangle = mesh.triangles[index]
                let ids = [triangle.x, triangle.y, triangle.z]
                let target = ids.map { projected[$0] }
                guard let transform = affine(from: ids.map { source[$0] }, to: target) else { continue }

                // The facet's own piece of the paper, overlapping its neighbors a hair so no
                // hairline gaps show between them.
                // A hard-edged clip: every pixel belongs to exactly one facet, so neighbors
                // never blend unshaded paper into each other's soft edges (that shows as a web
                // of light seams). The napkin's own outline stays smooth: the paper picture
                // carries it.
                let outline = dilated(target, by: 0.5)
                var facet = layer
                facet.clip(to: outline, style: FillStyle(antialiased: false))
                var texture = facet
                texture.concatenate(transform)
                texture.draw(paper, in: paperBounds)

                // Light and shade, blended across the facet from its corners; only on the
                // paper itself (`sourceAtop`), not past its edges. Flat paper gets none.
                let values = ids.map { shade(at: $0, of: index) }
                guard values.contains(where: { abs($0) > 0.002 }) else { continue }
                facet.blendMode = .sourceAtop
                facet.fill(Path(outline.boundingRect.insetBy(dx: -1, dy: -1)), with: gradient(values, at: target))
            }
        }
    }

    /// Shade (negative) or shine (positive) as a color over the paper.
    private static func tint(_ value: Double) -> Color {
        value < 0 ? shadeColor.opacity(min(-value, 0.45)) : .white.opacity(min(value * 1.3, 0.5))
    }

    /// Light that varies evenly across a triangle is a linear gradient: the three corner
    /// values fix its direction and its ends.
    private static func gradient(_ values: [Double], at corners: [CGPoint]) -> GraphicsContext.Shading {
        let d1 = CGPoint(x: corners[1].x - corners[0].x, y: corners[1].y - corners[0].y)
        let d2 = CGPoint(x: corners[2].x - corners[0].x, y: corners[2].y - corners[0].y)
        let e1 = values[1] - values[0], e2 = values[2] - values[0]
        let det = Double(d1.x * d2.y - d1.y * d2.x)
        let mean = values.reduce(0, +) / 3
        guard abs(det) > 1e-6 else { return .color(tint(mean)) }
        // Change in value per point, along x and y.
        let gx = (e1 * Double(d2.y) - e2 * Double(d1.y)) / det
        let gy = (Double(d1.x) * e2 - Double(d2.x) * e1) / det
        let slope = (gx * gx + gy * gy).squareRoot()
        let low = values.min()!, high = values.max()!
        guard slope > 1e-6, high - low > 0.004 else { return .color(tint(mean)) }
        func at(_ value: Double) -> CGPoint {
            let t = (value - values[0]) / (slope * slope)
            return CGPoint(x: Double(corners[0].x) + gx * t, y: Double(corners[0].y) + gy * t)
        }
        var stops: [Gradient.Stop] = [.init(color: tint(low), location: 0)]
        if low < 0, high > 0 {
            // Through "no change" where shade turns into shine.
            stops.append(.init(color: .clear, location: -low / (high - low)))
        }
        stops.append(.init(color: tint(high), location: 1))
        return .linearGradient(Gradient(stops: stops), startPoint: at(low), endPoint: at(high))
    }

    /// The transform taking triangle `s` onto triangle `t`, or `nil` if `s` is degenerate.
    private static func affine(from s: [CGPoint], to t: [CGPoint]) -> CGAffineTransform? {
        let s1 = CGPoint(x: s[1].x - s[0].x, y: s[1].y - s[0].y)
        let s2 = CGPoint(x: s[2].x - s[0].x, y: s[2].y - s[0].y)
        let t1 = CGPoint(x: t[1].x - t[0].x, y: t[1].y - t[0].y)
        let t2 = CGPoint(x: t[2].x - t[0].x, y: t[2].y - t[0].y)
        let det = s1.x * s2.y - s2.x * s1.y
        guard abs(det) > 1e-9 else { return nil }
        // M * [s1 s2] = [t1 t2]  →  M = [t1 t2] * inverse([s1 s2])
        let a = (t1.x * s2.y - t2.x * s1.y) / det
        let c = (t2.x * s1.x - t1.x * s2.x) / det
        let b = (t1.y * s2.y - t2.y * s1.y) / det
        let d = (t2.y * s1.x - t1.y * s2.x) / det
        return CGAffineTransform(a: a, b: b, c: c, d: d,
                                 tx: t[0].x - a * s[0].x - c * s[0].y,
                                 ty: t[0].y - b * s[0].x - d * s[0].y)
    }

    private static func dilated(_ points: [CGPoint], by amount: CGFloat) -> Path {
        let cx = (points[0].x + points[1].x + points[2].x) / 3
        let cy = (points[0].y + points[1].y + points[2].y) / 3
        return Path { path in
            for (i, p) in points.enumerated() {
                let dx = p.x - cx, dy = p.y - cy
                let length = max((dx * dx + dy * dy).squareRoot(), 0.001)
                let q = CGPoint(x: p.x + dx / length * amount, y: p.y + dy / length * amount)
                if i == 0 { path.move(to: q) } else { path.addLine(to: q) }
            }
            path.closeSubpath()
        }
    }

    static func clamp(_ x: Double) -> Double { min(max(x, 0), 1) }
    static func smootherstep(_ t: Double) -> Double { t * t * t * (t * (t * 6 - 15) + 10) }
}

// MARK: - Closing

/// A deleted note: scrunched up (edges first), tossed up a little, then dropped off the
/// bottom of the screen, spinning.
struct NapkinTossAway: View {
    /// 0 → 1, linear in time.
    var progress: Double
    var note: ClosingNote
    var stickyNote: StickyNoteColor? = nil

    @Environment(\.noteSeed) private var seed
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geometry in
            let paper = NapkinSheetImage.image(size: note.frame.size, scale: displayScale, seed: seed,
                                               content: note.content, contentFrame: note.contentFrame,
                                               contentScale: note.contentScale, stickyNote: stickyNote)
            let mesh = NapkinMesh.mesh(seed: seed ^ 0xC105E)
            let pose = Self.pose(progress, seed: seed, sheet: note.frame, screen: geometry.size)
            Canvas { context, _ in
                NapkinCrumple.draw(mesh, paper: context.resolve(paper), sheet: note.frame, pose: pose, in: &context)
            }
        }
    }

    static func pose(_ progress: Double, seed: UInt64, sheet: CGRect, screen: CGSize) -> NapkinCrumple.Pose {
        typealias C = NapkinCrumple
        var rng = SplitMix64(seed: seed ^ 0x7055)
        let axis = simd_normalize(SIMD3(rng.nextDouble(in: -1..<1), rng.nextDouble(in: -1..<1), rng.nextDouble(in: -0.4..<0.4)))
        let twist = rng.nextDouble(in: 0.5..<1.0)
        let spinRate = rng.nextDouble(in: 4..<7) * (rng.nextDouble(in: 0..<1) < 0.5 ? -1 : 1)
        let drift = rng.nextDouble(in: 60..<170) * (rng.nextDouble(in: 0..<1) < 0.5 ? -1 : 1)

        let radius = 0.2 * Double(min(sheet.width, sheet.height))
        // Scrunched up first: edges and corners fold in before the middle.
        let crumpleEnd = 0.36, flightStart = 0.3
        let squeeze = C.clamp(progress / crumpleEnd)
        // Then a short toss up and a fall off the bottom: y(t) = -up·t + down·t², with the
        // top of the arc `apex` above the start and the ball fully off screen at t = 1.
        let flight = C.clamp((progress - flightStart) / (1 - flightStart))
        let start = Double(sheet.midY)
        let apex = max(30, min(0.12 * Double(screen.height), start - radius - 8))
        let drop = Double(screen.height) - start + radius * 2.5
        let b = (2 * drop + 4 * apex + ((2 * drop + 4 * apex) * (2 * drop + 4 * apex) - 4 * drop * drop).squareRoot()) / 2
        let a = b - drop

        return C.Pose(
            openness: { 1 - C.smootherstep(C.clamp((squeeze - (1 - $0.delay) * 0.25) / 0.75)) },
            radius: radius,
            offset: CGVector(dx: drift * flight * flight, dy: -a * flight + b * flight * flight),
            rotation: simd_quatd(angle: twist * C.smootherstep(squeeze) + spinRate * flight * flight, axis: axis)
        )
    }
}

/// Delete All: one crumpled ball per note (up to five), starting just above the top of the
/// screen and falling past the bottom, spread across it, each a moment after another,
/// spinning as they go. They start as balls: no scrunching up first.
struct NapkinRainAway: View {
    /// 0 → 1, linear in time.
    var progress: Double
    var notes: [ClosingNote]
    var stickyNote: StickyNoteColor? = nil

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geometry in
            let balls = notes.prefix(5).enumerated().map { index, note in
                (note: note,
                 paper: NapkinSheetImage.image(size: note.frame.size, scale: displayScale, seed: note.seed,
                                               content: note.content, contentFrame: note.contentFrame,
                                               contentScale: note.contentScale, stickyNote: stickyNote),
                 mesh: NapkinMesh.mesh(seed: note.seed ^ 0xC105E),
                 fall: Self.fall(progress, index: index, count: min(notes.count, 5), note: note,
                                 screen: geometry.size))
            }
            Canvas { context, _ in
                for ball in balls {
                    NapkinCrumple.draw(ball.mesh, paper: context.resolve(ball.paper), sheet: ball.fall.sheet,
                                       pose: ball.fall.pose, in: &context)
                }
            }
        }
    }

    /// Where ball `index` of `count` is at `progress`: `sheet` centers it where it starts.
    static func fall(_ progress: Double, index: Int, count: Int, note: ClosingNote,
                     screen: CGSize) -> (sheet: CGRect, pose: NapkinCrumple.Pose) {
        typealias C = NapkinCrumple
        var rng = SplitMix64(seed: note.seed ^ 0xFA11)
        let axis = simd_normalize(SIMD3(rng.nextDouble(in: -1..<1), rng.nextDouble(in: -1..<1), rng.nextDouble(in: -0.5..<0.5)))
        let startAngle = rng.nextDouble(in: 0..<(2 * .pi))
        let spin = rng.nextDouble(in: 3..<6) * (rng.nextDouble(in: 0..<1) < 0.5 ? -1 : 1)
        let drift = rng.nextDouble(in: 20..<90) * (rng.nextDouble(in: 0..<1) < 0.5 ? -1 : 1)
        let jitter = rng.nextDouble(in: -0.35..<0.35)
        let size = rng.nextDouble(in: 0.9..<1.1)

        let radius = 0.2 * Double(min(note.frame.width, note.frame.height)) * size
        // Spread across the screen in lanes, in a shuffled order so they don't fall left to
        // right; each lane a little off its center.
        let lane = (Double(index) + 0.5 + jitter) / Double(count)
        let x = Double(screen.width) * min(max(lane, 0.08), 0.92)
        let start = -radius * 1.6 // just out of sight above the top
        let order = [0, 3, 1, 4, 2].filter { $0 < count }[index % count]
        let delay = count > 1 ? 0.32 * Double(order) / Double(count - 1) : 0
        // Falling from rest: y(t) = drop·t², fully below the bottom at t = 1.
        let t = C.clamp((progress - delay) / (1 - 0.32))
        let drop = Double(screen.height) - start + radius * 1.6

        let sheet = CGRect(x: x - Double(note.frame.width) / 2, y: start - Double(note.frame.height) / 2,
                           width: note.frame.width, height: note.frame.height)
        let pose = C.Pose(
            openness: { _ in 0 },
            radius: radius,
            offset: CGVector(dx: drift * t, dy: drop * t * t),
            rotation: simd_quatd(angle: startAngle + spin * t, axis: axis)
        )
        return (sheet, pose)
    }
}

// MARK: - Paper picture

/// The flat napkin for one note (its own creases and edges, and what's written on it),
/// rendered once per size so every facet of the animation can draw its piece of it.
@MainActor
enum NapkinSheetImage {
    private struct Key: Hashable {
        var width: CGFloat, height: CGFloat, scale: CGFloat, seed: UInt64
        var stickyNote: StickyNoteColor?
        var content: ObjectIdentifier?
    }
    private static var cache: [Key: Image] = [:]

    static func image(size: CGSize, scale: CGFloat, seed: UInt64, content: CGImage? = nil,
                      contentFrame: CGRect = .zero, contentScale: CGFloat = 2,
                      stickyNote: StickyNoteColor? = nil) -> Image {
        let key = Key(width: size.width, height: size.height, scale: scale, seed: seed,
                      stickyNote: stickyNote, content: content.map { ObjectIdentifier($0) })
        if let image = cache[key] { return image }
        let renderer = ImageRenderer(content:
            ZStack(alignment: .topLeading) {
                if let stickyNote { StickyNotePaper(color: stickyNote) } else { NapkinPaper() }
                if let content {
                    Image(decorative: content, scale: contentScale)
                        .offset(x: contentFrame.minX, y: contentFrame.minY)
                }
            }
            .environment(\.noteSeed, seed)
            .frame(width: max(size.width, 1), height: max(size.height, 1), alignment: .topLeading)
            .clipped())
        renderer.scale = scale
        let image = renderer.cgImage.map { Image(decorative: $0, scale: scale) } ?? Image(systemName: "square")
        if cache.count > 8 { cache.removeAll() }
        cache[key] = image
        return image
    }
}
