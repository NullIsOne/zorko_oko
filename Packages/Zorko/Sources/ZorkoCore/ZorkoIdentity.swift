import Foundation

/// Имена и идентификаторы, общие для приложения и расширения камеры.
public enum ZorkoIdentity {
    public static let appBundleID = "io.github.nullisone.zorkooko"
    public static let extensionBundleID = "io.github.nullisone.zorkooko.camera"

    /// Имя камеры, которое видят Zoom, Телемост и FaceTime.
    public static let cameraName = "Zorko Camera"
    public static let manufacturer = "Zorko Oko"
    public static let cameraModel = "Zorko Camera"
    /// Виртуальная камера OBS: временный мост вывода (этап 0.1). Её, как и свою, нельзя брать источником.
    public static let obsCameraName = "OBS Virtual Camera"

    /// Постоянный ID устройства CMIO: по нему хост находит камеру, а приложения звонков её помнят.
    /// 6B1C1D2E-5A0F-4E6B-9C55-0F1A7E2B3C40
    public static let deviceUUID = UUID(uuid: (
        0x6B, 0x1C, 0x1D, 0x2E, 0x5A, 0x0F, 0x4E, 0x6B,
        0x9C, 0x55, 0x0F, 0x1A, 0x7E, 0x2B, 0x3C, 0x40
    ))
    public static let deviceUID = "io.github.nullisone.zorkooko.camera.device"
    /// 2E7D5F11-3B2C-4C1A-8E2A-7A9B8C6D5E01
    public static let sourceStreamUUID = UUID(uuid: (
        0x2E, 0x7D, 0x5F, 0x11, 0x3B, 0x2C, 0x4C, 0x1A,
        0x8E, 0x2A, 0x7A, 0x9B, 0x8C, 0x6D, 0x5E, 0x01
    ))
    /// 9A4B3C2D-1E0F-4A5B-8C7D-6E5F4A3B2C02
    public static let sinkStreamUUID = UUID(uuid: (
        0x9A, 0x4B, 0x3C, 0x2D, 0x1E, 0x0F, 0x4A, 0x5B,
        0x8C, 0x7D, 0x6E, 0x5F, 0x4A, 0x3B, 0x2C, 0x02
    ))
}

/// Выходной формат виртуальной камеры. Формат постоянный, источник под него подгоняется,
/// поэтому смена источника не трогает приложение звонка.
public enum OutputFormat: String, CaseIterable, Sendable, Codable {
    /// Формат, который объявляет OBS Virtual Camera.
    case hd1080 = "1920x1080"
    case hd720 = "1280x720"
    case vga = "640x480"

    public var width: Int {
        switch self {
        case .hd1080: 1920
        case .hd720: 1280
        case .vga: 640
        }
    }

    public var height: Int {
        switch self {
        case .hd1080: 1080
        case .hd720: 720
        case .vga: 480
        }
    }

    public static let frameRate: Int = 30

    public var title: String { "\(width) × \(height)" }
}
