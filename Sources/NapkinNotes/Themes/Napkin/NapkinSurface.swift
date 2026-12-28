import AppKit
import MetalKit
import SwiftUI

/// One continuous sheet, sampled from the actual paper, handwriting and button.
/// The paper and the moving crease relief share a single draw call.
@MainActor
final class NapkinSurface: NSView {
    let gpu: NapkinGPU
    var button: AnyView?
    private var texture: MTLTexture?
    private var creases: MTLTexture?

    func prepareCreases(seed: UInt64) -> Bool {
        creases = gpu.texture(NapkinTexture.creases(seed: seed))
        return creases != nil
    }
    private var metal: CAMetalLayer { layer as! CAMetalLayer }

    init(gpu: NapkinGPU) {
        self.gpu = gpu
        super.init(frame: .zero)
        wantsLayer = true
        metal.device = gpu.device
        metal.pixelFormat = .bgra8Unorm
        metal.isOpaque = false
        // If a resize ever gets ahead of its drawing, keep the previous pixels at their
        // original scale, against the edges that aren't moving (see `holdStill`).
        metal.contentsGravity = .topLeft
        metal.presentsWithTransaction = true
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func makeBackingLayer() -> CALayer { CAMetalLayer() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func load(_ image: CGImage) -> Bool {
        texture = gpu.texture(image)
        return texture != nil
    }

    /// The corner that stays put while the opposite edges are dragged.
    func holdStill(top: Bool, left: Bool) {
        let gravity: CALayerContentsGravity = top ? (left ? .topLeft : .topRight) : (left ? .bottomLeft : .bottomRight)
        if metal.contentsGravity != gravity { metal.contentsGravity = gravity }
    }

    func releaseSheet() {
        holdStill(top: true, left: true)
        texture = nil
        creases = nil
    }

    func present(_ pose: PaperPull, scale: CGFloat) -> Bool {
        guard let texture else { return false }
        let pixels = CGSize(width: ((pose.size.width + 2 * pose.margin) * scale).rounded(),
                            height: ((pose.size.height + 2 * pose.margin) * scale).rounded())
        if metal.contentsScale != scale { metal.contentsScale = scale }
        if metal.drawableSize != pixels { metal.drawableSize = pixels }
        guard let drawable = metal.nextDrawable(),
              let command = gpu.draw(texture, creases: creases, pose: pose, into: drawable.texture) else { return false }
        command.commit()
        command.waitUntilScheduled()
        drawable.present()
        return true
    }
}

struct NapkinSurfaceView: NSViewRepresentable {
    let motion: WindowMotion
    let button: AnyView
    let gpu: NapkinGPU
    func makeNSView(context: Context) -> NapkinSurface {
        let surface = NapkinSurface(gpu: gpu)
        motion.surface = surface
        return surface
    }
    func updateNSView(_ view: NapkinSurface, context: Context) { view.button = button }
}

final class NapkinGPU {
    static let shared = NapkinGPU()
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let peelPipeline: MTLRenderPipelineState
    private let peelShadowPipeline: MTLRenderPipelineState

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        do {
            let library = try device.makeLibrary(source: Self.shader + Self.peelShader, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "bend")
            descriptor.fragmentFunction = library.makeFunction(name: "lightPaper")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
            descriptor.vertexFunction = library.makeFunction(name: "peelShadowQuad")
            descriptor.fragmentFunction = library.makeFunction(name: "peelShadow")
            peelShadowPipeline = try device.makeRenderPipelineState(descriptor: descriptor)
            // The paper is drawn over its shadow (premultiplied).
            let color = descriptor.colorAttachments[0]!
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .one
            color.sourceAlphaBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            descriptor.vertexFunction = library.makeFunction(name: "peelSheet")
            descriptor.fragmentFunction = library.makeFunction(name: "peelPaper")
            peelPipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            NSLog("Napkin Notes: paper renderer unavailable: %@", String(describing: error))
            return nil
        }
    }

    func texture(_ image: CGImage) -> MTLTexture? {
        let w = image.width, h = image.height
        // The note's snapshot comes as half floats in extended sRGB: the same encoding, only
        // finer. Metal reads those as they are; converting them took most of a frame.
        let isHalfFloat = image.bitsPerComponent == 16 && image.bitsPerPixel == 64
            && image.alphaInfo == .premultipliedLast && image.bitmapInfo.contains(.floatComponents)
            && image.bitmapInfo.intersection(.byteOrderMask) == .byteOrder16Little
            && image.colorSpace?.name == CGColorSpace.extendedSRGB
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: isHalfFloat ? .rgba16Float : .rgba8Unorm,
                                                                   width: w, height: h, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        let region = MTLRegionMake2D(0, 0, w, h)
        if isHalfFloat {
            guard let bytes = image.dataProvider?.data, let base = CFDataGetBytePtr(bytes) else { return nil }
            texture.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: image.bytesPerRow)
            return texture
        }
        // ImageRenderer normally gives us premultiplied sRGB in Metal's RGBA order.
        if image.bitsPerComponent == 8, image.bitsPerPixel == 32,
           image.alphaInfo == .premultipliedLast,
           image.bitmapInfo.intersection(.byteOrderMask) == .byteOrderDefault,
           image.colorSpace?.name == CGColorSpace.sRGB,
           let bytes = image.dataProvider?.data, let base = CFDataGetBytePtr(bytes) {
            texture.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: image.bytesPerRow)
            return texture
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        texture.replace(region: region, mipmapLevel: 0, withBytes: data, bytesPerRow: w * 4)
        return texture
    }

