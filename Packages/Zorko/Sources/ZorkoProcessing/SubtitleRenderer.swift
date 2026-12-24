import CoreGraphics
import CoreText
import CoreVideo
import Foundation
import os

/// Где субтитры в кадре.
public enum SubtitlePosition: String, Codable, CaseIterable, Sendable {
    case bottom
    case top
}

/// Вид субтитров.
public struct SubtitleStyle: Codable, Equatable, Hashable, Sendable {
    /// Размер букв — доля высоты кадра выхода.
    public static let sizeRange: ClosedRange<Double> = 0.03 ... 0.1

    public var font = OverlayFont.system
    public var size = 0.055
    public var textColor = OverlayColor.white
    /// Плашка под строкой; прозрачность — в `alpha`.
    public var plateColor = OverlayColor(red: 0, green: 0, blue: 0, alpha: 0.55)
    public var position = SubtitlePosition.bottom
    /// «Буквы изо рта»: новое слово вылетает изо рта и падает на место в строке.
    public var lettersFromMouth = true

    public init() {}

    enum CodingKeys: String, CodingKey {
        case font, size, textColor, plateColor, position, lettersFromMouth
    }

    /// Новые поля и незнакомое положение читаются с умолчаниями.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = SubtitleStyle()
        font = try container.decodeIfPresent(OverlayFont.self, forKey: .font) ?? defaults.font
        size = try container.decodeIfPresent(Double.self, forKey: .size) ?? defaults.size
        textColor = try container.decodeIfPresent(OverlayColor.self, forKey: .textColor) ?? defaults.textColor
        plateColor = try container.decodeIfPresent(OverlayColor.self, forKey: .plateColor) ?? defaults.plateColor
        let position = try container.decodeIfPresent(String.self, forKey: .position)
        self.position = position.flatMap(SubtitlePosition.init(rawValue:)) ?? defaults.position
        lettersFromMouth = try container.decodeIfPresent(Bool.self, forKey: .lettersFromMouth) ?? defaults.lettersFromMouth
    }

    /// Размер в допустимых пределах.
    public var clampedSize: Double {
        min(max(size, Self.sizeRange.lowerBound), Self.sizeRange.upperBound)
    }
}

/// «Буквы изо рта» для отладки: где рот, сколько букв в полёте, сколько слов летело и сколько стоит рендер.
public struct SubtitleLetterStats: Sendable, Equatable {
    /// Букв ещё не на месте.
    public var flying = 0
    /// Рот в долях кадра выхода (y снизу); nil — лица нет или буквы не нужны.
    public var mouth: CGPoint?
    public var words = LetterFlights.Stats()
    /// Рендер субтитров в кадр выхода за последние 5 с: среднее и худшее, с.
    public var renderAverage: TimeInterval = 0
    public var renderWorst: TimeInterval = 0

    public init() {}
}

/// Субтитры поверх итогового кадра: после эффектов, приватности и реакций, до затемнения и «Скоро вернусь»
/// (поверх заглушек не рисуются). Текст раскладывает `SubtitleLayout`, строки рисуются Core Text с плашкой
/// и тенью в кешируемые картинки и перерисовываются, только когда меняется текст строки, вид или набор ещё
/// не приземлившихся букв; в кадр картинка кладётся Core Graphics (как реакции: без лишнего прохода GPU).
/// Пока надписи нет, кадр не трогается.
///
/// «Буквы изо рта» (`LetterFlights`): новое слово вылетает изо рта (`mouth`, его ставит конвейер на каждый кадр)
/// по букве и по дуге падает на своё место; пока буква не приземлилась, в строке её нет. Лица нет — слово
/// сразу в строке.
///
/// Надпись не отражается: ни в кадре собеседника, ни в зеркальном превью (там она рисуется поверх отражённой
/// копии кадра), иначе её не прочитать. Буквы в превью вылетают из отражённого рта — там, где его видно.
public final class SubtitleRenderer: @unchecked Sendable {
    /// Отступ строк от края кадра — доля высоты.
    public static let margin = 0.06
    /// Раз во столько секунд — строка журнала про буквы (если они летали).
    public static let logInterval: TimeInterval = 5

    private let lock = NSLock()
    private let clock: @Sendable () -> TimeInterval
    // Под `lock`.
    private var layout = SubtitleLayout()
    private var lockedStyle = SubtitleStyle()
    /// Ширина строк, пт, для шрифта `measuredFor`: раскладка меряет строки каждый кадр.
    private var widths: [String: Double] = [:]
    private var measuredFor: FontKey?
    private var measuringFont: CTFont?
    private var flights = LetterFlights()
    private var lockedMouth: CGPoint?
    private var lockedListening = false
    private var timing = Timing()
    // Только на потоке обработки.
    private var cache: [LineKey: CGImage] = [:]
    private var metricsCache: [MetricsKey: LineMetrics] = [:]
    private var glyphs: [GlyphKey: Glyph] = [:]

