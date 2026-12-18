import CoreVideo
import Metal
import os
import ZorkoCore

/// «Голограмма» и облако точек по глубине Kinect: Metal-шейдер рисует прямо в `CVPixelBuffer`.
/// Всё ближе границы — строки (или точки), окрашенные по расстоянию: ближе — голубой, дальше — фиолетовый;
/// контур силуэта ярче. Дальше границы и без данных — чёрный. Свечение добавляет Core Image после.
///
/// В такт речи: от рта (ориентиры лица, если включены «глаза и рот») или от центра головы (по глубине) расходятся
/// волны. Строки изгибаются волной и светлеют на гребне по громкости, длина волны — по «яркости» речи (шипящие —
/// короче); точки дрожат
/// и разлетаются на пиках; контур «дышит» — толщина и яркость края бегут волной вокруг. Без речи — как раньше.
///
/// Шейдер компилируется из исходника при запуске: так не нужен отдельный шаг сборки .metal в SPM.
public final class HologramRenderer: @unchecked Sendable {
    /// Ближняя граница окраски, мм (ближе — самый яркий цвет).
    static let nearMillimeters: Float = 500

    /// Те же поля и порядок, что в шейдере; все по 4 байта, без выравнивания.
    private struct Params {
        var nearMM: Float
        var farMM: Float
        var style: UInt32
        var time: Float
        var pulse: Float
        var flash: Float
        var tone: Float
        var originX: Float
        var originY: Float
        var hasOrigin: UInt32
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

