import AppKit

extension NapkinGPU {
    /// A sticky note picked up off the screen, in perspective: the free end comes away first and
    /// bends toward you, then the glued top pops off too, and the whole note floats closer
    /// (so larger) over its shadow. It outgrows the note's window; see `PeelOverlay`.
    static let peelShader = """

    struct Peel { float2 size; float grip, progress, margin, padding; };
    struct PeelVertex { float4 position [[position]]; float2 uv; };

    // How far the glued top has come off (it goes last, with a small pop).
    float unstuck(float progress) {
        float t = saturate((progress-0.22f)/0.78f)-1.f;
        return 1.f + t*t*(2.1f*t+1.1f);
    }

    float4 onOverlay(float2 p, constant Peel &m) {
        return float4((p+m.margin)/(m.size+2.f*m.margin)*float2(2,-2)+float2(-1,1),0,1);
    }

    constant int peelColumns = 24, peelRows = 60;

    vertex PeelVertex peelSheet(uint id [[vertex_id]], constant Peel &m [[buffer(0)]]) {
        constexpr float2 corners[] = {{0,0},{1,0},{0,1},{0,1},{1,0},{1,1}};
        int cell = id/6;
        float2 uv = (float2(cell%peelColumns,cell/peelColumns)+corners[id%6])/float2(peelColumns,peelRows);
        // Two points beyond the paper, so its edges are smoothed like the rest.
        float2 p = uv*(m.size+4.f)-2.f;
        float2 paper = p/m.size;

        // The side under the hand comes off first. Rounded at the hand, or it would crease.
        float away = (p.x-m.grip)/m.size.x;
        float side = saturate(sqrt(away*away+0.04f)-0.2f);
        float lift = smoothstep(0.2f*side,0.2f*side+0.75f,m.progress);

        // The free end is a piece of a cylinder, rolling toward the viewer.
        float roll = m.size.y*mix(0.25f,0.62f,lift);
        // Tall notes bend less, so the end never comes much closer than on a normal one.
        float steepest = min(0.36f,98.f/roll)*lift;
        float below = p.y-(m.size.y-roll);
        float height = 0.f;
        if (below > 0.f && steepest > 0.0005f) {
            float radius = roll/steepest;
            float turn = below/radius;
            p.y = m.size.y-roll+radius*sin(turn);
            height = radius*(1.f-cos(turn));
        }
        height += 88.f*unstuck(m.progress);

        // Nearer is larger, seen from straight in front of the note; from farther back for a
        // big one, so it stays within the overlay.
        float2 center = m.size*0.5f;
        float distance = max(1350.f,1.1f*max(m.size.x,m.size.y)+200.f);
        p = center+(p-center)*(distance/(distance-height));
        return {onOverlay(p,m),paper};
    }

    fragment float4 peelPaper(PeelVertex in [[stage_in]], texture2d<float> paper [[texture(0)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_zero);
        return paper.sample(s,in.uv); // only bent: the paper keeps its color
    }

    vertex PeelVertex peelShadowQuad(uint id [[vertex_id]], constant Peel &m [[buffer(0)]]) {
        float2 p = float2(id & 1, id >> 1)*(m.size+2.f*m.margin)-m.margin;
        return {onOverlay(p,m),p};
    }

    // The note's shadow on what's behind it, softer and lower the farther it's lifted.
    fragment float4 peelShadow(PeelVertex in [[stage_in]], constant Peel &m [[buffer(0)]]) {
        float up = max(0.f,unstuck(m.progress));
        float bend = smoothstep(0.f,0.8f,m.progress);
        float2 p = in.uv-float2(0.f,26.f*up+10.f*bend*saturate(in.uv.y/m.size.y));
        float blur = 5.f+25.f*up+10.f*bend*saturate(in.uv.y/m.size.y);
        float2 inside = smoothstep(-blur,blur,p)*smoothstep(-blur,blur,m.size-p);
        // Gone well before the edge of the overlay.
        float2 rim = min(in.uv+m.margin,m.size+m.margin-in.uv);
        float fade = smoothstep(0.f,24.f,min(rim.x,rim.y));
        return float4(0,0,0,0.42f*inside.x*inside.y*fade*smoothstep(0.f,0.5f,m.progress));
    }
    """
    static let peelVertexCount = 24 * 60 * 6
}

/// The see-through window a held sticky note is drawn in: larger than the note, so the note can
/// come toward you past its own outline. It's the note's child window, so macOS moves the two
/// together, and it never takes clicks.
@MainActor
final class PeelOverlay {
    /// Room around the note for the enlarged paper and its shadow.
    static let margin: CGFloat = 110

    let surface: NapkinSurface
    private let panel: NSWindow

    init(over note: NSWindow, gpu: NapkinGPU) {
        let frame = note.frame.insetBy(dx: -Self.margin, dy: -Self.margin)
        surface = NapkinSurface(gpu: gpu)
        panel = OverlayWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.level = note.level
        panel.contentView = surface
        panel.setFrame(frame, display: false)
        note.addChildWindow(panel, ordered: .above)
    }

    /// Once the note itself is showing again (`later`), so there's no frame without either.
    func remove(later: Bool) {
        let panel = panel
        let close = {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        if later { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: close) } else { close() }
    }
}

/// macOS moves windows down to keep them clear of the menu bar. Near the top of the screen the
/// overlay's margin reaches past it, and the held note would jump down, away from the hand.
private final class OverlayWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
