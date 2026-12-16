@preconcurrency import AVFoundation
import os
import ZorkoShared

/// Камера macOS в списке источников.
public struct CameraInfo: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let modelID: String
    public let manufacturer: String

    public init(id: String, name: String, modelID: String, manufacturer: String) {
        self.id = id
        self.name = name
        self.modelID = modelID
        self.manufacturer = manufacturer
    }

    public init(device: AVCaptureDevice) {
        self.init(id: device.uniqueID, name: device.localizedName,
                  modelID: device.modelID, manufacturer: device.manufacturer)
    }
}

public enum CameraList {
    /// Камеры, в которые мы сами выводим картинку («Zorko Camera», мост через OBS Virtual Camera),
    /// не должны попадать в источники, иначе получится петля.
    public static func isOwnOutput(_ camera: CameraInfo) -> Bool {
        camera.name == ZorkoIdentity.cameraName
            || camera.modelID == ZorkoIdentity.cameraModel
            || camera.manufacturer == ZorkoIdentity.manufacturer
            || camera.name == ObsVirtualCameraSink.deviceName
    }

    public static func filtered(_ cameras: [CameraInfo]) -> [CameraInfo] {
        cameras.filter { !isOwnOutput($0) }
    }

    public static let deviceTypes: [AVCaptureDevice.DeviceType] = [
        .builtInWideAngleCamera, .external, .continuityCamera,
    ]

    /// Внешние, встроенные и Continuity-камеры без «Zorko Camera».
    public static func available() -> [CameraInfo] {
        let session = AVCaptureDevice.DiscoverySession(deviceTypes: deviceTypes,
                                                       mediaType: .video, position: .unspecified)
        return filtered(session.devices.map(CameraInfo.init(device:)))
    }
}

/// Кандидат формата камеры, чтобы выбор лучшего формата можно было проверить тестом.
public struct CameraFormatCandidate: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let maxFrameRate: Double

    public init(width: Int, height: Int, maxFrameRate: Double) {
        self.width = width
        self.height = height
        self.maxFrameRate = maxFrameRate
    }

    /// Лучший формат не больше `limitWidth`×`limitHeight`: сначала те, что дают ≥ 25 к/с,
    /// среди них наибольший по площади. Если ни один не влез в предел — самый маленький.
    public static func bestIndex(_ formats: [CameraFormatCandidate],
                                 limitWidth: Int = 1280, limitHeight: Int = 720) -> Int? {
        guard !formats.isEmpty else {
            return nil
        }
        let fitting = formats.indices.filter { formats[$0].width <= limitWidth && formats[$0].height <= limitHeight }
        guard !fitting.isEmpty else {
            return formats.indices.min { formats[$0].width * formats[$0].height < formats[$1].width * formats[$1].height }
        }
        let smooth = fitting.filter { formats[$0].maxFrameRate >= 25 }
        let pool = smooth.isEmpty ? fitting : smooth
        return pool.max { a, b in
            let areaA = formats[a].width * formats[a].height, areaB = formats[b].width * formats[b].height
            if areaA != areaB {
                return areaA < areaB
            }
            return formats[a].maxFrameRate < formats[b].maxFrameRate
        }
    }
}

/// Камера macOS через AVFoundation. Отдаёт BGRA. Если камеру отключили — состояние `waitingForDevice`,
/// а когда она снова появится, захват поднимается сам.
public final class SystemCameraSource: NSObject, CaptureSource, @unchecked Sendable {
    public let cameraID: String

    private let queue = DispatchQueue(label: "zorko.systemcamera.session")
    private let frameQueue = DispatchQueue(label: "zorko.systemcamera.frames", qos: .userInteractive)

    private let lock = NSLock()
    // Под `lock`: читается и с потока кадров.
    private var lockedHandler: CaptureHandler?
    private var reportedRunning = false

    // Только на `queue`.
    private var session: AVCaptureSession?
    private var sessionErrorObserver: NSObjectProtocol?
    private var observers: [NSObjectProtocol] = []
    private var active = false

    public init(cameraID: String) {
        self.cameraID = cameraID
    }

    public func start(handler: CaptureHandler) {
        queue.async { [self] in
            lock.withLock { lockedHandler = handler }
            guard !active else {
                return
            }
            active = true
            observeDevices()
            startSession()
        }
    }

    public func stop() {
        queue.async { [self] in
            active = false
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
            stopSession()
            handler?.state(.stopped)
        }
    }
}

// MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

