import CoreMedia
import CoreVideo
import ZorkoShared

/// Куда уходят готовые кадры: виртуальная камера, которую видят Zoom, Телемост и FaceTime.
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

/// Временный мост (этап 0.1): кадры идут в уже установленную и подписанную виртуальную камеру OBS.
/// OBS при этом запускать не нужно, нужно только одобренное расширение камеры OBS.
public final class ObsVirtualCameraSink: CMIOSinkWriter, @unchecked Sendable {
    public static let deviceName = "OBS Virtual Camera"

    public init() {
        super.init(cameraName: Self.deviceName, formats: [.hd1080]) { device in
            device.name == Self.deviceName
        }
    }
}

/// Собственное расширение «Zorko Camera». Требует подписи с capability System Extension
/// (платный Apple Developer Program), поэтому пока не используется по умолчанию.
public final class ZorkoCameraSink: CMIOSinkWriter, @unchecked Sendable {
    public init() {
        super.init(cameraName: ZorkoIdentity.cameraName, formats: [.hd720, .vga]) { device in
            device.uid == ZorkoIdentity.deviceUID || device.name == ZorkoIdentity.cameraName
        }
    }
}
