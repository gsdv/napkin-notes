import SwiftUI

enum StickyNoteColor: String, CaseIterable {
    case canary, peach, pink, lilac, sky, mint

    var paper: Color {
        switch self {
        case .canary: Color(red: 1, green: 0.956, blue: 0.56)
        case .peach: Color(red: 1, green: 0.79, blue: 0.56)
        case .pink: Color(red: 1, green: 0.74, blue: 0.81)
        case .lilac: Color(red: 0.86, green: 0.79, blue: 1)
        case .sky: Color(red: 0.69, green: 0.88, blue: 1)
        case .mint: Color(red: 0.74, green: 0.94, blue: 0.74)
        }
    }
}

struct StickyNoteTheme: NoteTheme {
    static let id = "sticky-note"
    var id: String { Self.id }
    var name: String { "Sticky Note" }
    var colorScheme: ColorScheme? { .light }
    var windowBackground: AnyShapeStyle { AnyShapeStyle(Color.clear) }
    var isPaper: Bool { true }
    var animationSettingName: String? { "Animations" }

    private let ink = NapkinTheme()
    var editor: EditorStyle {
        var style = ink.editor
        style.selectionColor = NSColor.systemBlue.withAlphaComponent(0.28)
        style.rightTextPadding = 0
        style.bottomMargin = 0
        return style
    }
    var fontOptions: [FontOption] { ink.fontOptions }
    var toolbar: ToolbarStyle { ink.toolbar }
    var copyButtonStyle: InkCopyButtonStyle { ink.copyButtonStyle }
    func icon(_ icon: NoteIcon) -> AnyView? { ink.icon(icon) }

    func decoration() -> some View {
        StickyNotePaper(color: ThemeStore.shared.stickyNoteColor)
    }

    var closing: OpeningAnimation? { ink.closing }
    func closingOverlay(progress: Double, note: ClosingNote) -> NapkinTossAway {
        NapkinTossAway(progress: progress, note: note, stickyNote: ThemeStore.shared.stickyNoteColor)
    }
    var deleteAll: OpeningAnimation? { ink.deleteAll }
    func deleteAllOverlay(progress: Double, notes: [ClosingNote]) -> NapkinRainAway {
        NapkinRainAway(progress: progress, notes: notes, stickyNote: ThemeStore.shared.stickyNoteColor)
    }
}

/// The adhesive holds the top flush. Only the free edge curls up, catching
/// a thin highlight.
struct StickyNotePaper: View {
    let color: StickyNoteColor
    @Environment(\.noteSeed) private var seed

    var body: some View {
        Canvas { [seed] context, size in
            let w = size.width, h = size.height
            let bias = CGFloat(seed & 255) / 255
            let left = h - 1.6 - 3 * bias
            let right = h - 4.6 + 3 * bias
            var sheet = Path()
            sheet.move(to: .zero)
            sheet.addLine(to: CGPoint(x: w, y: 0))
            sheet.addLine(to: CGPoint(x: w, y: h - 42))
            sheet.addQuadCurve(to: CGPoint(x: w - 1.5, y: right), control: CGPoint(x: w, y: h - 14))
            sheet.addQuadCurve(to: CGPoint(x: 1.5, y: left), control: CGPoint(x: w * 0.5, y: h + 2.6))
            sheet.addQuadCurve(to: CGPoint(x: 0, y: h - 42), control: CGPoint(x: 0, y: h - 14))
            sheet.closeSubpath()

            context.fill(sheet, with: .color(color.paper))
            context.fill(sheet, with: .linearGradient(Gradient(stops: [
                .init(color: .black.opacity(0.048), location: 0),
                .init(color: .black.opacity(0.035), location: 0.12),
                .init(color: .clear, location: 0.19),
                .init(color: .white.opacity(0.06), location: 0.5),
                .init(color: .clear, location: 1)
            ]), startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
            context.drawLayer { grain in
                grain.opacity = 0.23
                grain.fill(sheet, with: .tiledImage(Image(decorative: NapkinTexture.grain,
                                                           scale: NapkinTexture.grainScale)))
            }
            let bottom = CGPoint(x: 0, y: h)
            context.fill(sheet, with: .linearGradient(Gradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black.opacity(0.055), location: 0.64),
                .init(color: .white.opacity(0.29), location: 1)
            ]), startPoint: CGPoint(x: 0, y: h - 38), endPoint: bottom))
            context.stroke(sheet, with: .color(.white.opacity(0.36)), lineWidth: 0.6)
        }
    }
}
