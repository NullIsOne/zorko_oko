import CoreImage
import CoreVideo
import Metal
import ZorkoCore
import ZorkoEffects

/// Рендер одного шейдера: кадр, маска и глубина → текстуры → наше ядро с функцией пользователя → кадр.
/// Своим буфером команд, а не внутри графа Core Image: иначе не измерить время GPU именно этого эффекта.
final class ShaderRenderer: @unchecked Sendable {
    /// Те же поля и порядок, что в ядре.
    private struct Uniforms {
        var visible: SIMD4<Float>
        var size: SIMD2<Float>
        var time: Float
        var flags: UInt32
        var avatar: SIMD2<Float>
    }

    /// Общее для всех шейдеров.
    private struct Shared: @unchecked Sendable {
        let device: MTLDevice
        let queue: MTLCommandQueue
        let context: CIContext
    }

    private static let shared: Shared? = {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsDynamicLibraries,
              let queue = device.makeCommandQueue() else {
            return nil
        }
        // Без управления цветом, как весь конвейер.
        return Shared(device: device, queue: queue, context: CIContext(mtlDevice: device, options: [
            .workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false,
        ]))
    }()

    /// Дольше кадр не ждём, с: GPU завис, а вместе с ним встал бы звонок.
    static let hangLimit: TimeInterval = 1

    private static let broken = EffectError.invalidContent("Шейдер завис или сломался при рендере")

    private static let hung = EffectError.invalidContent("Шейдер завис: GPU не ответил вовремя")

    private struct Textures: @unchecked Sendable {
        let all: [CVMetalTexture]
    }

    private let shared: Shared
    private let pipeline: MTLComputePipelineState
    private let hangLimit: TimeInterval
    private let lock = NSLock()
    // Под `lock`.
    private var textureCache: CVMetalTextureCache?
    private var pool: PixelBufferPool?
    private var depthTexture: MTLTexture?
    /// Кадр такой площади уже проверен пробой.
    private var provenPixels = 0.0
    /// Не дождались GPU: этот шейдер больше не запускается.
    private var isHung = false
    private let emptyDepth: MTLTexture

    /// `library` — собранная библиотека, `url` — путь, с которым её собирали: пока ядро связывается, файл лежит там.
    init(library: Data, at url: URL, hangLimit: TimeInterval = ShaderRenderer.hangLimit) throws {
        guard let shared = Self.shared, let emptyDepth = Self.makeDepthTexture(shared.device, width: 1, height: 1) else {
            throw EffectError.invalidContent("Этот Mac не поддерживает свои шейдеры")
        }
        self.shared = shared
        self.emptyDepth = emptyDepth
        self.hangLimit = hangLimit
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            try library.write(to: url)
            let effect = try shared.device.makeDynamicLibrary(url: url)
            let options = MTLCompileOptions()
            options.libraries = [effect]
            let kernel = try shared.device.makeLibrary(source: ShaderLibrary.kernel, options: options)
            guard let function = kernel.makeFunction(name: ShaderLibrary.kernelName) else {
                throw Self.broken
            }
            pipeline = try shared.device.makeComputePipelineState(function: function)
        } catch {
            throw EffectError.invalidContent("Шейдер собрался, но не запускается на этом Mac")
        }
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, shared.device, nil, &textureCache)
    }

    /// Проба на кадрах до `size`; меньшие кадры потом не проверяются.
    func prove(_ size: CGSize, trial: ShaderTrial, parameters: [EffectParameter]) throws {
        let pixels = size.width * size.height
        guard lock.withLock({ provenPixels }) < pixels else {
            return
        }
        try trial.run(size, parameters: parameters) { size, values, time in
            try render(Self.trialFrame(size), values: values, time: time).time
        }
        lock.withLock { provenPixels = max(provenPixels, pixels) }
    }

    /// Кадр после шейдера; ждёт GPU. `values` — ползунки по порядку.
    func render(_ frame: EffectFrame, values: [Float], time: TimeInterval) throws -> (image: CIImage, time: TimeInterval) {
        try lock.withLock { try renderLocked(frame, values: values, time: time) }
    }
}

// MARK: - Private