    public convenience init() {
        self.init { ProcessInfo.processInfo.systemUptime }
    }

    /// `clock` — время в секундах (как `systemUptime`); для тестов.
    init(clock: @escaping @Sendable () -> TimeInterval) {
        self.clock = clock
    }

    public var style: SubtitleStyle {
        get { lock.withLock { lockedStyle } }
        set { lock.withLock { lockedStyle = newValue } }
    }

    /// Распознавание идёт (ставит контроллер субтитров): тогда для букв нужен рот.
    public var isListening: Bool {
        get { lock.withLock { lockedListening } }
        set { lock.withLock { lockedListening = newValue } }
    }

    /// Нужен ли рот: распознавание идёт и включены «Буквы изо рта». Конвейер тогда просит ориентиры лица.
    public var wantsMouth: Bool {
        lock.withLock { lockedListening && lockedStyle.lettersFromMouth }
    }

    /// Центр рта в долях кадра выхода (y снизу, как у Core Graphics); nil — лица нет. Ставит конвейер на каждый
    /// кадр до рисования.
    public var mouth: CGPoint? {
        get { lock.withLock { lockedMouth } }
        set { lock.withLock { lockedMouth = newValue } }
    }

    /// Пришло распознавание (`SubtitleLayout.apply`). С любого потока.
    public func apply(text: String, isFinal: Bool) {
        let now = clock()
        lock.withLock { layout.apply(text: text, isFinal: isFinal, now: now) }
    }

    /// Стереть надпись (субтитры выключили). С любого потока.
    public func clear() {
        lock.withLock {
            layout.clear()
            flights.reset()
        }
    }

    /// Надпись сейчас видна в кадре шириной `width` и высотой `height`.
    public func isVisible(width: Int, height: Int) -> Bool {
        current(width: Double(width), height: Double(height)).frame.isVisible
    }

    /// Буквы для отладки (окно, журнал).
    public var letterStats: SubtitleLetterStats {
        let now = clock()
        return lock.withLock {
            var stats = SubtitleLetterStats()
            stats.flying = flights.flyingLetters(now: now)
            stats.mouth = lockedListening && lockedStyle.lettersFromMouth ? lockedMouth : nil
            stats.words = flights.stats
            stats.renderAverage = timing.frames > 0 ? timing.total / Double(timing.frames) : 0
            stats.renderWorst = timing.worst
            return stats
        }
    }

    /// Рисует субтитры прямо в `buffer` (BGRA) и возвращает его же. Только на потоке обработки.
    @discardableResult
    public func render(_ buffer: CVPixelBuffer) -> CVPixelBuffer {
        let started = ProcessInfo.processInfo.systemUptime
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let snapshot = current(width: Double(width), height: Double(height))
        guard snapshot.frame.isVisible else {
            return buffer
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue)
        else {
            return buffer
        }
        draw(snapshot, width: Double(width), height: Double(height), mirroredMouth: false, in: context)
        noteRender(ProcessInfo.processInfo.systemUptime - started, now: snapshot.now)
        return buffer
    }

    /// Субтитры в зеркальное превью: `context` — уже отражённая уменьшенная копия кадра выхода размера
    /// `outputSize`. Надпись рисуется как в кадре выхода, не отражённой. Только на потоке обработки.
    public func renderPreview(in context: CGContext, outputSize: CGSize) {
        guard outputSize.width > 0, outputSize.height > 0 else {
            return
        }
        let snapshot = current(width: outputSize.width, height: outputSize.height)
        guard snapshot.frame.isVisible else {
            return
        }
        context.saveGState()
        defer { context.restoreGState() }
        context.scaleBy(x: Double(context.width) / outputSize.width, y: Double(context.height) / outputSize.height)
        draw(snapshot, width: outputSize.width, height: outputSize.height, mirroredMouth: true, in: context)
    }
}

// MARK: - Private

