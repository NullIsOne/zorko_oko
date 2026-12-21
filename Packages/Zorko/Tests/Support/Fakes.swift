import CoreMedia
import CoreVideo
import Foundation
import ZorkoCore
import ZorkoInput

/// Виртуальная камера для тестов: запоминает размеры кадров, которые ей отправили.
public final class FakeFrameSink: FrameSink, @unchecked Sendable {
    public let cameraName = "Fake Camera"
    public let formats: [OutputFormat]

    private let lock = NSLock()
    private var sent: [CGSize] = []
    private var lastSent: CVPixelBuffer?
    private var connected = false

    public init(formats: [OutputFormat] = [.hd1080]) {
        self.formats = formats
    }

    public var sentSizes: [CGSize] { lock.withLock { sent } }
    /// Последний кадр, ушедший в камеру.
    public var lastBuffer: CVPixelBuffer? { lock.withLock { lastSent } }
    public var isConnected: Bool { lock.withLock { connected } }
    public var isOutputInUse: Bool? { nil }

    @discardableResult
    public func connectIfNeeded() -> Bool {
        lock.withLock {
            connected = true
            return true
        }
    }

    public func send(_ pixelBuffer: CVPixelBuffer, time _: CMTime) {
        let size = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        lock.withLock {
            sent.append(size)
            lastSent = pixelBuffer
        }
    }

    public func disconnect() {
        lock.withLock { connected = false }
    }
}

/// Источник для тестов: запоминает вызовы и отдаёт кадры и состояния по команде.
public class FakeVideoSource: VideoSource, @unchecked Sendable {
    public enum Call: Equatable {
        case start
        case stop
        case stopAndWait
    }

    private let lock = NSLock()
    private var lockedCalls: [Call] = []
    private var lockedHandler: CaptureHandler?

    public init() {}

    public var calls: [Call] { lock.withLock { lockedCalls } }
    public var isStarted: Bool { lock.withLock { lockedCalls.last == .start } }

    public func start(handler: CaptureHandler) {
        lock.withLock {
            lockedHandler = handler
            lockedCalls.append(.start)
        }
    }

    public func stop() {
        lock.withLock { lockedCalls.append(.stop) }
    }

    public func stopAndWait(timeout _: TimeInterval) {
        lock.withLock { lockedCalls.append(.stopAndWait) }
    }

    /// Состояние так, как его прислал бы источник со своего потока, — через последний полученный handler.
    public func emit(_ state: CaptureState) {
        let handler = lock.withLock { lockedHandler }
        handler?.state(state)
    }

    public func emit(_ frame: VideoFrame) {
        let handler = lock.withLock { lockedHandler }
        handler?.frame(frame)
    }
}

/// Kinect для тестов: источник плюс режимы, мотор и индикатор.
public final class FakeKinect: FakeVideoSource, HasVideoModes, ProvidesDepth, HasInfraredProjector, Tiltable, HasIndicator,
    SamplesColorBrightness, @unchecked Sendable {
    private let stateLock = NSLock()
    private var lockedMode: VideoMode = .color
    private var lockedTilts: [Double] = []
    private var lockedIndicator: IndicatorState?
    private var lockedMotorRetries = 0
    private var lockedDepthEnabled = false
    private var lockedIRBrightness: Int?
    private var lockedColorSamples = 0
    private var lockedColorBrightness: Double?

    public var onMotorAvailability: (@Sendable (Bool) -> Void)?

    override public init() {}

    public var mode: VideoMode {
        get { stateLock.withLock { lockedMode } }
        set { stateLock.withLock { lockedMode = newValue } }
    }

    public var depthEnabled: Bool {
        get { stateLock.withLock { lockedDepthEnabled } }
        set { stateLock.withLock { lockedDepthEnabled = newValue } }
    }

    /// Что вернёт следующий замер яркости цветом (nil — замер не удался).
    public var colorBrightness: Double? {
        get { stateLock.withLock { lockedColorBrightness } }
        set { stateLock.withLock { lockedColorBrightness = newValue } }
    }

    public var colorSamples: Int { stateLock.withLock { lockedColorSamples } }

    public func sampleColorBrightness(completion: @escaping @Sendable (Double?) -> Void) {
        let value = stateLock.withLock {
            lockedColorSamples += 1
            return lockedColorBrightness
        }
        completion(value)
    }

    public var irBrightnessRange: ClosedRange<Int> { 1 ... 50 }

    public var irBrightness: Int? {
        get { stateLock.withLock { lockedIRBrightness } }
        set { stateLock.withLock { lockedIRBrightness = newValue } }
    }

    public var tiltRange: ClosedRange<Double> { -27 ... 27 }
    public var tilts: [Double] { stateLock.withLock { lockedTilts } }
    public var indicator: IndicatorState? { stateLock.withLock { lockedIndicator } }
    public var motorRetries: Int { stateLock.withLock { lockedMotorRetries } }

    public func setTilt(degrees: Double) {
        stateLock.withLock { lockedTilts.append(degrees) }
    }

    public func retryMotor() {
        stateLock.withLock { lockedMotorRetries += 1 }
    }

    public func setIndicator(_ state: IndicatorState) {
        stateLock.withLock { lockedIndicator = state }
    }
}

/// Ждёт, пока условие станет истинным (колбэки источников переходят на главный поток через `Task`).
/// Запас 10 с — на загруженный раннер CI; сбывшееся условие возвращается сразу, тест не замедляется.
@MainActor
public func eventually(timeout: TimeInterval = 10, _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !condition() {
        guard Date() < deadline else {
            return false
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}
