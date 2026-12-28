import AppKit
import SwiftUI

/// Lets the SwiftUI toolbar drive the AppKit text view, and tells it which formats are on
/// at the cursor.
@MainActor
@Observable
final class EditorController {
    @ObservationIgnored weak var textView: DraftTextView? {
        didSet { textView?.onFormatsMayChange = { [weak self] in self?.updateFormats() } }
    }
    private(set) var isBold = false
    private(set) var isItalic = false
    private(set) var isStruck = false

    /// Only writes real changes, so moving the cursor doesn't redraw the toolbar each time.
    private func updateFormats() {
        guard let formats = textView?.activeFormats else { return }
        if isBold != formats.bold { isBold = formats.bold }
        if isItalic != formats.italic { isItalic = formats.italic }
        if isStruck != formats.struck { isStruck = formats.struck }
    }

    func bold() { textView?.toggle(bold: true) }
    func italic() { textView?.toggle(bold: false) }
    func strikethrough() { textView?.toggleStrikethrough() }
    func link() { textView?.promptForLink() }

    /// Copies the whole draft (trailing blank lines trimmed). Returns false if empty.
    func copyAll() -> Bool {
        guard let storage = textView?.textStorage else { return false }
        var end = storage.length
        let ns = storage.string as NSString
        while end > 0, let scalar = UnicodeScalar(ns.character(at: end - 1)),
              CharacterSet.whitespacesAndNewlines.contains(scalar) { end -= 1 }
        guard end > 0 else { return false }
        RichText.writeToPasteboard(storage.attributedSubstring(from: NSRange(location: 0, length: end)))
        return true
    }
}

struct NoteWindow: View {
    let noteID: UUID
    let close: () -> Void

    /// The window's own scheme, which follows the system (themes never change it).
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var controller = EditorController()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var chrome = WindowChrome()
    @State private var copied = false
    /// True while the theme's opening animation plays (brand-new notes only).
    @State private var isOpening: Bool
    /// Text, toolbar and copy button; hidden until the opening animation finishes.
    @State private var showsContent: Bool
    private var store = NoteStore.shared
    private var themes = ThemeStore.shared
    private var settings = AppSettings.shared

    init(noteID: UUID, close: @escaping () -> Void) {
        self.noteID = noteID
        self.close = close
        // `State` keeps only the first value, so later re-inits can't re-trigger this.
        let animates = NoteStore.shared.takeIsNewlyCreated(noteID)
            && ThemeStore.shared.current.opening != nil
            && ThemeStore.shared.playsAnimations
        _isOpening = State(initialValue: animates)
        _showsContent = State(initialValue: !animates)
    }

    var body: some View {
        let theme = themes.current
        let physics = themes.playsAnimations && !reduceMotion && !isOpening
        let styledCopyButton = AnyView(theme.copyButton(copyButton).environment(\.themeFont, themes.font))
        // Every theme value goes through a modifier that is always present, so switching
        // themes never rebuilds the text view.
        VStack(spacing: 0) {
            TopBar(chrome: chrome) { toolbar(theme) }
            RichTextEditor(noteID: noteID, controller: controller, style: themes.editor, onCopyAll: copyAll)
        }
            .opacity(showsContent ? 1 : 0)
            .overlay(alignment: .bottomTrailing) {
                styledCopyButton
                    .padding(16)
                    .opacity(showsContent ? 1 : 0)
            }
            .background {
                theme.surface()
                    .environment(\.noteSeed, noteID.seed)
                    .opacity(isOpening ? 0 : 1)
            }
            .modifier(PaperMotionEffect(chrome: chrome, editor: controller,
                                        enabled: physics, seed: noteID.seed,
                                        stickyNote: themes.isStickyNote ? themes.stickyNoteColor : nil,
                                        button: styledCopyButton))
            // Content only, not `preferredColorScheme`: going back from `.light` to `nil`
            // there leaves the window stuck in light mode.
            .environment(\.colorScheme, theme.colorScheme ?? systemColorScheme)
            .background(WindowAccessor(onAttach: attach))
            .onChange(of: theme.id) { chrome.applyTheme(theme) }
            // Names the window in Mission Control; it isn't drawn anywhere on the note.
            .onChange(of: title) { chrome.window?.title = title }
            .onChange(of: settings.keepNotesOnTop) {
                chrome.window?.level = settings.noteWindowLevel
            }
            .onChange(of: store.notes.contains { $0.id == noteID }) { _, exists in
                if !exists { close() } // deleted from the menu
            }
    }