private extension ShaderRenderer {
    static func makeDepthTexture(_ device: MTLDevice, width: Int, height: Int) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Uint, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        return device.makeTexture(descriptor: descriptor)
    }

    /// Кадр для пробы: слева фон, справа человек, глубина разная — шейдер пройдёт по всем своим веткам.
    static func trialFrame(_ size: CGSize) -> EffectFrame {
        let extent = CGRect(origin: .zero, size: size)
        let person = CIImage(color: .white).cropped(to: CGRect(x: size.width / 2, y: 0, width: size.width / 2, height: size.height * 0.7))
        let depth = DepthFrame(width: 64, height: 36, millimeters: (0 ..< 64 * 36).map { UInt16($0 % 64 * 80) })
        return EffectFrame(image: CIImage(color: .gray).cropped(to: extent),
                           mask: person.composited(over: CIImage(color: .black).cropped(to: extent)), depth: depth)
    }

    func renderLocked(_ frame: EffectFrame, values: [Float], time: TimeInterval) throws -> (image: CIImage, time: TimeInterval) {
        guard !isHung else {
            throw Self.hung
        }
        let extent = frame.image.extent
        let width = Int(extent.width), height = Int(extent.height)
        if pool?.width != width || pool?.height != height {
            pool = PixelBufferPool(width: width, height: height)
        }
        // CVMetalTexture нужно держать, пока работает GPU.
        guard let color = texture(of: frame.image, extent: extent),
              let mask = frame.mask.map({ texture(of: $0, extent: extent) }) ?? color,
              let output = pool?.make(), let target = texture(output),
              let commands = shared.queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else {
            throw Self.broken
        }
        let depth = frame.depth.flatMap(upload)
        // У Core Image y снизу, у шейдера — сверху.
        let visible = frame.visible
        var uniforms = Uniforms(
            visible: SIMD4(Float((visible.minX - extent.minX) / extent.width), Float((extent.maxY - visible.maxY) / extent.height),
                           Float(visible.width / extent.width), Float(visible.height / extent.height)),
            size: SIMD2(Float(visible.width), Float(visible.height)),
            time: Float(time.truncatingRemainder(dividingBy: 3600)),
            flags: (frame.mask == nil ? 0 : 1) | (depth == nil ? 0 : 2),
            avatar: SIMD2(Float(frame.replacement?.opacity ?? 0), Float(frame.replacement?.distance ?? 0))
        )
        var values = values + Array(repeating: 0, count: max(ShaderSource.maximumParameters - values.count, 0))
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(CVMetalTextureGetTexture(color), index: 0)
        encoder.setTexture(CVMetalTextureGetTexture(mask), index: 1)
        encoder.setTexture(depth ?? emptyDepth, index: 2)
        encoder.setTexture(CVMetalTextureGetTexture(target), index: 3)
        encoder.setBytes(&values, length: MemoryLayout<Float>.stride * values.count, index: 0)
        encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        // Группа не самая большая: на M1 с группой 32×32 тяжёлый шейдер подвешивал GPU, с 32×16 такого не было.
        let groupWidth = pipeline.threadExecutionWidth
        let group = MTLSize(width: groupWidth, height: min(max(pipeline.maxTotalThreadsPerThreadgroup / groupWidth, 1), 16), depth: 1)
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: group)
        encoder.endEncoding()
        let done = DispatchSemaphore(value: 0)
        // Текстуры живут, пока GPU не закончит, даже если мы его не дождались.
        let textures = Textures(all: [color, mask, target])
        commands.addCompletedHandler { _ in
            withExtendedLifetime(textures) {}
            done.signal()
        }
        commands.commit()
        guard done.wait(timeout: .now() + hangLimit) == .success else {
            isHung = true
            throw Self.hung
        }
        if let textureCache {
            CVMetalTextureCacheFlush(textureCache, 0)
        }
        guard commands.status == .completed else {
            throw Self.broken
        }
        let image = CIImage(cvPixelBuffer: output).transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
        return (image, commands.gpuEndTime - commands.gpuStartTime)
    }

    /// Картинка Core Image, отрендеренная в текстуру.
    func texture(of image: CIImage, extent: CGRect) -> CVMetalTexture? {
        guard let buffer = pool?.make() else {
            return nil
        }
        shared.context.render(image, to: buffer, bounds: extent, colorSpace: nil)
        return texture(buffer)
    }

    func texture(_ buffer: CVPixelBuffer) -> CVMetalTexture? {
        guard let textureCache else {
            return nil
        }
        var texture: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, textureCache, buffer, nil, .bgra8Unorm,
                                                  CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), 0, &texture)
        return texture
    }

    func upload(_ depth: DepthFrame) -> MTLTexture? {
        if depthTexture?.width != depth.width || depthTexture?.height != depth.height {
            depthTexture = Self.makeDepthTexture(shared.device, width: depth.width, height: depth.height)
        }
        depth.millimeters.withUnsafeBytes { bytes in
            if let base = bytes.baseAddress {
                depthTexture?.replace(region: MTLRegionMake2D(0, 0, depth.width, depth.height), mipmapLevel: 0,
                                      withBytes: base, bytesPerRow: depth.width * MemoryLayout<UInt16>.stride)
            }
        }
        return depthTexture
    }
}
