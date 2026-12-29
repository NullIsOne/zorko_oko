import CoreGraphics
import Foundation
import ZorkoEffects

/// Проба шейдера до того, как он попадёт в звонок: сначала крошечный кадр, потом всё больше. Начатую работу GPU
/// прервать нельзя, поэтому следующая ступень не запускается, если по предыдущей видно, что она затянется.
struct ShaderTrial: Sendable {
    /// Кадр, на котором шейдер проверяется при загрузке. Кадр больше — ещё одна проба, уже по месту.
    static let size = CGSize(width: 1280, height: 720)
    /// Доли стороны кадра: на 1280×720 это 16×9, 64×36 и 320×180.
    static let scales: [Double] = [1.0 / 80, 1.0 / 20, 1.0 / 4]
    /// Повторы ступени: лучший проход, чужая нагрузка только прибавляет.
    static let repeats = 2
    /// Зависания бывают не на каждом кадре, поэтому полных кадров — серия.
    static let fullFrames = 8

    typealias Render = (_ size: CGSize, _ values: [Float], _ time: TimeInterval) throws -> TimeInterval

    /// Предел на полный кадр, с.
    var limit = EffectBudget.limit
    /// Ступень, которая по оценке займёт больше, не запускается, с.
    var maximumStep: TimeInterval = 0.1

    /// `render` — один кадр: сколько он занял на GPU; ошибка рендера — отказ. Ползунки — и по умолчанию, и на краях.
    func run(_ size: CGSize, parameters: [EffectParameter], render: Render) throws {
        let standard = parameters.map { Float($0.defaultValue) }
        var sets = [standard]
        for edge in [parameters.map { Float($0.range.lowerBound) }, parameters.map { Float($0.range.upperBound) }]
            where !sets.contains(edge) {
            sets.append(edge)
        }
        var expected = Array(repeating: TimeInterval.zero, count: sets.count)
        for (index, scale) in Self.scales.enumerated() {
            let step = CGSize(width: max((size.width * scale).rounded(), 1), height: max((size.height * scale).rounded(), 1))
            let next = index + 1 < Self.scales.count ? Self.scales[index + 1] : 1
            for (set, values) in sets.enumerated() {
                let best = try Self.best(Self.repeats) { try render(step, values, Double($0)) }
                expected[set] = best * (next / scale) * (next / scale)
                try check(expected[set], against: maximumStep)
            }
        }
        try check(try Self.best(Self.fullFrames) { try render(size, standard, Double($0) * 0.4) }, against: limit)
    }
}

// MARK: - Private

private extension ShaderTrial {
    static func best(_ count: Int, _ body: (Int) throws -> TimeInterval) rethrows -> TimeInterval {
        try (0 ..< count).map(body).min() ?? .infinity
    }

    func check(_ time: TimeInterval, against maximum: TimeInterval) throws {
        guard time <= maximum else {
            throw EffectError.tooSlow(milliseconds: time * 1000, limit: limit * 1000)
        }
    }
}
