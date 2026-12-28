import AppKit
import Foundation
import Observation

/// The registry of themes and the user's current choice (persisted in user defaults).
@MainActor
@Observable
final class ThemeStore {
    static let shared = ThemeStore()

    /// Every theme, in the order Settings shows them. Register new themes here.
    static let all: [AnyNoteTheme] = [
        AnyNoteTheme(NapkinTheme()),
        AnyNoteTheme(StickyNoteTheme()),
        AnyNoteTheme(GlassTheme()),
    ]

    /// Used on first launch and if the saved theme no longer exists.
    static let defaultID = NapkinTheme.id

    private static let defaultsKey = "themeID"
    var isStickyNote: Bool { current.id == StickyNoteTheme.id }

    private static let colorKey = "stickyNoteColor"
    var stickyNoteColor = StickyNoteColor(rawValue: UserDefaults.standard.string(forKey: colorKey) ?? "") ?? .canary {
        didSet { UserDefaults.standard.set(stickyNoteColor.rawValue, forKey: Self.colorKey) }
    }

    // Each paper theme has its own animation preference.
    private static let stickyNoteAnimationsKey = "stickyNoteAnimations"
    private var stickyNoteAnimations: Bool {
        didSet { UserDefaults.standard.set(stickyNoteAnimations, forKey: Self.stickyNoteAnimationsKey) }
    }

    var animationsEnabled: Bool {
        get { isStickyNote ? stickyNoteAnimations : napkinAnimations }
        set { if isStickyNote { stickyNoteAnimations = newValue } else { napkinAnimations = newValue } }
    }

    private static let animationsKey = "themeAnimations"

    private(set) var current: AnyNoteTheme {
        didSet { fontID = Self.savedFontID(for: current) }
    }

    /// The picked entry of `current.fontOptions` (saved per theme). `nil` means the first.
    private var fontID: String?

    /// The font option in use, or `nil` if the theme offers none.
    var font: FontOption? {
        current.fontOptions.first { $0.id == fontID } ?? current.fontOptions.first
    }

    /// The current theme's editor style, in the picked font.
    var editor: EditorStyle {
        var style = current.editor
        if let font { style.fonts = font.fonts }
        return style
    }

    /// The theme's own animations (e.g. Napkin's crumple), toggled in Settings. Off by default.
    private var napkinAnimations: Bool {
        didSet { UserDefaults.standard.set(napkinAnimations, forKey: Self.animationsKey) }
    }

    /// Sounds that go with the animations (paper sliding and crumpling), shared by all themes. On by
    /// default, but only heard, and only offered in Settings, while animations are on.
    private static let soundsKey = "themeSounds"
    var soundsEnabled = UserDefaults.standard.object(forKey: soundsKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(soundsEnabled, forKey: Self.soundsKey) }
    }

    private init() {
        let saved = UserDefaults.standard.string(forKey: Self.defaultsKey)
        current = Self.theme(withID: saved) ?? Self.theme(withID: Self.defaultID) ?? Self.all[0]
        stickyNoteAnimations = UserDefaults.standard.object(forKey: Self.stickyNoteAnimationsKey) as? Bool ?? true
        napkinAnimations = UserDefaults.standard.bool(forKey: Self.animationsKey)
        fontID = Self.savedFontID(for: current)
    }

    func selectFont(_ id: String) {
        guard current.fontOptions.contains(where: { $0.id == id }) else { return }
        fontID = id
        UserDefaults.standard.set(id, forKey: Self.fontKey(for: current))
    }

    private static func fontKey(for theme: AnyNoteTheme) -> String { "fontID.\(theme.id)" }

    private static func savedFontID(for theme: AnyNoteTheme) -> String? {
        UserDefaults.standard.string(forKey: fontKey(for: theme))
    }

    /// Whether the current theme's animations should play right now.
    var playsAnimations: Bool {
        animationsEnabled && current.animationSettingName != nil
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    func select(_ id: String) {
        guard id != current.id, let theme = Self.theme(withID: id) else { return }
        current = theme
        UserDefaults.standard.set(id, forKey: Self.defaultsKey)
    }

    private static func theme(withID id: String?) -> AnyNoteTheme? {
        all.first { $0.id == id }
    }
}