    /// Кадр голограммы размера глубины. `farMillimeters` — граница: дальше ничего не рисуется. `speech` — речь
    /// для волн; `mouth` — центр рта в долях кадра (Vision, начало внизу слева), nil — центр головы по глубине.
    public func render(depth: DepthFrame, farMillimeters: Float, style: EffectSettings.HologramStyle,
                       speech: SpeechPulse = .silent, mouth: CGPoint? = nil,
                       time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> CVPixelBuffer? {
        guard let depthTexture = uploadDepth(depth),
              let output = pool(width: depth.width, height: depth.height).make(),
              let (cvTexture, outputTexture) = texture(for: output),
              let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeComputeCommandEncoder()
        else {
            return nil
        }
        let far = max(farMillimeters, Self.nearMillimeters + 1)
        let origin = mouth.map { CGPoint(x: $0.x * CGFloat(depth.width), y: (1 - $0.y) * CGFloat(depth.height)) }
            ?? Self.headCenter(depth, farMillimeters: far)
        var params = Params(nearMM: Self.nearMillimeters, farMM: far, style: style == .lines ? 0 : 1,
                            time: Float(time.truncatingRemainder(dividingBy: 3600)), pulse: Float(speech.pulse),
                            flash: Float(speech.flash), tone: Float(speech.tone),
                            originX: Float(origin?.x ?? CGFloat(depth.width) / 2),
                            originY: Float(origin?.y ?? CGFloat(depth.height) / 3), hasOrigin: origin == nil ? 0 : 1)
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

    /// Центр головы по глубине, в пикселях глубины (начало вверху слева): самая верхняя строка, где есть человек
    /// ближе границы, и средняя по ширине точка в полосе под ней. Никого — nil.
    public static func headCenter(_ depth: DepthFrame, farMillimeters: Float) -> CGPoint? {
        let step = 4
        let far = UInt16(min(max(farMillimeters, 0), Float(UInt16.max)))
        func inside(_ x: Int, _ y: Int) -> Bool {
            let value = depth.millimeters[y * depth.width + x]
            return value != DepthFrame.noValue && value < far
        }
        var top: Int?
        for y in stride(from: 0, to: depth.height, by: step) {
            let count = stride(from: 0, to: depth.width, by: step).filter { inside($0, y) }.count
            if count >= 3 {
                top = y
                break
            }
        }
        guard let top else {
            return nil
        }
        let band = max(step, depth.height * 15 / 100)
        var sum = 0, count = 0
        for y in stride(from: top, to: min(depth.height, top + band), by: step) {
            for x in stride(from: 0, to: depth.width, by: step) where inside(x, y) {
                sum += x
                count += 1
            }
        }
        guard count > 0 else {
            return nil
        }
        return CGPoint(x: Double(sum) / Double(count), y: Double(top + band / 2))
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
        float time;
        float pulse;
        float flash;
        float tone;
        float originX;
        float originY;
        uint hasOrigin;
    };

    static ushort depthAt(texture2d<ushort, access::read> depth, int x, int y) {
        x = clamp(x, 0, int(depth.get_width()) - 1);
        y = clamp(y, 0, int(depth.get_height()) - 1);
        return depth.read(uint2(x, y)).r;
    }

    static bool inside(texture2d<ushort, access::read> depth, int x, int y, float farMM) {
        ushort d = depthAt(depth, x, y);
        return d > 0 && float(d) < farMM;
    }

    static float hash(uint2 p) {
        uint h = p.x * 374761393u + p.y * 668265263u;
        h = (h ^ (h >> 13)) * 1274126177u;
        return float(h & 0xffffu) / 65535.0;
    }

    kernel void hologram(texture2d<ushort, access::read> depth [[texture(0)]],
                         texture2d<half, access::write> output [[texture(1)]],
                         constant Params &p [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= output.get_width() || gid.y >= output.get_height()) {
            return;
        }
        // Волна от рта или головы: длина по «яркости» речи, 2,2 волны в секунду, затухает с расстоянием.
        float2 pos = float2(gid);
        float2 rel = pos - float2(p.originX, p.originY);
        float r = length(rel);
        float speed = 2.0 * M_PI_F * 2.2;
        float wavelength = mix(70.0, 22.0, p.tone);
        float wave = sin(r * 2.0 * M_PI_F / wavelength - p.time * speed);
        float falloff = exp(-r / 320.0);
        float amplitude = p.hasOrigin != 0 ? p.pulse : 0.0;
        float2 source = pos;
        if (p.style == 0) {
            // Строки изгибаются волной вверх-вниз (полоса считается по смещённой строке) и чуть колышутся вбок.
            source.y -= amplitude * 7.0 * wave * falloff;
            source.x -= amplitude * 4.0 * wave * falloff;
        } else {
            // Точки дрожат с волной и разлетаются от рта на пиках.
            float2 direction = r > 1.0 ? rel / r : float2(0.0);
            float scatter = (p.flash * 14.0 + amplitude * 3.0 * wave) * falloff;
            uint2 cell = gid / 4;
            float2 jitter = (float2(hash(cell), hash(cell + uint2(17, 31))) - 0.5) * (p.flash * 6.0 + amplitude * 2.0);
            source -= direction * scatter + jitter;
        }
        int x = int(round(source.x));
        int y = int(round(source.y));
        ushort d = depthAt(depth, x, y);
        if (d == 0 || float(d) >= p.farMM) {
            output.write(half4(0, 0, 0, 1), gid);
            return;
        }
        float t = clamp((float(d) - p.nearMM) / (p.farMM - p.nearMM), 0.0, 1.0);
        half3 color = mix(half3(0.35, 1.0, 1.0), half3(0.6, 0.3, 1.0), half(t));
        // Контур «дышит»: толщина края бежит волной вокруг рта или головы.
        float breath = 0.5 + 0.5 * sin(atan2(rel.y, rel.x) * 5.0 + p.time * speed);
        int e = 2 + int(round(p.pulse * 3.0 * breath));
        bool edge = !inside(depth, x - e, y, p.farMM) || !inside(depth, x + e, y, p.farMM)
            || !inside(depth, x, y - e, p.farMM) || !inside(depth, x, y + e, p.farMM);
        float intensity;
        if (p.style == 0) {
            int row = int(round(source.y));
            intensity = (row % 3 == 0) ? 1.0 : 0.18;
            // Гребень волны ярче: видно, как волна бежит от рта.
            intensity *= 1.0 + 1.2 * amplitude * max(wave, 0.0) * falloff;
        } else {
            uint size = t < 0.5 ? 2 : 1;
            uint gx = uint(max(x, 0));
            uint gy = uint(max(y, 0));
            intensity = (gx % 4 < size && gy % 4 < size) ? 1.0 : 0.0;
        }
        if (edge) {
            intensity = 1.0 + 0.6 * p.pulse * breath;
        }
        intensity *= 1.0 - 0.45 * t;
        output.write(half4(min(color * half(intensity), half3(1.0)), 1), gid);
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
