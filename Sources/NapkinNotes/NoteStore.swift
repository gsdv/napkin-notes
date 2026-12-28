import AppKit
import Foundation
import Observation

struct Note: Identifiable, Codable, Hashable {
    var id = UUID()
    var rtf = Data()
    var plainText = ""
    var created = Date()
    var updated = Date()
    /// When it was deleted; `nil` for a live note. Deleted notes are kept for
    /// `NoteStore.retention` so an accidental delete can be undone, then erased.
    var deleted: Date?

    var isEmpty: Bool { plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var title: String {
        let firstLine = plainText
            .split(whereSeparator: \.isNewline)
            .lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        if firstLine.isEmpty { return "Untitled draft" }
        return firstLine.count > 44 ? String(firstLine.prefix(44)) + "…" : firstLine
    }
}

/// Keeps drafts on local disk only (Application Support/NapkinNotes/notes.json in the app's sandbox container),
/// deleted ones included until they expire.
@MainActor
@Observable
final class NoteStore {
    static let shared = NoteStore()

    /// Live notes (what the menu lists).
    private(set) var notes: [Note] = []
    /// Notes deleted in the last `retention`, newest first; restorable from the menu.
    private(set) var recentlyDeleted: [Note] = []
    static let retention: TimeInterval = 24 * 60 * 60
    @ObservationIgnored private var purgeTimer: Timer?
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// The file on disk holds something `load` couldn't read and that isn't backed up yet.
    /// Nothing may be saved over it until it is.
    @ObservationIgnored private var needsBackup = false
    /// Notes created this session whose window hasn't opened yet (they get the theme's
    /// opening animation). Not persisted.
    @ObservationIgnored private var unopenedNewNotes: Set<UUID> = []

    var sortedNotes: [Note] { notes.sorted { $0.updated > $1.updated } }

    private init() {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("NapkinNotes", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("notes.json")
        load()
        dropEmptyNotes()
        purgeExpired()
        let timer = Timer(timeInterval: 60 * 60, repeats: true) { _ in
            MainActor.assumeIsolated { NoteStore.shared.purgeExpired() }
        }
        RunLoop.main.add(timer, forMode: .common)
        purgeTimer = timer
    }

    func note(_ id: UUID) -> Note? { notes.first { $0.id == id } }

    /// A new, empty note. `animated: false` skips the theme's opening animation for it
    /// (the corner napkin animates its own way out).
    func create(id: UUID = UUID(), animated: Bool = true) -> UUID {
        var note = Note()
        note.id = id
        notes.insert(note, at: 0)
        if animated { unopenedNewNotes.insert(note.id) }
        save()
        return note.id
    }

    /// True the first time it's asked about a note created by `create()`, false after.
    func takeIsNewlyCreated(_ id: UUID) -> Bool {
        unopenedNewNotes.remove(id) != nil
    }

    func update(_ id: UUID, with text: NSAttributedString) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        let range = NSRange(location: 0, length: text.length)
        notes[i].rtf = (try? text.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])) ?? Data()
        notes[i].plainText = text.string
        notes[i].updated = Date()
        scheduleSave()
    }

    /// Takes the note out of the list. It's kept (restorable) for `retention` unless it's
    /// empty, in which case it's gone right away.
    func delete(_ id: UUID) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        var note = notes.remove(at: i)
        if !note.isEmpty {
            note.deleted = Date()
            recentlyDeleted.insert(note, at: 0)
        }
        save()
    }

    func deleteAll() {
        let now = Date()
        let kept = notes.filter { !$0.isEmpty }.map { note -> Note in
            var note = note
            note.deleted = now
            return note
        }
        recentlyDeleted.insert(contentsOf: kept, at: 0)
        notes.removeAll()
        save()
    }

    /// Puts a recently deleted note back in the list, as it was.
    func restore(_ id: UUID) {
        guard let i = recentlyDeleted.firstIndex(where: { $0.id == id }) else { return }
        var note = recentlyDeleted.remove(at: i)
        note.deleted = nil
        notes.insert(note, at: 0)
        save()
    }

    /// Closing an empty note's window deletes it, but quitting, a crash or a restart with the
    /// window open doesn't get there. No note windows are open at launch (they aren't
    /// restored), so any empty note is a leftover.
    private func dropEmptyNotes() {
        let count = notes.count
        notes.removeAll(where: \.isEmpty)
        if notes.count != count { save() }
    }

    /// Erases deleted notes older than `retention`.
    func purgeExpired() {
        let cutoff = Date().addingTimeInterval(-Self.retention)
        let count = recentlyDeleted.count
        recentlyDeleted.removeAll { ($0.deleted ?? .distantPast) < cutoff }
        if recentlyDeleted.count != count { save() }
    }

    func save() {
        saveTask?.cancel()
        saveTask = nil
        guard !needsBackup || backUpFile() != nil else {
            NSLog("Napkin Notes: not saving, the unreadable notes file couldn't be backed up")
            return
        }
        do {
            let data = try JSONEncoder().encode(notes + recentlyDeleted)
            try data.write(to: fileURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            NSLog("Napkin Notes: failed to save notes: \(error)")
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    /// Reads the notes one by one, so a damaged one doesn't take the others with it. If
    /// anything can't be read, the file is backed up before it can be saved over.
    private func load() {
        var entries: [SavedNote] = []
        var isDamaged = false
        do {
            entries = try JSONDecoder().decode([SavedNote].self, from: Data(contentsOf: fileURL))
            isDamaged = entries.contains { $0.note == nil }
        } catch CocoaError.fileReadNoSuchFile {
            return // first launch
        } catch {
            NSLog("Napkin Notes: failed to read notes: \(error)")
            isDamaged = true
        }
        let all = entries.compactMap(\.note)
        notes = all.filter { $0.deleted == nil }
        recentlyDeleted = all.filter { $0.deleted != nil }.sorted { $0.deleted! > $1.deleted! }

        guard isDamaged else { return }
        needsBackup = true
        let backup = backUpFile()
        if backup != nil { save() } // a clean file, so the next launch doesn't report it again
        reportDamage(recovered: all.count, backup: backup)
    }

    /// One entry of the notes file; `note` is `nil` if it can't be read.
    private struct SavedNote: Decodable {
        let note: Note?
        init(from decoder: Decoder) { note = try? Note(from: decoder) }
    }

    /// Copies the notes file, as it is, next to itself. `nil` if that fails.
    private func backUpFile() -> URL? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let backup = fileURL.deletingLastPathComponent()
            .appendingPathComponent("notes-unreadable-\(formatter.string(from: Date())).json")
        do {
            try FileManager.default.copyItem(at: fileURL, to: backup)
        } catch {
            NSLog("Napkin Notes: failed to back up notes: \(error)")
            return nil
        }
        needsBackup = false
        return backup
    }

    private func reportDamage(recovered: Int, backup: URL?) {
        // Once launching is done: the store is created while the app is still starting.
        DispatchQueue.main.async { [fileURL] in
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = recovered == 0 ? "Your notes couldn't be read" : "Some notes couldn't be read"
            alert.informativeText = if let backup {
                "The original file was kept as “\(backup.lastPathComponent)”."
            } else {
                "The file was left as it is, but it couldn't be backed up. New notes and changes "
                    + "won't be saved until it can be."
            }
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Show in Finder")
            NSApp.takeFocus()
            if alert.runModal() == .alertSecondButtonReturn {
                NSWorkspace.shared.activateFileViewerSelecting([backup ?? fileURL])
            }
        }
    }
}
