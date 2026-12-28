import AppKit
import SwiftUI

// MARK: - Theme contract
//
// A theme changes how a note window *looks*, never what it does. Everything a theme can
// touch is listed in `NoteTheme`; the note window (`NoteWindow`) is the only consumer and
// applies every value through modifiers that are always present, so switching themes
// never rebuilds the text view (cursor, selection and undo survive a live switch).
//
// To add a theme:
//   1. Create `Themes/<Name>/<Name>Theme.swift` with a type conforming to `NoteTheme`.
//      Only override what differs from the defaults below.
//   2. Register it in `ThemeStore.all`.
//
// Rules for themes:
//   - Don't change text attributes (fonts, colors) in the document. Stored and copied text
//     must stay theme-independent so the clipboard keeps working the same everywhere.
//     Set `colorScheme` instead to get dark or light text.
//   - Keep everything local: no network fetches for assets.

@MainActor
protocol NoteTheme {
    associatedtype Decoration: View = EmptyView
    associatedtype CopyButtonStyle: ViewModifier
    associatedtype OpeningOverlay: View = EmptyView
    associatedtype ClosingOverlay: View = EmptyView
    associatedtype DeleteAllOverlay: View = EmptyView

    /// Stable identifier, persisted in user defaults. Never change it once shipped.
    var id: String { get }
    /// Shown in Settings' Theme picker.
    var name: String { get }

    /// Forces light or dark for the window (text color, controls). `nil` follows the system.
    var colorScheme: ColorScheme? { get }

    /// Fills the note, with rounded corners, behind `decoration()`. Unused for `isPaper` and
    /// `clearWindow`, which draw all of it themselves.
    var windowBackground: AnyShapeStyle { get }

    /// Drawn over `windowBackground`, edge to edge (under the toolbar as well).
    @ViewBuilder func decoration() -> Decoration

    /// Paper draws its own shape, square corners included, and has no shadow.
    var isPaper: Bool { get }

    /// No background behind `decoration()`, which draws the whole rounded note itself
    /// (`WindowChrome.cornerRadius`), e.g. Glass. Has a shadow.
    var clearWindow: Bool { get }

    var editor: EditorStyle { get }
    var toolbar: ToolbarStyle { get }

    /// Applied to the "Copy" button. The label, help text and shortcut are fixed
    /// by the window; the theme only styles the button (e.g. `.buttonStyle(...)`).
    var copyButtonStyle: CopyButtonStyle { get }

    /// The theme's own drawing of an icon (toolbar buttons, the copy button), or `nil` for
    /// the SF Symbol. It's drawn in the button's label, so keep it about 18 points.
    func icon(_ icon: NoteIcon) -> AnyView?

    /// Fonts the user can pick between in Settings, first one the default. Each replaces
    /// `editor.fonts` and is put in the environment as `\.themeFont` (e.g. for the copy
    /// button). Empty if the theme offers no choice.
    var fontOptions: [FontOption] { get }

    /// Settings toggle for opening, dragging and deleting. `nil` for themes without animations.
    var animationSettingName: String? { get }

    /// Plays once when a brand-new note's window opens. `nil` means no animation.
    var opening: OpeningAnimation? { get }

    /// The opening animation's frame at `progress` (0 → 1, linear in time; apply your own
    /// easing). It's drawn like `closingOverlay`, in a see-through window covering the whole
    /// screen, while the note's own window stays fully transparent, so it can come from
    /// anywhere (off screen too). `note` says where the note will be and which screen corner
    /// new notes come from. At `progress == 1` it should look exactly like `decoration()` at
    /// `note.frame`, which replaces it. Read `\.noteSeed` for the note's seed.
    @ViewBuilder func openingOverlay(progress: Double, note: OpeningNote) -> OpeningOverlay

    /// Plays when a note is deleted from its window. `nil` means it just closes.
    var closing: OpeningAnimation? { get }

    /// The closing animation's frame at `progress` (0 → 1, linear in time). It's drawn in a
    /// see-through window covering the whole screen the note was on (the note's own window
    /// is gone), so it can move anywhere, off screen too. At `progress == 0` it should look
    /// exactly like the note did. `note` says where that was and what was written on it.
    /// Read `\.noteSeed` for the note's seed.
    @ViewBuilder func closingOverlay(progress: Double, note: ClosingNote) -> ClosingOverlay

    /// Plays when every note is deleted at once (the menu's Delete All Notes, after the
    /// user confirms). `nil` means they just go.
    var deleteAll: OpeningAnimation? { get }

