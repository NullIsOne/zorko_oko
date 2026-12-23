import CoreText
import CoreVideo
import Foundation
import ZorkoCore

/// Шрифт и цвет цифр счёта на пальцах (эмодзи — всегда из системного шрифта эмодзи).
public struct ReactionStyle: Codable, Equatable, Hashable, Sendable {
    public var numberFont = OverlayFont.system
    public var numberColor = OverlayColor.white

    public init() {}

    enum CodingKeys: String, CodingKey {
        case numberFont, numberColor
    }

    /// Новые поля читаются с умолчаниями.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ReactionStyle()
        numberFont = try container.decodeIfPresent(OverlayFont.self, forKey: .numberFont) ?? defaults.numberFont
        numberColor = try container.decodeIfPresent(OverlayColor.self, forKey: .numberColor) ?? defaults.numberColor
    }
}

/// Реакция в кадре.
public enum ReactionKind: Sendable, Equatable {
    /// Большой 👍 и вспышка частиц.
    case thumbsUp
    /// Конфетти (✌️).
    case confetti
    /// Всплывающие сердца (сердечко руками).
    case hearts
    /// Крупная цифра (счёт на пальцах).
    case number(Int)
    /// Свайп: 👈 или 👉 уезжает вслед за рукой; `leftInFrame` — рука ушла в кадре влево.
    case swipe(leftInFrame: Bool)
    /// Салют из точки хлопка: три залпа разноцветных искр с хвостами, падают и гаснут.
    case fireworks
    /// «Пуф»: вспышка искр там, где раздавили предмет на ладони.
    case poof

    /// Сколько идёт анимация, с.
    public var duration: Double {
        switch self {
        case .thumbsUp, .confetti: 2.5
        case .hearts: 3
        case .number: 1.5
        case .swipe: 0.9
        case .fireworks: 2.2
        case .poof: 1.2
        }
    }
}

/// Анимации реакций поверх итогового кадра — после эффектов и приватности, до «Скоро вернусь» (поверх заглушек
/// не рисуются). Без файлов: эмодзи и цифры рисуются Core Text из системного шрифта в кешируемые картинки,
/// частицы — фигурами Core Graphics прямо в кадр, без лишнего буфера и прохода GPU: слой из сотни частиц
/// через Core Image стоил ~20 мс на кадр 720p, рисование в кадр — доли миллисекунды. Каждый кадр анимации —
/// функция времени от начала реакции, поэтому кадры по подставным часам предсказуемы. Пока реакций нет,
/// кадр не трогается и ничего не стоит.
///
/// Место реакции — в долях кадра источника (как точки рук); nil — снизу по центру (кадр вебки, а рука перед
/// Kinect: координаты не совпадают).
public final class ReactionRenderer: @unchecked Sendable {
    /// Место реакции без руки: снизу по центру (доли выхода, начало слева сверху).
    public static let fixedPosition = CGPoint(x: 0.5, y: 0.78)

    private let lock = NSLock()
    private let clock: @Sendable () -> TimeInterval
    // Только на потоке обработки.
    private var images: [String: CGImage] = [:]
    /// Рисуем в зеркальное превью: надписи и эмодзи отражаются ещё раз, чтобы читались. Только на потоке обработки.
    private var counterMirrored = false
    /// Вид цифр на этот кадр. Только на потоке обработки.
    private var drawingStyle = ReactionStyle()
    // Под `lock`.
    private var reactions: [Reaction] = []
    private var held: Held?
    private var lockedStyle = ReactionStyle()

    public convenience init() {
        self.init { ProcessInfo.processInfo.systemUptime }
    }

    /// `clock` — время в секундах (как `systemUptime`); для тестов.
    init(clock: @escaping @Sendable () -> TimeInterval) {
        self.clock = clock
    }

    /// Шрифт и цвет цифр счёта. С любого потока.
    public var style: ReactionStyle {
        get { lock.withLock { lockedStyle } }
        set { lock.withLock { lockedStyle = newValue } }
    }

