import AppKit
import SwiftUI

/// Plays a theme's animations: a new note's opening while its window is still transparent,
/// one note's closing after its window is gone, or every note's on Delete All. Each is a
/// see-through, click-through window over the whole screen, showing the theme's overlay
/// until it's done.
@MainActor
enum ThemeAnimator {
    /// Overlay windows still playing (kept alive until they finish).
    private static var playing: Set<NSWindow> = []

    /// Plays the opening for `window` (already where it will stay, and transparent), from the
    /// screen corner new notes come from. `finished` runs on the last frame; the overlay
    /// stays a moment longer so the window can draw the same picture underneath first.
    static func playOpening(_ theme: AnyNoteTheme, for window: NSWindow, seed: UInt64,
                            finished: @escaping () -> Void) {
        guard let opening = theme.opening, let screen = window.screen ?? NSScreen.main else {
            finished()
            return
        }
        let corner = AppSettings.shared.newNoteCorner
        let note = OpeningNote(frame: noteFrame(of: window, on: screen),
                               corner: corner == .off ? .bottomLeft : corner)
        present(on: screen, duration: opening.duration, lingering: 0.12,
                sound: sound(for: opening, noteCount: 1), finished: finished) { progress in
            theme.openingOverlay(progress: progress, note: note).environment(\.noteSeed, seed)
        }
    }

    /// The window frame in a screen overlay's coordinates.
    /// AppKit's screen coordinates start bottom-left; the overlay's SwiftUI ones top-left.
    private static func noteFrame(of window: NSWindow, on screen: NSScreen) -> CGRect {
        let screenFrame = screen.frame
        let windowFrame = window.frame
        return CGRect(x: windowFrame.minX - screenFrame.minX,
                      y: screenFrame.maxY - windowFrame.maxY,
                      width: windowFrame.width,
                      height: windowFrame.height)
    }

    /// Starts the closing animation from where `window` is now. `content` (the text area) is
    /// captured so what was written goes with the note.
    static func playClosing(_ theme: AnyNoteTheme, from window: NSWindow, seed: UInt64, content: NSView?) {
        guard let closing = theme.closing, let screen = window.screen ?? NSScreen.main else { return }
        let sound = sound(for: closing, noteCount: 1)
        let windowFrame = window.frame
        var note = ClosingNote(frame: noteFrame(of: window, on: screen), content: nil, contentFrame: .zero,
                               contentScale: window.backingScaleFactor)
        if let content, let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
            content.cacheDisplay(in: content.bounds, to: rep)
            let inWindow = content.convert(content.bounds, to: nil)
            note.content = rep.cgImage
            note.contentFrame = CGRect(x: inWindow.minX,
                                       y: windowFrame.height - inWindow.maxY,
                                       width: inWindow.width, height: inWindow.height)
        }