    /// The delete-all animation's frame at `progress` (0 → 1, linear in time), drawn like
    /// `closingOverlay` in a see-through window over the whole screen. `notes` are the most
    /// recently edited ones (at most five), each with its `seed` and what was written on it;
    /// their `frame`s only give the size, since none of them is necessarily on screen.
    @ViewBuilder func deleteAllOverlay(progress: Double, notes: [ClosingNote]) -> DeleteAllOverlay
}

extension NoteTheme {
    var colorScheme: ColorScheme? { nil }
    var isPaper: Bool { false }
    var clearWindow: Bool { false }
    var editor: EditorStyle { .system }
    var toolbar: ToolbarStyle { .system }
    func icon(_ icon: NoteIcon) -> AnyView? { nil }
    var fontOptions: [FontOption] { [] }
    var animationSettingName: String? { nil }
    var opening: OpeningAnimation? { nil }
    var closing: OpeningAnimation? { nil }
    var deleteAll: OpeningAnimation? { nil }
}

extension NoteTheme where Decoration == EmptyView {
    func decoration() -> EmptyView { EmptyView() }
}

extension NoteTheme where OpeningOverlay == EmptyView {
    func openingOverlay(progress: Double, note: OpeningNote) -> EmptyView { EmptyView() }
}

extension NoteTheme where ClosingOverlay == EmptyView {
    func closingOverlay(progress: Double, note: ClosingNote) -> EmptyView { EmptyView() }
}

extension NoteTheme where DeleteAllOverlay == EmptyView {
    func deleteAllOverlay(progress: Double, notes: [ClosingNote]) -> EmptyView { EmptyView() }
}

/// Icons a theme can draw itself (`NoteTheme.icon`).
enum NoteIcon: CaseIterable {
    case bold, italic, strikethrough, link, delete, copy, copied
}

// MARK: - Per-note variation

extension EnvironmentValues {
    /// A number unique to the note being drawn, the same every time it's opened. Themes
    /// read it in `decoration()` to make each note look a little different.
    @Entry var noteSeed: UInt64 = 0
}

extension UUID {
    /// A stable number from the ID's bytes (`hashValue` changes between launches).
    var seed: UInt64 {
        withUnsafeBytes(of: uuid) { $0.loadUnaligned(as: UInt64.self) ^ $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self) }
    }
}

// MARK: - Theme values

/// Colors the text view uses *around* the text. They aren't stored in the document.
struct EditorStyle {
    var linkColor: NSColor = .linkColor
    /// `nil` keeps the system caret color.
    var insertionPointColor: NSColor? = nil
    /// `nil` keeps the system selection highlight.
    var selectionColor: NSColor? = nil
    /// Additional room to the right of the text, for decorations inside the sheet.
    var rightTextPadding: CGFloat = 0
    /// Room between the editor and the window's bottom edge, for a sheet whose edge sits
    /// inside the window: text and selection stop there instead of running off the paper.
    var bottomMargin: CGFloat = 0
    /// The fonts text is shown in. Display only: saved and copied text is always converted
    /// back to `.system` (`RichText.canonical`), so the clipboard is the same in every theme.
    var fonts: RichText.Fonts = .system

    static let system = EditorStyle()

    /// Room around the text, the same in every theme. The toolbar above already leaves some
    /// room under its icons, so the top needs little more.
    static let textInset = NSSize(width: 20, height: 8)
}

/// A font choice a theme offers in Settings. Display only, like `EditorStyle.fonts`.
struct FontOption: Identifiable {
    let id: String
    let name: String
    /// What note text is shown in.
    let fonts: RichText.Fonts
    /// For the theme's own views, such as its copy button.
    let buttonFont: Font
}

extension EnvironmentValues {
    /// The font option the user picked for the current theme, if it offers any.
    @Entry var themeFont: FontOption? = nil
}

struct ToolbarStyle {
    /// Liquid Glass behind the toolbar buttons.
    var glass = true
    /// Icon color for the formatting buttons. `nil` keeps the system color.
    var tint: Color? = nil

    static let system = ToolbarStyle()
}

struct OpeningAnimation {
    /// How long the overlay plays, in seconds.
    var duration: TimeInterval
    /// How long the note's contents (text, toolbar, copy button) take to fade in after.
    /// (Unused for closing.)
    var contentFadeIn: TimeInterval = 0.25
    /// Makes the sound that starts with the animation (an audio file's contents), given how
    /// many notes are in it. Called for every play, off the main thread. `nil` is silent.
    /// The opening's also plays when a note slides out of the corner napkin.
    var sound: ((_ noteCount: Int) -> Data)? = nil
}