    /// Запустить реакцию; `position` — доли кадра источника (начало слева сверху), nil — снизу по центру;
    /// `mirrored` — эмодзи отражён по горизонтали (👍 под другую руку). С любого потока.
    public func trigger(_ kind: ReactionKind, at position: CGPoint?, mirrored: Bool = false) {
        let now = clock()
        lock.withLock {
            reactions.removeAll { $0.isFinished(now: now) }
            reactions.append(Reaction(kind: kind, position: position, mirrored: mirrored, start: now,
                                      seed: UInt64(reactions.count + 1)))
        }
    }

    /// Показать или подвинуть то, что держится в кадре: `position` — доли кадра источника (nil — снизу по центру),
    /// `size` — высота в долях высоты кадра источника. Появляется с отскоком. С любого потока.
    public func showSticker(_ sticker: Sticker, at position: CGPoint?, size: Double) {
        let now = clock()
        lock.withLock {
            let shownAt = held.flatMap { $0.hiddenAt == nil && $0.sticker == sticker ? $0.shownAt : nil } ?? now
            held = Held(sticker: sticker, position: position, size: size, shownAt: shownAt, hiddenAt: nil)
        }
    }

    /// Жест отпустили: то, что держалось, гаснет за `stickerFade`.
    public func hideSticker() {
        let now = clock()
        lock.withLock {
            if held?.hiddenAt == nil {
                held?.hiddenAt = now
            }
        }
    }

    /// То, что держится, раздавлено (кулак на предмете): сжимается за `stickerFade` и рассыпается искрами.
    public func crushSticker() {
        let now = clock()
        lock.withLock {
            guard var current = held, current.hiddenAt == nil else {
                return
            }
            current.hiddenAt = now
            current.crushed = true
            held = current
            reactions.removeAll { $0.isFinished(now: now) }
            reactions.append(Reaction(kind: .poof, position: current.position, mirrored: false, start: now,
                                      seed: UInt64(reactions.count + 1)))
        }
    }

    /// Сколько гаснет то, что держалось, с.
    public static let stickerFade = 0.3

    /// Идёт хоть одна реакция или что-то держится в кадре.
    public var isActive: Bool {
        let now = clock()
        return lock.withLock { reactions.contains { !$0.isFinished(now: now) } || held?.isFinished(now: now) == false }
    }

    /// Рисует реакции прямо в `buffer` (BGRA) и возвращает его же. `sourceSize` — размер кадра источника, чтобы
    /// перевести место руки в кадр выхода. Только на потоке обработки.
    @discardableResult
    public func render(_ buffer: CVPixelBuffer, sourceSize: CGSize) -> CVPixelBuffer {
        let now = clock()
        let (current, sticker) = snapshot(now: now)
        guard !current.isEmpty || sticker != nil else {
            return buffer
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue)
        else {
            return buffer
        }
        let canvas = Canvas(width: Double(width), height: Double(height), sourceSize: sourceSize)
        if let sticker {
            draw(sticker, now: now, canvas: canvas, in: context)
        }
        for reaction in current {
            draw(reaction, time: now - reaction.start, canvas: canvas, in: context)
        }
        return buffer
    }

    /// Реакции в зеркальное превью: `context` — уже отражённая уменьшенная копия кадра выхода размера `outputSize`.
    /// Места, разлёт частиц и движение отражены вместе с кадром, а цифры, эмодзи и картинки на ладони читаются
    /// как обычно; 👍 повторяет руку (отражён вместе с ней), 👈/👉 показывает, куда рука ушла в превью.
    /// Кадр выхода не трогается. Только на потоке обработки.
    public func renderMirrored(in context: CGContext, outputSize: CGSize, sourceSize: CGSize) {
        let now = clock()
        let (current, sticker) = snapshot(now: now)
        guard !current.isEmpty || sticker != nil, outputSize.width > 0, outputSize.height > 0 else {
            return
        }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: Double(context.width), y: 0)
        context.scaleBy(x: -Double(context.width) / outputSize.width, y: Double(context.height) / outputSize.height)
        counterMirrored = true
        defer { counterMirrored = false }
        let canvas = Canvas(width: outputSize.width, height: outputSize.height, sourceSize: sourceSize)
        if let sticker {
            draw(sticker, now: now, canvas: canvas, in: context)
        }
        for reaction in current {
            draw(reaction, time: now - reaction.start, canvas: canvas, in: context)
        }
    }
}

