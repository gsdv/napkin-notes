import AppKit
import SwiftUI

/// Glass: the whole window is Liquid Glass over the desktop, with system colors and
/// glass buttons. Clear or frosted, tinted or not, dark or light text: `GlassOptions`.
struct GlassTheme: NoteTheme {
    static let id = "glass"

    var id: String { Self.id }
    var name: String { "Glass" }
    /// Unused: `clearWindow` drops the window background.
    var windowBackground: AnyShapeStyle { AnyShapeStyle(Color.clear) }
    var clearWindow: Bool { true }
    var copyButtonStyle: GlassCopyButtonStyle { GlassCopyButtonStyle() }

    /// Dark or light text, or following the system (Settings: Text).
    var colorScheme: ColorScheme? { GlassOptions.shared.text.colorScheme }

    /// Glass over the whole window, with the window's own corners.
    func decoration() -> some View {
        WindowGlass()
    }
}

/// Reads the options in its body, so changing them in Settings updates every note.
private struct WindowGlass: View {
    private var options = GlassOptions.shared

    var body: some View {
        GlassEffect(style: options.glass.style, tint: options.tintColor)
    }
}

/// AppKit's glass view, which blends with what's behind the window (the desktop, other
/// apps).
private struct GlassEffect: NSViewRepresentable {
    let style: NSGlassEffectView.Style
    let tint: NSColor?

    func makeNSView(context: Context) -> NSGlassEffectView {
        let view = NSGlassEffectView()
        view.cornerRadius = WindowChrome.cornerRadius
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: NSGlassEffectView, context: Context) {
        if view.style != style { view.style = style }
        if view.tintColor != tint { view.tintColor = tint }
    }
}

/// The glass Copy button, in the glass's tint when there is one, so the note reads as one
/// color.
struct GlassCopyButtonStyle: ViewModifier {
    private var options = GlassOptions.shared

    func body(content: Content) -> some View {
        content
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .tint(options.tint.color.map { Color(nsColor: $0) })
    }
}
