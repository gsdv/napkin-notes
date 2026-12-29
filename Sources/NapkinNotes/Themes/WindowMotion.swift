import AppKit
import SwiftUI

/// Coordinates are in points from the top left of the paper. Pull is the
/// displacement of the hand relative to the trailing mass, in screen axes (y down).
struct PaperPull {
    var grip: CGPoint = .zero
    var pull: CGVector = .zero
    var resizing = false
    var tail: CGVector = .zero
    var size = CGSize.zero
    var creaseOrigin = CGPoint.zero
    var field: [SIMD4<Float>] = []
    var settle: CGFloat = 0
    var peel: CGFloat?
    /// Room around the paper in what's drawn (a lifted sticky note).
    var margin: CGFloat = 0
}

/// The hand holds the last tension until release. The hem follows with a delay.
/// Integrate distance, not event counts, so coalesced events don't amplify the bend.
struct PaperInertia {
    private var lag = CGVector.zero
    private var minimumLag: CGFloat = 0
    private(set) var pull = CGVector.zero
    private(set) var tail = CGVector.zero

    private(set) var lifted = false

    // Until the first real displacement, the sheet hangs below the grip.
    // Keep this direction separate from lag so it doesn't resist a new drag.
    mutating func pickUp() {
        lifted = true
        minimumLag = 7
    }

    mutating func advance(by delta: CGVector, seconds: Double, released: Bool) {
        let dt = min(0.1, max(0.001, seconds))
        if delta != .zero || released {
            let decay = exp(-dt / 0.055)
            let gain = (1 - decay) * 0.055 / dt
            lag.dx = lag.dx * decay + delta.dx * gain
            lag.dy = lag.dy * decay + delta.dy * gain
            let length = hypot(lag.dx, lag.dy)
            if length > 80 {
                lag.dx *= 80 / length
                lag.dy *= 80 / length
            }
            if delta != .zero {
                lifted = true
                // Keep a light grip visible without adding artificial momentum
                // that would resist a slow change of direction.
                minimumLag = 7
                if length < 0.001 { lag = delta }
            } else {
                minimumLag *= decay
            }
        }
        let length = hypot(lag.dx, lag.dy)
        let strength = tanh(max(minimumLag, length) / 22)
        let direction = length > 0 ? CGVector(dx: lag.dx / length, dy: lag.dy / length)
                                   : CGVector(dx: 0, dy: -1)
        let response = 1 - exp(-dt / 0.045)
        pull.dx += (direction.dx * strength - pull.dx) * response
        pull.dy += (direction.dy * strength - pull.dy) * response
        let follow = 1 - exp(-dt / 0.060)
        tail.dx += (pull.dx - tail.dx) * follow
        tail.dy += (pull.dy - tail.dy) * follow
    }
}

@MainActor
@Observable
final class WindowMotion: NSObject {
    private(set) var active = false
    @ObservationIgnored private var stickyNote: StickyNoteColor?
    @ObservationIgnored private var pickupTime = 0.0
    @ObservationIgnored private var sheet: TissueSheet?
    @ObservationIgnored private var releaseTime = 0.0
    @ObservationIgnored private var lastMovement = 0.0
    @ObservationIgnored private var creaseOrigin = CGPoint.zero
    @ObservationIgnored weak var surface: NapkinSurface?
    /// Where a held sticky note is drawn, instead of `surface`.
    @ObservationIgnored private var overlay: PeelOverlay?
    @ObservationIgnored private weak var editor: EditorController?
    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var seed: UInt64 = 0
    @ObservationIgnored private var enabled = false
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var resizeObserver: NSObjectProtocol?
    @ObservationIgnored private var previous = CGRect.zero
    @ObservationIgnored private var previousMouse = CGPoint.zero
    @ObservationIgnored private var lastTime = 0.0
    @ObservationIgnored private var inertia = PaperInertia()
    @ObservationIgnored private var grip = CGPoint.zero
    @ObservationIgnored private var resizing = false
    @ObservationIgnored private var released = false
    @ObservationIgnored private var capturedSize = CGSize.zero
    /// The window buttons and toolbar (`TopBar`), and their picture for the moving sheet.
    @ObservationIgnored weak var topBar: NSView?
    @ObservationIgnored private var topBarImage: CGImage?
    @ObservationIgnored private var editorOrigin = CGPoint.zero

    func configure(editor: EditorController, enabled: Bool, seed: UInt64, stickyNote: StickyNoteColor?) {
        if self.stickyNote != stickyNote { stop() }
        self.stickyNote = stickyNote
        self.editor = editor
        self.enabled = enabled
        self.seed = seed
        if !enabled { stop() }
    }