// MARK: - Private

private extension ReactionRenderer {
    /// Идущие реакции и то, что держится в кадре; закончившиеся убираются.
    func snapshot(now: TimeInterval) -> ([Reaction], Held?) {
        lock.withLock { () -> ([Reaction], Held?) in
            drawingStyle = lockedStyle
            reactions.removeAll { $0.isFinished(now: now) }
            if held?.isFinished(now: now) == true {
                held = nil
            }
            return (reactions, held)
        }
    }

    struct Reaction {
        let kind: ReactionKind
        let position: CGPoint?
        let mirrored: Bool
        let start: TimeInterval
        let seed: UInt64

        func isFinished(now: TimeInterval) -> Bool {
            now - start >= kind.duration
        }
    }

    /// То, что держится в кадре, пока держат жест.
    struct Held {
        let sticker: Sticker
        let position: CGPoint?
        let size: Double
        let shownAt: TimeInterval
        var hiddenAt: TimeInterval?
        /// Раздавлено: не гаснет, а сжимается.
        var crushed = false

        func isFinished(now: TimeInterval) -> Bool {
            hiddenAt.map { now - $0 >= ReactionRenderer.stickerFade } ?? false
        }
    }

    /// Кадр выхода: перевод мест из долей кадра источника, единица размера — высота кадра.
    struct Canvas {
        let width: Double
        let height: Double
        let sourceSize: CGSize

        /// Длина в долях высоты кадра источника → пиксели выхода (с тем же кадрированием, что у кадра).
        func length(_ fraction: Double) -> Double {
            guard sourceSize.width > 0, sourceSize.height > 0 else {
                return fraction * height
            }
            let crop = FrameGeometry.aspectFillCrop(sourceWidth: Int(sourceSize.width), sourceHeight: Int(sourceSize.height),
                                                    targetWidth: Int(width), targetHeight: Int(height))
            return fraction * sourceSize.height / crop.height * height
        }

        /// Место реакции в пикселях выхода (y снизу, как у Core Graphics), не ближе 12 % высоты к краям.
        func point(_ position: CGPoint?) -> CGPoint {
            var visible = ReactionRenderer.fixedPosition
            if let position, sourceSize.width > 0, sourceSize.height > 0 {
                let crop = FrameGeometry.aspectFillCrop(sourceWidth: Int(sourceSize.width), sourceHeight: Int(sourceSize.height),
                                                        targetWidth: Int(width), targetHeight: Int(height))
                visible = CGPoint(x: (position.x * sourceSize.width - crop.minX) / crop.width,
                                  y: (position.y * sourceSize.height - crop.minY) / crop.height)
            }
            let margin = 0.12 * height
            return CGPoint(x: min(max(visible.x * width, margin), width - margin),
                           y: min(max((1 - visible.y) * height, margin), height - margin))
        }
    }

    /// Детерминированный генератор для разлёта частиц (одна и та же реакция — одни и те же кадры).
    struct Random {
        var state: UInt64

        mutating func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(1 << 53)
        }

