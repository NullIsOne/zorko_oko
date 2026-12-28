import Observation
import ZorkoInput

/// Управление Kinect: режим «Цвет / ИК», наклон, индикатор записи на светодиоде.
/// Работает с `KinectDevice`, поэтому в тестах вместо libfreenect — фейк.
@MainActor @Observable
public final class KinectControls {
    public private(set) var motorAvailable = false
    public var tilt: Double = 0

    public var mode: VideoMode {
        didSet {
            settings.kinectMode = mode
            device.mode = mode
            onModeChange?(mode)
        }
    }

    /// Смена режима «Цвет / ИК» (эффектам важно: в ИК края маски только по глубине).
    @ObservationIgnored public var onModeChange: ((VideoMode) -> Void)?
    /// Мотор наклонил камеру: сдвинулся весь кадр (эталон осанки больше не годится).
    @ObservationIgnored public var onTiltChange: (() -> Void)?

    /// Светодиод мигает красным, пока камеру читает звонок, и горит зелёным в покое.
    public var recordingIndicator: Bool {
        didSet {
            settings.recordingIndicator = recordingIndicator
            updateIndicator()
        }
    }

    @ObservationIgnored private let device: any KinectDevice
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private var outputInUse: Bool?
    @ObservationIgnored private var kinectRunning = false
    /// Последний заданный наклон; nil — в этом запуске не задавали, где мотор — неизвестно.
    @ObservationIgnored private var appliedTilt: Double?

    public init(device: any KinectDevice, settings: SettingsStore) {
        self.device = device
        self.settings = settings
        self.mode = settings.kinectMode
        self.recordingIndicator = settings.recordingIndicator
        device.mode = mode
        device.onMotorAvailability = { [weak self] available in
            Task { @MainActor in
                self?.motorAvailable = available
            }
        }
    }

    public var tiltRange: ClosedRange<Double> { device.tiltRange }

    public func applyTilt() {
        device.setTilt(degrees: tilt)
        if tilt != appliedTilt {
            appliedTilt = tilt
            onTiltChange?()
        }
    }

    public func retryMotor() {
        device.retryMotor()
    }

    /// Читает ли камеру приложение звонка (nil — определить нельзя, см. `FrameSink.isOutputInUse`).
    public func outputInUseChanged(_ inUse: Bool?) {
        outputInUse = inUse
        updateIndicator()
    }

    /// Выбран ли Kinect и отдаёт ли он кадры.
    public func kinectRunningChanged(_ running: Bool) {
        kinectRunning = running
        updateIndicator()
    }

    /// Звонок читает камеру → мигает красным. Если это определить нельзя, считаем «идёт запись»,
    /// пока Kinect отдаёт кадры. Индикатор выключен → ровный зелёный.
    nonisolated public static func indicator(enabled: Bool, outputInUse: Bool?, kinectRunning: Bool) -> IndicatorState {
        let inUse = outputInUse ?? kinectRunning
        return enabled && inUse ? .recording : .idle
    }
}

// MARK: - Private

private extension KinectControls {
    func updateIndicator() {
        device.setIndicator(Self.indicator(enabled: recordingIndicator, outputInUse: outputInUse,
                                           kinectRunning: kinectRunning))
    }
}
