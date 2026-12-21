import Accelerate
import CoreVideo
import Foundation
import os
import Vision
import ZorkoCore

/// Маска людей для кадра (Apple Vision): `VNGeneratePersonSegmentationRequest` balanced, а для «невидимой стены»
/// без глубины ещё `VNGeneratePersonInstanceMaskRequest` — из маски убираются все, кроме самого крупного человека.
///
/// Работает, только когда эффекты просят `.personMask`. Vision считает на своей очереди и не держит обработку
/// кадра: к кадру прикладывается последняя готовая маска (отстаёт не больше чем на кадр), а пока Vision занят,
/// новые кадры его не ждут. Так Vision (10–17 мс) не входит в бюджет кадра 33 мс.
///
/// Vision запускается не чаще `minimumInterval` (15 раз в секунду): без предела он считал подряд почти на каждый
/// кадр и занимал ~20% процессора (замер 17.12). С Kinect (в требованиях есть глубина) Vision только уточняет
/// край маски глубины, поэтому там предел вдвое строже — `edgeOnlyFactor` — и качество `.fast`: на кадр
/// 6 мс вместо 17 и заметно меньше нагрузки на процессор, а внутри силуэта всё равно решает глубина.
public final class PersonMaskAnalyzer: FrameAnalyzer, @unchecked Sendable {
    public static let defaultMinimumInterval: TimeInterval = 1.0 / 15
    /// Во сколько раз реже Vision, когда маска — глубина Kinect, а Vision уточняет только край (7,5 раза в секунду).
    static let edgeOnlyFactor: Double = 2

    /// Вся маска (вебка) — `.balanced`; только край маски глубины (Kinect) — `.fast`.
    private let balancedSegmentation: VNGeneratePersonSegmentationRequest
    private let fastSegmentation: VNGeneratePersonSegmentationRequest
    private let instances = VNGeneratePersonInstanceMaskRequest()
    private let sequence = VNSequenceRequestHandler()
    private let visionQueue = DispatchQueue(label: "zorko.vision", qos: .userInteractive)
    private let lock = NSLock()
    private let minimumInterval: TimeInterval
    /// Часы для предела частоты; в тестах подставляются, чтобы не зависеть от скорости Vision.
    private let clock: @Sendable () -> TimeInterval

    // Только на потоке обработки.
    private var lastRequirements: FrameRequirements = []
    // Под `lock`.
    private var latestMask: CVPixelBuffer?
    private var busy = false
    /// Номер набора требований: маска, посчитанная для прежних требований, отбрасывается.
    private var generation = 0
    private var durations: [TimeInterval] = []
    private var lastStartedAt: TimeInterval = -.infinity
    private var runs = 0

    /// `minimumInterval` — не чаще одного распознавания за это время (0 — без предела, для тестов).
    public convenience init(minimumInterval: TimeInterval = PersonMaskAnalyzer.defaultMinimumInterval) {
        self.init(minimumInterval: minimumInterval) { ProcessInfo.processInfo.systemUptime }
    }

    /// `clock` — время в секундах (как `systemUptime`); для тестов.
    init(minimumInterval: TimeInterval, clock: @escaping @Sendable () -> TimeInterval) {
        self.minimumInterval = minimumInterval
        self.clock = clock
        balancedSegmentation = Self.segmentationRequest(.balanced)
        fastSegmentation = Self.segmentationRequest(.fast)
    }

    /// Качество сегментации по требованиям: с глубиной Vision уточняет только край — хватает `.fast`.
    public static func quality(for requirements: FrameRequirements) -> VNGeneratePersonSegmentationRequest.QualityLevel {
        requirements.contains(.depth) ? .fast : .balanced
    }

    /// Средняя длительность распознавания за последние кадры, мс (для замеров в отчёте).
    public var averageMilliseconds: Double {
        lock.withLock {
            durations.isEmpty ? 0 : durations.reduce(0, +) / Double(durations.count) * 1000
        }
    }

