import CoreGraphics
import Foundation
import simd

/// A lightweight sheet on a table. Distances are in grid cells. Short links
/// resist stretching, diagonals resist shear and weaker two-cell links let
/// the sheet buckle instead of compressing flat under the moving finger.
final class TissueSheet {
    static let columns = 61, rows = 45
    private typealias Point = SIMD3<Float>
    private struct Link {
        let a: Int, b: Int
        let length: Float, stiffness: Float
    }

    private static let links: [Link] = {
        var result = [Link]()
        for y in 0..<rows {
            for x in 0..<columns {
                let i = y * columns + x
                func connect(_ offset: Int, _ length: Float, _ stiffness: Float) {
                    result.append(Link(a: i, b: i - offset, length: length, stiffness: stiffness))
                }
                if x > 0 { connect(1, 1, 1) }
                if y > 0 { connect(columns, 1, 1) }
                if y > 0 && x > 0 { connect(columns + 1, sqrt(2), 0.85) }
                if y > 0 && x + 1 < columns { connect(columns - 1, sqrt(2), 0.85) }
                if x > 1 { connect(2, 2, 0.09) }
                if y > 1 { connect(2 * columns, 2, 0.09) }
            }
        }
        return result
    }()

    private var positions = [Point]()
    private var previous: [Point]
    private let pin: Int
    private let origin: Point
    private var hand = Point.zero
    private var accumulator = 0.0
    private let resizing: Bool
    private(set) var field: [SIMD4<Float>]

    init(grip: CGPoint, size: CGSize, resizing: Bool, seed: UInt64) {
        let w = Self.columns, h = Self.rows
        let x = min(w-1, max(0, Int((grip.x / size.width * CGFloat(w-1)).rounded())))
        let y = min(h-1, max(0, Int((grip.y / size.height * CGFloat(h-1)).rounded())))
        pin = y*w + x
        origin = Point(Float(x), Float(y), 0)
        self.resizing = resizing
        field = Array(repeating: .zero, count: w*h)
        var rng = SplitMix64(seed: seed)
        for row in 0..<h {
            for column in 0..<w {
                // Small variations in the fibers break the symmetry of the first buckle.
                positions.append(Point(Float(column), Float(row), Float(rng.nextDouble(in: 0.01..<0.13))))
            }
        }
        previous = positions
    }

    func advance(pull: CGVector, seconds: Double) {
        let direction = SIMD2(Float(pull.dx), Float(pull.dy))
        let strength = min(1, simd_length(direction))
        let lift = (resizing ? 7.6 : Float(9.4)) * min(1, strength * 1.2 + 0.36)
        let target = Point(direction.x * 6, direction.y * 5, lift)
        // Fixed substeps keep the sheet stiffness independent of the display rate.
        accumulator += min(seconds, 1.0 / 30)
        while accumulator >= 1.0 / 120 {
            accumulator -= 1.0 / 120
            let movement = target - hand
            hand += movement * min(0.105, 0.37 / max(0.001, simd_length(movement)))
            step()
        }
        updateField(strength: strength)
    }

    private func step() {
        let held = origin + hand, pin = pin
        // Straight through the memory: this runs tens of thousands of links per frame.
        positions.withUnsafeMutableBufferPointer { positions in
            previous.withUnsafeMutableBufferPointer { previous in
                Self.links.withUnsafeBufferPointer { links in
                    Self.step(positions, previous, links, pin: pin, held: held)
                }
            }
        }
    }

    private static func step(_ positions: UnsafeMutableBufferPointer<Point>,
                             _ previous: UnsafeMutableBufferPointer<Point>,
                             _ links: UnsafeBufferPointer<Link>, pin: Int, held: Point) {
        for i in positions.indices {
            let p = positions[i]
            // Table contact adds friction. Airborne parts keep their momentum.
            let velocity = (p - previous[i]) * (p.z < 0.01 ? 0.83 : Float(0.96))
            previous[i] = p
            positions[i] = p + velocity + Point(0, 0, -0.017)
        }
        for pass in 0..<6 {
            positions[pin] = held
            // Reverse the traversal to avoid bias toward one diagonal.
            for j in links.indices {
                let link = links[pass.isMultiple(of: 2) ? j : links.count - 1 - j]
                let d = positions[link.a] - positions[link.b]
                let correction = d * (0.5 * link.stiffness * (1 - link.length / max(0.001, simd_length(d))))
                positions[link.a] -= correction
                positions[link.b] += correction
            }
            for i in positions.indices { positions[i].z = max(0, positions[i].z) }
        }
        positions[pin] = held
    }

    /// XY is displacement relative to the grip, Z is fold lighting, and W
    /// keeps the pull strength at release so the crease fade has a stable start.
    private func updateField(strength: Float) {
        let w = Self.columns, h = Self.rows
        let sun = simd_normalize(Point(-0.65, -0.7, 0.65))
        for y in 0..<h {
            for x in 0..<w {
                let i = y*w + x
                let p = positions[i]
                let dx = positions[i + (x < w-1 ? 1 : 0)] - positions[i - (x > 0 ? 1 : 0)]
                let dy = positions[i + (y < h-1 ? w : 0)] - positions[i - (y > 0 ? w : 0)]
                let n = simd_cross(dx, dy)
                let light = simd_dot(n, sun) / max(0.001, simd_length(n)) - sun.z
                let displacement = p - Point(Float(x), Float(y), 0) - hand
                let distance = simd_length(Point(Float(x), Float(y), 0) - origin)
                let falloff = resizing ? max(0, 1 - distance / 42) : 1
                field[i] = SIMD4(displacement.x, displacement.y, light * falloff, strength)
            }
        }
    }
}