    func begin(in window: NSWindow, resizing: Bool) {
        guard enabled, let surface, NSEvent.pressedMouseButtons & 1 != 0 else { return }
        // willMove can arrive after a stationary press has already lifted the sheet.
        if link != nil {
            if !released && !resizing && !self.resizing && self.window === window { return }
            stop()
        }
        if stickyNote != nil {
            guard !resizing else { return }
        } else {
            creaseOrigin = NapkinPaper.creaseOrigin(seed: seed)
            guard surface.prepareCreases(seed: seed) else { return }
        }
        self.window = window
        if let view = editor?.textView?.enclosingScrollView {
            let rect = view.convert(view.bounds, to: nil)
            editorOrigin = CGPoint(x: rect.minX, y: window.frame.height - rect.maxY)
        }
        topBarImage = topBar.flatMap(Self.picture)
        previous = window.frame
        previousMouse = NSEvent.mouseLocation
        let point = window.mouseLocationOutsideOfEventStream
        grip = CGPoint(x: point.x, y: previous.height - point.y)
        self.resizing = resizing
        released = false
        // Upload once at pickup, before the display link starts. The first moving
        // frame then has the same work to do as all the subsequent ones.
        lastTime = CACurrentMediaTime()
        pickupTime = lastTime
        lastMovement = lastTime
        if !resizing && stickyNote == nil { inertia.pickUp() }
        if stickyNote != nil { overlay = PeelOverlay(over: window, gpu: surface.gpu) }
        if let image = snapshot(size: previous.size, scale: window.backingScaleFactor),
           (overlay?.surface ?? surface).load(image) {
            capturedSize = previous.size
        }
        let link = window.displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
        if resizing {
            resizeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification, object: window, queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.resized() }
            }
        }
    }

    /// Draws the sheet at the window's new size right away, so both reach the screen
    /// together. Left to the next display refresh, the window showed the old-size sheet for a
    /// frame, and the edge opposite the dragged one shook.
    private func resized() {
        guard link != nil, let window, let surface else { return }
        let frame = window.frame
        surface.holdStill(top: frame.maxY == previous.maxY, left: frame.minX == previous.minX)
        advance()
    }

    @objc private func tick() {
        // A resize has just drawn this refresh's frame.
        if resizing && !released && CACurrentMediaTime() - lastTime < 0.006 { return }
        advance()
    }

    private func advance() {
        guard let window, let surface, window.isVisible else { stop(); return }
        let now = CACurrentMediaTime()
        let frame = window.frame
        var delta = CGVector.zero
        if !released {
            if resizing {
                delta.dx = (frame.minX - previous.minX) + (frame.maxX - previous.maxX)
                delta.dy = (previous.minY - frame.minY) + (previous.maxY - frame.maxY)
                grip.x += frame.maxX - previous.maxX
                grip.y += previous.minY - frame.minY
            } else {
                // Window-server frame notifications can be batched. Sample the hand
                // directly on each display refresh instead.
                let mouse = NSEvent.mouseLocation
                delta = CGVector(dx: mouse.x - previousMouse.x, dy: previousMouse.y - mouse.y)
                previousMouse = mouse
            }
            released = NSEvent.pressedMouseButtons & 1 == 0
            if released { releaseTime = now }
        }
        if stickyNote != nil {
            guard capturedSize == frame.size, let overlay else { stop(); return }
            let pickupDuration = 0.38
            let rise = min(1, ((released ? releaseTime : now) - pickupTime) / pickupDuration)
            let peel = rise - (released ? (now - releaseTime) / 0.34 : 0)
            if peel <= 0 { stop(); return }
            if !released && active && lastTime - pickupTime >= pickupDuration { return }
            lastTime = now
            let pose = PaperPull(grip: grip, size: frame.size, peel: peel, margin: PeelOverlay.margin)
            present(pose, on: overlay.surface, scale: window.backingScaleFactor)
            return
        }
        // Keep polling for release without resubmitting an identical Metal
        // frame after the hem has caught up to the held grip.
        if delta != .zero { lastMovement = now }
        let dt = now - lastTime
        previous = frame
        lastTime = now
        if !released && delta == .zero && (!inertia.lifted || now - lastMovement > 0.65) { return }
        inertia.advance(by: delta, seconds: dt, released: released)
        guard inertia.lifted else {
            if released { stop() }
            return
        }
        if sheet == nil {
            sheet = TissueSheet(grip: grip, size: frame.size,
                                resizing: resizing, seed: seed)
        }
        guard let sheet else { return }
        let settle = released ? min(1, (now - releaseTime) / 0.36) : 0
        // The folds are worked out on another core while this one redraws the note at its new
        // size below; one after the other, they'd take more than a frame.
        let folding = DispatchGroup()
        if !released || settle == 0 {
            let pull = inertia.pull
            nonisolated(unsafe) let sheet = sheet // not touched here until `folding` is done
            DispatchQueue.global(qos: .userInteractive).async(group: folding) {
                sheet.advance(pull: pull, seconds: dt)
            }
        }
        defer { folding.wait() }
        if settle == 1 && hypot(inertia.pull.dx, inertia.pull.dy) < 0.002 &&
            hypot(inertia.tail.dx, inertia.tail.dy) < 0.003 {
            stop()
            return
        }

        let scale = window.backingScaleFactor
        // Each drawable gets its own exact-size sheet. Stretching a previous
        // frame until the next reflow makes every glyph oscillate in size.
        if capturedSize != frame.size {
            window.contentView?.layoutSubtreeIfNeeded()
            guard let image = snapshot(size: frame.size, scale: scale), surface.load(image) else {
                stop()
                return
            }
            capturedSize = frame.size
        }
        folding.wait()
        let anchor = CGPoint(x: min(max(0, grip.x), frame.width),
                             y: min(max(0, grip.y), frame.height))
        let pose = PaperPull(grip: anchor, pull: inertia.pull, resizing: resizing,
                             tail: inertia.tail, size: frame.size,
                             creaseOrigin: creaseOrigin, field: sheet.field, settle: settle)
        present(pose, on: surface, scale: scale)
    }

    private func present(_ pose: PaperPull, on surface: NapkinSurface, scale: CGFloat) {
        if surface.present(pose, scale: scale), !active { active = true }
    }

    private static func picture(of view: NSView) -> CGImage? {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap.cgImage
    }

    private func snapshot(size: CGSize, scale: CGFloat) -> CGImage? {
        guard let view = editor?.textView?.enclosingScrollView, view.window === window,
              let image = Self.picture(of: view) else { return nil }
        // The window and the SwiftUI scroll view can finish resizing on different
        // ticks. The editor inset is constant and the bitmap has its own pixel size.
        let renderer = ImageRenderer(content:
            Group {
                if let stickyNote {
                    StickyNotePaper(color: stickyNote)
                } else {
                    NapkinPaper()
                }
            }
                .environment(\.noteSeed, seed)
                .environment(\.drawsCreases, false)
                .frame(width: size.width, height: size.height)
                .overlay(alignment: .topLeading) {
                    Image(decorative: image, scale: scale)
                        .fixedSize()
                        .offset(x: editorOrigin.x, y: editorOrigin.y)
                }
                .overlay(alignment: .topLeading) {
                    // Everything in it is on the left, so it fits any width.
                    if let topBarImage { Image(decorative: topBarImage, scale: scale).fixedSize() }
                }
                .overlay(alignment: .bottomTrailing) { surface?.button.padding(16) }
                .environment(\.colorScheme, .light))
        renderer.scale = scale
        return renderer.cgImage
    }

    func stop() {
        topBarImage = nil
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        resizeObserver = nil
        link?.invalidate()
        link = nil
        sheet = nil
        surface?.releaseSheet()
        overlay?.remove(later: window?.isVisible == true)
        overlay = nil
        capturedSize = .zero
        inertia = PaperInertia()
        active = false
    }
}

