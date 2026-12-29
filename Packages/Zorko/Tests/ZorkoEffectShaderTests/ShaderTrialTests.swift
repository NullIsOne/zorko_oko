import CoreGraphics
import Foundation
import Testing
import ZorkoEffects
@testable import ZorkoEffectShader

/// Проба шейдера на подставном времени: GPU не участвует.
@Suite struct ShaderTrialTests {
    let slider = EffectParameter(id: "a", title: "А", range: 0 ... 4, defaultValue: 1)

    /// Прогнать пробу; `cost` — секунды на точку кадра при таком ползунке. Возвращает, какие кадры запускались.
    func run(_ size: CGSize = ShaderTrial.size, cost: (Float) throws -> Double) -> (steps: [CGSize], values: [Float], error: Error?) {
        var steps: [CGSize] = [], values: [Float] = []
        do {
            try ShaderTrial().run(size, parameters: [slider]) { step, sliders, _ in
                steps.append(step)
                values.append(sliders[0])
                return try cost(sliders[0]) * step.width * step.height
            }
            return (steps, values, nil)
        } catch {
            return (steps, values, error)
        }
    }

    /// Быстрый проходит все ступени по возрастанию, малые — и на краях ползунков, полные — серией.
    @Test func fastShaderPasses() {
        let result = run { _ in 1e-9 }
        #expect(result.error == nil)
        #expect(result.steps.first == CGSize(width: 16, height: 9))
        #expect(result.steps.map(\.width) == result.steps.map(\.width).sorted())
        #expect(result.steps.filter { $0 == ShaderTrial.size }.count == ShaderTrial.fullFrames)
        #expect(Set(result.values) == [0, 1, 4])
        #expect(Set(result.values.suffix(ShaderTrial.fullFrames)) == [1])
    }

    /// Очень тяжёлый останавливается на первой же ступени: больше 16×9 GPU ничего не получает.
    @Test func heavyShaderStopsAtFirstStep() {
        let result = run { _ in 1e-4 }
        #expect(result.steps.allSatisfy { $0.width == 16 })
        #expect(result.error?.localizedDescription.hasPrefix("Слишком медленный") == true)
    }

    /// Тяжёлый только с ползунком на краю — тоже отказ, и до полного кадра дело не доходит.
    @Test func heavySliderEdgeIsFound() {
        let result = run { $0 == 4 ? 1e-6 : 1e-9 }
        #expect(result.error != nil)
        #expect(!result.steps.contains(ShaderTrial.size))
    }

    /// Чуть медленнее предела: малые ступени проходит, отказ — по полному кадру.
    @Test func slowShaderIsRefused() {
        let result = run { _ in 0.01 / (1280 * 720) }
        #expect(result.error?.localizedDescription == "Слишком медленный: 10 мс на кадр, можно до 8")
        #expect(result.steps.last == ShaderTrial.size)
    }

    /// Один медленный проход из серии — чужая нагрузка, а не отказ.
    @Test func singleSpikeIsForgiven() {
        var frame = 0
        let result = run { _ in
            frame += 1
            return frame.isMultiple(of: 2) ? 1e-9 : 1e-6
        }
        #expect(result.error == nil)
    }

    /// GPU сломался или завис — проба сразу кончается с этой причиной.
    @Test func renderErrorStopsTrial() {
        let hung = EffectError.invalidContent("завис")
        let result = run { _ in throw hung }
        #expect(result.steps.count == 1)
        #expect(result.error as? EffectError == hung)
    }
}
