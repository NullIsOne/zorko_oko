import Foundation
import ZorkoCore

/// Источник кадров: Kinect, вебка, позже другие устройства. Возможности сверх кадров —
/// отдельные протоколы (`HasVideoModes`, `Tiltable`, `HasIndicator`), поэтому UI показывает
/// только то, что устройство умеет.
public protocol VideoSource: AnyObject, Sendable {
    func start(handler: CaptureHandler)
    func stop()
    /// Остановить и дождаться закрытия устройства (при выходе из приложения).
    func stopAndWait(timeout: TimeInterval)
}

public extension VideoSource {
    func stopAndWait(timeout _: TimeInterval) {
        stop()
    }
}

/// Что отдаёт видеопоток устройства.
public enum VideoMode: String, CaseIterable, Sendable, Codable {
    case color
    case infrared

    public var title: String { self == .color ? "Цвет" : "ИК" }
}

/// Устройство с несколькими видеорежимами (Kinect: цвет или ИК). Режим меняется на лету.
public protocol HasVideoModes: AnyObject, Sendable {
    var mode: VideoMode { get set }
}

/// Мотор наклона.
public protocol Tiltable: AnyObject, Sendable {
    var tiltRange: ClosedRange<Double> { get }
    func setTilt(degrees: Double)
    /// Переоткрыть устройство вместе с мотором, если в прошлый раз мотор не захватился.
    func retryMotor()
    /// Доступен ли мотор. Вызывается на потоке устройства.
    var onMotorAvailability: (@Sendable (Bool) -> Void)? { get set }
}

/// Устройство с картой глубины (Kinect). Поток глубины включается, только когда он нужен эффектам:
/// без него нагрузка на USB и процессор как в 0.1. Глубина приходит в `VideoFrame.depth`.
public protocol ProvidesDepth: AnyObject, Sendable {
    var depthEnabled: Bool { get set }
}

/// ИК-проектор с регулируемой яркостью (Kinect 1473, `freenect_set_ir_brightness`). Тусклее проектор —
/// меньше точек узора на ИК-картинке ночью, но хуже глубина.
public protocol HasInfraredProjector: AnyObject, Sendable {
    var irBrightnessRange: ClosedRange<Int> { get }
    /// nil — яркость не трогаем (как выставила прошивка).
    var irBrightness: Int? { get set }
}

/// Короткий замер яркости цветной камерой, пока видеопоток в ИК (ночной режим): ИК-картинка о свете в комнате
/// не говорит — светодиодные лампы почти не дают инфракрасного.
public protocol SamplesColorBrightness: AnyObject, Sendable {
    /// Переключиться в цвет на долю секунды, померить среднюю яркость (0…1) и вернуться в ИК. Кадры замера
    /// в выход не идут. `completion` — на потоке устройства; nil — замер не удался или поток не в ИК.
    func sampleColorBrightness(completion: @escaping @Sendable (Double?) -> Void)
}

/// Индикатор записи на устройстве.
public enum IndicatorState: Sendable, Equatable {
    /// Камера свободна (или индикатор выключен в настройках).
    case idle
    /// Камеру читает приложение звонка.
    case recording
}

/// Устройство с индикатором записи (светодиод Kinect).
public protocol HasIndicator: AnyObject, Sendable {
    func setIndicator(_ state: IndicatorState)
}

/// Всё, что умеет Kinect, без привязки к libfreenect: сервисы приложения работают с ним через этот тип,
/// а тесты — с фейком.
public typealias KinectDevice = HasIndicator & HasInfraredProjector & HasVideoModes & ProvidesDepth
    & SamplesColorBrightness & Tiltable & VideoSource
