import CoreGraphics
import Foundation
import ZorkoCore

/// Точки лица из одного запуска Vision для мимики аватара: доли кадра, начало — левый нижний угол.
struct FacePoints: Sendable, Equatable {
    /// Рамка лица.
    var box: CGRect
    var leftEye: [CGPoint]
    var rightEye: [CGPoint]
    var leftPupil: CGPoint?
    var rightPupil: CGPoint?
    var leftBrow: [CGPoint]
    var rightBrow: [CGPoint]
    /// Внутренний контур губ.
    var innerLips: [CGPoint]
    /// Кончик носа.
    var nose: CGPoint?
}

/// Лицо в числах, которые не зависят от размера, места и наклона головы. Что для этого человека «спокойно»,
/// ещё не известно: это знает `AvatarRigTrack`. «Левый» и «правый» — стороны кадра.
struct FaceMeasures: Sendable, Equatable {
    /// Насколько кончик носа выступает перед глазами, в расстояниях между глазами.
    static let noseDepth = 0.5
    /// Глаза ближе этого (в долях ширины рамки лица) — точки сбились.
    static let minimumEyeDistance = 0.15

    /// Рамка лица в долях кадра.
    var box: CGRect
    /// Высота глаза к его ширине.
    var leftEye: Double
    var rightEye: Double
    /// Сдвиг зрачков от середины глаза в половинах его ширины; nil — зрачков нет.
    var gaze: CGPoint?
    /// Просвет между губами в расстояниях между глазами.
    var mouth: Double
    /// Брови над глазами в расстояниях между глазами.
    var brow: Double?
    var roll: Double
    /// Поворот по сдвигу носа вбок: он симметричен, поэтому сразу в радианах от прямого взгляда.
    var yaw: Double
    /// Наклон вверх-вниз по высоте носа. Ноль у каждого свой.
    var pitch: Double

    /// `size` — размер кадра в пикселях; nil — по точкам ничего не понять.
    init?(_ points: FacePoints, size: CGSize) {
        guard let first = Self.center(points.leftEye), let second = Self.center(points.rightEye),
              size.width > 0, size.height > 0 else {
            return nil
        }
        // Vision называет глаза по-своему, аватару важна сторона кадра.
        let swapped = first.x > second.x
        let left = Self.pixels(swapped ? second : first, size), right = Self.pixels(swapped ? first : second, size)
        let distance = hypot(right.x - left.x, right.y - left.y)
        guard distance > points.box.width * size.width * Self.minimumEyeDistance else {
            return nil
        }
        roll = atan2(right.y - left.y, right.x - left.x)
        // Своя система координат: начало между глазами, ось x — по линии глаз, единица — расстояние между глазами.
        let origin = CGPoint(x: (left.x + right.x) / 2, y: (left.y + right.y) / 2)
        let axis = CGPoint(x: (right.x - left.x) / distance, y: (right.y - left.y) / distance)
        func local(_ point: CGPoint) -> CGPoint {
            let pixel = Self.pixels(point, size)
            let dx = pixel.x - origin.x, dy = pixel.y - origin.y
            return CGPoint(x: (dx * axis.x + dy * axis.y) / distance, y: (dy * axis.x - dx * axis.y) / distance)
        }
        let eyes = [points.leftEye, points.rightEye].map { Self.bounds($0.map(local)) }
        let ratios = eyes.map { $0.width > 0 ? $0.height / $0.width : 0 }
        leftEye = ratios[swapped ? 1 : 0]
        rightEye = ratios[swapped ? 0 : 1]
        gaze = Self.gaze(pupils: [points.leftPupil, points.rightPupil].map { $0.map(local) }, eyes: eyes)
        let nose = points.nose.map(local)
        yaw = nose.map { atan($0.x / Self.noseDepth) } ?? 0
        // Повёрнутая вбок голова сближает глаза в кадре: без поправки рот и брови «росли» бы от поворота.
        let shortening = cos(yaw)
        mouth = points.innerLips.isEmpty ? 0 : Self.bounds(points.innerLips.map(local)).height * shortening
        // Без atan: нос и в покое ниже глаз, и он бы занижал наклон, особенно вниз. Ноль вычитает AvatarRigTrack.
        pitch = nose.map { $0.y * shortening / Self.noseDepth } ?? 0
        let brows = [points.leftBrow, points.rightBrow].compactMap { Self.center($0.map(local)) }
        brow = brows.isEmpty ? nil : brows.map(\.y).reduce(0, +) / Double(brows.count) * shortening
        box = points.box
    }
}