    public func analyze(_ frame: VideoFrame, requirements: FrameRequirements) -> VideoFrame {
        guard requirements.contains(.personMask) else {
            if !lastRequirements.isEmpty {
                reset()
                lastRequirements = []
            }
            return frame
        }
        if requirements != lastRequirements {
            reset()
            lastRequirements = requirements
        }
        let interval = requirements.contains(.depth) ? minimumInterval * Self.edgeOnlyFactor : minimumInterval
        startIfIdle(frame.pixelBuffer, largestOnly: requirements.contains(.largestPersonOnly),
                    quality: Self.quality(for: requirements), interval: interval)
        var result = frame
        result.personMask = lock.withLock { latestMask }
        return result
    }

    /// Сколько раз Vision запускался (для тестов).
    var runCount: Int {
        lock.withLock { runs }
    }

    /// Дождаться текущего распознавания (для тестов).
    func waitUntilIdle() {
        visionQueue.sync {}
    }
}

// MARK: - Private

private extension PersonMaskAnalyzer {
    static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "vision")
    /// Сегментация Vision одновременно из нескольких анализаторов небезопасна: при первом запуске в процессе
    /// `+[VNGenerateSemanticSegmentationCompoundRequest detectorTypeForSemanticSegmentationRequest]` гоняется
    /// между потоками и падает с EXC_BAD_ACCESS (крэш xctest на CI 21.12, прогон 50744460314). В приложении
    /// анализатор один, лок не мешает; в тестах их несколько параллельно.
    static let performLock = NSLock()

    func reset() {
        lock.withLock {
            generation += 1
            latestMask = nil
        }
    }

    static func segmentationRequest(
        _ quality: VNGeneratePersonSegmentationRequest.QualityLevel
    ) -> VNGeneratePersonSegmentationRequest {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = quality
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return request
    }

    func startIfIdle(_ pixelBuffer: CVPixelBuffer, largestOnly: Bool,
                     quality: VNGeneratePersonSegmentationRequest.QualityLevel, interval: TimeInterval) {
        let now = clock()
        let started: Int? = lock.withLock {
            // Первая маска после сброса считается сразу, дальше — не чаще `interval`.
            guard !busy, latestMask == nil || now - lastStartedAt >= interval else {
                return nil
            }
            busy = true
            lastStartedAt = now
            runs += 1
            return generation
        }
        guard let started else {
            return
        }
        let buffer = UncheckedBuffer(pixelBuffer)
        visionQueue.async { [self] in
            let began = ProcessInfo.processInfo.systemUptime
            let mask = mask(for: buffer.value, largestOnly: largestOnly, quality: quality)
            let duration = ProcessInfo.processInfo.systemUptime - began
            lock.withLock {
                if started == generation, let mask {
                    latestMask = mask
                }
                busy = false
                durations.append(duration)
                if durations.count > 30 {
                    durations.removeFirst()
                }
            }
        }
    }

    func mask(for pixelBuffer: CVPixelBuffer, largestOnly: Bool,
              quality: VNGeneratePersonSegmentationRequest.QualityLevel) -> CVPixelBuffer? {
        let segmentation = quality == .fast ? fastSegmentation : balancedSegmentation
        do {
            try Self.performLock.withLock {
                try sequence.perform(largestOnly ? [segmentation, instances] : [segmentation], on: pixelBuffer)
            }
        } catch {
            Self.log.error("vision failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        guard let mask = segmentation.results?.first?.pixelBuffer else {
            return nil
        }
        guard largestOnly else {
            // Копия: маску читают очереди обработки и маски, пока Vision считает следующую,
            // а свой выходной буфер Vision может переиспользовать.
            return MaskBuffers.make(width: CVPixelBufferGetWidth(mask), height: CVPixelBufferGetHeight(mask),
                                    bytes: MaskBuffers.bytes(of: mask))
        }
        guard let labels = instances.results?.first?.instanceMask else {
            // Людей не нашли: маска пустая, оставлять в кадре некого.
            return MaskMath.empty(like: mask)
        }
        return MaskMath.keepLargestInstance(mask: mask, labels: labels)
    }
}