    func draw(_ source: MTLTexture, creases: MTLTexture?, pose: PaperPull, into destination: MTLTexture) -> MTLCommandBuffer? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = destination
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        pass.colorAttachments[0].storeAction = .store
        guard let command = queue.makeCommandBuffer(), let encoder = command.makeRenderCommandEncoder(descriptor: pass)
        else { return nil }
        encoder.setFragmentTexture(source, index: 0)
        if let peel = pose.peel {
            let values = [pose.size.width, pose.size.height, pose.grip.x, peel, pose.margin, 0].map { Float($0) }
            values.withUnsafeBytes {
                encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 0)
                encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0)
            }
            encoder.setRenderPipelineState(peelShadowPipeline)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encoder.setRenderPipelineState(peelPipeline)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: Self.peelVertexCount)
        } else if let creases, let field = makeField(pose) {
            drawTissue(encoder, pose: pose, creases: creases, field: field)
        } else {
            encoder.endEncoding()
            return nil
        }
        encoder.endEncoding()
        return command
    }

    private func makeField(_ pose: PaperPull) -> MTLTexture? {
        // A fresh field per frame keeps the CPU from overwriting a grid still in use by Metal.
        let w = TissueSheet.columns, h = TissueSheet.rows
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: w,
                                                            height: h, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = .shaderRead
        guard pose.field.count == w*h, let field = device.makeTexture(descriptor: desc) else { return nil }
        pose.field.withUnsafeBytes {
            field.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: $0.baseAddress!,
                          bytesPerRow: w * MemoryLayout<SIMD4<Float>>.stride)
        }
        return field
    }

    private func drawTissue(_ encoder: MTLRenderCommandEncoder, pose: PaperPull,
                            creases: MTLTexture, field: MTLTexture) {
        encoder.setRenderPipelineState(pipeline)
        let values = [pose.size.width, pose.size.height, pose.grip.x, pose.grip.y,
                      pose.pull.dx, pose.pull.dy, pose.tail.dx, pose.tail.dy,
                      pose.creaseOrigin.x, pose.creaseOrigin.y, pose.resizing ? 1 : 0,
                      pose.settle, CGFloat(NapkinTexture.creaseTile), 0].map { Float($0) }
        values.withUnsafeBytes {
            encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 0)
            encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0)
        }
        encoder.setVertexTexture(field, index: 0)
        encoder.setFragmentTexture(field, index: 2)
        encoder.setFragmentTexture(creases, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 96 * 80 * 6)
    }

    // Runtime compilation keeps the app buildable with the standard Swift toolchain.
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Motion {
        float2 size, grip, pull, tail;
        float2 origin;
        float resize, settle, tile, padding;
    };
    struct Vertex { float4 position [[position]]; float2 uv; };

    // Interpolate the simulated grid in material coordinates. Both stages
    // sample the same nodes, so the ink bends where the light changes.
    float4 tissue(texture2d<float> field, float2 uv) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float2 grid = float2(field.get_width(), field.get_height());
        // Cubic B-spline interpolation via four bilinear taps. The normals
        // stay continuous as a narrow ridge crosses from one cell to the next.
        float2 position = uv*(grid-1.f);
        float2 f = fract(position), g = 1.f-f;
        float2 a = g*g*g/6.f;
        float2 b = (4.f-6.f*f*f+3.f*f*f*f)/6.f;
        float2 d = f*f*f/6.f;
        float2 left = a+b;
        float2 center = floor(position)+0.5f;
        float2 lo = (center-a/left)/grid;
        float2 hi = (center+1.f+d/(1.f-left))/grid;
        float4 top = mix(field.sample(s,float2(hi.x,lo.y),level(0)), field.sample(s,lo,level(0)), left.x);
        float4 bottom = mix(field.sample(s,hi,level(0)), field.sample(s,float2(lo.x,hi.y),level(0)), left.x);
        return mix(bottom,top,left.y);
    }

    vertex Vertex bend(uint id [[vertex_id]], constant Motion &m [[buffer(0)]],
                       texture2d<float> field [[texture(0)]]) {
        constexpr float2 corners[] = {{0,0},{1,0},{0,1},{0,1},{1,0},{1,1}};
        uint cell = id / 6;
        float2 uv = (float2(cell%96, cell/96) + corners[id%6])/float2(96,80);
        float2 size = m.size;
        float2 p = uv*size;
        float2 d = p - m.grip;
        float span = clamp(min(size.x, size.y), 260.f, 680.f);
        float r = length(d)/span;
        float depth = smoothstep(0.f, 0.95f, r);
        float2 drag = mix(m.pull, m.tail, depth * 0.85f);
        float speed = length(drag);
        float reach = smoothstep(0.f, 0.32f, r);
        float weight = mix(1.f, 0.61f*(1.f-smoothstep(0.24f,0.95f,r)),m.resize);
        float lift = speed * reach * weight;
        float2 shift = -drag * reach * weight * (12.f + 17.f*depth);
        shift += (size*0.5f - p)/size * lift * (21.f + 16.f*depth);
        shift.y += (p.x/size.x - 0.5f) * drag.x * 24.f * reach * weight - lift * 12.f;
        // Bound the simulated compression to keep small glyphs readable.
        float2 fold = tissue(field,p/size).xy - tissue(field,m.grip/size).xy;
        float held = 1.f-smoothstep(0.f,1.f,m.settle);
        float2 displacement = 23.f*tanh(fold*0.115f) * held * weight;
        if (m.resize > 0.f) {
            shift += displacement;
            shift.x *= mix(0.06f,1.f,smoothstep(0.f, min(110.f,size.y*0.38f), p.y));
            shift.y *= mix(0.06f,1.f,smoothstep(0.f, min(175.f,size.y*0.52f), p.y));
        } else {
            float side = d.x/span;
            float wing = tanh(side*3.f);
            float2 rim = float2(-drag.x*(10.f+10.f*depth) - speed*14.f*wing,
                                speed*(16.f+14.f*depth) + 8.f*drag.x*wing - 10.f*drag.y);
            shift = mix(rim*smoothstep(0.f,0.48f,abs(side)),shift,smoothstep(0.f,0.68f,max(0.f,d.y)/span));
            shift += displacement;
        }
        float2 room = select(p, size-p, shift > 0.f) + 6.f;
        shift = room * tanh(shift/room);
        return {float4((p+shift)/m.size*float2(2,-2)+float2(-1,1),0,1),uv};
    }

    fragment float4 lightPaper(Vertex in [[stage_in]], texture2d<float> paper [[texture(0)]],
                               texture2d<float> relief [[texture(1)]], texture2d<float> field [[texture(2)]],
                               constant Motion &m [[buffer(0)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        constexpr sampler repeatTile(filter::linear, address::repeat);
        float4 c = paper.sample(s,in.uv);
        float2 p = in.uv*m.size;
        float2 size = m.size;
        float4 folds = tissue(field,p/size);
        float flat = smoothstep(0.f,1.f,m.settle);
        float distance = length(p-m.grip)/min(size.x,size.y);
        float strain = min(1.f, 1.6f*folds.w + abs(folds.z));
        if (m.resize > 0.f) strain *= 1.f-smoothstep(0.3f,0.95f,distance);
        // The far edges touch down first, the grip last. Restore the original
        // texture completely before handing the sheet back to SwiftUI.
        float delay = 0.32f*(1.f-smoothstep(0.f,1.f,distance));
        float contact = smoothstep(0.05f+delay,0.68f+delay,m.settle);
        float mask = smoothstep(0.65f,0.92f,min(c.r,min(c.g,c.b)));
        float4 line = relief.sample(repeatTile,(p-m.origin)/m.tile);
        c.rgb += (line.rgb - line.a*c.rgb)*mask*(1.f-0.92f*strain*(1.f-contact));
        float light = clamp(folds.z * (1.f-flat),-0.85f,0.45f);
        // Keep the planes matte, with a little more definition at the trough.
        float contrast = mix(0.33f, 0.46f, smoothstep(0.06f, 0.38f, -light));
        c.rgb *= 1.f + light*contrast;
        return min(c, float4(c.a));
    }
    """
}
