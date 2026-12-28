import AppKit

/// Formatting helpers plus the clipboard writer that makes pastes into Slack keep
/// bold / italic / strikethrough / links *and* every line break.
enum RichText {
    static let fontSize: CGFloat = 14

    static var baseAttributes: [NSAttributedString.Key: Any] {
        [.font: font(bold: false, italic: false), .foregroundColor: NSColor.textColor]
    }

    static func font(bold: Bool, italic: Bool) -> NSFont {
        let base = NSFont.systemFont(ofSize: fontSize, weight: bold ? .bold : .regular)
        guard italic else { return base }
        let descriptor = base.fontDescriptor.withSymbolicTraits(base.fontDescriptor.symbolicTraits.union(.italic))
        return NSFont(descriptor: descriptor, size: fontSize) ?? base
    }

    static func traits(of value: Any?) -> (bold: Bool, italic: Bool) {
        guard let font = value as? NSFont else { return (false, false) }
        let t = font.fontDescriptor.symbolicTraits
        let bold = t.contains(.bold) || NSFontManager.shared.weight(of: font) >= 8
        // A slanted font counts as italic: display fonts without an italic face are slanted.
        return (bold, t.contains(.italic) || font.textTransform.m21 != 0)
    }

    // MARK: - Display fonts

    /// The fonts the text view shows text in. Stored and copied text always uses `.system`
    /// (`canonical`), whatever the text view shows; a theme can show the same text in other
    /// fonts (`EditorStyle.fonts`). Only bold and italic carry over between them.
    struct Fonts: Equatable {
        let id: String
        /// Thickens bold text by drawing its outline too, in percent of the font size, for
        /// fonts whose bold face is hardly heavier than the regular one. Display only:
        /// `canonical` removes it.
        var boldStroke: CGFloat = 0
        let make: (_ bold: Bool, _ italic: Bool) -> NSFont

        static let system = Fonts(id: "system") { RichText.font(bold: $0, italic: $1) }

        var baseAttributes: [NSAttributedString.Key: Any] {
            [.font: make(false, false), .foregroundColor: NSColor.textColor]
        }

        /// The `.strokeWidth` that goes with `make(bold, _)`. Negative means the letters are
        /// filled as well as outlined; `nil` means no outline.
        func strokeWidth(bold: Bool) -> CGFloat? {
            bold && boldStroke > 0 ? -boldStroke : nil
        }

        static func == (lhs: Fonts, rhs: Fonts) -> Bool { lhs.id == rhs.id }
    }

    /// The same text and formatting, shown in `fonts`.
    static func restyle(_ text: NSAttributedString, with fonts: Fonts) -> NSMutableAttributedString {
        let out = NSMutableAttributedString(attributedString: text)
        restyle(out, with: fonts, in: NSRange(location: 0, length: out.length))
        return out
    }

    /// Restyles `text` in place (for the text view's own storage).
    static func restyle(_ text: NSMutableAttributedString, with fonts: Fonts, in range: NSRange) {
        guard range.length > 0 else { return }
        text.enumerateAttribute(.font, in: range) { value, run, _ in
            let (bold, italic) = traits(of: value)
            text.addAttribute(.font, value: fonts.make(bold, italic), range: run)
            if let stroke = fonts.strokeWidth(bold: bold) {
                text.addAttribute(.strokeWidth, value: stroke, range: run)
            } else {
                text.removeAttribute(.strokeWidth, range: run)
            }
        }
        indentLists(in: text)
    }

    /// Lines up the wrapped lines of a list item under its text instead of its marker.
    /// Display only: `canonical` removes it. Touches only lines whose indent is wrong, so
    /// it's cheap to run after every edit.
    static func indentLists(in text: NSMutableAttributedString) {
        let ns = text.string as NSString
        text.beginEditing()
        for line in lineRanges(in: ns) where line.length > 0 {
            var indent: CGFloat = 0
            if let marker = ListMarker(in: ns.substring(with: line)) {
                let markerRange = NSRange(location: line.location, length: marker.length)
                indent = text.attributedSubstring(from: markerRange).size().width
            }
            let shown = text.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle
            guard abs((shown?.headIndent ?? 0) - indent) > 0.01 else { continue }
            let paragraph = ns.paragraphRange(for: line)
            if indent > 0 {
                let style = NSMutableParagraphStyle()
                style.headIndent = indent
                text.addAttribute(.paragraphStyle, value: style, range: paragraph)
            } else {
                text.removeAttribute(.paragraphStyle, range: paragraph)
            }
        }
        text.endEditing()
    }

