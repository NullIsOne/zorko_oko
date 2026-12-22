import CoreGraphics
import CoreVideo
import Foundation
import ZorkoCore

/// Рисунок в воздухе поверх кадра — после эффектов и приватности, под реакциями (поверх заглушек не виден).
/// Точки приходят от пера в долях кадра источника, 15 раз в секунду; линия сглаживается кривыми через середины
/// отрезков и кончается ровно в последней точке — там же, где курсор и кончик пальца в «Скелете» (точки
/// переводятся в кадр выхода тем же кадрированием по центру, что и сам кадр). Ластик стирает то, что попало
/// в круг, и может разрезать линию надвое. Пока рисунка и курсора нет, кадр не трогается.
///
/// Готовая часть рисунка (законченные линии и начало текущей, кусками по `chunk` точек) кешируется картинкой
/// размера выхода: рисовать её — доли миллисекунды, а исписанный кадр 720p кривыми заново — около 4 мс.
/// Каждый кадр рисуется только хвост текущей линии.
///
/// `mirroredForViewer` — рисунок отражается по горизонтали: кадр камеры не зеркальный, и надпись, написанная
/// слева направо, в нём выходит задом наперёд; отражённую собеседник читает, но линия уходит от пальца.
public final class AirCanvas: @unchecked Sendable {
    /// Как рисовать: цвет, толщина (доля высоты кадра выхода), отражение для собеседника.
    public struct Style: Sendable, Equatable {
        public var red: Double
        public var green: Double
        public var blue: Double
        public var width: Double
        public var mirroredForViewer: Bool

        public init(red: Double = 1, green: Double = 0.85, blue: Double = 0.2, width: Double = 0.012,
                    mirroredForViewer: Bool = false) {
            self.red = red
            self.green = green
            self.blue = blue
            self.width = width
            self.mirroredForViewer = mirroredForViewer
        }
    }

    /// Текущая линия уходит в кеш кусками по столько точек.
    static let chunk = 30

    private let lock = NSLock()
    // Под `lock`.
    private var strokes: [[CGPoint]] = []
    private var penDown = false
    private var cursor: (point: CGPoint, down: Bool)?
    private var eraser: Eraser?
    private var currentStyle = Style()
    /// Растёт при стирании: кеш прежнего рисунка не подходит, даже если число точек совпало.
    private var generation = 0
    // Только на потоке обработки.
    private var cache: (key: CacheKey, image: CGImage?)?

    public init() {}

    public var style: Style {
        get { lock.withLock { currentStyle } }
        set { lock.withLock { currentStyle = newValue } }
    }

    /// Точка линии (доли кадра источника); первая после `lift` начинает новую линию. С любого потока.
    public func add(_ point: CGPoint) {
        lock.withLock {
            if !penDown || strokes.isEmpty {
                strokes.append([])
                penDown = true
            }
            strokes[strokes.count - 1].append(point)
        }
    }

    /// Стереть то, что внутри круга: `center` — доли кадра источника, `radius` — доли его высоты, `aspect` —
    /// ширина кадра к высоте; `from` — где круг был до этого: стирается вся полоса оттуда (кругами через
    /// полрадиуса). Линия, которую круг пересёк, распадается на части. С любого потока.
    public func erase(center: CGPoint, radius: Double, aspect: Double, from: CGPoint? = nil) {
        let erasers = Eraser.path(from: from ?? center, to: center, radius: radius, aspect: aspect)
        lock.withLock {
            var changed = false
            var erased = strokes
            for eraser in erasers {
                erased = erased.flatMap { stroke -> [[CGPoint]] in
                    guard eraser.touches(stroke) else {
                        return [stroke]
                    }
                    changed = true
                    return eraser.cut(stroke)
                }
            }
            guard changed else {
                return
            }
            strokes = erased
            penDown = false
            generation += 1
        }
    }

    /// Перо поднято: следующая точка — новая линия.
    public func lift() {
        lock.withLock { penDown = false }
    }

    /// Стереть всё.
    public func clear() {
        lock.withLock {
            strokes = []
            penDown = false
            generation += 1
        }
    }

