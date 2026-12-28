import AppKit
import SwiftUI

/// A note's window as far as its theme goes: its shadow, and resizing it from its edges.
@MainActor
final class WindowChrome {
    private(set) weak var window: NSWindow?
    let motion = WindowMotion()
    /// The corners of notes that aren't paper, as macOS rounds its own windows.
    static let cornerRadius: CGFloat = 16

    /// How far in from the window frame a drag resizes the window (0: not at all).
    private var resizeBand: CGFloat = 0
    /// How far outside the frame a press still counts as on the edge, as macOS sends those to
    /// the window too.
    private static let outerBand: CGFloat = 5
    nonisolated(unsafe) private var eventMonitor: Any?
    private var showsResizeCursor = false

    func attach(_ window: NSWindow) {
        self.window = window
    }

    deinit {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
    }

    func applyTheme(_ theme: AnyNoteTheme) {
        window?.hasShadow = !theme.isPaper
        // Its shape comes from what's drawn, so once the new theme is.
        DispatchQueue.main.async { [weak window] in window?.invalidateShadow() }
    }

    // MARK: Edge resizing

    /// Lets a drag that starts within `width` points of the window frame resize the window.
    func setResizeBand(_ width: CGFloat) {
        resizeBand = width
        if width > 0, eventMonitor == nil {
            window?.acceptsMouseMovedEvents = true
            eventMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .mouseMoved, .cursorUpdate]
            ) { [weak self] event in
                // Local monitors run on the main thread, inside the app's event dispatch.
                nonisolated(unsafe) let event = event
                let consumed = MainActor.assumeIsolated { self?.consumes(event) ?? false }
                return consumed ? nil : event
            }
        } else if width == 0 {
            if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
            eventMonitor = nil
            if showsResizeCursor { NSCursor.arrow.set() }
            showsResizeCursor = false
        }
    }

    private struct Edges: OptionSet {
        let rawValue: Int
        static let left = Edges(rawValue: 1), right = Edges(rawValue: 2)
        static let bottom = Edges(rawValue: 4), top = Edges(rawValue: 8)
    }

    /// Returns true when the event was handled here and must not reach the window.
    private func consumes(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, resizeBand > 0 else { return false }
        let edges = resizeEdges(at: event.locationInWindow, in: window)
        switch event.type {
        case .leftMouseDown:
            if edges.isEmpty { return false }
            trackResize(from: event, edges: edges, in: window)
            return true
        default: // mouse moved, cursor update
            if let cursor = cursor(for: edges) {
                cursor.set()
                showsResizeCursor = true
                return event.type == .cursorUpdate
            }
            if showsResizeCursor {
                showsResizeCursor = false
                // Leaving the band without crossing into a view again: put back its cursor.
                let hit = window.contentView?.hitTest(event.locationInWindow)
                (hit is NSTextView ? NSCursor.iBeam : NSCursor.arrow).set()
            }
            return false
        }
    }

    private func resizeEdges(at point: NSPoint, in window: NSWindow) -> Edges {
        let size = window.frame.size
        guard window.styleMask.contains(.resizable),
              NSRect(origin: .zero, size: size).insetBy(dx: -Self.outerBand, dy: -Self.outerBand).contains(point)
        else { return [] }
        // Controls near an edge keep their clicks.
        if window.contentView?.hitTest(point) is NSControl { return [] }
        let band = resizeBand
        let corner = band + 10 // corners are a little easier to grab than straight edges
        var edges: Edges = []
        if point.x < band { edges.insert(.left) }
        if point.x > size.width - band { edges.insert(.right) }
        if point.y < band { edges.insert(.bottom) }
        if point.y > size.height - band { edges.insert(.top) }
        if !edges.intersection([.left, .right]).isEmpty {
            if point.y < corner { edges.insert(.bottom) }
            if point.y > size.height - corner { edges.insert(.top) }
        }
        if !edges.intersection([.top, .bottom]).isEmpty {
            if point.x < corner { edges.insert(.left) }
            if point.x > size.width - corner { edges.insert(.right) }
        }
        return edges
    }

    private func cursor(for edges: Edges) -> NSCursor? {
        let position: NSCursor.FrameResizePosition
        switch edges {
        case [.top, .left]: position = .topLeft
        case [.top, .right]: position = .topRight
        case [.bottom, .left]: position = .bottomLeft
        case [.bottom, .right]: position = .bottomRight
        case .top: position = .top
        case .bottom: position = .bottom
        case .left: position = .left
        case .right: position = .right
        default: return nil
        }
        return NSCursor.frameResize(position: position, directions: .all)
    }

    /// Resizes the window while the mouse is held down, moving only the grabbed edges.
    private func trackResize(from event: NSEvent, edges: Edges, in window: NSWindow) {
        motion.begin(in: window, resizing: true)
        let start = NSEvent.mouseLocation
        let startFrame = window.frame
        let contentMin = window.frameRect(forContentRect: NSRect(origin: .zero, size: window.contentMinSize)).size
        let minSize = NSSize(width: max(window.minSize.width, contentMin.width),
                             height: max(window.minSize.height, contentMin.height))
        let maxSize = window.maxSize
        cursor(for: edges)?.set()
        showsResizeCursor = true

        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]),
              next.type == .leftMouseDragged {
            // Every step redraws the note, so skip to the latest one if they pile up.
            if window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantPast,
                                inMode: .eventTracking, dequeue: false)?.type == .leftMouseDragged { continue }
            let mouse = NSEvent.mouseLocation
            let dx = mouse.x - start.x, dy = mouse.y - start.y
            var frame = startFrame
            if edges.contains(.right) {
                frame.size.width = (startFrame.width + dx).clamped(minSize.width, maxSize.width)
            } else if edges.contains(.left) {
                frame.size.width = (startFrame.width - dx).clamped(minSize.width, maxSize.width)
                frame.origin.x = startFrame.maxX - frame.width
            }
            if edges.contains(.top) {
                frame.size.height = (startFrame.height + dy).clamped(minSize.height, maxSize.height)
            } else if edges.contains(.bottom) {
                frame.size.height = (startFrame.height - dy).clamped(minSize.height, maxSize.height)
                frame.origin.y = startFrame.maxY - frame.height
            }
            window.setFrame(frame, display: true)
        }
    }

}

private extension CGFloat {
    func clamped(_ low: CGFloat, _ high: CGFloat) -> CGFloat { Swift.min(Swift.max(self, low), high) }
}

/// Calls `onAttach` as soon as the view is placed in its window, before it's shown.
struct WindowAccessor: NSViewRepresentable {
    let onAttach: (NSWindow) -> Void

    func makeNSView(context: Context) -> AccessorView {
        let view = AccessorView()
        view.onAttach = onAttach
        return view
    }

    func updateNSView(_ nsView: AccessorView, context: Context) {}

    final class AccessorView: NSView {
        var onAttach: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onAttach?(window) }
        }
    }
}
