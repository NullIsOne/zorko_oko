import CoreMedia
import CoreVideo

/// Куда уходят готовые кадры: виртуальная камера, которую видят Zoom, Телемост и браузеры.
/// Протокол лежит в ZorkoCore: конвейер (ZorkoProcessing) пишет в него, а реализации живут в ZorkoOutput,
/// и модули одного уровня друг о друге не знают.
public protocol FrameSink: AnyObject, Sendable {
    /// Имя камеры, которое пользователь выбирает в приложении звонка.
    var cameraName: String { get }
    /// Форматы, которые принимает камера; первый — по умолчанию.
    var formats: [OutputFormat] { get }
    /// Подключиться, если камера уже есть в системе. Возвращает, подключены ли. Можно звать часто.
    @discardableResult func connectIfNeeded() -> Bool
    var isConnected: Bool { get }
    /// Читает ли камеру кто-то, кроме нас (приложение звонка). nil — определить нельзя.
    var isOutputInUse: Bool? { get }
    func send(_ pixelBuffer: CVPixelBuffer, time: CMTime)
    func disconnect()
}
