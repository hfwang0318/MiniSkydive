import MetalKit
import SwiftUI
import UIKit

// MARK: - 着色器参数（与 MSL `OrbUniforms` 内存布局一一对应）

/// 传给 Metal 片元着色器的参数。字段顺序与类型必须与 `MetalOrbRenderer.shaderSource`
/// 中的 `struct OrbUniforms` 完全一致（共 144 字节）。
struct OrbUniforms {
    var size: SIMD2<Float> = .zero
    var time: Float = 0
    var level: Float = 0
    var flowSpeed: Float = 1
    var warpAmount: Float = 0.02
    var active: Float = 0
    var motion: Float = 1
    var highlight: SIMD4<Float> = SIMD4(1, 1, 1, 1)
    var mid: SIMD4<Float> = SIMD4(0.5, 0.83, 1, 1)
    var deep: SIMD4<Float> = SIMD4(0.05, 0.53, 0.93, 1)
    var blobA: SIMD4<Float> = SIMD4(0.8, 0.95, 1, 1)
    var blobB: SIMD4<Float> = SIMD4(0.3, 0.75, 1, 1)
    var aura: SIMD4<Float> = SIMD4(0.3, 0.78, 1, 1)
    var white: SIMD4<Float> = SIMD4(1, 1, 1, 1)
}

// MARK: - 可用性探测

/// 运行时编译 Metal 着色器（不依赖构建期 Metal Toolchain），失败时回退 SwiftUI 绘制。
enum MetalOrbSupport {
    static let isAvailable: Bool = {
        guard let device = MTLCreateSystemDefaultDevice() else { return false }
        return MetalOrbRenderer.makePipeline(device: device) != nil
    }()
}

// MARK: - MTKView 渲染器

/// 用 `MTKView` 把天蓝色液态球体（含白色高光、液态丝带、音量驱动的表面波与声波环）
/// 全屏片元着色器绘制到透明画布上。`motion == 0`（减弱动态效果 / 终态）时只画一帧静态图。
final class MetalOrbRenderer: NSObject, MTKViewDelegate {

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let startTime: CFTimeInterval = CACurrentMediaTime()

    var level: Float = 0
    var flowSpeed: Float = 1
    var warpAmount: Float = 0.02
    var active: Float = 0
    var motion: Float = 1
    var highlight = SIMD4<Float>(1, 1, 1, 1)
    var mid = SIMD4<Float>(0.5, 0.83, 1, 1)
    var deep = SIMD4<Float>(0.05, 0.53, 0.93, 1)
    var blobA = SIMD4<Float>(0.8, 0.95, 1, 1)
    var blobB = SIMD4<Float>(0.3, 0.75, 1, 1)
    var aura = SIMD4<Float>(0.3, 0.78, 1, 1)

    init?(device: MTLDevice) {
        guard let queue = device.makeCommandQueue(),
              let pipeline = Self.makePipeline(device: device) else { return nil }
        self.device = device
        self.commandQueue = queue
        self.pipeline = pipeline
        super.init()
    }

    // 编译结果进程内缓存（着色器源码固定、只针对一个设备）。
    private static var cachedPipeline: MTLRenderPipelineState?