    private var title: String { store.note(noteID)?.title ?? "Draft" }

    // MARK: Opening animation

    /// Runs once the window exists but before it's on screen.
    private func attach(_ window: NSWindow) {
        guard chrome.window !== window else { return }
        chrome.attach(window)
        window.level = settings.noteWindowLevel
        chrome.applyTheme(themes.current)
        chrome.setResizeBand(6)
        window.title = title
        NoteWindowPlacement.place(window, for: noteID) // opened from the corner napkin
        guard isOpening, let opening = themes.current.opening else { return }
        window.animationBehavior = .none // the theme's is enough
        DispatchQueue.main.async {
            // Drawn in its own window over the screen, so it can come in from a corner.
            ThemeAnimator.playOpening(themes.current, for: window, seed: noteID.seed) {
                finishOpening(fadeIn: opening.contentFadeIn)
            }
        }
    }

    private func finishOpening(fadeIn: TimeInterval) {
        // The overlay's last frame matches the note, so swapping is seamless.
        isOpening = false
        withAnimation(.easeOut(duration: fadeIn)) { showsContent = true }
    }

    // MARK: Toolbar

    private func toolbar(_ theme: AnyNoteTheme) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                formatButtons(theme)
            }
            .padding(.horizontal, 2)
            .foregroundStyle(theme.toolbar.tint ?? .primary)
            // A press between two icons does nothing, instead of moving the window.
            .background(PressBlocker())
            .modifier(ToolbarGlass(isOn: theme.toolbar.glass))

            Button(role: .destructive, action: deleteDraft) { label("Delete Draft", "trash", .delete, theme) }
                .help("Delete this draft")
                .foregroundStyle(.red)
                .modifier(ToolbarGlass(isOn: theme.toolbar.glass))
        }
        .font(.system(size: 16))
        .buttonStyle(QuietToolbarButtonStyle())
        .padding(.leading, theme.toolbar.glass ? 17 : 11)
    }

    @ViewBuilder
    private func formatButtons(_ theme: AnyNoteTheme) -> some View {
        FormatButton(controller: controller, isOn: \.isBold, action: controller.bold) {
            label("Bold", "bold", .bold, theme)
        }.help("Bold (⌘B)")
        FormatButton(controller: controller, isOn: \.isItalic, action: controller.italic) {
            label("Italic", "italic", .italic, theme)
        }.help("Italic (⌘I)")
        FormatButton(controller: controller, isOn: \.isStruck, action: controller.strikethrough) {
            label("Strikethrough", "strikethrough", .strikethrough, theme)
        }.help("Strikethrough (⇧⌘X)")
        Button(action: controller.link) { label("Link", "link", .link, theme) }.help("Add link (⌘K)")
    }

    /// A toolbar or button label: the theme's own icon if it draws one, else the SF Symbol.
    private func label(_ title: String, _ symbol: String, _ icon: NoteIcon, _ theme: AnyNoteTheme) -> some View {
        Label {
            Text(title)
        } icon: {
            if let custom = theme.icon(icon) { custom } else { Image(systemName: symbol) }
        }
    }

    // MARK: Delete

    private func deleteDraft() {
        let theme = themes.current
        if themes.playsAnimations, theme.closing != nil, let window = chrome.window {
            // Don't capture the caret or a selection on the paper.
            controller.textView?.setSelectedRange(NSRange(location: 0, length: 0))
            window.makeFirstResponder(nil)
            ThemeAnimator.playClosing(theme, from: window, seed: noteID.seed,
                                 content: controller.textView?.enclosingScrollView)
            // The overlay now shows the note where it was; let it draw before this goes.
            DispatchQueue.main.async {
                window.animationBehavior = .none
                store.delete(noteID)
                close()
            }
        } else {
            store.delete(noteID)
            close()
        }
    }

    // MARK: Copy

    private var copyButton: some View {
        Button {
            copyAll()
        } label: {
            label(copied ? "Copied" : "Copy", copied ? "checkmark" : "doc.on.doc",
                  copied ? .copied : .copy, themes.current)
                .contentTransition(.symbolEffect(.replace))
                .padding(.horizontal, 4)
        }
        .help("Copy the whole draft with formatting (⇧⌘C)")
    }

    private func copyAll() {
        guard controller.copyAll() else { NSSound.beep(); return }
        withAnimation { copied = true }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            withAnimation { copied = false }
        }
    }
}

