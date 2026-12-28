import AppKit
import SwiftUI

/// Where a note opened from the corner napkin should land (AppKit screen coordinates, the
/// whole window). `NoteWindow` places its window when it attaches; the window then stays
/// invisible until the napkin has landed.
@MainActor
enum NoteWindowPlacement {
    private static var pending: [UUID: (frame: NSRect, attached: (NSWindow) -> Void)] = [:]

    /// `attached` runs once the note's window exists, in place and invisible (`alphaValue` 0).
    static func set(_ frame: NSRect, for id: UUID, attached: @escaping (NSWindow) -> Void) {
        pending[id] = (frame, attached)
    }

    static func place(_ window: NSWindow, for id: UUID) {
        guard let (frame, attached) = pending.removeValue(forKey: id) else { return }
        window.animationBehavior = .none
        window.alphaValue = 0
        window.setFrame(frame, display: false)
        attached(window)
    }
}

/// New Note from a screen corner: when the pointer reaches the corner picked in Settings, a
/// napkin peeks out with a plus pressed into it. Click it and it slides out flat into a new
/// note next to the corner; swipe it away with two fingers and it stays away (the corner is
/// clickable) until the pointer leaves the corner. It's the new note's
/// own napkin (its seed is picked up front), so the window that replaces it looks the same.
@MainActor
final class CornerNapkin {
    static let shared = CornerNapkin()

    /// The square in the corner where the peeking napkin shows (and takes clicks).
    private static let peekSize: CGFloat = 190
    /// How close to the corner (points, straight-line) the pointer must come to bring the
    /// napkin out: about an inch, so there's no need to push all the way into the corner.
    /// Smaller than `peekSize`, so the napkin stays out while the pointer is in range.
    private static let reach: CGFloat = 70

    private let model = NapkinModel()
    private var peekPanel: NSPanel?
    private var overlay: NSWindow?
    /// Watches the pointer over other apps. `nil` while a menu of ours is open.
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var leaveTimer: Timer?
    private var busy = false
    /// Swiped away: the napkin stays put until the pointer has left `swipedArea`, so whatever
    /// is in the corner can be clicked as usual.
    private var swipedArea: NSRect?