/// Поворот головы по глубине Kinect: плоскость, проведённая через лицо.
struct FaceDepthPose: Sendable, Equatable {
    /// Фокусное расстояние Kinect при ширине кадра 640.
    static let focalLength = 525.0 / 640
    /// Точки дальше этого от середины лица (мм) — волосы и фон.
    static let maximumOffset = 90.0
    /// Меньше этой доли точек с глубиной — не верим.
    static let minimumCoverage = 0.5
    static let steps = 16

    var yaw: Double
    /// Ноль у каждого лица свой: нос и подбородок наклоняют плоскость.
    var pitch: Double

    /// `box` — рамка лица в долях кадра, начало внизу слева.
    init?(_ depth: DepthFrame, box: CGRect) {
        // Края рамки — уже волосы и фон.
        let face = box.insetBy(dx: box.width * 0.2, dy: box.height * 0.15)
        var points: [(x: Double, y: Double, z: Double)] = []
        for row in 0 ..< Self.steps {
            for column in 0 ..< Self.steps {
                let x = face.minX + face.width * (Double(column) + 0.5) / Double(Self.steps)
                let y = face.minY + face.height * (Double(row) + 0.5) / Double(Self.steps)
                let column = Int(x * Double(depth.width)), row = Int((1 - y) * Double(depth.height))
                guard column >= 0, row >= 0, column < depth.width, row < depth.height else {
                    continue
                }
                let z = Double(depth.millimeters[row * depth.width + column])
                if z > 0 {
                    // Доли кадра → миллиметры на этом расстоянии.
                    let scale = z / Self.focalLength
                    points.append(((x - 0.5) * scale, (y - 0.5) * scale * Double(depth.height) / Double(depth.width), z))
                }
            }
        }
        let needed = Int(Double(Self.steps * Self.steps) * Self.minimumCoverage)
        guard points.count >= needed else {
            return nil
        }
        let middle = points.map(\.z).sorted()[points.count / 2]
        points.removeAll { abs($0.z - middle) > Self.maximumOffset }
        guard points.count >= needed, let slope = Self.slope(points) else {
            return nil
        }
        // Правая сторона дальше — лицо смотрит вправо; верх дальше — вверх.
        yaw = atan(slope.x)
        pitch = atan(slope.y)
    }
}

// MARK: - Private

private extension FaceMeasures {
    static func pixels(_ point: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: point.x * size.width, y: point.y * size.height)
    }

    static func center(_ points: [CGPoint]) -> CGPoint? {
        guard !points.isEmpty else {
            return nil
        }
        let box = bounds(points)
        return CGPoint(x: box.midX, y: box.midY)
    }

    static func bounds(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else {
            return .zero
        }
        return points.dropFirst().reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    /// Среднее по глазам, у которых есть зрачок.
    static func gaze(pupils: [CGPoint?], eyes: [CGRect]) -> CGPoint? {
        let shifts = zip(pupils, eyes).compactMap { pupil, eye -> CGPoint? in
            guard let pupil, eye.width > 0 else {
                return nil
            }
            return CGPoint(x: (pupil.x - eye.midX) / (eye.width / 2), y: (pupil.y - eye.midY) / (eye.width / 2))
        }
        guard !shifts.isEmpty else {
            return nil
        }
        let sum = shifts.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        return CGPoint(x: sum.x / Double(shifts.count), y: sum.y / Double(shifts.count))
    }
}

private extension FaceDepthPose {
    /// Наклон плоскости z = a·x + b·y + c по методу наименьших квадратов.
    static func slope(_ points: [(x: Double, y: Double, z: Double)]) -> CGPoint? {
        let count = Double(points.count)
        let mean = points.reduce((x: 0.0, y: 0.0, z: 0.0)) { ($0.x + $1.x / count, $0.y + $1.y / count, $0.z + $1.z / count) }
        var xx = 0.0, yy = 0.0, xy = 0.0, xz = 0.0, yz = 0.0
        for point in points {
            let x = point.x - mean.x, y = point.y - mean.y, z = point.z - mean.z
            xx += x * x
            yy += y * y
            xy += x * y
            xz += x * z
            yz += y * z
        }
        let determinant = xx * yy - xy * xy
        guard determinant > 1 else {
            return nil
        }
        return CGPoint(x: (xz * yy - yz * xy) / determinant, y: (yz * xx - xz * xy) / determinant)
    }
}