/// A formatting button that looks selected while its format is on at the cursor. It reads
/// the state itself, so a change redraws just this button, not the whole note.
private struct FormatButton<Label: View>: View {
    let controller: EditorController
    let isOn: KeyPath<EditorController, Bool>
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        let on = controller[keyPath: isOn]
        Button(action: action) { label }
            .environment(\.isFormatOn, on)
            .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private extension EnvironmentValues {
    @Entry var isFormatOn = false
}

/// Liquid Glass behind toolbar buttons, for themes that have it.
private struct ToolbarGlass: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        content.frame(minHeight: 36).glassEffect(isOn ? .regular : .identity, in: .capsule)
    }
}

/// A toolbar button with nothing behind it until the pointer is over it: then a soft,
/// rounded tint in the icon's own color (a bit stronger while pressed). A format that's on
/// at the cursor keeps a tint.
private struct QuietToolbarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverTinted(configuration: configuration)
    }

    private struct HoverTinted: View {
        let configuration: Configuration
        @State private var hovering = false
        /// Whether this note is the focused window. The tint only shows there, like the
        /// rest of the toolbar's highlights.
        @Environment(\.appearsActive) private var focused
        @Environment(\.isFormatOn) private var isOn
        /// The tint and the clickable area are this same rounded square.
        private static let side: CGFloat = 34

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
            let hover = hovering && focused
            let tint = isOn ? (configuration.isPressed ? 0.34 : hover ? 0.28 : 0.22)
                : configuration.isPressed ? 0.2 : hover ? 0.12 : 0
            configuration.label
                .labelStyle(.iconOnly)
                .frame(width: Self.side, height: Self.side)
                // `.primary` here is the button's foreground (the theme's tint).
                .background { shape.fill(.primary.opacity(tint)) }
                // The full square, like the hover tracking: with the corners cut off here, the
                // button was lit there but a press moved the window.
                .contentShape(Rectangle())
                .background(PointerTracker(inside: $hovering))
                .animation(.easeOut(duration: 0.12), value: hovering && focused)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}

struct RichTextEditor: NSViewRepresentable {
    let noteID: UUID
    let controller: EditorController
    let style: EditorStyle
    let onCopyAll: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(noteID: noteID) }

    func makeNSView(context: Context) -> EditorContainerView {
        let textView = DraftTextView(frame: .zero)
        textView.delegate = context.coordinator
        textView.onCopyAll = onCopyAll
        textView.isRichText = true
        textView.writingToolsBehavior = .none
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true // highlight matches as you type
        textView.isAutomaticLinkDetectionEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        // Typos get macOS's red dotted underline as you type, like Slack's composer; right-
        // click one for suggestions. Words are only marked, never changed. The marks aren't
        // part of the text, so saved and copied text is unaffected. Runs on the Mac only.
        textView.isContinuousSpellCheckingEnabled = true
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.textContainerInset = EditorStyle.textInset
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        context.coordinator.systemInsertionPointColor = textView.insertionPointColor
        context.coordinator.systemSelectedTextAttributes = textView.selectedTextAttributes
        apply(style, to: textView, coordinator: context.coordinator)

        if let note = NoteStore.shared.note(noteID), !note.rtf.isEmpty,
           let saved = NSAttributedString(rtf: note.rtf, documentAttributes: nil) {
            textView.textStorage?.setAttributedString(RichText.restyle(RichText.normalize(saved), with: textView.fonts))
        }
        textView.typingAttributes = textView.fonts.baseAttributes
        controller.textView = textView

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        // The editor sits below the toolbar, so there's no automatic inset to keep; the
        // container sets the room below the text (`EditorContainerView.roomBelowText`).
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.documentView = textView

        DispatchQueue.main.async {
            textView.window?.makeFirstResponder(textView)
            textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        }
        let container = EditorContainerView(scrollView: scrollView)
        container.bottomMargin = style.bottomMargin
        return container
    }

    func updateNSView(_ nsView: EditorContainerView, context: Context) {
        nsView.colorScheme = context.environment.colorScheme
        nsView.bottomMargin = style.bottomMargin
        guard let textView = nsView.scrollView.documentView as? DraftTextView else { return }
        apply(style, to: textView, coordinator: context.coordinator)
    }

    /// Theme colors around the text, and the fonts it's shown in. None of these are stored
    /// in the document.
    private func apply(_ style: EditorStyle, to textView: DraftTextView, coordinator: Coordinator) {
        textView.use(style.fonts)
        if textView.rightTextPadding != style.rightTextPadding {
            textView.rightTextPadding = style.rightTextPadding
        }
        if textView.linkTextAttributes?[.foregroundColor] as? NSColor != style.linkColor {
            textView.linkTextAttributes = [
                .foregroundColor: style.linkColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
                .cursor: NSCursor.iBeam,
            ]
            // Existing links only pick up new link attributes when re-laid out. This marks
            // the text as restyled without changing it (no undo entry, no save).
            if let storage = textView.textStorage, storage.length > 0 {
                storage.edited(.editedAttributes, range: NSRange(location: 0, length: storage.length), changeInLength: 0)
            }
        }
        // The view draws its own cursor (see `DraftTextView.caretColor`).
        textView.caretColor = style.insertionPointColor ?? coordinator.systemInsertionPointColor
        if let selection = style.selectionColor {
            textView.selectedTextAttributes = [.backgroundColor: selection]
        } else {
            textView.selectedTextAttributes = coordinator.systemSelectedTextAttributes
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        let noteID: UUID
        var systemInsertionPointColor: NSColor = .textColor
        var systemSelectedTextAttributes: [NSAttributedString.Key: Any] = [:]
        init(noteID: UUID) { self.noteID = noteID }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? DraftTextView else { return }
            if textView.string.isEmpty { textView.typingAttributes = textView.fonts.baseAttributes }
            // Saved in our own fonts, whatever the theme shows.
            NoteStore.shared.update(noteID, with: RichText.canonical(textView.attributedString()))
        }
    }
}

