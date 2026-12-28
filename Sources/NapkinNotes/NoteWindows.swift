import AppKit
import SwiftUI

/// A window without macOS's frame: no title bar and no rounded shape, so what the theme draws
/// is the whole window, square corners included, right up to its edge. `TopBar` stands in
/// for the title bar, and `WindowChrome` resizes from the edges.
final class BorderlessWindow: NSWindow {
    /// Runs when the window closes, however that happens.
    var onClose: (() -> Void)?

    init(size: CGSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .closable, .miniaturizable, .resizable],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isRestorable = false
        isOpaque = false
        backgroundColor = .clear
        // Said outright, or presses on see-through spots (a napkin's uneven edge) would go to
        // the window behind.
        ignoresMouseEvents = false
        // Each note stays in the Space where it was opened or moved, also when it floats.
        collectionBehavior = [.managed, .fullScreenNone]
        animationBehavior = .documentWindow
    }

    // Windows without a title bar refuse the keyboard unless told otherwise.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// The standard version presses the title bar's close button, which isn't there.
    override func performClose(_ sender: Any?) { close() }
    override func close() {
        super.close()
        onClose?()
        onClose = nil
        // Takes the views down, and their timers and monitors with them.
        DispatchQueue.main.async { self.contentViewController = nil; self.contentView = nil }
    }
    override func performMiniaturize(_ sender: Any?) { miniaturize(sender) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "w": performClose(nil)
        case "m": performMiniaturize(nil)
        default: return false
        }
        return true
    }
}

/// Opens note windows and the Settings window, one of each at most.
@MainActor
enum NoteWindows {
    /// Size of a new note.
    static let size = CGSize(width: 560, height: 440)
    private static let minSize = CGSize(width: 380, height: 292)

    private static var notes: [UUID: NSWindow] = [:]
    private static var settings: NSWindow?

    /// Opens a note's window, or raises it if it's already open.
    static func open(_ id: UUID) {
        if let window = notes[id] { return window.bringToFront() }
        NSApp.takeFocus()
        let window = BorderlessWindow(size: size)
        window.contentMinSize = minSize
        center(window)
        notes[id] = window
        window.onClose = {
            notes[id] = nil
            // Don't leave empty drafts around when a new note is closed without typing.
            let store = NoteStore.shared
            if store.note(id)?.isEmpty == true { store.delete(id) } else { store.save() }
        }
        let host = NSHostingView(rootView: NoteWindow(noteID: id) { [weak window] in window?.close() })
        host.sizingOptions = [] // the window decides the size, not the text
        window.contentView = host
        window.makeKeyAndOrderFront(nil) // raised above other apps in `DraftTextView.viewDidMoveToWindow`
    }

    static func openSettings() {
        if let settings { return settings.bringToFront() }
        NSApp.takeFocus()
        let window = BorderlessWindow(size: CGSize(width: 456, height: 400))
        window.styleMask.remove(.resizable)
        window.title = "Settings"
        settings = window
        window.onClose = { settings = nil }
        let host = NSHostingController(rootView: SettingsWindow())
        host.sizingOptions = .preferredContentSize // grows and shrinks with its rows
        window.contentViewController = host
        window.setContentSize(host.view.fittingSize)
        center(window)
        window.bringToFront()
    }

    /// In the middle of the screen, a step down and right of any window already there.
    private static func center(_ window: NSWindow) {
        guard let area = NSScreen.main?.visibleFrame else { return }
        var origin = NSPoint(x: (area.midX - window.frame.width / 2).rounded(),
                             y: (area.midY - window.frame.height / 2).rounded())
        while notes.values.contains(where: { abs($0.frame.minX - origin.x) < 8 && abs($0.frame.maxY - origin.y - window.frame.height) < 8 }),
              origin.y - 24 > area.minY {
            origin.x += 24
            origin.y -= 24
        }
        window.setFrameOrigin(origin)
    }
}
