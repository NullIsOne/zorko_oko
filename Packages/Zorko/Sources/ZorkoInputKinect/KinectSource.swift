import CLibFreenect
import CoreMedia
import Foundation
import os
import ZorkoCore
import ZorkoInput
import ZorkoKinectDevice

private let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "kinect")

/// Kinect для Xbox 360 через libfreenect: видеопоток (цвет 640×480 или ИК 640×488 → 640×480),
/// по запросу поток глубины, плюс мотор наклона и светодиод.
///
/// Само устройство — `KinectConnection` из ZorkoKinectDevice: его же открывает звук (`KinectAudioSource`),
/// там поток libfreenect, повторы запуска, мотор и светодиод. Здесь — видео, глубина и их сторожа.
///
/// Глубина (этап 0.2) идёт параллельно с видео и кладётся в `VideoFrame.depth`. С цветом — режим
/// `FREENECT_DEPTH_REGISTERED` (миллиметры, совмещённые с цветом 640×480), с ИК — `FREENECT_DEPTH_MM`:
/// он снят той же ИК-камерой, поэтому совпадает с ИК-картинкой с точностью до сдвига `infraredDepthOffset`.
/// Поток глубины включается, только когда он нужен эффектам; если он встал, перезапускается сам.
public final class KinectSource: KinectDevice, KinectClient, @unchecked Sendable {
    public static let tiltRange: ClosedRange<Double> = KinectConnection.tiltRange
    /// Яркость ИК-проектора 1473 (`freenect_set_ir_brightness`).
    public static let irBrightnessRange: ClosedRange<Int> = 1 ... 50

    public let connection: KinectConnection
    private let lock = NSLock()

    // Под `lock`.
    private var handler: CaptureHandler?
    /// Обработчик заменили на ходу (Kinect из источника стал датчиком или наоборот): новому сообщить `.running`.
    private var handlerReplaced = false
    private var desiredMode: VideoMode
    private var desiredDepth = false
    private var desiredIRBrightness: Int?
    private var pendingColorSample: (@Sendable (Double?) -> Void)?

    // Только на потоке Kinect.
    private var state: StreamState?
    private var lastFrameAt: TimeInterval?
    private var reportedRunning = false
    private let pool = PixelBufferPool(width: 640, height: 480)
    private var latestDepth: DepthFrame?
    /// Идёт замер яркости цветом (поток Kinect).
    private var colorSample: ColorSample?
    private var lastDepthAt: TimeInterval?

    public init(mode: VideoMode = .color, connection: KinectConnection = KinectConnection()) {
        self.desiredMode = mode
        self.connection = connection
    }

    deinit {
        connection.detach(self)
    }

    // MARK: - Управление (с любого потока)

    /// Доступен ли мотор (и светодиод). Вызывается на потоке Kinect.
    public var onMotorAvailability: (@Sendable (Bool) -> Void)? {
        get { connection.onMotorAvailability }
        set { connection.onMotorAvailability = newValue }
    }

    public var tiltRange: ClosedRange<Double> { Self.tiltRange }

    public var irBrightnessRange: ClosedRange<Int> { Self.irBrightnessRange }

    public var irBrightness: Int? {
        get { lock.withLock { desiredIRBrightness } }
        set {
            let range = Self.irBrightnessRange
            lock.withLock { desiredIRBrightness = newValue.map { min(max($0, range.lowerBound), range.upperBound) } }
        }
    }

    public func sampleColorBrightness(completion: @escaping @Sendable (Double?) -> Void) {
        lock.withLock {
            // Новый запрос заменяет прежний, который ещё не начался.
            pendingColorSample?(nil)
            pendingColorSample = completion
        }
    }

    public var depthEnabled: Bool {
        get { lock.withLock { desiredDepth } }
        set { lock.withLock { desiredDepth = newValue } }
    }

    public var mode: VideoMode {
        get { lock.withLock { desiredMode } }
        set { lock.withLock { desiredMode = newValue } }
    }

    public func setTilt(degrees: Double) {
        connection.setTilt(degrees: degrees)
    }

    /// Индикатор записи на светодиоде; применяется, пока мотор (и светодиод) доступен.
    public func setIndicator(_ indicator: IndicatorState) {
        connection.setRecordingIndicator(indicator == .recording)
    }

