import AppKit

/// NSTextView that copies in a Slack-friendly way and has Slack-like shortcuts:
/// ⌘B bold, ⌘I italic, ⇧⌘X strikethrough, ⌘K link, ⇧⌘C copy whole draft, ⇧⌘V paste without formatting.
final class DraftTextView: NSTextView {
    var onCopyAll: (() -> Void)?
    /// Called whenever bold, italic or strikethrough at the cursor may have changed (see `activeFormats`).
    var onFormatsMayChange: (() -> Void)?

    /// The fonts this view shows text in (a theme's choice). Text read out of it for saving
    /// or copying goes through `RichText.canonical`, so this never reaches the clipboard.
    private(set) var fonts: RichText.Fonts = .system

    /// Narrows wrapping on the right while leaving the text view's clickable area intact.
    var rightTextPadding: CGFloat = 0 {
        didSet { updateTextContainerWidth() }
    }

    private func updateTextContainerWidth() {
        guard let container = textContainer else { return }
        if rightTextPadding == 0 {
            container.widthTracksTextView = true
            return
        }
        container.widthTracksTextView = false
        let width = max(0, bounds.width - 2 * textContainerInset.width - rightTextPadding)
        if container.containerSize.width != width {
            container.containerSize.width = width
        }
    }

    /// Shows the text in other fonts, keeping bold and italic. Not an edit: no undo entry,
    /// nothing to save (the canonical text is the same).
    func use(_ fonts: RichText.Fonts) {
        guard fonts != self.fonts else { return }
        self.fonts = fonts
        if let storage = textStorage, storage.length > 0 {
            storage.beginEditing()
            RichText.restyle(storage, with: fonts, in: NSRange(location: 0, length: storage.length))
            storage.endEditing()
        }
        let (bold, italic) = RichText.traits(of: typingAttributes[.font])
        setTypingFont(bold: bold, italic: italic)
        updateCaretSoon()
    }