private extension SubtitleRenderer {
    static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "subtitles")

    struct FontKey: Hashable {
        let font: OverlayFont
        let size: Double
    }

    struct LineKey: Hashable {
        let text: String
        let style: SubtitleStyle
        let height: Int
        /// Буквы (`Character`) строки, которых ещё нет на месте: рисуются прозрачными.
        let hidden: [Int]
    }

    struct MetricsKey: Hashable {
        let text: String
        let font: OverlayFont
        let size: Double
    }

    struct GlyphKey: Hashable {
        let character: Character
        let style: SubtitleStyle
        let height: Int
    }

    /// Размеры строки: картинка, поля и где по x начинается каждая буква.
    struct LineMetrics {
        let width: Int
        let height: Int
        let padding: Double
        let vertical: Double
        let ascent: Double
        let descent: Double
        /// x начала каждой буквы (`Character`) от начала текста, пт.
        let letterX: [Double]
    }

    /// Летящая буква: картинка с полями `margin`, текст в ней с (`margin`, `margin + descent`).
    struct Glyph {
        let image: CGImage
        let size: CGSize
    }

    /// Раскладка и буквы на момент `now`.
    struct Snapshot {
        let frame: SubtitleFrame
        let style: SubtitleStyle
        let flights: LetterFlights
        let now: TimeInterval
    }

    struct Timing {
        var since: TimeInterval = -.infinity
        var frames = 0
        var total: TimeInterval = 0
        var worst: TimeInterval = 0
        var reported = LetterFlights.Stats()
    }

    /// Раскладка на сейчас под кадр этого размера; новые слова вылетают изо рта.
    func current(width: Double, height: Double) -> Snapshot {
        let now = clock()
        let (snapshot, outcomes, mouth) = lock.withLock {
            let style = lockedStyle
            let font = measuringFontLocked(FontKey(font: style.font, size: style.clampedSize * height))
            let padding = Self.padding(style, height: height) * 2
            let frame = layout.frame(now: now) { text in
                let measured = widths[text] ?? OverlayText.width(text, font: font)
                widths[text] = measured
                return (measured + padding) / max(width, 1)
            }
            if widths.count > 512 {
                widths = [:]
            }
            let mouth = lockedListening ? lockedMouth : nil
            let outcomes = flights.update(words: frame.words.flatMap { $0 }, mouth: mouth,
                                          enabled: style.lettersFromMouth, now: now)
            return (Snapshot(frame: frame, style: style, flights: flights, now: now), outcomes, mouth)
        }
        Self.logWords(outcomes, mouth: mouth)
        return snapshot
    }

    /// Журнал `subtitles` на каждое новое слово (уровень notice — виден в `log stream` без sudo): полёт или
    /// почему без полёта. Текст слова в журнал не пишется. «Выключено» не пишется.
    static func logWords(_ outcomes: [(index: Int, outcome: LetterFlights.Outcome)], mouth: CGPoint?) {
        let mouthText = mouth.map { String(format: "%.2f,%.2f", $0.x, $0.y) } ?? "нет"
        for (index, outcome) in outcomes where outcome != .disabled {
            let verdict = outcome == .launched ? "полёт" : "без полёта (\(outcome.rawValue))"
            log.notice("word \(index, privacy: .public): \(verdict, privacy: .public), рот \(mouthText, privacy: .public)")
        }
    }

    /// Под `lock`: шрифт для измерения; сменился шрифт или размер — ширины меряются заново.
    func measuringFontLocked(_ key: FontKey) -> CTFont {
        if key != measuredFor || measuringFont == nil {
            measuredFor = key
            measuringFont = key.font.ctFont(size: key.size)
            widths = [:]
        }
        return measuringFont ?? key.font.ctFont(size: key.size)
    }

    /// Время рендера в кадр выхода; раз в `logInterval` — строка журнала, если буквы летали.
    func noteRender(_ duration: TimeInterval, now: TimeInterval) {
        let report: (SubtitleLetterStats, LetterFlights.Stats)? = lock.withLock {
            if timing.since == -.infinity {
                timing.since = now
            }
            guard now - timing.since < Self.logInterval else {
                let words = flights.stats
                var stats = SubtitleLetterStats()
                stats.mouth = lockedMouth
                stats.words = words
                stats.renderAverage = timing.frames > 0 ? timing.total / Double(timing.frames) : 0
                stats.renderWorst = timing.worst
                let previous = timing.reported
                timing = Timing(since: now, frames: 1, total: duration, worst: duration, reported: words)
                return words == previous ? nil : (stats, previous)
            }
            timing.frames += 1
            timing.total += duration
            timing.worst = max(timing.worst, duration)
            return nil
        }
        guard let (stats, previous) = report else {
            return
        }
        let mouth = stats.mouth.map { String(format: "%.2f,%.2f", $0.x, $0.y) } ?? "none"
        let words = stats.words
        Self.log.notice("""
        letters: launched \(words.launched - previous.launched, privacy: .public), \
        no face \(words.noFace - previous.noFace, privacy: .public), \
        over budget \(words.overBudget - previous.overBudget, privacy: .public), mouth \(mouth, privacy: .public), \
        render avg \(stats.renderAverage * 1000, format: .fixed(precision: 2), privacy: .public) ms, \
        worst \(stats.renderWorst * 1000, format: .fixed(precision: 2), privacy: .public) ms
        """)
    }

    /// Поля плашки по бокам, пт.
    static func padding(_ style: SubtitleStyle, height: Double) -> Double {
        style.clampedSize * height * 0.4
    }

    func draw(_ snapshot: Snapshot, width: Double, height: Double, mirroredMouth: Bool, in context: CGContext) {
        let (frame, style) = (snapshot.frame, snapshot.style)
        let metrics = frame.lines.map { self.metrics(text: $0, style: style, height: height) }
        let gap = style.clampedSize * height * 0.15
        let total = metrics.map { Double($0.height) }.reduce(0, +) + gap * Double(max(metrics.count - 1, 0))
        let margin = Self.margin * height
        // y снизу, как у Core Graphics: верх блока строк.
        var top = style.position == .bottom ? margin + total : height - margin
        var letters: [(image: CGImage, rect: CGRect, alpha: Double)] = []
        var usedKeys: Set<LineKey> = []
        context.saveGState()
        context.setAlpha(frame.opacity)
        for (index, text) in frame.lines.enumerated() {
            let line = metrics[index]
            let rect = CGRect(x: ((width - Double(line.width)) / 2).rounded(), y: (top - Double(line.height)).rounded(),
                              width: Double(line.width), height: Double(line.height))
            top -= Double(line.height) + gap
            var hidden: [Int] = []
            let words = index < frame.words.count ? frame.words[index] : []
            for word in words where snapshot.flights.isFlying(word.index) {
                for (letterIndex, character) in word.text.enumerated() {
                    let state = snapshot.flights.state(of: word.index, letter: letterIndex, now: snapshot.now)
                    guard state != .landed else {
                        continue
                    }
                    hidden.append(word.offset + letterIndex)
                    guard case let .flying(progress) = state, let mouth = snapshot.flights.mouth(of: word.index),
                          word.offset + letterIndex < line.letterX.count,
                          let glyph = glyph(character, style: style, height: height)
                    else {
                        continue
                    }
                    let target = CGPoint(x: rect.minX + line.padding + line.letterX[word.offset + letterIndex]
                                             + glyph.size.width / 2 - glyphMargin(style, height: height),
                                         y: rect.minY + line.vertical + line.descent
                                             + (line.ascent - line.descent) / 2)
                    let spread = snapshot.flights.configuration.spread * height
                    let start = CGPoint(
                        x: (mirroredMouth ? 1 - mouth.x : mouth.x) * width
                            + LetterFlights.jitter(index: word.index, letter: letterIndex) * spread,
                        y: mouth.y * height + LetterFlights.jitter(index: word.index, letter: letterIndex + 97) * spread / 2)
                    let center = LetterFlights.point(progress: progress, from: start, to: target,
                                                     arc: snapshot.flights.configuration.arc * height)
                    let scale = LetterFlights.scale(progress: progress)
                    let size = CGSize(width: glyph.size.width * scale, height: glyph.size.height * scale)
                    letters.append((glyph.image, CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                                                        width: size.width, height: size.height),
                                    LetterFlights.opacity(progress: progress)))
                }
            }
            let key = LineKey(text: text, style: style, height: Int(height), hidden: hidden)
            usedKeys.insert(key)
            if let image = lineImage(key, metrics: line) {
                context.draw(image, in: rect)
            }
        }
        for letter in letters {
            context.saveGState()
            context.setAlpha(frame.opacity * letter.alpha)
            context.draw(letter.image, in: letter.rect)
            context.restoreGState()
        }
        context.restoreGState()
        if cache.count > 32 {
            cache = cache.filter { usedKeys.contains($0.key) }
        }
        if metricsCache.count > 64 {
            metricsCache = [:]
        }
        if glyphs.count > 256 {
            glyphs = [:]
        }
    }

    /// Размеры строки; из кеша, пока текст, шрифт и размер те же.
    func metrics(text: String, style: SubtitleStyle, height: Double) -> LineMetrics {
        let size = style.clampedSize * height
        let key = MetricsKey(text: text, font: style.font, size: size)
        if let cached = metricsCache[key] {
            return cached
        }
        let font = style.font.ctFont(size: size)
        let line = OverlayText.line(text, font: font, color: .white)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let textWidth = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        let padding = Self.padding(style, height: height)
        let vertical = size * 0.2
        let letterX = text.indices.map { index in
            Double(CTLineGetOffsetForStringIndex(line, text.utf16.distance(from: text.startIndex, to: index), nil))
        }
        let metrics = LineMetrics(width: Int((textWidth + padding * 2).rounded(.up)),
                                  height: Int((ascent + descent + vertical * 2).rounded(.up)),
                                  padding: padding, vertical: vertical, ascent: ascent, descent: descent,
                                  letterX: letterX)
        metricsCache[key] = metrics
        return metrics
    }

    /// Картинка строки: плашка, тень и текст без `hidden` букв. Из кеша, пока текст, вид и `hidden` те же.
    func lineImage(_ key: LineKey, metrics: LineMetrics) -> CGImage? {
        if let cached = cache[key] {
            return cached
        }
        let image = Self.drawLine(key, metrics: metrics)
        cache[key] = image
        return image
    }

    static func drawLine(_ key: LineKey, metrics: LineMetrics) -> CGImage? {
        let style = key.style
        let size = style.clampedSize * Double(key.height)
        guard metrics.width > 0, metrics.height > 0,
              let context = CGContext(data: nil, width: metrics.width, height: metrics.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue)
        else {
            return nil
        }
        let plate = CGRect(x: 0, y: 0, width: metrics.width, height: metrics.height)
        context.setFillColor(style.plateColor.cgColor)
        context.addPath(CGPath(roundedRect: plate, cornerWidth: size * 0.3, cornerHeight: size * 0.3, transform: nil))
        context.fillPath()
        context.setShadow(offset: CGSize(width: 0, height: -size * 0.05), blur: size * 0.12,
                          color: OverlayColor.black.withAlpha(0.8).cgColor)
        context.textPosition = CGPoint(x: metrics.padding, y: metrics.vertical + metrics.descent)
        CTLineDraw(line(key.text, hidden: key.hidden, style: style, size: size), context)
        return context.makeImage()
    }

    /// Строка Core Text; буквы `hidden` прозрачные (место под них остаётся).
    static func line(_ text: String, hidden: [Int], style: SubtitleStyle, size: Double) -> CTLine {
        let font = style.font.ctFont(size: size)
        guard !hidden.isEmpty else {
            return OverlayText.line(text, font: font, color: style.textColor)
        }
        let attributed = NSMutableAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): style.textColor.cgColor,
        ])
        let indices = Array(text.indices)
        for offset in hidden where offset < indices.count {
            let range = NSRange(indices[offset] ..< text.index(after: indices[offset]), in: text)
            attributed.addAttribute(NSAttributedString.Key(kCTForegroundColorAttributeName as String),
                                    value: OverlayColor.black.withAlpha(0).cgColor, range: range)
        }
        return CTLineCreateWithAttributedString(attributed)
    }

    /// Поля картинки летящей буквы (под тень), пт.
    func glyphMargin(_ style: SubtitleStyle, height: Double) -> Double {
        (style.clampedSize * height * 0.2).rounded(.up)
    }

    /// Картинка летящей буквы: текст и тень, без плашки. Центр картинки — центр буквы в строке.
    func glyph(_ character: Character, style: SubtitleStyle, height: Double) -> Glyph? {
        let key = GlyphKey(character: character, style: style, height: Int(height))
        if let cached = glyphs[key] {
            return cached
        }
        let size = style.clampedSize * height
        let font = style.font.ctFont(size: size)
        let line = OverlayText.line(String(character), font: font, color: style.textColor)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let advance = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        let margin = glyphMargin(style, height: height)
        let width = Int((advance + margin * 2).rounded(.up)), imageHeight = Int((ascent + descent + margin * 2).rounded(.up))
        guard width > 0, imageHeight > 0,
              let context = CGContext(data: nil, width: width, height: imageHeight, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue)
        else {
            return nil
        }
        context.setShadow(offset: CGSize(width: 0, height: -size * 0.05), blur: size * 0.12,
                          color: OverlayColor.black.withAlpha(0.8).cgColor)
        context.textPosition = CGPoint(x: margin, y: margin + descent)
        CTLineDraw(line, context)
        guard let image = context.makeImage() else {
            return nil
        }
        let glyph = Glyph(image: image, size: CGSize(width: width, height: imageHeight))
        glyphs[key] = glyph
        return glyph
    }
}