    func start() {
        guard localMonitor == nil else { return }
        // Pointer moves over other apps (global) and over our own windows (local). Watching
        // the pointer needs no permission, and nothing runs while it's still.
        watchOtherApps()
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { event in
            MainActor.assumeIsolated { CornerNapkin.shared.pointerMoved() }
            return event
        }

        // On macOS 27 a global mouse-moved monitor swallows most of the moves meant for our
        // own menu bar menu while it's open, so its highlight lagged and skipped rows.
        let center = NotificationCenter.default
        center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { CornerNapkin.shared.ignoreOtherApps() }
        }
        center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { CornerNapkin.shared.watchOtherApps() }
        }
    }

    private func watchOtherApps() {
        guard globalMonitor == nil else { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { _ in
            MainActor.assumeIsolated { CornerNapkin.shared.pointerMoved() }
        }
    }

    private func ignoreOtherApps() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        globalMonitor = nil
    }

    // MARK: Peeking

    private func pointerMoved() {
        if let area = swipedArea {
            guard !NSMouseInRect(NSEvent.mouseLocation, area, false) else { return }
            swipedArea = nil // left the corner; the next visit brings the napkin back
        }
        guard !busy, peekPanel == nil, NSEvent.pressedMouseButtons == 0 else { return }
        let corner = AppSettings.shared.newNoteCorner
        guard corner != .off else { return }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) else { return }
        let point = Self.cornerPoint(of: screen.frame, corner)
        guard hypot(mouse.x - point.x, mouse.y - point.y) <= Self.reach else { return }
        showPeek(on: screen, corner: corner)
    }

    private func showPeek(on screen: NSScreen, corner: NoteCorner) {
        let theme = ThemeStore.shared.current
        model.theme = theme
        model.seedID = UUID()
        model.corner = corner
        model.screen = screen.frame
        model.stage = .hidden
        model.hovering = false

        let size = Self.peekSize
        let origin = NSPoint(x: corner.isLeft ? screen.frame.minX : screen.frame.maxX - size,
                             y: corner.isBottom ? screen.frame.minY : screen.frame.maxY - size)
        let panel = NSPanel(contentRect: NSRect(origin: origin, size: CGSize(width: size, height: size)),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        let host = PeekHostView(model: model, panelFrame: panel.frame)
        host.onPress = { [weak self] event in self?.track(from: event) }
        host.onSwipe = { [weak self] motion in self?.swipeAway(motion) }
        host.onHover = { [weak self] inside in
            withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { self?.model.hovering = inside }
        }
        panel.contentView = host
        panel.orderFrontRegardless()
        peekPanel = panel

        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.72)) { self.model.stage = .peeking }
        }
        // Slide back in once the pointer has wandered off.
        leaveTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated { CornerNapkin.shared.checkLeave() }
        }
    }

    private var awaySince: Date?

    private func checkLeave() {
        guard let panel = peekPanel, !busy else { return }
        let inside = NSMouseInRect(NSEvent.mouseLocation, panel.frame.insetBy(dx: -12, dy: -12), false)
        if inside { awaySince = nil; return }
        let since = awaySince ?? Date()
        awaySince = since
        if Date().timeIntervalSince(since) > 0.35 { hidePeek() }
    }

    private func hidePeek() {
        leaveTimer?.invalidate()
        leaveTimer = nil
        awaySince = nil
        guard let panel = peekPanel else { return }
        withAnimation(.easeIn(duration: 0.2)) { model.stage = .hidden }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
            panel.orderOut(nil)
            if self?.peekPanel === panel { self?.peekPanel = nil }
        }
    }

    /// A two-finger swipe on the peeking napkin sends it off the way the fingers moved
    /// (`motion`, +y down) and keeps it away until the pointer leaves the corner.
    private func swipeAway(_ motion: CGVector) {
        guard let panel = peekPanel, !busy else { return }
        leaveTimer?.invalidate()
        leaveTimer = nil
        awaySince = nil
        swipedArea = panel.frame.insetBy(dx: -12, dy: -12)
        peekPanel = nil
        let length = max(hypot(motion.dx, motion.dy), 1)
        withAnimation(.easeIn(duration: 0.18)) {
            model.swipe = CGSize(width: motion.dx / length * 360, height: motion.dy / length * 360)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            panel.orderOut(nil)
            self?.model.swipe = .zero
        }
    }

    // MARK: Click out

    /// Follows a press on the peeking napkin: released on it, the napkin slides out flat into
    /// a note next to the corner; released elsewhere, nothing happens (like any button).
    private func track(from down: NSEvent) {
        guard let panel = peekPanel else { return }
        busy = true
        // Made during the press, so it's ready on release. Like all sounds it's part of the
        // theme's animations, though the corner napkin slides out without them too.
        let themes = ThemeStore.shared
        let sound = themes.playsAnimations
            ? model.theme.opening.flatMap { ThemeAnimator.sound(for: $0, noteCount: 1) } : nil
        while let event = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture,
                                          inMode: .eventTracking, dequeue: true), event.type != .leftMouseUp {}
        guard NSMouseInRect(NSEvent.mouseLocation, panel.frame, false) else {
            busy = false
            return
        }
        leaveTimer?.invalidate()
        leaveTimer = nil
        showOverlay(pose: model.pose(stage: model.stage, hovering: model.hovering))
        panel.orderOut(nil)
        peekPanel = nil
        settle(at: model.restingCenter(), sound: sound)
    }

    /// A see-through, click-through window over the whole screen that draws the napkin while
    /// it slides out.
    private func showOverlay(pose: NapkinModel.Pose) {
        model.overlayPose = pose
        model.landing = nil
        model.flatten = false
        model.out = false
        let window = NSWindow(contentRect: model.screen, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: OverlayNapkin(model: model))
        window.setFrame(model.screen, display: false)
        window.orderFrontRegardless()
        window.displayIfNeeded()
        overlay = window
    }

    /// Opens the new note's window, invisible, where the napkin will land, slides the napkin
    /// there, then swaps the two. The window comes first because making it holds up the main
    /// thread: before the slide that's too short to notice, during it the napkin would
    /// stutter, and after it the note's buttons would show up late.
    private func settle(at center: CGPoint, sound: ThemeSound?) {
        let napkin = model.napkinSize
        // Window frame in AppKit screen coordinates.
        let frame = NSRect(x: model.screen.minX + center.x - napkin.width / 2,
                           y: model.screen.maxY - center.y - napkin.height / 2,
                           width: NoteWindows.size.width, height: NoteWindows.size.height)
        let id = model.seedID
        var started = false
        func slide(to window: NSWindow?) {
            guard !started else { return }
            started = true
            sound?.play()
            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                model.flatten = true
                model.out = true
                model.landing = center
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) { [weak self] in
                self?.land(on: window)
            }
        }
        NoteWindowPlacement.set(frame.integral, for: id) { window in
            // Once the window has been laid out and drawn.
            DispatchQueue.main.async { DispatchQueue.main.async { slide(to: window) } }
            // Whatever happens to the slide, never leave a note invisible.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { window.alphaValue = 1 }
        }
        _ = NoteStore.shared.create(id: id, animated: false)
        NoteWindows.open(id)
        // In case the window doesn't come.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { slide(to: nil) }
    }

    /// Shows the note's window under the drawn napkin and fades the napkin away. They look
    /// the same except for the note's buttons, so those are all that seems to fade in.
    private func land(on window: NSWindow?) {
        window?.alphaValue = 1
        guard let overlay else { busy = false; return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            overlay.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated {
                overlay.orderOut(nil)
                self.overlay = nil
                self.busy = false
            }
        }
    }

    static func cornerPoint(of frame: NSRect, _ corner: NoteCorner) -> NSPoint {
        NSPoint(x: corner.isLeft ? frame.minX : frame.maxX - 1, y: corner.isBottom ? frame.minY : frame.maxY - 1)
    }
}