/// Кадр для очереди Vision: буфер только читается.
private struct UncheckedBuffer: @unchecked Sendable {
    let value: CVPixelBuffer

    init(_ value: CVPixelBuffer) {
        self.value = value
    }
}

/// Операции над масками на процессоре — vImage и vDSP, без циклов по пикселям на Swift (пакет в отладочной
/// сборке компилируется без оптимизаций). Открыты для тестов на синтетических буферах.
enum MaskMath {
    /// Номер самого крупного экземпляра в карте меток (0 — фон); nil — людей нет.
    static func largestLabel(_ labels: CVPixelBuffer) -> UInt8? {
        var histogram = [vImagePixelCount](repeating: 0, count: 256)
        CVPixelBufferLockBaseAddress(labels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(labels, .readOnly) }
        var source = vImage_Buffer(data: CVPixelBufferGetBaseAddress(labels),
                                   height: vImagePixelCount(CVPixelBufferGetHeight(labels)),
                                   width: vImagePixelCount(CVPixelBufferGetWidth(labels)),
                                   rowBytes: CVPixelBufferGetBytesPerRow(labels))
        guard source.data != nil,
              vImageHistogramCalculation_Planar8(&source, &histogram, vImage_Flags(kvImageDoNotTile)) == kvImageNoError
        else {
            return nil
        }
        histogram[0] = 0
        guard let best = histogram.indices.max(by: { histogram[$0] < histogram[$1] }), histogram[best] > 0 else {
            return nil
        }
        return UInt8(best)
    }

    /// Убирает из маски людей, кроме самого крупного. Пиксели фона в карте меток (у неё разрешение ниже)
    /// не трогаем, иначе съедаются края самого крупного человека.
    static func keepLargestInstance(mask: CVPixelBuffer, labels: CVPixelBuffer) -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(mask), height = CVPixelBufferGetHeight(mask)
        guard let largest = largestLabel(labels) else {
            return MaskBuffers.make(width: width, height: height, bytes: [UInt8](repeating: 0, count: width * height))
        }
        // Метка → «оставить» (255) или «убрать» (0), затем масштаб до размера маски и умножение.
        var table = [Pixel_8](repeating: 0, count: 256)
        table[0] = 255
        table[Int(largest)] = 255
        let labelWidth = CVPixelBufferGetWidth(labels), labelHeight = CVPixelBufferGetHeight(labels)
        var keep = MaskBuffers.bytes(of: labels)
        // Без `Array(repeating:)`: в отладочной сборке он идёт поэлементно.
        let keepScaled = keep.withUnsafeMutableBytes { keepBytes in
            [UInt8](unsafeUninitializedCapacity: width * height) { scaledBytes, count in
                var buffer = vImage_Buffer(data: keepBytes.baseAddress, height: vImagePixelCount(labelHeight),
                                           width: vImagePixelCount(labelWidth), rowBytes: labelWidth)
                var scaled = vImage_Buffer(data: scaledBytes.baseAddress, height: vImagePixelCount(height),
                                           width: vImagePixelCount(width), rowBytes: width)
                vImageTableLookUp_Planar8(&buffer, &buffer, table, vImage_Flags(kvImageDoNotTile))
                vImageScale_Planar8(&buffer, &scaled, nil, vImage_Flags(kvImageEdgeExtend | kvImageDoNotTile))
                count = width * height
            }
        }
        let values = VectorConvert.floats(MaskBuffers.bytes(of: mask))
        let factors = vDSP.multiply(1 / 255, VectorConvert.floats(keepScaled))
        return MaskBuffers.make(width: width, height: height, bytes: VectorConvert.bytes(vDSP.multiply(values, factors)))
    }

    /// Пустая маска того же размера: оставлять в кадре некого.
    static func empty(like mask: CVPixelBuffer) -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(mask), height = CVPixelBufferGetHeight(mask)
        return MaskBuffers.make(width: width, height: height, bytes: [UInt8](repeating: 0, count: width * height))
    }
}
