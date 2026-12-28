import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

@main
struct NapkinNotesApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
        } label: {
            MenuBarIcon()
        }
        .menuBarExtraStyle(.menu)
    }
}

/// The pre-macOS 14 activation call, reached through a protocol so its deprecation
/// warning doesn't fire on every build (the deprecation is known; see `takeFocus`).
private protocol LegacyActivation {
    func activate(ignoringOtherApps flag: Bool)
}
extension NSApplication: LegacyActivation {}

extension NSApplication {
    /// Makes this the active app, taking focus from whatever app is in front.
    /// `activate()` (macOS 14+) only asks: the frontmost app has to yield, and choosing
    /// New Note from the menu bar or pressing the global shortcut doesn't count as using
    /// this app, so the request was turned down and new notes stayed unfocused, behind
    /// grey window buttons. The older call still takes focus outright.
    func takeFocus() {
        (self as LegacyActivation).activate(ignoringOtherApps: true)
    }
}

extension NSWindow {
    /// Puts this window above all other apps' windows and focuses it.
    /// Activation can lose the race with the menu closing; shown while the app is still
    /// inactive, a window lands behind the frontmost app's. So the window floats above
    /// everything for a moment, then goes back to its resting level (`AppSettings.noteWindowLevel`), ordered on top once more.
    func bringToFront() {
        if isMiniaturized { deminiaturize(nil) }
        NSApp.takeFocus()
        level = .floating
        orderFrontRegardless()
        makeKeyAndOrderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            level = AppSettings.shared.noteWindowLevel
            guard isVisible else { return }
            orderFrontRegardless()
            if !NSApp.isActive { NSApp.takeFocus() }
            makeKey()
            MenuFocus.shared.float()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            CornerNapkin.shared.start()
            MenuFocus.shared.start()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { NoteStore.shared.save() }
    }
}

/// Launching at login: off until it's turned on in Settings. macOS keeps the choice.
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func setEnabled(_ enabled: Bool) {
        if enabled { try? SMAppService.mainApp.register() }
        else { try? SMAppService.mainApp.unregister() }
    }
}

/// The menu bar icon. Unlike the dropdown's content, which only exists while the menu is
/// open, the icon is there as long as the app runs, so it owns the global New Note shortcut.
struct MenuBarIcon: View {
    var body: some View {
        Image(systemName: "square.and.pencil")
            .accessibilityLabel("Napkin Notes")
            .onAppear {
                // ⌃⌥⌘N from any app, same as New Note in the menu.
                GlobalHotKey.register(id: 1, keyCode: kVK_ANSI_N,
                                      modifiers: cmdKey | optionKey | controlKey) {
                    NoteWindows.open(NoteStore.shared.create())
                }
            }
    }
}

/// The dropdown shown when clicking the menu bar icon.
struct MenuContent: View {
    private var store = NoteStore.shared
    private var themes = ThemeStore.shared

    var body: some View {
        Button("New Note", systemImage: "square.and.pencil") {
            NoteWindows.open(store.create())
        }
        .keyboardShortcut("n", modifiers: [.command, .option, .control])

        Divider()

        if store.notes.isEmpty {
            Text("No drafts")
        } else {
            Section("Drafts") {
                ForEach(store.sortedNotes) { note in
                    Button(note.title) { NoteWindows.open(note.id) }
                }
            }
            Divider()
            // After the menu has finished closing: running the dialog from inside the menu's
            // own action made it show up late.
            Button("Delete All Notes…", role: .destructive) {
                DispatchQueue.main.async { confirmDeleteAll() }
            }
        }

        let deleted = store.recentlyDeleted.filter {
            ($0.deleted ?? .distantPast) > Date().addingTimeInterval(-NoteStore.retention)
        }
        if !deleted.isEmpty {
            Menu("Recently Deleted", systemImage: "trash") {
                Section("Kept for 24 hours. Choose one to restore it.") {
                    ForEach(deleted) { note in
                        Button(note.title) {
                            store.restore(note.id)
                            NoteWindows.open(note.id)
                        }
                    }
                }
            }
        }

        Divider()

        Button("Settings…", systemImage: "gearshape") { NoteWindows.openSettings() }
            .keyboardShortcut(",")

        Button("Quit Napkin Notes") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func confirmDeleteAll() {
        NSApp.takeFocus()
        let alert = NSAlert()
        let count = store.notes.count
        alert.messageText = count == 1 ? "Delete your note?" : "Delete all \(count) notes?"
        alert.informativeText = "You can restore them from Recently Deleted for 24 hours."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete All").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let going = store.sortedNotes.filter { !$0.isEmpty }
        store.deleteAll()
        // The theme's animation shows the latest ones going (the store keeps them all
        // restorable either way). Setting it up takes ~0.1 s (each note's paper is drawn),
        // so it runs once the dialog is gone; the balls start out of sight above the screen.
        guard themes.playsAnimations else { return }
        let theme = themes.current, fonts = themes.editor.fonts
        DispatchQueue.main.async {
            ThemeAnimator.playDeleteAll(theme, notes: going, fonts: fonts)
        }
    }
}