    static func makePipeline(device: MTLDevice) -> MTLRenderPipelineState? {
        if let cachedPipeline { return cachedPipeline }
        do {
            let library = try device.makeLibrary(source: shaderSource, options: nil)
            guard let vertex = library.makeFunction(name: "orbVertex"),
                  let fragment = library.makeFunction(name: "orbFragment") else { return nil }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertex
            descriptor.fragmentFunction = fragment
            let attachment = descriptor.colorAttachments[0]!
            attachment.pixelFormat = .bgra8Unorm
            attachment.isBlendingEnabled = true
            attachment.sourceRGBBlendFactor = .one
            attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
            attachment.rgbBlendOperation = .add
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            attachment.alphaBlendOperation = .add
            let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
            cachedPipeline = pipeline
            return pipeline
        } catch {
            NSLog("[MetalOrbRenderer] 编译语音球着色器失败：\(error.localizedDescription)")
            return nil
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let descriptor = view.currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        descriptor.colorAttachments[0].loadAction = .clear

        var uniforms = OrbUniforms()
        uniforms.size = SIMD2<Float>(Float(view.drawableSize.width), Float(view.drawableSize.height))
        uniforms.time = motion > 0.5 ? Float(CACurrentMediaTime() - startTime) : 0
        uniforms.level = level
        uniforms.flowSpeed = flowSpeed
        uniforms.warpAmount = warpAmount
        uniforms.active = active
        uniforms.motion = motion
        uniforms.highlight = highlight
        uniforms.mid = mid
        uniforms.deep = deep
        uniforms.blobA = blobA
        uniforms.blobB = blobB
        uniforms.aura = aura
        uniforms.white = SIMD4(1, 1, 1, 1)

        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<OrbUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    // MARK: - MSL 源码（运行时编译）

    static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct OrbUniforms {
        float2 size;
        float time;
        float level;
        float flowSpeed;
        float warpAmount;
        float active;
        float motion;
        float4 highlight;
        float4 mid;
        float4 deep;
        float4 blobA;
        float4 blobB;
        float4 aura;
        float4 white;
    };

    struct OrbVertexOut {
        float4 position [[position]];
    };

    vertex OrbVertexOut orbVertex(uint vertexID [[vertex_id]]) {
        float2 positions[4] = {
            float2(-1.0, -1.0), float2(1.0, -1.0),
            float2(-1.0, 1.0), float2(1.0, 1.0)
        };
        OrbVertexOut out;
        out.position = float4(positions[vertexID], 0.0, 1.0);
        return out;
    }

    static float orbHash(float2 p) {
        return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453);
    }

    static float orbNoise(float2 p) {
        float2 i = floor(p);
        float2 f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        float a = orbHash(i);
        float b = orbHash(i + float2(1.0, 0.0));
        float c = orbHash(i + float2(0.0, 1.0));
        float d = orbHash(i + float2(1.0, 1.0));
        return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
    }

    static float orbFBM(float2 p) {
        float value = 0.0;
        float amplitude = 0.55;
        for (int i = 0; i < 4; i++) {
            value += amplitude * orbNoise(p);
            p = p * 2.02 + float2(13.7, 7.9);
            amplitude *= 0.5;
        }
        return value;
    }

    fragment half4 orbFragment(OrbVertexOut in [[stage_in]], constant OrbUniforms &u [[buffer(0)]]) {
        float2 position = in.position.xy;
        float2 halfSize = u.size * 0.5;
        float minHalf = max(min(halfSize.x, halfSize.y), 1.0);
        float2 uv = (position - halfSize) / minHalf;
        const float radius = 0.6666667;

        float lv = clamp(u.level, 0.0, 1.0);
        float anim = clamp(u.motion, 0.0, 1.0);
        float act = clamp(u.active, 0.0, 1.0);
        float flowT = u.time * u.flowSpeed * anim;
        float t = u.time * anim;

        float r = length(uv);
        float theta = atan2(uv.y, uv.x);

        // 1. 液态边界：三组低频谐波 + 音量驱动的细密表面波
        float warpBase = u.warpAmount * (act > 0.5 ? (0.78 + 0.48 * lv) : 1.0);
        float h1 = sin(theta * 3.0 + flowT * 0.85) * 0.55;
        float h2 = sin(theta * 5.0 - flowT * 0.58 + 1.1) * 0.28;
        float h3 = sin(theta * 2.0 + flowT * 0.38 + 2.3) * 0.17;
        float surface = act * lv * 0.011 * sin(theta * 8.0 - t * 6.5);
        float R = radius * (1.0 + warpBase * (h1 + h2 + h3) + surface);

        float px = 1.0 / minHalf;
        float inside = smoothstep(px * 1.6, -px * 1.6, r - R);

        float3 white = u.white.rgb;
        float3 cHi = u.highlight.rgb;
        float3 cMi = u.mid.rgb;
        float3 cDe = u.deep.rgb;
        float3 cBA = u.blobA.rgb;
        float3 cBB = u.blobB.rgb;
        float3 cAu = u.aura.rgb;

        // 2. 球体基础色：左上亮白蓝、中间天蓝、右下深蓝
        float2 pn = uv / max(R, 0.001);
        float rr = clamp(r / max(R, 0.001), 0.0, 1.0);
        float diag = clamp(dot(pn, float2(0.52, 0.68)) * 0.5 + 0.5, 0.0, 1.0);
        float3 base = diag < 0.46
            ? mix(cHi, cMi, smoothstep(0.0, 0.46, diag))
            : mix(cMi, cDe, smoothstep(0.46, 1.0, diag));

        // 3. 球面法线与光照
        float z = sqrt(max(0.0, 1.0 - rr * rr));
        float3 n = normalize(float3(pn.x, pn.y, z));
        float3 lightDir = normalize(float3(-0.42, -0.62, 0.66));
        float3 halfVec = normalize(lightDir + float3(0.0, 0.0, 1.0));
        float diffuse = max(dot(n, lightDir), 0.0);
        float spec = pow(max(dot(n, halfVec), 0.0), 40.0);
        float sheen = pow(max(dot(n, lightDir), 0.0), 3.0);

        // 4. 内部液态纹理与漂移光斑（fbm 域扭曲，音量越大流动越活跃）
        float2 fp = pn * 1.55;
        float2 warpVec = float2(flowT * 0.22, -flowT * 0.17);
        float n1 = orbFBM(fp + warpVec);
        float n2 = orbFBM(fp * 1.55 + float2(-warpVec.y, warpVec.x) + n1 * 1.35);
        float liquidA = orbFBM(fp * 0.9 + float2(-flowT * 0.11, flowT * 0.13) + 4.2);
        float liquidB = orbFBM(fp * 1.1 + float2(flowT * 0.10, -flowT * 0.09) + 9.7);

        float2 aCenter = float2(cos(flowT * 0.62 + 0.4), sin(flowT * 0.48 + 1.2)) * 0.42;
        float2 bCenter = float2(cos(flowT * 0.54 + 2.6), sin(flowT * 0.43 + 0.7)) * 0.46;
        float blobA = smoothstep(0.72, 0.0, length(pn - aCenter) + (liquidA - 0.5) * 0.36);
        float blobB = smoothstep(0.72, 0.0, length(pn - bCenter) + (liquidB - 0.5) * 0.36);
        base = mix(base, cBA, blobA * 0.42);
        base = mix(base, cBB, blobB * 0.30);

        // 白色液态丝带 / 焦散：沿流动纹理的柔和白色高光
        float wispField = orbFBM(fp * 1.8 + n2 * 0.9 + float2(flowT * 0.18, -flowT * 0.14));
        float wisp = smoothstep(0.56, 0.86, wispField + lv * 0.06) * (0.20 + 0.16 * lv + 0.16 * spec);
        float caustic = pow(smoothstep(0.40, 0.90, n2), 3.0) * (0.15 + 0.22 * lv);

        // 5. 体积感：底部深色内阴影 + 左侧柔光
        float rimZone = smoothstep(0.80, 1.0, rr);
        float bottomShade = smoothstep(0.15, 1.05, (pn.y * 0.68 + pn.x * 0.42) * 0.5 + 0.5) * (0.22 + 0.18 * rimZone);
        base = mix(base, cDe, bottomShade);
        base += white * sheen * 0.10;
        base += cBB * diffuse * 0.08;

        // 6. 白色高光：左上椭圆镜面反光 + 次级小亮点
        float2 pin = pn - float2(-0.36, -0.47);
        float2 rotA = float2(pin.x * 0.92 + pin.y * 0.38, -pin.x * 0.38 + pin.y * 0.92);
        float ellipse = exp(-pow(rotA.x / 0.36, 2.0) * 2.2 - pow(rotA.y / 0.20, 2.0) * 2.4);
        float dotHi = exp(-pow(length(pn - float2(-0.08, -0.62)) / 0.11, 2.0) * 2.0);
        float specular = clamp(spec * 1.10 + ellipse * (0.46 + 0.07 * lv) + dotHi * 0.24, 0.0, 1.0);
        base = mix(base, white, specular * 0.76);
        base = mix(base, white, wisp * 0.58);
        base += white * caustic;

        // 7. 聆听能量：随音量增强的内部声波环与中心光晕（只在活跃阶段出现）
        if (act > 0.5) {
            float phase = rr * 9.0 - t * 7.0;
            float envelope = smoothstep(0.95, 0.25, rr);
            float voiceWave = (0.5 + 0.5 * sin(phase)) * envelope * lv;
            float core = exp(-pow(rr / 0.46, 2.0) * 1.6);
            base += white * core * (0.04 + 0.08 * lv);
            base += white * voiceWave * 0.11;
            base += cHi * lv * 0.04;
        }

        // 8. 边缘玻璃描边：左上亮、右下柔；贴边内环
        float rimLight = clamp(dot(pn, lightDir.xy) * 0.5 + 0.5, 0.0, 1.0);
        float edge = smoothstep(0.90, 1.0, rr) * (1.0 - smoothstep(1.0, 1.045, rr));
        base = mix(base, white, edge * (0.24 + 0.42 * rimLight) * (0.88 + 0.24 * lv));
        float innerRing = smoothstep(0.86, 0.895, rr) * (1.0 - smoothstep(0.895, 0.93, rr));
        base += white * innerRing * (0.05 + 0.06 * lv);

        // 9. 球外光晕与扩散声波环（随音量放大）
        float3 outRGB = float3(0.0);
        float outAlpha = 0.0;
        if (r > R - px * 2.0) {
            float gap = max(r - R, 0.0);
            float aura = exp(-gap * 7.5) * (0.15 + 0.10 * lv + 0.12 * act * lv);
            outRGB += cAu * aura;
            outAlpha = max(outAlpha, aura * 0.62);

            if (act > 0.5) {
                for (int i = 0; i < 2; i++) {
                    float progress = fract(t * 0.20 + float(i) * 0.5);
                    float ringR = R * (1.03 + 0.30 * progress);
                    float width = 0.016 + 0.014 * progress;
                    float ring = exp(-pow((r - ringR) / width, 2.0));
                    float fade = pow(1.0 - progress, 2.0);
                    float ringAlpha = ring * fade * (0.13 + 0.28 * lv) * act;
                    outRGB += (white * 0.46 + cAu * 0.54) * ringAlpha;
                    outAlpha = max(outAlpha, ringAlpha * 0.72);
                }
            }
        }

        float3 finalRGB = base * inside + outRGB;
        float finalAlpha = clamp(inside + outAlpha, 0.0, 1.0);
        return half4(half3(finalRGB), half(finalAlpha));
    }
    """
}

// MARK: - SwiftUI 包装

/// 把 `MetalOrbRenderer` 包装为透明背景的 `MTKView`（SwiftUI 负责布局、手势与中心图形叠加）。
struct MetalVoiceOrbView: UIViewRepresentable {
    var level: Double
    var isActivePhase: Bool
    var motionEnabled: Bool
    var palette: VoiceOrbPalette
    var colorScheme: ColorScheme

    final class Coordinator {
        var renderer: MetalOrbRenderer?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MTKView {
        let device = MTLCreateSystemDefaultDevice()
        let view = MTKView(frame: .zero, device: device)
        view.backgroundColor = .clear
        view.isOpaque = false
        view.layer.isOpaque = false
        view.layer.backgroundColor = UIColor.clear.cgColor
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.preferredFramesPerSecond = 30
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        if let device, let renderer = MetalOrbRenderer(device: device) {
            context.coordinator.renderer = renderer
            view.delegate = renderer
        } else {
            view.isPaused = true
        }
        apply(to: view, coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        apply(to: uiView, coordinator: context.coordinator)
    }

    private func apply(to view: MTKView, coordinator: Coordinator) {
        guard let renderer = coordinator.renderer else { return }
        let style: UIUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        let traits = UITraitCollection(userInterfaceStyle: style)
        renderer.level = Float(min(max(level, 0), 1))
        renderer.flowSpeed = Float(palette.flowSpeed)
        renderer.warpAmount = Float(palette.warpAmplitude)
        renderer.active = isActivePhase ? 1 : 0
        renderer.motion = motionEnabled ? 1 : 0
        renderer.highlight = Self.rgba(palette.highlight, traits: traits)
        renderer.mid = Self.rgba(palette.mid, traits: traits)
        renderer.deep = Self.rgba(palette.deep, traits: traits)
        renderer.blobA = Self.rgba(palette.blobA, traits: traits)
        renderer.blobB = Self.rgba(palette.blobB, traits: traits)
        renderer.aura = Self.rgba(palette.aura, traits: traits)
        if motionEnabled {
            view.enableSetNeedsDisplay = false
            view.isPaused = false
        } else {
            view.isPaused = true
            view.enableSetNeedsDisplay = true
            view.setNeedsDisplay()
        }
    }

    private static func rgba(_ color: Color, traits: UITraitCollection) -> SIMD4<Float> {
        let resolved = UIColor(color).resolvedColor(with: traits)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 1
        resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return SIMD4<Float>(Float(red), Float(green), Float(blue), Float(alpha))
    }
}

// MARK: - 回退绘制（没有 Metal 设备或着色器编译失败时）

/// 极简 SwiftUI 回退球体（正常设备不会走到这里，仅作为环境异常时的兜底）。
struct FallbackVoiceOrbView: View {
    let palette: VoiceOrbPalette
    let diameter: CGFloat
    let level: Double

    var body: some View {
        let clamped = min(max(level, 0), 1)
        Circle()
            .fill(
                LinearGradient(
                    stops: [
                        .init(color: palette.highlight, location: 0),
                        .init(color: palette.mid, location: 0.5),
                        .init(color: palette.deep, location: 1),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay {
                Ellipse()
                    .fill(Color.white.opacity(0.55 + 0.2 * clamped))
                    .frame(width: diameter * 0.44, height: diameter * 0.26)
                    .blur(radius: diameter * 0.06)
                    .offset(x: -diameter * 0.14, y: -diameter * 0.2)
            }
            .overlay {
                Circle()
                    .strokeBorder(Color.white.opacity(0.45), lineWidth: 1.2)
            }
            .frame(width: diameter, height: diameter)
    }
}
