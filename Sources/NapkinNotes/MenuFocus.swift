import AppKit

/// Keeps notes in place while our own menu is open. A click on a menu bar icon makes macOS
/// hand focus back to the app used before, even when the icon's own app is the active one,
/// and that app's windows then cover the notes. By the time we hear of it, that has been on
/// screen for a frame. So the notes in front float the whole time the app is active (which
/// shows no difference), and until the menu closes if the focus went to a menu bar click.
@MainActor
final class MenuFocus {
    static let shared = MenuFocus()

    private var floating: [NSWindow] = []
    private weak var keyWindow: NSWindow?
    private var menuIsOpen = false
    /// The app macOS gave the focus to.
    private var otherApp: NSRunningApplication?
    private var giveUp: DispatchWorkItem?

    func start() {
        observe(NSWindow.didBecomeKeyNotification) { focus, note in
            guard note.object is BorderlessWindow else { return }
            // Once the click that did this has put the window in front.
            DispatchQueue.main.async { focus.float() }
        }
        observe(NSWindow.didResignKeyNotification) { focus, note in
            // Still ours at this point; by the time the app has lost focus there's no key window.
            if let window = note.object as? BorderlessWindow { focus.keyWindow = window }
        }
        observe(NSApplication.didResignActiveNotification) { focus, _ in
            if focus.isMenuBarClick { focus.waitForMenu() } else { focus.settle() }
        }
        observe(NSMenu.didBeginTrackingNotification) { focus, _ in
            guard !focus.floating.isEmpty, !NSApp.isActive else { return } // else a menu on a note
            focus.menuIsOpen = true
            focus.giveUp?.cancel()
            focus.otherApp = NSWorkspace.shared.frontmostApplication
        }
        observe(NSMenu.didEndTrackingNotification) { focus, _ in
            guard focus.menuIsOpen else { return }
            // After the click that closed the menu has done what it does.
            DispatchQueue.main.async { focus.menuClosed() }
        }
    }

    private func observe(_ name: Notification.Name, _ action: @escaping @MainActor (MenuFocus, Notification) -> Void) {
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { note in
            nonisolated(unsafe) let note = note // these are all posted on the main thread
            MainActor.assumeIsolated { action(MenuFocus.shared, note) }
        }
    }

    /// Whether the app is losing focus to a click in the menu bar, not to ⌘⇥ or another window.
    private var isMenuBarClick: Bool {
        let mouse = NSEvent.mouseLocation
        let inMenuBar = NSScreen.screens.contains { screen in
            let bottom = min(screen.visibleFrame.maxY, screen.frame.maxY - NSStatusBar.system.thickness)
            return NSMouseInRect(mouse, screen.frame, false) && mouse.y >= bottom
        }
        return inMenuBar && (NSEvent.pressedMouseButtons != 0
            || CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown) < 0.5)
    }

    /// Floats the notes no other app's window covers (one that's covered should stay so), with
    /// the one being used in front.
    func float() {
        guard NSApp.isActive else { return }
        let key = NSApp.keyWindow as? BorderlessWindow
        let minimized = floating.filter(\.isMiniaturized)
        floating = minimized + Self.notesBackToFront().filter { $0.window === key || !$0.covered || floating.contains($0.window) }
            .map(\.window)
        for note in floating where note.level != .floating { note.level = .floating }
        key?.orderFront(nil)
    }

    private func waitForMenu() {
        // It was another app's icon: no menu of ours is coming.
        settle(after: 1.5)
    }

    private func menuClosed() {
        menuIsOpen = false
        // Not if the menu opened something, or the user has moved on to another app.
        guard let keyWindow, keyWindow.isVisible, NSApp.modalWindow == nil,
              NSApp.keyWindow == nil || NSApp.keyWindow === keyWindow,
              NSWorkspace.shared.frontmostApplication == otherApp else {
            // What the menu opened takes the focus a moment later, and the notes float on.
            let front = NSWorkspace.shared.frontmostApplication
            settle(after: front == otherApp || front == .current ? 0.5 : 0)
            return
        }
        NSApp.takeFocus()
        keyWindow.makeKey()
        settle(after: 0.5) // unless the focus came back
    }

    private func settle(after delay: Double) {
        giveUp?.cancel()
        let giveUp = DispatchWorkItem { [weak self] in
            if !NSApp.isActive { self?.settle() }
        }
        self.giveUp = giveUp
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: giveUp)
    }

    /// Back to the notes' usual level, in the order they're in now.
    private func settle() {
        giveUp?.cancel()
        menuIsOpen = false
        let ordered = NSApp.orderedWindows.reversed().filter(floating.contains)
        let offScreen = floating.filter { !ordered.contains($0) } // minimized
        floating = []
        (offScreen + ordered).forEach { $0.level = AppSettings.shared.noteWindowLevel }
    }

    private static func notesBackToFront() -> [(window: NSWindow, covered: Bool)] {
        let notes = NSApp.windows.filter { $0 is BorderlessWindow && $0.isVisible }
        guard !notes.isEmpty, let onScreen = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        var result: [(window: NSWindow, covered: Bool)] = []
        var inFront: [CGRect] = [] // other apps' windows, so far
        for info in onScreen {
            guard let number = info[kCGWindowNumber as String] as? Int,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { continue }
            if let note = notes.first(where: { $0.windowNumber == number }) {
                result.insert((note, inFront.contains { $0.intersects(frame) }), at: 0)
            } else if info[kCGWindowLayer as String] as? Int == 0,
                      info[kCGWindowOwnerPID as String] as? pid_t != ProcessInfo.processInfo.processIdentifier {
                inFront.append(frame)
            }
        }
        return result
    }
}