// MARK: - State

/// What the peeking and outgoing napkin looks like, in the coordinates of a window covering
/// the screen (top-left origin, points).
@MainActor
@Observable
final class NapkinModel {
    enum Stage { case hidden, peeking }

    struct Pose {
        var center: CGPoint
        var angle: Double // degrees, clockwise
    }

    var theme = ThemeStore.shared.current
    var seedID = UUID()
    var corner = NoteCorner.bottomLeft
    var screen = NSRect.zero
    var stage = Stage.hidden
    var hovering = false
    /// How far a swipe has sent the peeking napkin.
    var swipe = CGSize.zero

    // Overlay (after a click).
    var overlayPose = Pose(center: .zero, angle: 0)
    /// Where the napkin is headed (its center); `nil` while it's still where it peeked.
    var landing: CGPoint?
    var flatten = false
    var out = false

    var napkinSize: CGSize {
        NoteWindows.size
    }

    /// Inward directions from the corner: +x to the right, +y down.
    private var inward: (x: Double, y: Double) { (corner.isLeft ? 1 : -1, corner.isBottom ? -1 : 1) }

    /// The napkin tilted in from the corner: its own corner `depth` points (diagonally) in.
    func pose(stage: Stage, hovering: Bool) -> Pose {
        let depth: Double = switch stage {
        case .hidden: -24
        case .peeking: hovering ? 104 : 86
        }
        let (sx, sy) = inward
        let corner = CGPoint(x: sx > 0 ? 0 : screen.width, y: sy > 0 ? 0 : screen.height)
        let tip = CGPoint(x: corner.x + sx * depth, y: corner.y + sy * depth)
        let angle = 9 * sx * sy
        // The napkin's corner that points inward, from its center, turned by `angle`.
        let local = CGPoint(x: sx * napkinSize.width / 2, y: sy * napkinSize.height / 2)
        let r = angle * .pi / 180
        let turned = CGPoint(x: local.x * cos(r) - local.y * sin(r), y: local.x * sin(r) + local.y * cos(r))
        return Pose(center: CGPoint(x: tip.x - turned.x, y: tip.y - turned.y), angle: angle)
    }

    /// Where a clicked napkin comes to rest: flat, next to its corner, inside the usable area.
    func restingCenter() -> CGPoint {
        let (sx, sy) = inward
        let visible = NSScreen.screens.first { $0.frame == screen }?.visibleFrame ?? screen
        // Usable area in overlay coordinates.
        let area = CGRect(x: visible.minX - screen.minX, y: screen.maxY - visible.maxY,
                          width: visible.width, height: visible.height)
        let pad: CGFloat = 36
        let x = sx > 0 ? area.minX + pad + napkinSize.width / 2 : area.maxX - pad - napkinSize.width / 2
        let y = sy > 0 ? area.minY + pad + napkinSize.height / 2 : area.maxY - pad - napkinSize.height / 2
        return CGPoint(x: x, y: y)
    }
}

// MARK: - Views