    /// Остановить и дождаться закрытия устройства (при выходе из приложения: вернуть светодиод в зелёный).
    public func stopAndWait(timeout: TimeInterval) {
        stop()
        connection.waitUntilClosed(timeout: timeout)
    }

    /// Переоткрыть Kinect вместе с мотором (если в прошлый раз мотор не захватился).
    public func retryMotor() {
        connection.retryMotor()
    }

    /// Уже запущенный Kinect не переоткрывается: кадры просто пойдут новому обработчику.
    public func start(handler: CaptureHandler) {
        lock.withLock {
            self.handler = handler
            handlerReplaced = true
        }
        connection.attach(self)
    }

    public func stop() {
        connection.detach(self)
    }

    // MARK: - KinectClient (поток Kinect)

    public var subdevices: KinectSubdevices { .camera }

    public func kinectOpened(_ device: KinectOpenedDevice, connection _: KinectConnection) -> KinectSessionEnd? {
        guard device.hasCamera else {
            return .failed
        }
        var state = StreamState(mode: mode)
        guard startVideo(device.device, mode: state.mode) else {
            log.error("start video failed, mode \(state.mode.rawValue, privacy: .public)")
            return .failed
        }
        log.notice("video started, mode \(state.mode.rawValue, privacy: .public), motor \(device.hasMotor)")
        state.startedAt = ProcessInfo.processInfo.systemUptime
        self.state = state
        return nil
    }

    public func kinectTick(_ device: KinectOpenedDevice, connection: KinectConnection, now _: TimeInterval) -> KinectSessionEnd? {
        guard var state else {
            return nil
        }
        defer { self.state = state }
        if lastFrameAt != nil {
            state.gotFrames = true
            connection.markData()
        }
        return applyRequests(device.device, state: &state)
            ?? checkWatchdog(device.device, state: &state)
            ?? checkDepthWatchdog(device.device, state: &state)
    }

    public func kinectClosing(_ device: KinectOpenedDevice) {
        if var state {
            stopStreams(device.device, state: &state)
        }
        state = nil
        if let sample = colorSample {
            // Сессия закончилась посреди замера: сообщить, что замера не будет.
            colorSample = nil
            sample.completion(nil)
        }
    }

    public func kinectStateChanged(_ state: CaptureState) {
        emit(state)
    }

    public func kinectVideo(_ device: OpaquePointer, data: UnsafeMutableRawPointer) {
        handleVideo(dev: device, data: data)
    }

    public func kinectDepth(_ device: OpaquePointer, data: UnsafeMutableRawPointer) {
        handleDepth(dev: device, data: data)
    }
}

// MARK: - Private

private extension KinectSource {
    var policy: RetryPolicy { connection.retryPolicy }

    func emit(_ state: CaptureState) {
        let handler = lock.withLock { self.handler }
        handler?.state(state)
    }

    /// Состояние запущенного видеопотока внутри сессии.
    struct StreamState {
        var mode: VideoMode
        var startedAt = ProcessInfo.processInfo.systemUptime
        var gotFrames = false
        var depthOn = false
        var depthStartedAt: TimeInterval = 0
        /// Перезапуски вставшей глубины подряд; после `maxDepthRestarts` переоткрываем Kinect целиком.
        var depthRestarts = 0
        /// Яркость проектора, выставленная в этой сессии (nil — не трогали).
        var irBrightness: Int?
    }

    static let maxDepthRestarts = 3
    /// Глубина старше этого к видеокадру не прикладывается.
    static let depthMaxAge: TimeInterval = 0.1
    /// Сдвиг глубины (`FREENECT_DEPTH_MM`) относительно ИК-картинки 640×480 в пикселях.
    /// ИК 640×488 обрезается до 480 строк сверху, глубина снята той же камерой.
    static let infraredDepthOffset = (x: 0, y: 0)