    /// The theme-independent form, in our own fonts: what gets saved and copied.
    static func canonical(_ text: NSAttributedString) -> NSAttributedString {
        let out = restyle(text, with: .system)
        out.removeAttribute(.paragraphStyle, range: NSRange(location: 0, length: out.length))
        return out
    }

    static func linkURL(_ value: Any?) -> String? {
        if let url = value as? URL { return url.absoluteString }
        if let s = value as? String, !s.isEmpty { return s }
        return nil
    }

    static func isStruck(_ value: Any?) -> Bool { ((value as? Int) ?? 0) != 0 }

    /// Rebuilds text with only the formatting Slack understands, in our own font and
    /// a color that follows light/dark mode. Used on load and on paste.
    static func normalize(_ source: NSAttributedString) -> NSMutableAttributedString {
        let text = source.string.replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
            .replacingOccurrences(of: "\r\n", with: "\n")
        // Only keep the attribute runs if the length is unchanged (it is unless "\r\n" was present).
        let out = NSMutableAttributedString(string: text, attributes: baseAttributes)
        guard (text as NSString).length == source.length else { return out }

        source.enumerateAttributes(in: NSRange(location: 0, length: source.length)) { attrs, range, _ in
            let (bold, italic) = traits(of: attrs[.font])
            if bold || italic { out.addAttribute(.font, value: font(bold: bold, italic: italic), range: range) }
            if isStruck(attrs[.strikethroughStyle]) {
                out.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            }
            if let link = linkURL(attrs[.link]) { out.addAttribute(.link, value: link, range: range) }
        }
        return out
    }