/// The napkin itself in the current theme, with the plus pressed into it near the corner that
/// points out of the screen corner.
private struct NapkinPiece: View {
    let model: NapkinModel
    var plusOpacity: Double

    var body: some View {
        let theme = model.theme
        let size = model.napkinSize
        ZStack {
            if !theme.isPaper {
                // Themes without their own shape: the window's background, rounded like a window.
                RoundedRectangle(cornerRadius: WindowChrome.cornerRadius, style: .continuous).fill(theme.windowBackground)
            }
            theme.decoration()
                .environment(\.noteSeed, model.seedID.seed)
            ImprintedPlus()
                .opacity(plusOpacity)
                .position(plusPoint(in: size))
        }
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, theme.colorScheme ?? .light)
    }

    private func plusPoint(in size: CGSize) -> CGPoint {
        let inset: CGFloat = 52 // past the ribbed border, on smooth paper
        let corner = model.corner
        // The napkin's corner that points into the screen is opposite to the screen corner.
        return CGPoint(x: corner.isLeft ? size.width - inset : inset,
                       y: corner.isBottom ? inset : size.height - inset)
    }
}

/// A plus pressed into the paper: a soft shadow on its upper-left side and a light edge on
/// its lower-right, like an embossing pressed in from the front.
private struct ImprintedPlus: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let glyph = Image(systemName: "plus").font(.system(size: 22, weight: .regular))
        ZStack {
            glyph.foregroundStyle(Color.white.opacity(scheme == .dark ? 0.12 : 0.9)).offset(x: 0.7, y: 0.9)
            glyph.foregroundStyle(Color.black.opacity(scheme == .dark ? 0.5 : 0.2)).offset(x: -0.5, y: -0.6)
            glyph.foregroundStyle(Color.black.opacity(scheme == .dark ? 0.25 : 0.07))
        }
        .accessibilityLabel("New note")
    }
}

/// The peeking napkin, drawn inside the small corner panel.
private struct PeekNapkin: View {
    let model: NapkinModel
    /// The panel's frame in AppKit screen coordinates.
    let panelFrame: NSRect

    var body: some View {
        let pose = model.pose(stage: model.stage, hovering: model.hovering)
        // From overlay (screen) coordinates to the panel's own.
        let offset = CGPoint(x: panelFrame.minX - model.screen.minX, y: model.screen.maxY - panelFrame.maxY)
        NapkinPiece(model: model, plusOpacity: 1)
            .rotationEffect(.degrees(pose.angle))
            .position(x: pose.center.x - offset.x, y: pose.center.y - offset.y)
            .offset(model.swipe)
            .frame(width: panelFrame.width, height: panelFrame.height)
    }
}

/// The napkin on its way out: from where it peeked, flat, to where it lands.
private struct OverlayNapkin: View {
    let model: NapkinModel

    var body: some View {
        let start = model.overlayPose
        NapkinPiece(model: model, plusOpacity: model.out ? 0 : 1)
            .rotationEffect(.degrees(model.flatten ? 0 : start.angle))
            .position(model.landing ?? start.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
    }
}

/// The corner panel's content: draws the peeking napkin and turns presses and hovering on it
/// into calls (the panel never takes focus from the app in front).
private final class PeekHostView: NSView {
    var onPress: ((NSEvent) -> Void)?
    var onHover: ((Bool) -> Void)?
    /// A two-finger swipe, as finger motion (+y down).
    var onSwipe: ((CGVector) -> Void)?
    private var swipe = CGVector.zero

    init(model: NapkinModel, panelFrame: NSRect) {
        super.init(frame: NSRect(origin: .zero, size: panelFrame.size))
        let host = NSHostingView(rootView: PeekNapkin(model: model, panelFrame: panelFrame))
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // Clicks go to this view, not the drawing inside it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { onPress?(event) }

    /// Two fingers on a trackpad (or a Magic Mouse) only: a wheel's line-by-line scrolling
    /// isn't a swipe.
    override func scrollWheel(with event: NSEvent) {
        guard event.hasPreciseScrollingDeltas else { return }
        if event.phase == .began { swipe = .zero }
        // With natural scrolling the deltas follow the fingers; otherwise they're reversed.
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        swipe.dx += event.scrollingDeltaX * sign
        swipe.dy += event.scrollingDeltaY * sign
        if hypot(swipe.dx, swipe.dy) > 28 {
            onSwipe?(swipe)
            swipe = .zero
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}