    /// Смена режима, глубина, яркость проектора и замер яркости — всё на потоке Kinect.
    func applyRequests(_ dev: OpaquePointer, state: inout StreamState) -> KinectSessionEnd? {
        let now = ProcessInfo.processInfo.systemUptime
        let (wantedMode, wantedDepth) = lock.withLock { (desiredMode, desiredDepth) }
        applyIRBrightness(dev, state: &state)
        if let end = applyColorSample(dev, state: &state, now: now) {
            return end
        }
        if colorSample != nil {
            // Пока идёт замер, режим и глубину не трогаем: вернёмся в ИК и применим запросы потом.
            return nil
        }
        if wantedMode != state.mode {
            let oldMode = state.mode
            log.notice("mode \(oldMode.rawValue, privacy: .public) -> \(wantedMode.rawValue, privacy: .public)")
            freenect_stop_video(dev)
            state.mode = wantedMode
            guard startVideo(dev, mode: state.mode) else {
                return .failed
            }
            state.startedAt = now
            if state.depthOn {
                // Режим глубины зависит от видео: совмещённая с цветом или с ИК-камерой.
                stopDepth(dev, state: &state)
                startDepth(dev, state: &state, now: now)
            }
        }
        if wantedDepth != state.depthOn {
            if wantedDepth {
                startDepth(dev, state: &state, now: now)
            } else {
                stopDepth(dev, state: &state)
            }
        }
        return nil
    }

    func checkWatchdog(_ dev: OpaquePointer, state: inout StreamState) -> KinectSessionEnd? {
        let now = ProcessInfo.processInfo.systemUptime
        guard policy.isStalled(now: now, startedAt: state.startedAt, lastFrameAt: lastFrameAt) else {
            return nil
        }
        let gotFrames = state.gotFrames
        log.notice("watchdog: no frames, got frames before \(gotFrames)")
        // Потоки остановит `kinectClosing` перед закрытием устройства.
        return state.gotFrames ? .lost : .failed
    }

    /// Глубина встала при живом видео: перезапускаем только её, а после нескольких неудач подряд —
    /// весь Kinect (как сторож видео из 0.1).
    func checkDepthWatchdog(_ dev: OpaquePointer, state: inout StreamState) -> KinectSessionEnd? {
        let now = ProcessInfo.processInfo.systemUptime
        guard state.depthOn,
              policy.isStalled(now: now, startedAt: state.depthStartedAt, lastFrameAt: lastDepthAt)
        else {
            return nil
        }
        state.depthRestarts += 1
        let restarts = state.depthRestarts
        log.notice("depth watchdog: no depth frames, restart \(restarts)")
        guard state.depthRestarts <= Self.maxDepthRestarts else {
            return state.gotFrames ? .lost : .failed
        }
        stopDepth(dev, state: &state)
        startDepth(dev, state: &state, now: now)
        state.depthRestarts = restarts
        return nil
    }

    /// Яркость проектора меняется на лету, по камере (мотор не нужен).
    func applyIRBrightness(_ dev: OpaquePointer, state: inout StreamState) {
        let wanted = lock.withLock { desiredIRBrightness }
        guard let wanted, wanted != state.irBrightness else {
            return
        }
        let result = freenect_set_ir_brightness(dev, UInt16(wanted))
        log.notice("ir brightness \(wanted) -> \(result), now \(freenect_get_ir_brightness(dev))")
        state.irBrightness = wanted
    }

    func stopStreams(_ dev: OpaquePointer, state: inout StreamState) {
        stopDepth(dev, state: &state)
        freenect_stop_video(dev)
    }

    func startDepth(_ dev: OpaquePointer, state: inout StreamState, now: TimeInterval) {
        let mode = state.mode
        let format = mode == .color ? FREENECT_DEPTH_REGISTERED : FREENECT_DEPTH_MM
        let frameMode = freenect_find_depth_mode(FREENECT_RESOLUTION_MEDIUM, format)
        latestDepth = nil
        lastDepthAt = nil
        state.depthStartedAt = now
        state.depthRestarts = 0
        guard frameMode.is_valid != 0, freenect_set_depth_mode(dev, frameMode) >= 0,
              freenect_start_depth(dev) >= 0
        else {
            // Сторож глубины повторит запуск.
            log.error("start depth failed, mode \(mode.rawValue, privacy: .public)")
            state.depthOn = true
            return
        }
        log.notice("depth started, \(mode == .color ? "registered" : "mm", privacy: .public)")
        state.depthOn = true
    }

