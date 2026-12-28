import AppKit
import SwiftUI

/// What a title bar would be: the window buttons, then `content` (a note's toolbar). Dragging
/// it anywhere else moves the window. It has an AppKit view of its own (`BarHost`), so
/// `WindowMotion` can draw it on the moving paper.
struct TopBar<Content: View>: View {
    static var height: CGFloat { 52 }

    let chrome: WindowChrome
    var canZoom = true
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        BarHost(motion: chrome.motion, content: AnyView(bar))
            .frame(height: Self.height)
    }

    private var bar: some View {
        HStack(spacing: 0) {
            WindowButtons(chrome: chrome, canZoom: canZoom)
                .padding(.leading, 19)
            content
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WindowDragArea(chrome: chrome))
        .environment(\.colorScheme, colorScheme)
    }
}

private struct BarHost: NSViewRepresentable {
    let motion: WindowMotion
    let content: AnyView

    func makeNSView(context: Context) -> NSHostingView<AnyView> {
        let view = NSHostingView(rootView: content)
        view.sizingOptions = []
        motion.topBar = view
        return view
    }

    func updateNSView(_ view: NSHostingView<AnyView>, context: Context) { view.rootView = content }
}

/// Close, minimize and zoom, drawn like macOS's. The real ones only work in a title bar: their
/// signs, shown while the pointer is over them, never appear outside of one.
private struct WindowButtons: View {
    let chrome: WindowChrome
    let canZoom: Bool
    @Environment(\.appearsActive) private var active
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 9) {
            button("Close", "xmark", Color(red: 1, green: 0.37, blue: 0.34)) { $0.performClose(nil) }
            button("Minimize", "minus", Color(red: 1, green: 0.74, blue: 0.18)) { $0.performMiniaturize(nil) }
            button("Zoom", "plus", Color(red: 0.16, green: 0.78, blue: 0.25), enabled: canZoom) { $0.zoom(nil) }
        }
        .background(PointerTracker(inside: $hovering, whenInactive: true))
    }

    private func button(_ name: String, _ sign: String, _ color: Color, enabled: Bool = true,
                        action: @escaping (NSWindow) -> Void) -> some View {
        Button {
            if let window = chrome.window { action(window) }
        } label: {
            Image(systemName: sign)
                .font(.system(size: 8, weight: .heavy))
                .foregroundStyle(.black.opacity(hovering && enabled ? 0.55 : 0))
                .frame(width: 14, height: 14)
        }
        .buttonStyle(WindowButtonStyle(color: enabled && (active || hovering) ? color : nil))
        .disabled(!enabled)
        .accessibilityLabel(name)
    }
}

private struct WindowButtonStyle: ButtonStyle {
    /// `nil` is the gray of a window that isn't in use.
    let color: Color?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                Circle()
                    .fill(color ?? Color.primary.opacity(0.16))
                    .overlay { Circle().fill(.black.opacity(configuration.isPressed ? 0.2 : 0)) }
                    .overlay { Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5) }
            }
            .contentShape(Circle())
    }
}

/// Moves the window when dragged, like a title bar; a double-click does what's picked for
/// title bars in System Settings.
private struct WindowDragArea: NSViewRepresentable {
    let chrome: WindowChrome

    func makeNSView(context: Context) -> DragView {
        let view = DragView()
        view.chrome = chrome
        return view
    }

    func updateNSView(_ view: DragView, context: Context) {}

    final class DragView: NSView {
        weak var chrome: WindowChrome?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "None": break
                case "Minimize": window.performMiniaturize(nil)
                default: if window.styleMask.contains(.resizable) { window.zoom(nil) }
                }
                return
            }
            chrome?.motion.begin(in: window, resizing: false)
            window.performDrag(with: event)
        }
    }
}

/// Takes presses that miss the buttons in front of it, which would otherwise reach the bar
/// and move the window.
struct PressBlocker: NSViewRepresentable {
    func makeNSView(context: Context) -> BlockingView { BlockingView() }
    func updateNSView(_ view: BlockingView, context: Context) {}

    final class BlockingView: NSView {
        override func mouseDown(with event: NSEvent) {}
    }
}

/// Reports whether the pointer is over this view's area, with an AppKit tracking area, only
/// while its window is the focused (key) one unless `whenInactive`. It never takes clicks: hit
/// testing passes straight through it.
struct PointerTracker: NSViewRepresentable {
    @Binding var inside: Bool
    var whenInactive = false

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.activity = whenInactive ? .activeAlways : .activeInKeyWindow
        view.onChange = { inside = $0 }
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.onChange = { inside = $0 }
    }

    final class TrackingView: NSView {
        var onChange: ((Bool) -> Void)?
        var activity: NSTrackingArea.Options = .activeInKeyWindow

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, activity, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }

        override func mouseEntered(with event: NSEvent) { onChange?(true) }
        override func mouseExited(with event: NSEvent) { onChange?(false) }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { onChange?(false) }
        }
    }
}
