import AppKit
import SwiftUI

/// A paper napkin: soft white tissue with a ribbed border along two edges, and
/// ballpoint-blue ink.
struct NapkinTheme: NoteTheme {
    static let id = "napkin"

    var id: String { Self.id }
    var name: String { "Napkin" }

    /// Starts computing the paper texture as soon as the theme is registered (app launch).
    init() { NapkinTexture.prewarm() }

    /// Paper is always light, so dark text keeps its contrast in Dark Mode too.
    var colorScheme: ColorScheme? { .light }

    var windowBackground: AnyShapeStyle { AnyShapeStyle(NapkinPalette.paper) }
    var isPaper: Bool { true }
    func decoration() -> NapkinPaper { NapkinPaper() }

    var editor: EditorStyle {
        EditorStyle(
            linkColor: NSColor(NapkinPalette.ink),
            insertionPointColor: NSColor(NapkinPalette.ink),
            selectionColor: NSColor(NapkinPalette.highlighter),
            rightTextPadding: 24,
            // The cut bottom edge wanders up to ~7 pt in from the window's edge.
            bottomMargin: 9
        )
    }

    /// Text shown as if written on the napkin, in open-source fonts that come with the app
    /// (`Resources/Fonts`, loaded through Info.plist's `ATSApplicationFontsPath`). Italic is
    /// the same hand slanted. Klee One's bold is only a little heavier than its regular, so
    /// it's thickened to stand out. Display only: saved and copied text is in the app's own
    /// fonts.
    var fontOptions: [FontOption] {
        [
            Self.hand("playpen-sans", "Playpen Sans", regular: "PlaypenSans-Regular", bold: "PlaypenSans-Bold"),
            Self.hand("klee-one", "Klee One", regular: "KleeOne-Regular", bold: "KleeOne-SemiBold", boldStroke: 7),
            Self.hand("mali", "Mali", regular: "Mali-Regular", bold: "Mali-Bold"),
        ]
    }

    private static func hand(_ id: String, _ name: String, regular: String, bold: String,
                             boldStroke: CGFloat = 0) -> FontOption {
        let fonts = RichText.Fonts(id: "napkin.\(id)", boldStroke: boldStroke) { isBold, italic in
            let size: CGFloat = 16
            guard let hand = NSFont(name: isBold ? bold : regular, size: size) else {
                return RichText.font(bold: isBold, italic: italic)
            }
            guard italic else { return hand }
            // Core Text, because an `NSFontDescriptor` matrix replaces the size: with this
            // one, the text came out 1 pt tall.
            var slant = CGAffineTransform(a: 1, b: 0, c: 0.21, d: 1, tx: 0, ty: 0)
            return CTFontCreateCopyWithAttributes(hand, size, &slant, nil) as NSFont
        }
        return FontOption(id: id, name: name, fonts: fonts, buttonFont: .custom(bold, size: 15))
    }

    /// Pencil-drawn icons: gray for formatting, red pencil for delete, paper-white on the
    /// ink copy button.
    func icon(_ icon: NoteIcon) -> AnyView? {
        let color: Color = switch icon {
        case .delete: NapkinPalette.redPencil
        case .copy, .copied: NapkinPalette.paper
        default: NapkinPalette.pencil
        }
        return AnyView(NapkinSketchIcon(icon: icon, color: color, size: icon == .copy || icon == .copied ? 16 : 18))
    }

    var toolbar: ToolbarStyle {
        ToolbarStyle(glass: false, tint: NapkinPalette.pencil)
    }

    var copyButtonStyle: InkCopyButtonStyle { InkCopyButtonStyle() }

    /// New notes slide out flat from the screen corner; deleted ones are scrunched up and
    /// tossed away. Every note's crumple is different.
    var animationSettingName: String? { "Animations" }

    var opening: OpeningAnimation? {
        OpeningAnimation(duration: 0.275, contentFadeIn: 0.15, sound: { _ in SlideSynth.file() })
    }
    func openingOverlay(progress: Double, note: OpeningNote) -> NapkinSlideOut {
        NapkinSlideOut(progress: progress, note: note)
    }

    var closing: OpeningAnimation? {
        OpeningAnimation(duration: 0.7, sound: { _ in CrumpleSynth.file(CrumpleSynth.toss) })
    }
    func closingOverlay(progress: Double, note: ClosingNote) -> NapkinTossAway {
        NapkinTossAway(progress: progress, note: note)
    }

    /// Delete All: the notes, already crumpled into balls, drop past the screen from just
    /// above it.
    var deleteAll: OpeningAnimation? {
        OpeningAnimation(duration: 1.5, sound: { CrumpleSynth.file(CrumpleSynth.rain(count: $0)) })
    }
    func deleteAllOverlay(progress: Double, notes: [ClosingNote]) -> NapkinRainAway {
        NapkinRainAway(progress: progress, notes: notes)
    }

}

struct InkCopyButtonStyle: ViewModifier {
    func body(content: Content) -> some View {
        content.buttonStyle(InkButtonStyle())
    }
}

/// A ballpoint-blue pill, like a pen sitting on the napkin.
struct InkButtonStyle: ButtonStyle {
    @Environment(\.themeFont) private var font

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(font?.buttonFont ?? .system(size: 14, weight: .semibold))
            .foregroundStyle(NapkinPalette.paper)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Capsule().fill(NapkinPalette.ink.opacity(configuration.isPressed ? 0.82 : 1)))
            .shadow(color: NapkinPalette.shadow.opacity(0.3), radius: 3, y: 1.5)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(Capsule())
    }
}