    /// Где перо (доли кадра источника) и опущено ли; nil — курсор не показывать.
    public func setCursor(_ point: CGPoint?, down: Bool) {
        lock.withLock { cursor = point.map { ($0, down) } }
    }

    /// Где ластик — круг в кадре; `center` nil — ластика нет.
    public func setEraser(_ center: CGPoint?, radius: Double, aspect: Double) {
        lock.withLock { eraser = center.map { Eraser(center: $0, radius: radius, aspect: aspect) } }
    }

    /// Сколько линий в рисунке.
    public var strokeCount: Int {
        lock.withLock { strokes.count }
    }

    /// Есть что рисовать.
    public var isEmpty: Bool {
        lock.withLock { strokes.isEmpty && cursor == nil && eraser == nil }
    }

    /// Рисует прямо в `buffer` (BGRA) и возвращает его же. `sourceSize` — размер кадра источника, чтобы перевести
    /// точки в кадр выхода. Только на потоке обработки.
    @discardableResult
    public func render(_ buffer: CVPixelBuffer, sourceSize: CGSize) -> CVPixelBuffer {
        let snapshot = lock.withLock {
            Snapshot(strokes: strokes, penDown: penDown, cursor: cursor, eraser: eraser, style: currentStyle,
                     generation: generation)
        }
        guard !snapshot.strokes.isEmpty || snapshot.cursor != nil || snapshot.eraser != nil else {
            return buffer
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard let context = Self.context(width: width, height: height, data: CVPixelBufferGetBaseAddress(buffer),
                                         bytesPerRow: CVPixelBufferGetBytesPerRow(buffer))
        else {
            return buffer
        }
        let mapping = Mapping(width: Double(width), height: Double(height), sourceSize: sourceSize,
                              mirrored: snapshot.style.mirroredForViewer)
        let ink = Ink(style: snapshot.style, height: Double(height))
        let settled = snapshot.settledCounts
        let key = CacheKey(width: width, height: height, sourceSize: sourceSize, style: snapshot.style,
                           generation: snapshot.generation, settled: settled)
        if cache?.key != key {
            cache = (key, Self.settledImage(snapshot.strokes, settled: settled, mapping: mapping, ink: ink))
        }
        if let image = cache?.image {
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        Self.prepare(context, ink: ink)
        for (index, stroke) in snapshot.strokes.enumerated() where settled[index] < stroke.count {
            Self.stroke(stroke.map(mapping.point), from: settled[index], ink: ink, in: context)
        }
        if let cursor = snapshot.cursor {
            Self.drawCursor(at: mapping.point(cursor.point), down: cursor.down, ink: ink, in: context)
        }
        if let eraser = snapshot.eraser {
            let center = mapping.point(eraser.center), radius = mapping.length(eraser.radius)
            context.setStrokeColor(CGColor(gray: 1, alpha: 0.8))
            context.setLineWidth(max(ink.width * 0.3, 1.5))
            context.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        }
        return buffer
    }
}

// MARK: - Private

private extension AirCanvas {
    /// Ластик: круг в долях кадра (радиус — доля высоты).
    struct Eraser {
        let center: CGPoint
        let radius: Double
        let aspect: Double

        /// Круги от `start` до `end` через полрадиуса — полоса, по которой прошёл ластик.
        static func path(from start: CGPoint, to end: CGPoint, radius: Double, aspect: Double) -> [Eraser] {
            let length = hypot((end.x - start.x) * aspect, end.y - start.y)
            let steps = radius > 0 ? min(Int((length / (radius / 2)).rounded(.up)), 40) : 0
            return (0 ... steps).map { index in
                let progress = steps > 0 ? Double(index) / Double(steps) : 1
                return Eraser(center: CGPoint(x: start.x + (end.x - start.x) * progress, y: start.y + (end.y - start.y) * progress),
                              radius: radius, aspect: aspect)
            }
        }

        /// Расстояние в долях высоты кадра.
        func distance(_ point: CGPoint) -> Double {
            hypot((point.x - center.x) * aspect, point.y - center.y)
        }

        /// Расстояние от середины круга до отрезка, в долях высоты кадра.
        func distance(from start: CGPoint, to end: CGPoint) -> Double {
            let ax = start.x * aspect, ay = start.y, bx = end.x * aspect, by = end.y
            let cx = center.x * aspect, cy = center.y
            let length = (bx - ax) * (bx - ax) + (by - ay) * (by - ay)
            let along = length > 0 ? min(max(((cx - ax) * (bx - ax) + (cy - ay) * (by - ay)) / length, 0), 1) : 0
            return hypot(ax + (bx - ax) * along - cx, ay + (by - ay) * along - cy)
        }

        func touches(_ stroke: [CGPoint]) -> Bool {
            guard stroke.count > 1 else {
                return stroke.first.map { distance($0) <= radius } ?? false
            }
            return zip(stroke, stroke.dropFirst()).contains { distance(from: $0, to: $1) <= radius }
        }

        /// Линия без того, что внутри круга: отрезки у круга дробятся шагом в треть радиуса, точки внутри
        /// выпадают, линия распадается на части.
        func cut(_ stroke: [CGPoint]) -> [[CGPoint]] {
            var dense: [CGPoint] = stroke.first.map { [$0] } ?? []
            for (start, end) in zip(stroke, stroke.dropFirst()) {
                let length = hypot((end.x - start.x) * aspect, end.y - start.y)
                let steps = distance(from: start, to: end) <= radius * 1.5 ? max(Int((length / (radius / 3)).rounded(.up)), 1) : 1
                for index in 1 ... steps {
                    let progress = Double(index) / Double(steps)
                    dense.append(CGPoint(x: start.x + (end.x - start.x) * progress, y: start.y + (end.y - start.y) * progress))
                }
            }
            var parts: [[CGPoint]] = [], current: [CGPoint] = []
            for point in dense {
                if distance(point) <= radius {
                    if !current.isEmpty {
                        parts.append(current)
                        current = []
                    }
                } else {
                    current.append(point)
                }
            }
            if !current.isEmpty {
                parts.append(current)
            }
            return parts
        }
    }

    struct Snapshot {
        let strokes: [[CGPoint]]
        let penDown: Bool
        let cursor: (point: CGPoint, down: Bool)?
        let eraser: Eraser?
        let style: Style
        let generation: Int

        /// Сколько первых точек каждой линии уже в кеше: законченная — вся, текущая — кусками по `chunk`,
        /// а последние точки (и растущий отрезок) рисуются каждый кадр.
        var settledCounts: [Int] {
            strokes.enumerated().map { index, stroke in
                let active = penDown && index == strokes.count - 1
                guard active else {
                    return stroke.count
                }
                return max(stroke.count - 2, 0) / AirCanvas.chunk * AirCanvas.chunk
            }
        }
    }

    /// Кеш годится, пока не изменились размер выхода, стиль, рисунок до стирания и число готовых точек.
    struct CacheKey: Equatable {
        let width: Int
        let height: Int
        let sourceSize: CGSize
        let style: Style
        let generation: Int
        let settled: [Int]
    }

    /// Цвет и толщина линии в пикселях выхода.
    struct Ink {
        let color: CGColor
        let width: Double

        init(style: Style, height: Double) {
            color = CGColor(red: style.red, green: style.green, blue: style.blue, alpha: 1)
            width = max(style.width * height, 1)
        }
    }

    /// Доли кадра источника → пиксели выхода (y снизу, как у Core Graphics), с тем же кадрированием, что у кадра.
    struct Mapping {
        let width: Double
        let height: Double
        let sourceSize: CGSize
        let mirrored: Bool

        func point(_ location: CGPoint) -> CGPoint {
            var visible = location
            if sourceSize.width > 0, sourceSize.height > 0 {
                let crop = FrameGeometry.aspectFillCrop(sourceWidth: Int(sourceSize.width), sourceHeight: Int(sourceSize.height),
                                                        targetWidth: Int(width), targetHeight: Int(height))
                visible = CGPoint(x: (location.x * sourceSize.width - crop.minX) / crop.width,
                                  y: (location.y * sourceSize.height - crop.minY) / crop.height)
            }
            let x = mirrored ? 1 - visible.x : visible.x
            return CGPoint(x: x * width, y: (1 - visible.y) * height)
        }

        /// Длина в долях высоты кадра источника → пиксели выхода.
        func length(_ fraction: Double) -> Double {
            guard sourceSize.width > 0, sourceSize.height > 0 else {
                return fraction * height
            }
            let crop = FrameGeometry.aspectFillCrop(sourceWidth: Int(sourceSize.width), sourceHeight: Int(sourceSize.height),
                                                    targetWidth: Int(width), targetHeight: Int(height))
            return fraction * sourceSize.height / crop.height * height
        }
    }

    static func context(width: Int, height: Int, data: UnsafeMutableRawPointer?, bytesPerRow: Int) -> CGContext? {
        CGContext(data: data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }

    static func prepare(_ context: CGContext, ink: Ink) {
        context.setStrokeColor(ink.color)
        context.setFillColor(ink.color)
        context.setLineWidth(ink.width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
    }

    /// Готовые части линий на прозрачной картинке размера выхода; nil — готового ещё нет.
    static func settledImage(_ strokes: [[CGPoint]], settled: [Int], mapping: Mapping, ink: Ink) -> CGImage? {
        guard settled.contains(where: { $0 > 0 }),
              let context = context(width: Int(mapping.width), height: Int(mapping.height), data: nil, bytesPerRow: 0)
        else {
            return nil
        }
        prepare(context, ink: ink)
        for (index, stroke) in strokes.enumerated() where settled[index] > 0 {
            let points = stroke.prefix(settled[index]).map(mapping.point)
            // Законченная линия — целиком, начало текущей — до середины отрезка после последней готовой точки,
            // откуда хвост продолжится.
            if settled[index] == stroke.count {
                Self.stroke(points, from: 0, ink: ink, in: context)
            } else {
                let next = mapping.point(stroke[settled[index]])
                Self.stroke(points + [next], from: 0, upTo: settled[index] - 1, ink: ink, in: context)
            }
        }
        return context.makeImage()
    }

    /// Линия кривыми через середины отрезков: кривая i идёт к середине между точками i и i+1 с вершиной в точке i,
    /// последний отрезок — прямо в последнюю точку. `from` — начать с середины отрезка после точки `from − 1`
    /// (продолжение закешированного начала); `upTo` — закончить в середине после точки `upTo`.
    static func stroke(_ points: [CGPoint], from start: Int, upTo end: Int? = nil, ink: Ink, in context: CGContext) {
        guard let first = points.first else {
            return
        }
        guard points.count >= 2 else {
            context.fillEllipse(in: CGRect(x: first.x - ink.width / 2, y: first.y - ink.width / 2, width: ink.width,
                                           height: ink.width))
            return
        }
        func mid(_ index: Int) -> CGPoint {
            CGPoint(x: (points[index].x + points[index + 1].x) / 2, y: (points[index].y + points[index + 1].y) / 2)
        }
        let path = CGMutablePath()
        path.move(to: start == 0 ? points[0] : mid(start - 1))
        let lastCurve = min(end ?? points.count - 2, points.count - 2)
        if max(start, 1) <= lastCurve {
            for index in max(start, 1) ... lastCurve {
                path.addQuadCurve(to: mid(index), control: points[index])
            }
        }
        if end == nil {
            path.addLine(to: points[points.count - 1])
        }
        context.addPath(path)
        context.strokePath()
    }

    static func drawCursor(at center: CGPoint, down: Bool, ink: Ink, in context: CGContext) {
        let radius = ink.width * (down ? 0.9 : 1.6)
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        if down {
            context.fillEllipse(in: rect)
        } else {
            context.setLineWidth(max(ink.width * 0.35, 1))
            context.strokeEllipse(in: rect)
        }
    }
}