    func stopDepth(_ dev: OpaquePointer, state: inout StreamState) {
        guard state.depthOn else {
            return
        }
        freenect_stop_depth(dev)
        state.depthOn = false
        latestDepth = nil
        lastDepthAt = nil
        log.notice("depth stopped")
    }

    func handleDepth(dev: OpaquePointer, data: UnsafeMutableRawPointer) {
        let mode = freenect_get_current_depth_mode(dev)
        let width = Int(mode.width), height = Int(mode.height)
        guard width > 0, height > 0 else {
            return
        }
        let count = width * height
        // Копия одним memcpy: в отладочной сборке создание массива из последовательности идёт поэлементно.
        var millimeters = [UInt16](unsafeUninitializedCapacity: count) { buffer, initialized in
            buffer.baseAddress?.update(from: data.assumingMemoryBound(to: UInt16.self), count: count)
            initialized = count
        }
        if mode.depth_format == FREENECT_DEPTH_MM {
            millimeters = Self.shifted(millimeters, width: width, height: height,
                                       dx: Self.infraredDepthOffset.x, dy: Self.infraredDepthOffset.y)
        }
        latestDepth = DepthFrame(width: width, height: height, millimeters: millimeters)
        lastDepthAt = ProcessInfo.processInfo.systemUptime
    }

    /// Замер яркости цветом в ИК-режиме: переключиться в цвет, дождаться, пока цветная камера подстроит
    /// экспозицию (`colorSampleSkipFrames`), усреднить несколько кадров и вернуться в ИК.
    func applyColorSample(_ dev: OpaquePointer, state: inout StreamState, now: TimeInterval) -> KinectSessionEnd? {
        if var sample = colorSample {
            let timedOut = now - sample.startedAt > Self.colorSampleTimeout
            guard sample.isComplete || timedOut else {
                return nil
            }
            let brightness = sample.isComplete ? sample.average : nil
            colorSample = nil
            sample.frames = 0
            log.notice("color sample \(brightness.map { String(format: "%.2f", $0) } ?? "failed", privacy: .public), back to IR")
            sample.completion(brightness)
            freenect_stop_video(dev)
            guard switchVideo(dev, to: .infrared) else {
                return .failed
            }
            state.startedAt = now
            return nil
        }
        let request = lock.withLock { () -> (@Sendable (Double?) -> Void)? in
            defer { pendingColorSample = nil }
            return pendingColorSample
        }
        guard let request else {
            return nil
        }
        guard state.mode == .infrared else {
            request(nil)
            return nil
        }
        log.notice("color sample: switching to color briefly")
        freenect_stop_video(dev)
        guard switchVideo(dev, to: .color) else {
            request(nil)
            return .failed
        }
        state.startedAt = now
        colorSample = ColorSample(completion: request, startedAt: now)
        return nil
    }

    /// Смена формата видео без сброса «кадры идут»: замер яркости не должен выглядеть как перезапуск.
    func switchVideo(_ dev: OpaquePointer, to mode: VideoMode) -> Bool {
        let format = mode == .color ? FREENECT_VIDEO_RGB : FREENECT_VIDEO_IR_8BIT
        let frameMode = freenect_find_video_mode(FREENECT_RESOLUTION_MEDIUM, format)
        guard frameMode.is_valid != 0, freenect_set_video_mode(dev, frameMode) >= 0 else {
            return false
        }
        lastFrameAt = nil
        return freenect_start_video(dev) >= 0
    }

    func startVideo(_ dev: OpaquePointer, mode: VideoMode) -> Bool {
        let format = mode == .color ? FREENECT_VIDEO_RGB : FREENECT_VIDEO_IR_8BIT
        let frameMode = freenect_find_video_mode(FREENECT_RESOLUTION_MEDIUM, format)
        guard frameMode.is_valid != 0, freenect_set_video_mode(dev, frameMode) >= 0 else {
            return false
        }
        lastFrameAt = nil
        reportedRunning = false
        return freenect_start_video(dev) >= 0
    }