    // A freshly opened note window must land on top of every other app's windows.
    // Deferred one runloop turn so it runs after SwiftUI's own window ordering.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeWindowFocus()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in self?.window?.bringToFront() }
    }

    // MARK: Cursor

    /// The cursor's color. macOS's own cursor (since macOS 14) fades in and out through a
    /// few coarse steps, which reads as choppy; this view draws its own instead, blinking
    /// crisply on and off like Slack's composer. The system cursor is made clear.
    var caretColor: NSColor = .textColor {
        didSet { updateCaretColor() }
    }

    private let caretLayer = CALayer()
    private var caretTimer: Timer?
    private var lastCaretSelection: NSRange?
    private var isTrackingMouse = false
    /// What the press in progress has selected so far; `nil` when no press is in progress.
    private var pressSelection: NSRange?
    private var windowObservers: [NSObjectProtocol] = []
    private static let caretWidth: CGFloat = 2
    private static let blinkInterval: TimeInterval = 0.53

    private func setUpCaretIfNeeded() {
        guard caretLayer.superlayer == nil, let layer else { return }
        if insertionPointColor != .clear { insertionPointColor = .clear }
        caretLayer.zPosition = 1000 // above the text's own layers
        caretLayer.actions = ["hidden": NSNull(), "position": NSNull(), "bounds": NSNull(),
                              "frame": NSNull(), "backgroundColor": NSNull(), "opacity": NSNull()]
        caretLayer.isHidden = true
        layer.addSublayer(caretLayer)
        updateCaretColor()
    }

    private func updateCaretColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            caretLayer.backgroundColor = caretColor.cgColor
        }
    }

    /// The selection the cursor follows. While the mouse button is down, `selectedRange()`
    /// can go back to the selection from before the click until the button is released, which
    /// made the cursor flash at its old place. So during a press, trust what it selected.
    private var caretSelection: NSRange { pressSelection ?? selectedRange() }

    /// Moves the cursor to the insertion point. A new selection or edit starts a full
    /// visible blink interval; layout-only updates keep the current blink phase.
    func updateCaret(afterEdit: Bool = false) {
        setUpCaretIfNeeded()
        guard let window, window.isKeyWindow, window.firstResponder === self,
              let rect = caretRect() else {
            caretTimer?.invalidate()
            caretTimer = nil
            lastCaretSelection = nil
            caretLayer.isHidden = true
            return
        }
        let selection = caretSelection
        let restartBlink = afterEdit || lastCaretSelection != selection || caretTimer == nil
        lastCaretSelection = selection
        caretLayer.frame = backingAlignedRect(rect, options: .alignAllEdgesNearest)
        guard restartBlink else { return }
        caretTimer?.invalidate()
        caretLayer.isHidden = false
        let timer = Timer(timeInterval: Self.blinkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.caretLayer.isHidden.toggle() }
        }
        RunLoop.main.add(timer, forMode: .common)
        caretTimer = timer
    }

    /// Where the cursor goes, in this view's coordinates; `nil` when text is selected.
    private func caretRect() -> NSRect? {
        let selection = caretSelection
        guard selection.length == 0 else { return nil }
        if let layout = textLayoutManager, let content = layout.textContentManager,
           let location = content.location(content.documentRange.location, offsetBy: selection.location) {
            // A resize makes TextKit 2 forget its layout and only estimate the height of the
            // lines above, so the cursor landed a line or two off until the text was drawn.
            // Wrap everything up to the cursor first (cheap when it's already laid out).
            if let above = NSTextRange(location: content.documentRange.location, end: location) {
                layout.ensureLayout(for: above)
            }
            layout.ensureLayout(for: NSTextRange(location: location))
            var segment: CGRect?
            layout.enumerateTextSegments(in: NSTextRange(location: location), type: .selection,
                                         options: [.rangeNotRequired]) { _, frame, _, _ in
                segment = frame
                return false
            }
            if let segment, segment.height > 0 {
                let origin = textContainerOrigin
                return NSRect(x: segment.minX + origin.x, y: segment.minY + origin.y,
                              width: Self.caretWidth, height: segment.height)
            }
        }
        // Fallback (TextKit 1): the system's own idea of the insertion point.
        guard let window else { return nil }
        let onScreen = firstRect(forCharacterRange: selection, actualRange: nil)
        guard onScreen.height > 0 else { return nil }
        let inView = convert(window.convertFromScreen(onScreen), from: nil)
        return NSRect(x: inView.minX, y: inView.minY, width: Self.caretWidth, height: inView.height)
    }

    private func observeWindowFocus() {
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers = []
        guard let window else {
            caretTimer?.invalidate()
            caretTimer = nil
            return
        }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            windowObservers.append(NotificationCenter.default.addObserver(
                forName: name, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateCaret() }
            })
        }
        // AppKit can change the selection during mouse tracking without calling our
        // setSelectedRanges override. The notification covers clicks and keyboard moves.
        windowObservers.append(NotificationCenter.default.addObserver(
            forName: NSTextView.didChangeSelectionNotification, object: self, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateCaretSoon() }
        })
        updateCaret()
    }

    override func mouseDown(with event: NSEvent) {
        isTrackingMouse = true
        super.mouseDown(with: event) // returns once the button is released
        isTrackingMouse = false
        pressSelection = nil
        updateCaretSoon()
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        pressSelection = isTrackingMouse && stillSelecting ? ranges.first?.rangeValue : nil
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        updateCaretSoon()
    }

    override func didChangeText() {
        // Before `super`, which reports the change. Text still being composed is left alone.
        if !hasMarkedText(), let storage = textStorage { RichText.indentLists(in: storage) }
        super.didChangeText()
        updateCaretSoon(afterEdit: true)
    }

    override func becomeFirstResponder() -> Bool {
        defer { updateCaretSoon() }
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        defer { updateCaretSoon() }
        return super.resignFirstResponder()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateTextContainerWidth()
        updateCaretSoon()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateCaretColor()
    }

    /// Now, and again once pending layout is done (the new text may not be laid out yet).
    private func updateCaretSoon(afterEdit: Bool = false) {
        updateCaret(afterEdit: afterEdit)
        onFormatsMayChange?()
        // AppKit may also update the typing attributes only after reporting a new selection.
        DispatchQueue.main.async { [weak self] in
            self?.updateCaret()
            self?.onFormatsMayChange?()
        }
    }

    // MARK: Shortcuts

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        // Find works from the note and from the find bar's own fields.
        if isFindTarget, let action = Self.findAction(key: key, flags: flags) {
            performFind(action)
            return true
        }
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }

        if flags == .command {
            switch key {
            case "b": toggle(bold: true); return true
            case "i": toggle(bold: false); return true
            case "k": promptForLink(); return true
            // Handled here too so they work even though this menu bar app has no visible Edit menu.
            case "c": copy(nil); return true
            case "x": cut(nil); return true
            case "v": paste(nil); return true
            case "a": selectAll(nil); return true
            case "z": undoManager?.undo(); return true
            default: break
            }
        } else if flags == [.command, .shift] {
            switch key {
            case "x": toggleStrikethrough(); return true
            case "c": onCopyAll?(); return true
            case "v": pasteAsPlainText(nil); return true
            case "z": undoManager?.redo(); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: Lists

    /// "- " or "* " typed at the start of a line becomes a bullet. ⌘Z brings the typed
    /// characters back.
    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        let typed = (string as? NSAttributedString)?.string ?? string as? String
        let caret = selectedRange()
        guard typed == " ", caret.length == 0, caret.location >= 2, !hasMarkedText() else { return }
        let ns = self.string as NSString
        let start = ns.lineRange(for: caret).location
        guard caret.location == start + 2, ["- ", "* "].contains(ns.substring(with: NSRange(location: start, length: 2)))
        else { return }
        // Its own undo step, apart from the typing in this same event.
        breakUndoCoalescing()
        if let undoManager, undoManager.groupingLevel == 1 {
            undoManager.endUndoGrouping()
            undoManager.beginUndoGrouping()
        }
        replaceCharacters(NSRange(location: start, length: 1), with: "•")
        breakUndoCoalescing()
        setSelectedRange(caret)
    }

    /// Return in a list item starts the next item; in an empty one it ends the list.
    override func insertNewline(_ sender: Any?) {
        let selection = selectedRange()
        let ns = string as NSString
        var start = 0, end = 0
        ns.getLineStart(&start, end: nil, contentsEnd: &end, for: NSRange(location: selection.location, length: 0))
        let line = ns.substring(with: NSRange(location: start, length: end - start))
        guard !hasMarkedText(), let marker = RichText.ListMarker(in: line),
              selection.location >= start + marker.length else {
            super.insertNewline(sender)
            return
        }
        if selection.length == 0, end == start + marker.length {
            insertText("", replacementRange: NSRange(location: start, length: marker.length))
            return
        }
        super.insertNewline(sender)
        insertText(marker.next, replacementRange: selectedRange())
        if marker.kind == .ordered { renumberItems(after: selectedRange().location, from: marker.number + 2) }
    }

    /// Renumbers the numbered items directly below the line at `location`.
    private func renumberItems(after location: Int, from first: Int) {
        let caret = selectedRange()
        var number = first
        var start = NSMaxRange((string as NSString).lineRange(for: NSRange(location: location, length: 0)))
        while start < (string as NSString).length {
            let ns = string as NSString
            let line = ns.substring(with: ns.lineRange(for: NSRange(location: start, length: 0)))
            guard let marker = RichText.ListMarker(in: line), marker.kind == .ordered else { break }
            if marker.number != number {
                let digits = line.prefix(while: \.isNumber).utf16.count
                replaceCharacters(NSRange(location: start, length: digits), with: "\(number)")
            }
            number += 1
            start = NSMaxRange((string as NSString).lineRange(for: NSRange(location: start, length: 0)))
        }
        setSelectedRange(caret)
    }

    /// An undoable edit that keeps the formatting of the text it replaces.
    private func replaceCharacters(_ range: NSRange, with text: String) {
        guard let storage = textStorage, shouldChangeText(in: range, replacementString: text) else { return }
        storage.replaceCharacters(in: range, with: text)
        didChangeText()
    }

    // MARK: Find and replace

    /// macOS's own find bar (`usesFindBar`), opened with the usual shortcuts, since this
    /// menu bar app has no Edit menu to send them: ⌘F find, ⌥⌘F find and replace, ⌘G / ⇧⌘G
    /// next / previous, ⌘E search for the selection. Esc closes the bar.
    private static func findAction(key: String, flags: NSEvent.ModifierFlags) -> NSTextFinder.Action? {
        switch (key, flags) {
        case ("f", .command): return .showFindInterface
        case ("f", [.command, .option]): return .showReplaceInterface
        case ("g", .command): return .nextMatch
        case ("g", [.command, .shift]): return .previousMatch
        case ("e", .command): return .setSearchString
        default: return nil
        }
    }

    /// The note, or a field in its find bar, has the keyboard.
    private var isFindTarget: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        if responder === self { return true }
        guard let scrollView = enclosingScrollView else { return false }
        return responder.isDescendant(of: scrollView)
    }

    private func performFind(_ action: NSTextFinder.Action) {
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        performTextFinderAction(sender)
    }

    // MARK: Clipboard

    override func copy(_ sender: Any?) {
        let range = selectedRange()
        guard range.length > 0, let storage = textStorage else { return }
        RichText.writeToPasteboard(storage.attributedSubstring(from: range))
    }

    override func cut(_ sender: Any?) {
        guard selectedRange().length > 0 else { return }
        copy(sender)
        delete(sender)
    }

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        let range = selectedRange()

        // Pasting a URL over selected text turns that text into a link (like Slack).
        if range.length > 0, let s = pb.string(forType: .string), RichText.looksLikeURL(s) {
            setLink(s.trimmingCharacters(in: .whitespacesAndNewlines), range: range)
            return
        }

        if let text = clipboardText(pb) {
            replace(range, with: RichText.restyle(text, with: fonts))
        }
    }

    /// Pastes just the words: no bold, italic, strikethrough or links, and a URL replaces
    /// selected text instead of linking it. The words come from the same place as a normal
    /// paste, since the plain text of our own copies has Markdown markers in it.
    override func pasteAsPlainText(_ sender: Any?) {
        guard let text = clipboardText(.general) else { return }
        replace(selectedRange(), with: NSAttributedString(string: text.string, attributes: fonts.baseAttributes))
    }

    /// The clipboard's text with only the formatting notes support, in our own fonts.
    private func clipboardText(_ pb: NSPasteboard) -> NSMutableAttributedString? {
        var rich: NSAttributedString?
        if let rtf = pb.data(forType: .rtf) {
            rich = NSAttributedString(rtf: rtf, documentAttributes: nil)
        } else if let html = pb.data(forType: .html) {
            rich = NSAttributedString(html: html, documentAttributes: nil)
        }

        if let rich {
            var cleaned = RichText.normalize(rich)
            // HTML imports usually end with a stray newline.
            if cleaned.string.hasSuffix("\n"), !(pb.string(forType: .string)?.hasSuffix("\n") ?? false) {
                cleaned = NSMutableAttributedString(attributedString: cleaned.attributedSubstring(from: NSRange(location: 0, length: cleaned.length - 1)))
            }
            return cleaned
        }
        return pb.string(forType: .string).map {
            NSMutableAttributedString(string: $0, attributes: RichText.baseAttributes)
        }
    }

    /// Clicking a link while editing should place the cursor, not open a browser. ⌘-click opens it.
    override func clicked(onLink link: Any, at charIndex: Int) {
        if NSEvent.modifierFlags.contains(.command) {
            super.clicked(onLink: link, at: charIndex)
        } else if let event = NSApp.currentEvent, event.window === window,
                  (event.type == .leftMouseDown || event.type == .leftMouseUp),
                  event.clickCount == 1 {
            let point = convert(event.locationInWindow, from: nil)
            setSelectedRange(NSRange(location: characterIndexForInsertion(at: point), length: 0))
        }
    }

    // MARK: Formatting

    /// What the toolbar shows as on: with text selected, the formats all of it has (so a
    /// lit button is one that would remove the format); else what typing here would have.
    var activeFormats: (bold: Bool, italic: Bool, struck: Bool) {
        let range = selectedRange()
        guard range.length > 0, let storage = textStorage else {
            let traits = RichText.traits(of: typingAttributes[.font])
            return (traits.bold, traits.italic, RichText.isStruck(typingAttributes[.strikethroughStyle]))
        }
        var active = (bold: true, italic: true, struck: true)
        storage.enumerateAttributes(in: range) { attributes, _, stop in
            let traits = RichText.traits(of: attributes[.font])
            active = (active.bold && traits.bold, active.italic && traits.italic,
                      active.struck && RichText.isStruck(attributes[.strikethroughStyle]))
            if !active.bold && !active.italic && !active.struck { stop.pointee = true }
        }
        return active
    }

    private func setTypingFont(bold: Bool, italic: Bool) {
        var attributes = typingAttributes
        attributes[.font] = fonts.make(bold, italic)
        attributes[.strokeWidth] = fonts.strokeWidth(bold: bold)
        typingAttributes = attributes
    }

    func toggle(bold: Bool) {
        let range = selectedRange()
        func flipped(_ f: Any?, on: Bool) -> (bold: Bool, italic: Bool) {
            var traits = RichText.traits(of: f)
            if bold { traits.bold = on } else { traits.italic = on }
            return traits
        }
        func has(_ f: Any?) -> Bool {
            let t = RichText.traits(of: f)
            return bold ? t.bold : t.italic
        }

        guard range.length > 0, let storage = textStorage else {
            let traits = flipped(typingAttributes[.font], on: !has(typingAttributes[.font]))
            setTypingFont(bold: traits.bold, italic: traits.italic)
            onFormatsMayChange?()
            return
        }
        var allHave = true
        storage.enumerateAttribute(.font, in: range) { v, _, stop in
            if !has(v) { allHave = false; stop.pointee = true }
        }
        guard shouldChangeText(in: range, replacementString: nil) else { return }
        storage.beginEditing()
        storage.enumerateAttribute(.font, in: range) { v, r, _ in
            let traits = flipped(v, on: !allHave)
            storage.addAttribute(.font, value: fonts.make(traits.bold, traits.italic), range: r)
            if let stroke = fonts.strokeWidth(bold: traits.bold) {
                storage.addAttribute(.strokeWidth, value: stroke, range: r)
            } else {
                storage.removeAttribute(.strokeWidth, range: r)
            }
        }
        storage.endEditing()
        didChangeText()
    }

    func toggleStrikethrough() {
        let range = selectedRange()
        guard range.length > 0, let storage = textStorage else {
            let on = RichText.isStruck(typingAttributes[.strikethroughStyle])
            typingAttributes[.strikethroughStyle] = on ? nil : NSUnderlineStyle.single.rawValue
            onFormatsMayChange?()
            return
        }
        var allStruck = true
        storage.enumerateAttribute(.strikethroughStyle, in: range) { v, _, stop in
            if !RichText.isStruck(v) { allStruck = false; stop.pointee = true }
        }
        guard shouldChangeText(in: range, replacementString: nil) else { return }
        if allStruck {
            storage.removeAttribute(.strikethroughStyle, range: range)
        } else {
            storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
        }
        didChangeText()
    }

    // MARK: Links

    func promptForLink() {
        guard let window, let storage = textStorage else { return }
        var range = selectedRange()

        // Caret inside an existing link → edit that whole link.
        var existing: String?
        let probe = range.length > 0 ? range.location : max(0, range.location - 1)
        if probe < storage.length {
            var effective = NSRange()
            existing = RichText.linkURL(storage.attribute(.link, at: probe, longestEffectiveRange: &effective, in: NSRange(location: 0, length: storage.length)))
            if existing != nil, range.length == 0 { range = effective }
        }

        let insertingNew = range.length == 0
        let urlField = NSTextField(string: existing ?? clipboardURL() ?? "")
        urlField.placeholderString = "https://…"
        let textField = NSTextField(string: "")
        textField.placeholderString = "Text to show (optional)"

        let stack = NSStackView(views: insertingNew ? [textField, urlField] : [urlField])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 320, height: insertingNew ? 56 : 24)
        for f in [urlField, textField] { f.widthAnchor.constraint(equalToConstant: 320).isActive = true }

        let alert = NSAlert()
        alert.messageText = existing != nil ? "Edit link" : (insertingNew ? "Insert link" : "Add link")
        alert.informativeText = insertingNew ? "Paste a URL. Leave the text empty to show the URL itself." : "Link the selected text to:"
        alert.accessoryView = stack
        alert.addButton(withTitle: "Apply")
        alert.addButton(withTitle: "Cancel")
        if existing != nil { alert.addButton(withTitle: "Remove Link") }
        alert.window.initialFirstResponder = insertingNew ? textField : urlField

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            switch response {
            case .alertFirstButtonReturn:
                guard let url = RichText.normalizedURL(urlField.stringValue) else { NSSound.beep(); return }
                if insertingNew {
                    let label = textField.stringValue.isEmpty ? urlField.stringValue.trimmingCharacters(in: .whitespaces) : textField.stringValue
                    var attrs = self.typingAttributes
                    attrs[.link] = url
                    self.replace(range, with: NSAttributedString(string: label, attributes: attrs))
                    self.typingAttributes[.link] = nil
                } else {
                    self.setLink(url, range: range)
                }
            case .alertThirdButtonReturn:
                self.setLink(nil, range: range)
            default:
                break
            }
            window.makeFirstResponder(self)
        }
    }

    private func clipboardURL() -> String? {
        guard let s = NSPasteboard.general.string(forType: .string), RichText.looksLikeURL(s) else { return nil }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func setLink(_ url: String?, range: NSRange) {
        guard let storage = textStorage, shouldChangeText(in: range, replacementString: nil) else { return }
        if let url { storage.addAttribute(.link, value: url, range: range) }
        else { storage.removeAttribute(.link, range: range) }
        didChangeText()
    }

    private func replace(_ range: NSRange, with text: NSAttributedString) {
        guard let storage = textStorage, shouldChangeText(in: range, replacementString: text.string) else { return }
        storage.replaceCharacters(in: range, with: text)
        didChangeText()
        setSelectedRange(NSRange(location: range.location + text.length, length: 0))
        scrollRangeToVisible(selectedRange())
    }
}