        mutating func next(_ range: ClosedRange<Double>) -> Double {
            range.lowerBound + next() * (range.upperBound - range.lowerBound)
        }
    }

    /// Кадр одной реакции: где она, сколько прошло с начала, единица размера (высота кадра), гашение к концу.
    struct Moment {
        let center: CGPoint
        let time: Double
        let unit: Double
        let fadeOut: Double
    }

    /// Строка для рисования: эмодзи или цифра; размер — высота строки в пикселях выхода.
    struct Glyph {
        let text: String
        let size: Double
        var outlined = false
        var mirrored = false
        /// Шрифт и цвет цифр; nil — системный шрифт, белый.
        var style: ReactionStyle?
    }

    static let confettiColors: [CGColor] = [
        CGColor(red: 0.98, green: 0.36, blue: 0.36, alpha: 1), CGColor(red: 0.99, green: 0.78, blue: 0.2, alpha: 1),
        CGColor(red: 0.3, green: 0.8, blue: 0.45, alpha: 1), CGColor(red: 0.3, green: 0.6, blue: 0.98, alpha: 1),
        CGColor(red: 0.75, green: 0.45, blue: 0.95, alpha: 1),
    ]

    func draw(_ reaction: Reaction, time: Double, canvas: Canvas, in context: CGContext) {
        let center = canvas.point(reaction.position)
        let unit = canvas.height
        var random = Random(state: reaction.seed &* 0x9E37_79B9_7F4A_7C15 &+ 1)
        let moment = Moment(center: center, time: time, unit: unit,
                            fadeOut: min(max((reaction.kind.duration - time) / 0.5, 0), 1))
        switch reaction.kind {
        case .thumbsUp:
            drawSparks(moment, random: &random, in: context)
            let lift = CGPoint(x: center.x, y: center.y + unit * 0.05 * time)
            // В зеркальном превью 👍 отражается вместе с рукой: без встречного отражения.
            drawSprite(Glyph(text: "👍", size: unit * 0.3, mirrored: reaction.mirrored != counterMirrored), at: lift,
                       scale: Self.popScale(time),
                       alpha: moment.fadeOut, in: context)
        case .confetti:
            drawConfetti(moment, random: &random, in: context)
        case .hearts:
            drawHearts(moment, random: &random, in: context)
        case .fireworks:
            drawFireworks(moment, random: &random, in: context)
        case .poof:
            drawSparks(moment, random: &random, in: context)
        case .swipe(let leftInFrame):
            let progress = min(time / reaction.kind.duration, 1)
            let shift = unit * 0.3 * (1 - (1 - progress) * (1 - progress)) * (leftInFrame ? -1 : 1)
            // В зеркальном превью рука ушла в другую сторону — и палец показывает туда.
            let pointsLeft = leftInFrame != counterMirrored
            drawSprite(Glyph(text: pointsLeft ? "👈" : "👉", size: unit * 0.22), at: CGPoint(x: center.x + shift, y: center.y),
                       scale: Self.popScale(time), alpha: moment.fadeOut, in: context)
        case .number(let value):
            let alpha = min(max((reaction.kind.duration - time) / 0.4, 0), 1)
            drawSprite(Glyph(text: "\(value)", size: unit * 0.32, outlined: true, style: drawingStyle), at: center,
                       scale: Self.popScale(time), alpha: alpha, in: context)
        }
    }

    /// Эмодзи или картинка, пока держат жест: появляется с отскоком, после отпускания гаснет.
    func draw(_ held: Held, now: TimeInterval, canvas: Canvas, in context: CGContext) {
        let center = canvas.point(held.position)
        let size = canvas.length(held.size)
        let gone = held.hiddenAt.map { 1 - min(max((now - $0) / Self.stickerFade, 0), 1) } ?? 1
        // Раздавленное сжимается до точки, не теряя цвета; отпущенное гаснет.
        let alpha = held.crushed ? (gone > 0 ? 1 : 0) : gone
        let scale = Self.popScale(now - held.shownAt) * (held.crushed ? gone * gone : 1)
        switch held.sticker {
        case .emoji(let text):
            drawSprite(Glyph(text: text, size: size), at: center, scale: scale, alpha: alpha, in: context)
        case .image(let sticker):
            guard alpha > 0, scale > 0.01, sticker.image.width > 0, sticker.image.height > 0 else {
                return
            }
            let fit = size * scale / Double(max(sticker.image.width, sticker.image.height))
            let width = Double(sticker.image.width) * fit, height = Double(sticker.image.height) * fit
            context.saveGState()
            context.setAlpha(alpha)
            context.translateBy(x: center.x, y: center.y)
            if counterMirrored {
                context.scaleBy(x: -1, y: 1)
            }
            context.draw(sticker.image, in: CGRect(x: -width / 2, y: -height / 2, width: width, height: height))
            context.restoreGState()
        }
    }

    /// Появление с отскоком за 0,25 с: 0 → 1,15 → 1.
    static func popScale(_ time: Double) -> Double {
        let progress = min(max(time / 0.25, 0), 1)
        let overshoot = 1.7
        let shifted = progress - 1
        return 1 + (overshoot + 1) * shifted * shifted * shifted + overshoot * shifted * shifted
    }

    /// Вспышка золотых частиц от руки за 1,2 с.
    func drawSparks(_ moment: Moment, random: inout Random, in context: CGContext) {
        let center = moment.center, time = moment.time, unit = moment.unit
        let life = 1.2
        guard time < life else {
            return
        }
        context.setFillColor(CGColor(red: 1, green: 0.85, blue: 0.3, alpha: 1 - time / life))
        for index in 0 ..< 18 {
            let angle = Double(index) / 18 * 2 * .pi + random.next(-0.15 ... 0.15)
            let distance = unit * random.next(0.25 ... 0.45) * (1 - pow(1 - time / life, 2))
            let size = unit * random.next(0.008 ... 0.016)
            context.fillEllipse(in: CGRect(x: center.x + cos(angle) * distance - size / 2,
                                           y: center.y + sin(angle) * distance - size / 2, width: size, height: size))
        }
    }

    /// Салют: залпы в 0; 0,35 и 0,7 с — первый из точки хлопка, следующие выше слева и справа. Каждый залп —
    /// 28 искр одного цвета по кругу, тормозят, падают и гаснут за 1,3 с; за искрой — хвост из двух точек.
    func drawFireworks(_ moment: Moment, random: inout Random, in context: CGContext) {
        let unit = moment.unit
        let shells: [(delay: Double, offset: CGVector)] = [(0, CGVector(dx: 0, dy: 0)), (0.35, CGVector(dx: -0.22, dy: 0.18)),
                                                           (0.7, CGVector(dx: 0.22, dy: 0.22))]
        let life = 1.3
        for (shell, burst) in shells.enumerated() {
            let colorIndex = Int(random.next() * Double(Self.confettiColors.count)) % Self.confettiColors.count
            let speeds = (0 ..< 28).map { _ in random.next(0.6 ... 1) }
            let time = moment.time - burst.delay
            guard time >= 0, time < life else {
                continue
            }
            let center = CGPoint(x: moment.center.x + burst.offset.dx * unit, y: moment.center.y + burst.offset.dy * unit)
            let alpha = (1 - time / life) * moment.fadeOut
            context.setFillColor(Self.confettiColors[(colorIndex + shell) % Self.confettiColors.count].copy(alpha: alpha)
                ?? Self.confettiColors[0])
            for (index, speed) in speeds.enumerated() {
                let angle = Double(index) / Double(speeds.count) * 2 * .pi
                for (step, lag) in [0.0, 0.06, 0.12].enumerated() {
                    let at = max(time - lag, 0)
                    // Разлёт с торможением и падение.
                    let distance: Double = unit * 0.32 * speed * (1 - exp(-at * 3))
                    let fall: Double = unit * 0.12 * at * at
                    let point = CGPoint(x: center.x + cos(angle) * distance, y: center.y + sin(angle) * distance - fall)
                    let size = unit * 0.012 * (1 - Double(step) * 0.3)
                    context.fillEllipse(in: CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size))
                }
            }
        }
    }

    /// Конфетти: вылетают вверх от руки и падают с вращением.
    func drawConfetti(_ moment: Moment, random: inout Random, in context: CGContext) {
        let center = moment.center, time = moment.time, unit = moment.unit, alpha = moment.fadeOut
        guard alpha > 0 else {
            return
        }
        context.saveGState()
        context.setAlpha(alpha)
        let piece = CGRect(x: -unit * 0.008, y: -unit * 0.015, width: unit * 0.016, height: unit * 0.03)
        for index in 0 ..< 50 {
            let velocity = CGVector(dx: unit * random.next(-0.45 ... 0.45), dy: unit * random.next(0.45 ... 1))
            let spin = random.next(-8 ... 8)
            let point = CGPoint(x: center.x + velocity.dx * time, y: center.y + velocity.dy * time - unit * 0.6 * time * time)
            context.saveGState()
            context.translateBy(x: point.x, y: point.y)
            context.rotate(by: spin * time)
            context.setFillColor(Self.confettiColors[index % Self.confettiColors.count])
            context.fill(piece)
            context.restoreGState()
        }
        context.restoreGState()
    }

    /// Сердца по очереди всплывают из точки между руками, покачиваясь, и гаснут.
    func drawHearts(_ moment: Moment, random: inout Random, in context: CGContext) {
        let center = moment.center, time = moment.time, unit = moment.unit
        let life = 1.6
        for index in 0 ..< 12 {
            let delay = Double(index) * 0.12
            let sway = random.next(0.03 ... 0.07), phase = random.next(0 ... 2 * .pi), size = random.next(0.06 ... 0.11)
            let age = time - delay
            guard age >= 0, age < life else {
                continue
            }
            let point = CGPoint(x: center.x + unit * sway * sin(age * 4 + phase), y: center.y + unit * 0.35 * age)
            let alpha = min(age / 0.15, 1) * min((life - age) / 0.5, 1)
            drawSprite(Glyph(text: "❤️", size: unit * size), at: point, scale: 1, alpha: alpha, in: context)
        }
    }

    /// Эмодзи или цифра по центру в `point`.
    func drawSprite(_ glyph: Glyph, at point: CGPoint, scale: Double, alpha: Double, in context: CGContext) {
        // Картинка кешируется с шагом 8 пикселей: разные размеры частиц не плодят кеш.
        let pixels = max((glyph.size / 8).rounded() * 8, 8)
        let key = "\(glyph.text)|\(Int(pixels))|\(glyph.outlined)|\(glyph.style.map { "\($0.hashValue)" } ?? "")"
        guard alpha > 0, scale > 0.01,
              let image = image(key: key, make: {
                  Self.textImage(glyph.text, size: pixels, outlined: glyph.outlined, style: glyph.style)
              })
        else {
            return
        }
        let factor = scale * glyph.size / pixels
        let width = Double(image.width) * factor, height = Double(image.height) * factor
        context.saveGState()
        context.setAlpha(alpha)
        context.translateBy(x: point.x, y: point.y)
        if glyph.mirrored != counterMirrored {
            context.scaleBy(x: -1, y: 1)
        }
        context.draw(image, in: CGRect(x: -width / 2, y: -height / 2, width: width, height: height))
        context.restoreGState()
    }

    func image(key: String, make: () -> CGImage?) -> CGImage? {
        if let cached = images[key] {
            return cached
        }
        let image = make()
        images[key] = image
        return image
    }

    /// Строка Core Text системным шрифтом (эмодзи — из системного шрифта эмодзи) в картинку с прозрачным фоном.
    /// `outlined` — цифры с тёмной тенью, чтобы читались на любом фоне; `style` — их шрифт и цвет (nil — системный,
    /// белый).
    static func textImage(_ text: String, size: Double, outlined: Bool, style: ReactionStyle? = nil) -> CGImage? {
        let font = (style?.numberFont ?? .system).ctFont(size: size)
        let line = OverlayText.line(text, font: font, color: style?.numberColor ?? .white)
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let pad = size * 0.12
        let width = Int((bounds.width + pad * 2).rounded(.up)), height = Int((bounds.height + pad * 2).rounded(.up))
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else {
            return nil
        }
        if outlined {
            context.setShadow(offset: .zero, blur: size * 0.08, color: CGColor(gray: 0, alpha: 0.9))
        }
        context.textPosition = CGPoint(x: pad - bounds.minX, y: pad - bounds.minY)
        CTLineDraw(line, context)
        return context.makeImage()
    }
}
