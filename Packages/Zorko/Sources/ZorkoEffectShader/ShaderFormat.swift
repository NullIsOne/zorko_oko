import CoreImage
import Foundation
import ZorkoEffects
import ZorkoShaderCompiler

/// Формат «Шейдер Metal»: файл `.metal` с функцией `effect`. Компилирует его `compiler` — в приложении это
/// отдельный процесс.
public struct ShaderFormat: EffectFormat {
    static let role = "shader"

    public let id = "metal.shader"
    public let version = 1
    public let title = "Шейдер Metal"
    public let importTypes = ["metal"]

    private let compiler: any ShaderCompiling
    private let trial: ShaderTrial

    public init(compiler: any ShaderCompiling) {
        self.init(compiler: compiler, trial: ShaderTrial())
    }

    init(compiler: any ShaderCompiling, trial: ShaderTrial) {
        self.compiler = compiler
        self.trial = trial
    }

    public var samples: [EffectSample] {
        ShaderSample.allCases.map { sample in
            EffectSample(id: "\(id).\(sample.rawValue)", title: sample.title, format: id) {
                EffectFile(name: "\(sample.title).metal", data: Data(sample.source.utf8))
            }
        }
    }

    public func resources(from file: EffectFile) throws -> [String: EffectFile] {
        [Self.role: EffectFile(name: ShaderSource.fileName, data: file.data)]
    }

    public func load(_ resources: [String: Data]) throws -> any EffectContent {
        guard let data = resources[Self.role] else {
            throw EffectError.missingFile(ShaderSource.fileName)
        }
        let source = try ShaderSource(parsing: data)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zorko-\(UUID().uuidString).metallib")
        let library: Data
        do {
            library = try compiler.compile(source.program, installName: url.path)
        } catch let error as ShaderCompileError {
            throw EffectError.invalidContent(Self.reason(error))
        }
        let renderer = try ShaderRenderer(library: library, at: url)
        // Отказ пробы — отказ загрузки: в библиотеку и в звонок такой эффект не попадёт, причина будет в окне.
        try renderer.prove(ShaderTrial.size, trial: trial, parameters: source.parameters)
        return ShaderContent(source: source, renderer: renderer, trial: trial)
    }
}

// MARK: - Private

private extension ShaderFormat {
    static func reason(_ error: ShaderCompileError) -> String {
        switch error {
        case .rejected(let log): ShaderSource.reason(log)
        case .timedOut: "Шейдер компилируется слишком долго"
        case .serviceFailed: "Компилятор шейдеров не ответил — попробуйте ещё раз"
        case .unsupported: "Этот Mac не поддерживает свои шейдеры"
        }
    }
}

struct ShaderContent: EffectContent {
    let source: ShaderSource
    let renderer: ShaderRenderer
    let trial: ShaderTrial

    var capabilities: EffectCapabilities { source.capabilities }
    var parameters: [EffectParameter] { source.parameters }

    func stage(parameters: [String: Double]) -> any EffectStage {
        ShaderStage(renderer: renderer, trial: trial, parameters: source.parameters,
                    values: source.parameters.map { Float($0.value(in: parameters)) })
    }
}

struct ShaderStage: EffectStage {
    let renderer: ShaderRenderer
    var trial = ShaderTrial()
    var parameters: [EffectParameter] = []
    let values: [Float]
    let budget = EffectBudget()

    var failure: EffectError? { budget.failure }

    func apply(to frame: EffectFrame) -> CIImage {
        guard budget.failure == nil else {
            return frame.image
        }
        do {
            // Кадр больше проверенного — сначала снова проба.
            try renderer.prove(frame.image.extent.size, trial: trial, parameters: parameters)
            let result = try renderer.render(frame, values: values, time: ProcessInfo.processInfo.systemUptime)
            budget.record(result.time)
            return result.image
        } catch {
            budget.fail(error as? EffectError ?? .unreadable)
            return frame.image
        }
    }
}
