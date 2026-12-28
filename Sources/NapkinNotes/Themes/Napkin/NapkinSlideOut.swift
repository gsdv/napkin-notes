import SwiftUI

/// A new note: the napkin slides out from the screen corner (the one picked for the corner
/// napkin, bottom left by default), tilted like the napkin peeking from there, and comes to
/// rest flat where the note opens.
struct NapkinSlideOut: View {
    /// 0 → 1, linear in time.
    var progress: Double
    var note: OpeningNote

    var body: some View {
        GeometryReader { geometry in
            let pose = Self.pose(progress, note: note, screen: geometry.size)
            NapkinPaper()
                .frame(width: note.frame.width, height: note.frame.height)
                .rotationEffect(.degrees(pose.angle))
                .position(pose.center)
        }
    }

    /// Where the napkin's center is (overlay coordinates, top-left origin) and its tilt
    /// (degrees, clockwise). At `progress == 1` it's exactly the note: centered on its
    /// frame, flat.
    static func pose(_ progress: Double, note: OpeningNote, screen: CGSize) -> (center: CGPoint, angle: Double) {
        // Inward from the corner: +x to the right, +y down.
        let sx: CGFloat = note.corner.isLeft ? 1 : -1
        let sy: CGFloat = note.corner.isBottom ? -1 : 1
        let corner = CGPoint(x: sx > 0 ? 0 : screen.width, y: sy > 0 ? 0 : screen.height)
        // Starts just past the corner, fully off screen however it's turned.
        let reach = hypot(note.frame.width, note.frame.height) / 2 + 24
        let start = CGPoint(x: corner.x - sx * reach, y: corner.y - sy * reach)
        let end = CGPoint(x: note.frame.midX, y: note.frame.midY)

        let t = min(max(progress, 0), 1)
        let travel = 1 - pow(1 - t, 3) // ease out: quick from the corner, gentle landing
        let straighten = 1 - pow(1 - t, 2.2) // turns flat a little behind the slide
        let tilt = 9 * Double(sx * sy) // as the corner napkin leans when it peeks
        return (CGPoint(x: start.x + (end.x - start.x) * travel, y: start.y + (end.y - start.y) * travel),
                tilt * (1 - straighten))
    }
}
