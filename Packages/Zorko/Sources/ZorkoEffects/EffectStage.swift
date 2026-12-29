import CoreImage
import ZorkoCore

/// Что нужно эффекту кроме самого кадра. Источник этого не даёт (вебка без глубины) — эффект пропускается,
/// а в окне видна причина.
public struct EffectCapabilities: OptionSet, Sendable, Hashable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let personMask = EffectCapabilities(rawValue: 1 << 0)
    public static let depth = EffectCapabilities(rawValue: 1 << 1)
    /// Глаза и рот (`FaceFeatures`).
    public static let face = EffectCapabilities(rawValue: 1 << 2)
    /// Мимика и поворот головы (`AvatarRig`).
    public static let avatarRig = EffectCapabilities(rawValue: 1 << 3)

    /// Почему эффект недоступен, если источник не даёт этих возможностей; nil — всё есть.
    public var missingReason: String? {
        if contains(.depth) {
            return "Нужна глубина — выберите Kinect"
        }
        if contains(.avatarRig) {
            return "Нужна мимика лица, а этот источник её не даёт"
        }
        if contains(.face) {
            return "Нужны глаза и рот, а этот источник их не даёт"
        }
        return contains(.personMask) ? "Нужна маска человека, а этот источник её не даёт" : nil
    }
}

/// Кадр на входе шага эффекта. Чего источник не дал — nil: маска и глубина могут появиться не с первого кадра.
public struct EffectFrame {
    /// Кадр после предыдущих эффектов.
    public var image: CIImage
    /// Растушёванная маска людей размером с кадр (красный канал: 1 — человек). Если на экране аватар с телом — его силуэт.
    public var mask: CIImage?
    public var depth: DepthFrame?
    public var face: FaceFeatures?
    public var avatarRig: AvatarRig?
    /// Часть кадра, которую увидят собеседники: кадр Kinect 4:3 обрезается до 16:9 уже после эффектов. Всё, что
    /// ставится по краям и углам, считается от неё.
    public var visible: CGRect
    /// Человека заменил аватар с телом; nil — нет.
    public var replacement: AvatarReplacement?
    /// Уже нарисованные аватары с телом.
    var figures: [AvatarFigure] = []

    public init(image: CIImage, mask: CIImage? = nil, depth: DepthFrame? = nil, face: FaceFeatures? = nil,
                avatarRig: AvatarRig? = nil, visible: CGRect? = nil) {
        self.image = image
        self.mask = mask
        self.depth = depth
        self.face = face
        self.avatarRig = avatarRig
        self.visible = visible ?? image.extent
    }
}

/// Шаг рендера одного эффекта: формат плюс параметры. Вызывается на потоке обработки кадра на каждый кадр,
/// поэтому обычно только собирает граф Core Image, а кто рендерит сам — следит за временем (`EffectBudget`). Область (человек, фон) применяет ядро, шагу о ней знать не нужно.
public protocol EffectStage: Sendable {
    func apply(to frame: EffectFrame) -> CIImage
    /// Почему шаг больше не работает: сломался или слишком медленный. Кадр он тогда отдаёт как есть, а эффект
    /// выключается с этой причиной.
    var failure: EffectError? { get }
    /// Целая фигура вместо человека (`EffectContent.replacesPerson`): прозрачная картинка в координатах кадра. Её рисует
    /// ядро, а силуэт отдаёт остальным эффектам. nil — сейчас фигуры нет.
    func figure(in frame: EffectFrame) -> CIImage?
}

public extension EffectStage {
    var failure: EffectError? { nil }

    func figure(in frame: EffectFrame) -> CIImage? { nil }
}