extension SystemCameraSource: AVCaptureVideoDataOutputSampleBufferDelegate {
    public func captureOutput(_: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                              from _: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }
        let (handler, firstFrame) = lock.withLock { () -> (CaptureHandler?, Bool) in
            defer { reportedRunning = true }
            return (lockedHandler, !reportedRunning)
        }
        if firstFrame {
            handler?.state(.running)
        }
        handler?.frame(VideoFrame(pixelBuffer: pixelBuffer,
                                  time: CMSampleBufferGetPresentationTimeStamp(sampleBuffer)))
    }
}

// MARK: - Private

private extension SystemCameraSource {
    var handler: CaptureHandler? { lock.withLock { lockedHandler } }

    func observeDevices() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification,
                                            object: nil, queue: nil) { [weak self] note in
            guard let self, (note.object as? AVCaptureDevice)?.uniqueID == cameraID else {
                return
            }
            queue.async {
                guard self.active else {
                    return
                }
                self.stopSession()
                self.handler?.state(.waitingForDevice)
            }
        })
        observers.append(center.addObserver(forName: AVCaptureDevice.wasConnectedNotification,
                                            object: nil, queue: nil) { [weak self] note in
            guard let self, (note.object as? AVCaptureDevice)?.uniqueID == cameraID else {
                return
            }
            queue.async {
                guard self.active, self.session == nil else {
                    return
                }
                self.startSession()
            }
        })
    }

    static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "camera")
    static let deniedMessage = "Нет разрешения «Камера» для Zorko Oko"

    /// Запуск с проверкой разрешения «Камера»: в первый раз macOS спросит пользователя,
    /// при отказе ждём, пока разрешение включат в настройках, и запускаемся сами.
    func startSession() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            startAuthorizedSession()
        case .notDetermined:
            handler?.state(.starting(attempt: 1))
            AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
                guard let self else {
                    return
                }
                queue.async {
                    if self.active, self.session == nil {
                        self.startSession()
                    }
                }
            }
        default:
            handler?.state(.failed(Self.deniedMessage))
            waitForPermission()
        }
    }

    /// Пока разрешения нет, проверяем раз в 2 с.
    func waitForPermission() {
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, active, session == nil else {
                return
            }
            if AVCaptureDevice.authorizationStatus(for: .video) == .authorized {
                startSession()
            } else {
                waitForPermission()
            }
        }
    }

    func startAuthorizedSession() {
        guard let device = AVCaptureDevice(uniqueID: cameraID) else {
            handler?.state(.waitingForDevice)
            return
        }
        handler?.state(.starting(attempt: 1))
        let session = AVCaptureSession()
        session.beginConfiguration()
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                throw CameraError.cannotAdd
            }
            session.addInput(input)
        } catch {
            session.commitConfiguration()
            handler?.state(.failed("Камера «\(device.localizedName)» не открылась: \(error.localizedDescription)"))
            return
        }
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: frameQueue)
        if session.canAddOutput(output) {
            session.addOutput(output)
        }
        session.commitConfiguration()
        // На macOS формат устройства задаётся после добавления входа; сессия сама переходит на него.
        configureBestFormat(device)

        sessionErrorObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil
        ) { [weak self] note in
            guard let self else {
                return
            }
            Self.log.error("session runtime error: \(String(describing: note.userInfo), privacy: .public)")
            queue.asyncAfter(deadline: .now() + 1) {
                guard self.active else {
                    return
                }
                self.stopSession()
                self.startSession()
            }
        }
        lock.withLock { reportedRunning = false }
        self.session = session
        session.startRunning()
    }

    func stopSession() {
        if let sessionErrorObserver {
            NotificationCenter.default.removeObserver(sessionErrorObserver)
        }
        sessionErrorObserver = nil
        session?.stopRunning()
        session = nil
    }

    func configureBestFormat(_ device: AVCaptureDevice) {
        let formats = device.formats
        let candidates = formats.map { format -> CameraFormatCandidate in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let fps = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
            return CameraFormatCandidate(width: Int(dims.width), height: Int(dims.height), maxFrameRate: fps)
        }
        guard let index = CameraFormatCandidate.bestIndex(candidates), (try? device.lockForConfiguration()) != nil
        else {
            return
        }
        let format = formats[index]
        device.activeFormat = format
        if format.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 }) {
            device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
        }
        device.unlockForConfiguration()
        let chosen = candidates[index]
        Self.log.notice("""
        \(device.localizedName, privacy: .private): \(chosen.width)x\(chosen.height), до \(chosen.maxFrameRate) к/с
        """)
    }

    enum CameraError: Error {
        case cannotAdd
    }
}
