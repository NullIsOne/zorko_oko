import ZorkoCore

/// Временный мост (этап 0.1): кадры идут в уже установленную и подписанную виртуальную камеру OBS.
/// OBS при этом запускать не нужно, нужно только одобренное расширение камеры OBS.
public final class ObsVirtualCameraSink: CMIOSinkWriter, @unchecked Sendable {
    public static let deviceName = ZorkoIdentity.obsCameraName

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