    func handleVideo(dev: OpaquePointer, data: UnsafeMutableRawPointer) {
        let mode = freenect_get_current_video_mode(dev)
        let width = Int(mode.width), height = Int(mode.height)
        guard width == 640, let buffer = pool.make() else {
            return
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
            if mode.video_format == FREENECT_VIDEO_IR_8BIT {
                PixelConvert.gray8ToBGRA(source: data, width: width, rows: min(height, 480),
                                         destination: base, destinationBytesPerRow: rowBytes)
            } else {
                PixelConvert.rgb24ToBGRA(source: data, width: width, height: min(height, 480),
                                         destination: base, destinationBytesPerRow: rowBytes)
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])

        lastFrameAt = ProcessInfo.processInfo.systemUptime
        if colorSample != nil {
            // Кадры замера в выход не идут: в звонке на долю секунды замирает последний ИК-кадр.
            if mode.video_format == FREENECT_VIDEO_RGB {
                colorSample?.add(Self.averageLuma(rgb: data, width: width, height: min(height, 480)))
            }
            return
        }
        let replaced = lock.withLock {
            defer { handlerReplaced = false }
            return handlerReplaced
        }
        if !reportedRunning || replaced {
            reportedRunning = true
            emit(.running)
        }
        let handler = lock.withLock { self.handler }
        handler?.frame(VideoFrame(pixelBuffer: buffer, depth: freshDepth(now: lastFrameAt ?? 0)))
    }

    func freshDepth(now: TimeInterval) -> DepthFrame? {
        guard let lastDepthAt, now - lastDepthAt <= Self.depthMaxAge else {
            return nil
        }
        return latestDepth
    }
}

// MARK: - Глубина

extension KinectSource {
    /// Сдвигает карту глубины на `dx`, `dy` пикселей; открывшийся край — без данных (0).
    static func shifted(_ millimeters: [UInt16], width: Int, height: Int, dx: Int, dy: Int) -> [UInt16] {
        guard dx != 0 || dy != 0 else {
            return millimeters
        }
        var result = [UInt16](repeating: DepthFrame.noValue, count: millimeters.count)
        for y in 0 ..< height {
            let sourceY = y - dy
            guard sourceY >= 0, sourceY < height else {
                continue
            }
            for x in 0 ..< width {
                let sourceX = x - dx
                guard sourceX >= 0, sourceX < width else {
                    continue
                }
                result[y * width + x] = millimeters[sourceY * width + sourceX]
            }
        }
        return result
    }
}

// MARK: - Замер яркости цветом

extension KinectSource {
    /// Первые кадры после переключения цветная камера подстраивает экспозицию — их пропускаем.
    static let colorSampleSkipFrames = 6
    /// Сколько кадров усредняем после пропуска.
    static let colorSampleFrames = 4
    /// Нет цветных кадров столько секунд — замер не удался, возвращаемся в ИК.
    static let colorSampleTimeout: TimeInterval = 2

    struct ColorSample {
        let completion: @Sendable (Double?) -> Void
        let startedAt: TimeInterval
        var frames = 0
        var sum = 0.0
        var counted = 0

        var isComplete: Bool { counted >= KinectSource.colorSampleFrames }
        var average: Double { counted == 0 ? 0 : sum / Double(counted) }

        mutating func add(_ brightness: Double) {
            frames += 1
            guard frames > KinectSource.colorSampleSkipFrames, !isComplete else {
                return
            }
            sum += brightness
            counted += 1
        }
    }

    /// Средняя яркость RGB24-кадра 0…1 по сетке через `step` пикселей (около 5 тысяч точек на 640×480).
    static func averageLuma(rgb: UnsafeRawPointer, width: Int, height: Int, step: Int = 8) -> Double {
        let pixels = rgb.assumingMemoryBound(to: UInt8.self)
        var sum = 0, count = 0
        for y in stride(from: 0, to: height, by: step) {
            for x in stride(from: 0, to: width, by: step) {
                let index = (y * width + x) * 3
                // Яркость по Rec. 601 в целых: (77 R + 150 G + 29 B) / 256.
                sum += (77 * Int(pixels[index]) + 150 * Int(pixels[index + 1]) + 29 * Int(pixels[index + 2])) >> 8
                count += 1
            }
        }
        return count == 0 ? 0 : Double(sum) / Double(count) / 255
    }
}