/// Holds the editor's scroll view and keeps it in the color scheme SwiftUI's environment
/// says (a theme can force one). SwiftUI picks the host view's appearance itself and
/// doesn't always follow a changed `colorScheme`; this makes sure text color does.
final class EditorContainerView: NSView {
    let scrollView: NSScrollView

    var colorScheme: ColorScheme = .light {
        didSet { if colorScheme != oldValue { syncAppearance() } }
    }

    /// Keeps the scroll view (text and selection) clear of the bottom of the view; the
    /// room under the text shrinks by as much, so the text still ends in the same place.
    var bottomMargin: CGFloat = 0 {
        didSet {
            guard bottomMargin != oldValue else { return }
            applyInsets()
            needsLayout = true
        }
    }

    /// The Copy button floats over the bottom of the editor (16 pt in, ~36 pt tall). Room
    /// below the text lets the last lines scroll up clear of it; with the text container's
    /// own inset this leaves a small gap above the button.
    private static let roomBelowText: CGFloat = 66 - EditorStyle.textInset.height

    init(scrollView: NSScrollView) {
        self.scrollView = scrollView
        super.init(frame: .zero)
        addSubview(scrollView)
        applyInsets()
    }

    private func applyInsets() {
        let bottom = max(Self.roomBelowText - max(bottomMargin, 0), 0)
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: bottom, right: 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        let margin = min(max(bottomMargin, 0), bounds.height)
        // Not flipped: y runs up from the bottom.
        scrollView.frame = CGRect(x: 0, y: margin, width: bounds.width, height: bounds.height - margin)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        syncAppearance()
    }

    /// Inherits when the inherited appearance already matches (the normal case, so nothing
    /// changes); otherwise pins the right lightness, keeping SwiftUI's vibrancy choice.
    private func syncAppearance() {
        let inherited = effectiveAppearance
        let inheritedIsDark = inherited.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let wantsDark = colorScheme == .dark
        guard inheritedIsDark != wantsDark else {
            if scrollView.appearance != nil { scrollView.appearance = nil }
            return
        }
        let vibrant = [.vibrantLight, .vibrantDark].contains(inherited.name)
        let name: NSAppearance.Name = switch (wantsDark, vibrant) {
        case (true, true): .vibrantDark
        case (true, false): .darkAqua
        case (false, true): .vibrantLight
        case (false, false): .aqua
        }
        scrollView.appearance = NSAppearance(named: name)
    }
}
