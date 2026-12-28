import SwiftUI

/// An icon drawn as if by hand with a pencil: wobbly strokes that don't quite meet, gone
/// over twice. Each icon is a few strokes in a 20 × 20 box; the wobble is fixed per icon,
/// so it looks the same every time it's drawn.
struct NapkinSketchIcon: View {
    let icon: NoteIcon
    var color: Color
    var size: CGFloat = 18

    var body: some View {
        Canvas { context, canvas in
            let scale = canvas.width / 20
            context.scaleBy(x: scale, y: scale)
            let strokes = Self.strokes(icon)
            let width: CGFloat = icon == .bold ? 2.1 : 1.45
            for (index, stroke) in strokes.enumerated() {
                let salt = CGFloat(index) * 1.7 + CGFloat(Self.salt(icon))
                // A firm line, then a lighter second pass that doesn't quite follow it.
                context.stroke(Self.sketch(stroke, salt: salt, wobble: 0.3), with: .color(color.opacity(0.92)),
                               style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
                context.stroke(Self.sketch(stroke, salt: salt + 9.3, wobble: 0.45), with: .color(color.opacity(0.4)),
                               style: StrokeStyle(lineWidth: width * 0.55, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    // MARK: Sketching

    /// A stroke through `points`, densified so even straight lines waver a little, and
    /// smoothed with curves so it reads as a pencil line rather than a polyline. The ends
    /// overshoot slightly, the way a quick line does.
    private static func sketch(_ points: [CGPoint], salt: CGFloat, wobble: CGFloat) -> Path {
        guard points.count > 1 else { return Path() }
        var dense: [CGPoint] = []
        var travelled: CGFloat = 0
        for (a, b) in zip(points, points.dropFirst()) {
            let length = hypot(b.x - a.x, b.y - a.y)
            let steps = max(Int(length / 1.1), 1)
            for step in 0..<steps {
                let t = CGFloat(step) / CGFloat(steps)
                let d = travelled + length * t
                let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                dense.append(CGPoint(x: p.x + wobble * (sin(d * 0.9 + salt) * 0.7 + sin(d * 2.3 + salt * 1.9) * 0.3),
                                     y: p.y + wobble * (sin(d * 0.8 + salt * 2.7) * 0.7 + sin(d * 2.1 + salt) * 0.3)))
            }
            travelled += length
        }
        dense.append(points[points.count - 1])

        // Overshoot the ends a touch (not on closed shapes).
        let closed = hypot(points[0].x - points[points.count - 1].x, points[0].y - points[points.count - 1].y) < 0.01
        if !closed, dense.count > 1 {
            dense[0] = extend(dense[0], from: dense[1], by: 0.5)
            dense[dense.count - 1] = extend(dense[dense.count - 1], from: dense[dense.count - 2], by: 0.6)
        }

        return Path { path in
            path.move(to: dense[0])
            for i in 1..<dense.count - 1 {
                let mid = CGPoint(x: (dense[i].x + dense[i + 1].x) / 2, y: (dense[i].y + dense[i + 1].y) / 2)
                path.addQuadCurve(to: mid, control: dense[i])
            }
            path.addLine(to: dense[dense.count - 1])
        }
    }

    private static func extend(_ p: CGPoint, from q: CGPoint, by amount: CGFloat) -> CGPoint {
        let dx = p.x - q.x, dy = p.y - q.y
        let length = max(hypot(dx, dy), 0.001)
        return CGPoint(x: p.x + dx / length * amount, y: p.y + dy / length * amount)
    }

    private static func salt(_ icon: NoteIcon) -> Int {
        NoteIcon.allCases.firstIndex(of: icon) ?? 0
    }

    // MARK: Shapes

    private static func strokes(_ icon: NoteIcon) -> [[CGPoint]] {
        switch icon {
        case .bold:
            return [
                [p(6.6, 4), p(6.5, 16.2)],
                [p(6.3, 4.1), p(10.4, 4)] + arc(10.4, 6.9, 2.9, 2.9, from: -90, to: 90) + [p(6.6, 9.8)],
                [p(6.6, 9.8), p(10.9, 9.8)] + arc(10.9, 13, 3.2, 3.2, from: -90, to: 90) + [p(6.3, 16.2)],
            ]
        case .italic:
            return [[p(12.5, 4.2), p(8.1, 15.9)], [p(9.7, 4), p(15, 4.1)], [p(5.3, 16), p(10.7, 15.9)]]
        case .strikethrough:
            return [
                arc(10, 7.1, 3.6, 3, from: -25, to: -270) + arc(10, 13.1, 3.6, 3, from: -90, to: 155),
                [p(3.4, 10.2), p(16.6, 10)],
            ]
        case .link:
            return [capsule(7.6, 12.4, length: 6.4, radius: 2.5, angle: -45),
                    capsule(12.4, 7.6, length: 6.4, radius: 2.5, angle: -45)]
        case .delete:
            return [
                [p(3.8, 5.6), p(16.2, 5.4)],
                [p(8, 5.4), p(8.2, 3.4), p(11.8, 3.4), p(12, 5.4)],
                [p(5.4, 5.9), p(6.4, 16.6), p(13.6, 16.6), p(14.6, 5.9)],
                [p(8.6, 8.3), p(8.9, 14.3)],
                [p(11.4, 8.3), p(11.1, 14.3)],
            ]
        case .copy:
            return [
                [p(7.1, 6.2), p(7, 3.3), p(15.7, 3.4), p(15.6, 12.7), p(13.2, 12.6)],
                [p(4.4, 7.3), p(13.1, 7.4), p(13, 16.7), p(4.3, 16.6), p(4.4, 7.3)],
            ]
        case .copied:
            return [[p(4.2, 10.5), p(8.2, 14.6), p(15.9, 5.1)]]
        }
    }

    private static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    /// Points along an ellipse, angles in degrees (0 = right, 90 = down).
    private static func arc(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat,
                            from start: CGFloat, to end: CGFloat) -> [CGPoint] {
        let steps = max(Int(abs(end - start) / 15), 2)
        return (0...steps).map { i in
            let a = (start + (end - start) * CGFloat(i) / CGFloat(steps)) * .pi / 180
            return CGPoint(x: cx + rx * cos(a), y: cy + ry * sin(a))
        }
    }

    /// A closed stadium shape: two half circles `length` apart, turned by `angle` degrees.
    private static func capsule(_ cx: CGFloat, _ cy: CGFloat, length: CGFloat, radius: CGFloat,
                                angle: CGFloat) -> [CGPoint] {
        let half = length / 2
        let local = arc(half, 0, radius, radius, from: -90, to: 90)
            + arc(-half, 0, radius, radius, from: 90, to: 270)
        let a = angle * .pi / 180
        let points = local.map { q in
            CGPoint(x: cx + q.x * cos(a) - q.y * sin(a), y: cy + q.x * sin(a) + q.y * cos(a))
        }
        return points + [points[0]]
    }
}
