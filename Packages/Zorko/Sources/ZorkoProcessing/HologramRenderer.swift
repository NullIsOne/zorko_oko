import CoreVideo
import Metal
import os
import ZorkoCore

/// «Голограмма» и облако точек по глубине Kinect: Metal-шейдер рисует прямо в `CVPixelBuffer`.
/// Всё ближе границы — строки (или точки), окрашенные по расстоянию: ближе — голубой, дальше — фиолетовый;
/// контур силуэта ярче. Дальше границы и без данных — чёрный. Свечение добавляет Core Image после.
///
/// Шейдер компилируется из исходника при запуске: так не нужен отдельный шаг сборки .metal в SPM.
public final class HologramRenderer: @unchecked Sendable {
    /// Ближняя граница окраски, мм (ближе — самый яркий цвет).
    static let nearMillimeters: Float = 500

    private struct Params {
        var nearMM: Float
        var farMM: Float
        var style: UInt32
    }

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private var textureCache: CVMetalTextureCache?
    private var depthTexture: MTLTexture?
    private var pools: [Int: PixelBufferPool] = [:]

    /// nil — Metal недоступен или шейдер не собрался (голограмма тогда не рисуется).
    public init?(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        guard let device, let queue = device.makeCommandQueue() else {
            return nil
        }
        do {
            let library = try device.makeLibrary(source: Self.shaderSource, options: nil)
            guard let function = library.makeFunction(name: "hologram") else {
                return nil
            }
            pipeline = try device.makeComputePipelineState(function: function)
        } catch {
            Self.log.error("hologram shader failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        self.device = device
        self.queue = queue
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache)
    }

    /// Кадр голограммы размера глубины. `farMillimeters` — граница: дальше ничего не рисуется.
    public func render(depth: DepthFrame, farMillimeters: Float, style: EffectSettings.HologramStyle) -> CVPixelBuffer? {
        guard let depthTexture = uploadDepth(depth),
              let output = pool(width: depth.width, height: depth.height).make(),
              let (cvTexture, outputTexture) = texture(for: output),
              let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeComputeCommandEncoder()
        else {
            return nil
        }
        var params = Params(nearMM: Self.nearMillimeters, farMM: max(farMillimeters, Self.nearMillimeters + 1),
                            style: style == .lines ? 0 : 1)
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(depthTexture, index: 0)
        encoder.setTexture(outputTexture, index: 1)
        encoder.setBytes(&params, length: MemoryLayout<Params>.stride, index: 0)
        let threadgroup = MTLSize(width: 16, height: 16, depth: 1)
        encoder.dispatchThreads(MTLSize(width: depth.width, height: depth.height, depth: 1),
                                threadsPerThreadgroup: threadgroup)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        // CVMetalTexture нужно держать, пока GPU пишет в буфер; потом кэш текстур можно чистить.
        withExtendedLifetime(cvTexture) {}
        if let textureCache {
            CVMetalTextureCacheFlush(textureCache, 0)
        }
        return output
    }
}

// MARK: - Private

private extension HologramRenderer {
    static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "hologram")

    static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Params {
        float nearMM;
        float farMM;
        uint style;
    };

    static bool inside(texture2d<ushort, access::read> depth, int x, int y, float farMM) {
        x = clamp(x, 0, int(depth.get_width()) - 1);
        y = clamp(y, 0, int(depth.get_height()) - 1);
        ushort d = depth.read(uint2(x, y)).r;
        return d > 0 && float(d) < farMM;
    }

    kernel void hologram(texture2d<ushort, access::read> depth [[texture(0)]],
                         texture2d<half, access::write> output [[texture(1)]],
                         constant Params &p [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= output.get_width() || gid.y >= output.get_height()) {
            return;
        }
        ushort d = depth.read(gid).r;
        if (d == 0 || float(d) >= p.farMM) {
            output.write(half4(0, 0, 0, 1), gid);
            return;
        }
        float t = clamp((float(d) - p.nearMM) / (p.farMM - p.nearMM), 0.0, 1.0);
        half3 color = mix(half3(0.35, 1.0, 1.0), half3(0.6, 0.3, 1.0), half(t));
        int x = int(gid.x);
        int y = int(gid.y);
        bool edge = !inside(depth, x - 2, y, p.farMM) || !inside(depth, x + 2, y, p.farMM)
            || !inside(depth, x, y - 2, p.farMM) || !inside(depth, x, y + 2, p.farMM);
        float intensity;
        if (p.style == 0) {
            intensity = (gid.y % 3 == 0) ? 1.0 : 0.18;
        } else {
            uint size = t < 0.5 ? 2 : 1;
            intensity = (gid.x % 4 < size && gid.y % 4 < size) ? 1.0 : 0.0;
        }
        if (edge) {
            intensity = 1.0;
        }
        intensity *= 1.0 - 0.45 * t;
        output.write(half4(color * half(intensity), 1), gid);
    }
    """

    func uploadDepth(_ depth: DepthFrame) -> MTLTexture? {
        if depthTexture?.width != depth.width || depthTexture?.height != depth.height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Uint, width: depth.width,
                                                                      height: depth.height, mipmapped: false)
            descriptor.usage = .shaderRead
            descriptor.storageMode = .shared
            depthTexture = device.makeTexture(descriptor: descriptor)
        }
        guard let depthTexture else {
            return nil
        }
        depth.millimeters.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else {
                return
            }
            depthTexture.replace(region: MTLRegionMake2D(0, 0, depth.width, depth.height), mipmapLevel: 0,
                                 withBytes: base, bytesPerRow: depth.width * MemoryLayout<UInt16>.size)
        }
        return depthTexture
    }

    func texture(for buffer: CVPixelBuffer) -> (CVMetalTexture, MTLTexture)? {
        guard let textureCache else {
            return nil
        }
        var cvTexture: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, textureCache, buffer, nil, .bgra8Unorm,
                                                  CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer),
                                                  0, &cvTexture)
        guard let cvTexture, let texture = CVMetalTextureGetTexture(cvTexture) else {
            return nil
        }
        return (cvTexture, texture)
    }

    func pool(width: Int, height: Int) -> PixelBufferPool {
        let key = width << 16 | height
        if let pool = pools[key] {
            return pool
        }
        let pool = PixelBufferPool(width: width, height: height)
        pools[key] = pool
        return pool
    }
}