/// A brand-new note, as the opening animation sees it.
struct OpeningNote {
    /// Where the note's own shape will be, in the opening
    /// overlay's coordinates (top-left origin, points).
    var frame: CGRect
    /// The screen corner new notes come from: the one picked for the corner napkin in
    /// Settings, bottom left when that's off. Never `.off`.
    var corner: NoteCorner
}

/// A note that's being deleted, as the closing animation sees it.
struct ClosingNote {
    /// Where the note's own shape was, in the closing
    /// overlay's coordinates (top-left origin, points).
    var frame: CGRect
    /// What was written on it (the text, transparent around it), and where, relative to
    /// `frame`'s top-left corner. `nil` if there was nothing to capture.
    var content: CGImage?
    var contentFrame: CGRect
    /// Pixels per point of `content`.
    var contentScale: CGFloat
    /// The note's own seed (`UUID.seed`). The single-note closing reads `\.noteSeed`
    /// instead; this is for `deleteAllOverlay`, which gets several notes.
    var seed: UInt64 = 0
}

// MARK: - Type erasure

/// What `NoteWindow` holds: any `NoteTheme`, with its views erased.
@MainActor
struct AnyNoteTheme: Identifiable {
    let id: String
    let name: String
    let windowBackground: AnyShapeStyle
    let isPaper: Bool
    let clearWindow: Bool
    let editor: EditorStyle
    let toolbar: ToolbarStyle
    let fontOptions: [FontOption]
    let animationSettingName: String?
    let opening: OpeningAnimation?
    let closing: OpeningAnimation?
    let deleteAll: OpeningAnimation?

    private let makeColorScheme: () -> ColorScheme?
    private let makeIcon: (NoteIcon) -> AnyView?
    private let makeDecoration: () -> AnyView
    private let styleCopyButton: (AnyView) -> AnyView
    private let makeOpeningOverlay: (Double, OpeningNote) -> AnyView
    private let makeClosingOverlay: (Double, ClosingNote) -> AnyView
    private let makeDeleteAllOverlay: (Double, [ClosingNote]) -> AnyView

    init<Theme: NoteTheme>(_ theme: Theme) {
        id = theme.id
        name = theme.name
        makeColorScheme = { theme.colorScheme }
        windowBackground = theme.windowBackground
        isPaper = theme.isPaper
        clearWindow = theme.clearWindow
        editor = theme.editor
        toolbar = theme.toolbar
        fontOptions = theme.fontOptions
        animationSettingName = theme.animationSettingName
        opening = theme.opening
        closing = theme.closing
        deleteAll = theme.deleteAll
        makeDeleteAllOverlay = { AnyView(theme.deleteAllOverlay(progress: $0, notes: $1)) }
        makeClosingOverlay = { AnyView(theme.closingOverlay(progress: $0, note: $1)) }
        makeIcon = { theme.icon($0) }
        makeDecoration = { AnyView(theme.decoration()) }
        styleCopyButton = { AnyView($0.modifier(theme.copyButtonStyle)) }
        makeOpeningOverlay = { AnyView(theme.openingOverlay(progress: $0, note: $1)) }
    }

    /// Read live, so a theme can let a setting decide it (Glass's Text option); views
    /// reading it in their body follow changes.
    var colorScheme: ColorScheme? { makeColorScheme() }

    /// The whole note without anything on it: `decoration()`, over the background if the
    /// theme has one.
    func surface() -> some View {
        decoration().background {
            if !isPaper && !clearWindow {
                RoundedRectangle(cornerRadius: WindowChrome.cornerRadius, style: .continuous).fill(windowBackground)
            }
        }
    }

    /// Whether any animation has a sound, so Settings can offer to turn it off.
    var hasSounds: Bool { opening?.sound != nil || closing?.sound != nil || deleteAll?.sound != nil }

    func decoration() -> AnyView { makeDecoration() }
    func icon(_ icon: NoteIcon) -> AnyView? { makeIcon(icon) }
    func copyButton(_ button: some View) -> AnyView { styleCopyButton(AnyView(button)) }
    func openingOverlay(progress: Double, note: OpeningNote) -> AnyView { makeOpeningOverlay(progress, note) }
    func closingOverlay(progress: Double, note: ClosingNote) -> AnyView { makeClosingOverlay(progress, note) }
    func deleteAllOverlay(progress: Double, notes: [ClosingNote]) -> AnyView { makeDeleteAllOverlay(progress, notes) }
}

// MARK: - Animation driver

/// Re-renders `content` for every interpolated `progress` value during an animation, so a
/// theme can describe its animations as plain functions of progress.
struct ProgressDriven<Content: View>: View, Animatable {
    var progress: Double
    @ViewBuilder let content: (Double) -> Content

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View { content(progress) }
}