struct PaperMotionEffect: ViewModifier {
    let chrome: WindowChrome
    let editor: EditorController
    let enabled: Bool
    let seed: UInt64
    let stickyNote: StickyNoteColor?
    let button: AnyView

    func body(content: Content) -> some View {
        let motion = chrome.motion
        content
            .opacity(enabled && motion.active ? 0 : 1)
            .background {
                if enabled, let gpu = NapkinGPU.shared {
                    NapkinSurfaceView(motion: motion, button: button, gpu: gpu)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        // A held sticky note is drawn in its overlay; this still has the last
                        // napkin frame from before the theme was switched.
                        .opacity(motion.active && stickyNote == nil ? 1 : 0)
                        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willMoveNotification)) { event in
                            if let window = event.object as? NSWindow, window === chrome.window {
                                motion.begin(in: window, resizing: false)
                            }
                        }
                        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willStartLiveResizeNotification)) { event in
                            if let window = event.object as? NSWindow, window === chrome.window {
                                motion.begin(in: window, resizing: true)
                            }
                        }
                }
            }
            .onChange(of: enabled, initial: true) { _, value in
                motion.configure(editor: editor, enabled: value, seed: seed, stickyNote: stickyNote)
            }
            .onChange(of: stickyNote) {
                motion.configure(editor: editor, enabled: enabled, seed: seed, stickyNote: stickyNote)
            }
            .onDisappear { motion.stop() }
    }
}