        present(on: screen, duration: closing.duration, sound: sound) { progress in
            theme.closingOverlay(progress: progress, note: note).environment(\.noteSeed, seed)
        }
    }

    /// Plays the theme's delete-all animation for `notes` (the most recently edited first;
    /// only the first five are shown) on the screen with the mouse, drawing what's written
    /// on each, whether or not its window is open.
    static func playDeleteAll(_ theme: AnyNoteTheme, notes: [Note], fonts: RichText.Fonts) {
        guard let animation = theme.deleteAll, !notes.isEmpty else { return }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
                ?? NSScreen.main else { return }
        let sound = sound(for: animation, noteCount: min(notes.count, 5))
        let scale = screen.backingScaleFactor
        // The size a new note opens at.
        let size = CGSize(width: 560, height: 440)
        let shown = notes.prefix(5).map { note -> ClosingNote in
            let (image, frame) = writing(of: note, on: size, theme: theme, fonts: fonts, scale: scale)
            return ClosingNote(frame: CGRect(origin: .zero, size: size), content: image,
                               contentFrame: frame, contentScale: scale, seed: note.id.seed)
        }
        present(on: screen, duration: animation.duration, sound: sound) { progress in
            theme.deleteAllOverlay(progress: progress, notes: shown)
        }
    }

    /// A fresh sound for one play of `animation`, or `nil` if it has none or sounds are off.
    static func sound(for animation: OpeningAnimation, noteCount: Int) -> ThemeSound? {
        guard ThemeStore.shared.soundsEnabled, let make = animation.sound else { return nil }
        return ThemeSound { make(noteCount) }
    }

    /// What's written on `note`, drawn about where its window shows it on a note of `size`:
    /// below the toolbar, inside the editor's insets, in the theme's fonts and colors.
    private static func writing(of note: Note, on size: CGSize, theme: AnyNoteTheme,
                                fonts: RichText.Fonts, scale: CGFloat) -> (CGImage?, CGRect) {
        let frame = CGRect(x: 0, y: 38, width: size.width, height: size.height - 38)
        guard !note.isEmpty, let saved = NSAttributedString(rtf: note.rtf, documentAttributes: nil),
              let context = CGContext(data: nil, width: Int(frame.width * scale), height: Int(frame.height * scale),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return (nil, frame) }
        let text = RichText.restyle(RichText.normalize(saved), with: fonts)
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { link, range, _ in
            guard link != nil else { return }
            text.addAttributes([.foregroundColor: theme.editor.linkColor,
                                .underlineStyle: NSUnderlineStyle.single.rawValue], range: range)
        }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: 0, y: frame.height)
        context.scaleBy(x: 1, y: -1)
        let appearance: NSAppearance? = switch theme.colorScheme {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        default: NSApp.effectiveAppearance
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        (appearance ?? NSApp.effectiveAppearance).performAsCurrentDrawingAppearance {
            let inset = EditorStyle.textInset
            text.draw(with: CGRect(origin: .zero, size: frame.size).insetBy(dx: inset.width, dy: inset.height),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        NSGraphicsContext.restoreGraphicsState()
        return (context.makeImage(), frame)
    }

    /// A see-through, click-through window over all of `screen`, showing `frame(progress)`
    /// as progress goes 0 → 1 over `duration`, with `sound` starting along. Then `finished` runs, and the window goes
    /// `lingering` seconds later.
    private static func present<Frame: View>(on screen: NSScreen, duration: TimeInterval,
                                             lingering: TimeInterval = 0, sound: ThemeSound? = nil,
                                             finished: (() -> Void)? = nil,
                                             frame: @escaping (Double) -> Frame) {
        let screenFrame = screen.frame
        let overlay = NSWindow(contentRect: screenFrame, styleMask: .borderless, backing: .buffered, defer: false)
        overlay.isOpaque = false
        overlay.backgroundColor = .clear
        overlay.hasShadow = false
        overlay.ignoresMouseEvents = true
        overlay.isReleasedWhenClosed = false
        // Above note windows, which may float (Keep Notes on Top).
        overlay.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        overlay.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        overlay.animationBehavior = .none
        overlay.contentView = NSHostingView(rootView: OverlayHost(duration: duration, sound: sound, frame: frame) { [weak overlay] in
            finished?()
            DispatchQueue.main.asyncAfter(deadline: .now() + lingering) {
                guard let overlay else { return }
                overlay.orderOut(nil)
                playing.remove(overlay)
            }
        })
        overlay.setFrame(screenFrame, display: false)
        playing.insert(overlay)
        overlay.orderFrontRegardless()
        overlay.displayIfNeeded()
    }
}

private struct OverlayHost<Frame: View>: View {
    let duration: TimeInterval
    let sound: ThemeSound?
    let frame: (Double) -> Frame
    let finished: () -> Void

    @State private var progress = 0.0

    var body: some View {
        ProgressDriven(progress: progress) { frame($0) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
            .onAppear {
                sound?.play()
                withAnimation(.linear(duration: duration)) {
                    progress = 1
                } completion: {
                    finished()
                }
            }
    }
}