    /// Turns user input like "example.com/foo" into a full URL string.
    static func normalizedURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }
        let withScheme = (trimmed.contains("://") || trimmed.hasPrefix("mailto:")) ? trimmed : "https://" + trimmed
        return URL(string: withScheme) != nil ? withScheme : nil
    }

    /// True for a single http(s) URL, used for "paste URL over selection = make link".
    static func looksLikeURL(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.contains(where: \.isWhitespace), let url = URL(string: t), let scheme = url.scheme?.lowercased() else { return false }
        return (scheme == "http" || scheme == "https") && url.host != nil
    }

    // MARK: - Clipboard

    /// Writes HTML (what Slack reads), RTF (other Mac apps) and plain text written as
    /// Markdown (what Slack reads instead of the HTML when the text looks like Markdown).
    static func writeToPasteboard(_ shown: NSAttributedString, pasteboard: NSPasteboard = .general) {
        // Whatever font a theme shows it in, the clipboard gets our own fonts.
        let text = canonical(shown)
        pasteboard.clearContents()
        pasteboard.declareTypes([.html, .rtf, .string], owner: nil)
        pasteboard.setString(html(from: text), forType: .html)
        let range = NSRange(location: 0, length: text.length)
        if let rtf = try? text.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
            pasteboard.setData(rtf, forType: .rtf)
        }
        pasteboard.setString(markdown(from: text), forType: .string)
    }

    /// One <div> per line and <div><br></div> for blank lines — the same shape a browser
    /// produces when copying from an editor, so line breaks never collapse into spaces.
    /// Lines written as list items ("1. ", "- ") become a real <ol>/<ul>, so Slack makes a
    /// list from our HTML rather than from the plain text (see `markdown(from:)`).
    static func html(from text: NSAttributedString) -> String {
        let ns = text.string as NSString
        var out = ""
        var openList: ListMarker.Kind?

        func lineHTML(_ range: NSRange) -> String {
            var html = ""
            if range.length > 0 {
                text.enumerateAttributes(in: range) { attrs, run, _ in
                    var piece = escape(ns.substring(with: run))
                    let (bold, italic) = traits(of: attrs[.font])
                    if isStruck(attrs[.strikethroughStyle]) { piece = "<s>\(piece)</s>" }
                    if italic { piece = "<i>\(piece)</i>" }
                    if bold { piece = "<b>\(piece)</b>" }
                    if let url = linkURL(attrs[.link]) { piece = "<a href=\"\(escape(url))\">\(piece)</a>" }
                    html += piece
                }
            }
            return html.isEmpty ? "<br>" : codeSpans(html, pattern: htmlCodeSpan, replacement: "<code>$1</code>")
        }

        func closeList() {
            guard let kind = openList else { return }
            out += kind == .ordered ? "</ol>" : "</ul>"
            openList = nil
        }

        for range in lineRanges(in: ns) {
            guard let marker = ListMarker(in: ns.substring(with: range)) else {
                closeList()
                out += "<div>\(lineHTML(range))</div>"
                continue
            }
            if openList != marker.kind {
                closeList()
                switch marker.kind {
                case .ordered: out += marker.number == 1 ? "<ol>" : "<ol start=\"\(marker.number)\">"
                case .bullet: out += "<ul>"
                }
                openList = marker.kind
            }
            let item = NSRange(location: range.location + marker.length, length: range.length - marker.length)
            out += "<li>\(lineHTML(item))</li>"
        }
        closeList()
        return "<meta charset=\"utf-8\">" + out
    }

    /// A line written as a list item: "1. " / "2) " (ordered) or "- ", "* ", "• " (bullet).
    struct ListMarker {
        enum Kind { case ordered, bullet }
        let kind: Kind
        let number: Int
        /// UTF-16 length of the marker and the spaces after it.
        let length: Int
        /// What the item after this one starts with: the same bullet, or the next number.
        let next: String

        private static let pattern = try! NSRegularExpression(pattern: "^(?:(\\d{1,3})[.)]|[-*•]) +")

        init?(in line: String) {
            let ns = line as NSString
            guard let match = Self.pattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length))
            else { return nil }
            let digits = match.range(at: 1)
            kind = digits.location == NSNotFound ? .bullet : .ordered
            number = digits.location == NSNotFound ? 0 : Int(ns.substring(with: digits)) ?? 1
            length = match.range.length
            let marker = ns.substring(with: match.range)
            next = kind == .bullet ? marker : "\(number + 1)" + marker.drop(while: \.isNumber)
        }
    }

    /// The plain-text flavor, with formatting written as Markdown: `**bold**`, `_italic_`,
    /// `~strike~` and `[text](url)`.
    ///
    /// Slack ignores the HTML and pastes the plain text when that text looks like Markdown
    /// (for example lines starting with "- "), converting it itself. Plain text without
    /// Markdown would lose every link and style on that path.
    ///
    /// Notes with code or lists are the exception: only the HTML carries those well (<code>,
    /// <ol>/<ul>; Slack's Markdown lists come with a blank line above them). Any Markdown at
    /// all, even one "**bold**", sends Slack to the plain text, so these notes get none
    /// (`plainLine`) and Slack reads the HTML, which has all the formatting.
    static func markdown(from text: NSAttributedString) -> String {
        let ns = text.string as NSString
        let lines = lineRanges(in: ns)
        let needsHTML = lines.contains { range in
            let line = ns.substring(with: range)
            return ListMarker(in: line) != nil
                || textCodeSpan.firstMatch(in: line, range: NSRange(location: 0, length: range.length)) != nil
        }
        return lines.map { needsHTML ? plainLine(text, range: $0) : markdownLine(text, range: $0) }
            .joined(separator: "\n")
    }

    /// A line with nothing in it that looks like Markdown: no style markers or backticks,
    /// links as "text (url)", bullets as "• " and numbers as "1\. ".
    private static func plainLine(_ text: NSAttributedString, range: NSRange) -> String {
        let ns = text.string as NSString
        var body = range
        var prefix = ""
        if let marker = ListMarker(in: ns.substring(with: range)) {
            let written = ns.substring(with: NSRange(location: range.location, length: marker.length))
            prefix = marker.kind == .bullet ? "• " : "\(marker.number)\\" + written.drop(while: \.isNumber)
            body = NSRange(location: range.location + marker.length, length: range.length - marker.length)
        }
        var out = ""
        text.enumerateAttribute(.link, in: body) { value, run, _ in
            let label = ns.substring(with: run)
            out += label
            if let url = linkURL(value), url != label.trimmingCharacters(in: .whitespaces) { out += " (\(url))" }
        }
        return prefix + codeSpans(out, pattern: textCodeSpan, replacement: "$1")
    }

    /// `code` written in backticks within one line, its text in group 1.
    private static let textCodeSpan = try! NSRegularExpression(pattern: "`([^`\\n]+)`")
    /// The same in a line of our HTML, where a span never reaches into a tag (text in it is
    /// escaped, so a real `<` or `>` is always part of a tag).
    private static let htmlCodeSpan = try! NSRegularExpression(pattern: "`([^`<>\\n]+)`")

    /// `line` with each code span replaced by `replacement` (`$1` is its text).
    private static func codeSpans(_ line: String, pattern: NSRegularExpression, replacement: String) -> String {
        let range = NSRange(line.startIndex..., in: line)
        return pattern.stringByReplacingMatches(in: line, range: range, withTemplate: replacement)
    }

    private enum Mark: CaseIterable {
        case bold, italic, strike

        var token: String {
            switch self {
            case .bold: "**"
            case .italic: "_"
            case .strike: "~"
            }
        }
    }

    private static func markdownLine(_ text: NSAttributedString, range: NSRange) -> String {
        guard range.length > 0 else { return "" }
        let ns = text.string as NSString

        // Merge neighboring runs with the same formatting, so markers never pile up ("****").
        var segments: [(text: String, marks: Set<Mark>, link: String?)] = []
        text.enumerateAttributes(in: range) { attrs, run, _ in
            let (bold, italic) = traits(of: attrs[.font])
            var marks: Set<Mark> = []
            if bold { marks.insert(.bold) }
            if italic { marks.insert(.italic) }
            if isStruck(attrs[.strikethroughStyle]) { marks.insert(.strike) }
            let link = linkURL(attrs[.link])
            let piece = ns.substring(with: run)
            if let last = segments.last, last.marks == marks, last.link == link {
                segments[segments.count - 1].text += piece
            } else {
                segments.append((piece, marks, link))
            }
        }

        var out = ""
        var open: [Mark] = [] // innermost last

        // Markdown markers must hug text: "**bold** " parses, "**bold **" doesn't.
        func close(keeping keep: Set<Mark>) {
            guard let first = open.firstIndex(where: { !keep.contains($0) }) else { return }
            let tokens = open[first...].reversed().map(\.token).joined()
            open.removeSubrange(first...)
            let trailing = out.reversed().prefix(while: \.isWhitespace).count
            out.insert(contentsOf: tokens, at: out.index(out.endIndex, offsetBy: -trailing))
        }

        for segment in segments {
            let core = segment.text.trimmingCharacters(in: .whitespaces)
            // Spaces between two styled pieces keep the current style open.
            guard !core.isEmpty else { out += segment.text; continue }
            let lead = String(segment.text.prefix(while: \.isWhitespace))
            let trail = String(segment.text.reversed().prefix(while: \.isWhitespace).reversed())

            if let url = segment.link {
                close(keeping: [])
                out += lead
                if core == url {
                    out += core // Slack links bare URLs by itself.
                } else {
                    var label = core.replacingOccurrences(of: "]", with: "\\]")
                    for mark in Mark.allCases.reversed() where segment.marks.contains(mark) {
                        label = mark.token + label + mark.token
                    }
                    let target = url.replacingOccurrences(of: " ", with: "%20")
                        .replacingOccurrences(of: "(", with: "%28")
                        .replacingOccurrences(of: ")", with: "%29")
                    out += "[\(label)](\(target))"
                }
                out += trail
            } else {
                close(keeping: segment.marks)
                out += lead
                for mark in Mark.allCases where segment.marks.contains(mark) && !open.contains(mark) {
                    out += mark.token
                    open.append(mark)
                }
                out += core + trail
            }
        }
        close(keeping: [])
        return out
    }

    /// Ranges of each line, without the line break. "\r\n" counts as one break.
    private static func lineRanges(in ns: NSString) -> [NSRange] {
        var ranges: [NSRange] = []
        var lineStart = 0
        var i = 0
        while i < ns.length {
            let c = ns.character(at: i)
            if c == 10 || c == 13 || c == 0x2028 || c == 0x2029 {
                ranges.append(NSRange(location: lineStart, length: i - lineStart))
                if c == 13, i + 1 < ns.length, ns.character(at: i + 1) == 10 { i += 1 }
                lineStart = i + 1
            }
            i += 1
        }
        ranges.append(NSRange(location: lineStart, length: ns.length - lineStart))
        return ranges
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "\t", with: "&nbsp;&nbsp;&nbsp;&nbsp;")
            .replacingOccurrences(of: "  ", with: " &nbsp;")
    }
}
