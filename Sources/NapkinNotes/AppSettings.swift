import AppKit
import Observation

/// Behavior settings, changed in Settings (theme choices live in `ThemeStore`).
@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()

    private static let keepOnTopKey = "keepNotesOnTop"
    private static let cornerKey = "newNoteCorner"

    /// Note windows float above every other app's windows, like sticky notes, so nothing
    /// covers them (not even the app you came from when the menu bar menu opens). Off by
    /// default.
    var keepNotesOnTop: Bool {
        didSet { UserDefaults.standard.set(keepNotesOnTop, forKey: Self.keepOnTopKey) }
    }

    /// The screen corner where a napkin peeks out when the pointer reaches it; click it for
    /// a new note. Bottom left by default.
    var newNoteCorner: NoteCorner {
        didSet { UserDefaults.standard.set(newNoteCorner.rawValue, forKey: Self.cornerKey) }
    }

    /// The level note windows rest at.
    var noteWindowLevel: NSWindow.Level { keepNotesOnTop ? .floating : .normal }

    private init() {
        keepNotesOnTop = UserDefaults.standard.bool(forKey: Self.keepOnTopKey)
        newNoteCorner = UserDefaults.standard.string(forKey: Self.cornerKey).flatMap(NoteCorner.init) ?? .bottomLeft
    }
}

/// Where the new-note napkin peeks out, if anywhere.
enum NoteCorner: String, CaseIterable, Identifiable {
    case off, topLeft, topRight, bottomLeft, bottomRight

    var id: String { rawValue }

    var name: String {
        switch self {
        case .off: "Off"
        case .topLeft: "Top left"
        case .topRight: "Top right"
        case .bottomLeft: "Bottom left"
        case .bottomRight: "Bottom right"
        }
    }

    var isLeft: Bool { self == .topLeft || self == .bottomLeft }
    var isBottom: Bool { self == .bottomLeft || self == .bottomRight }
}
