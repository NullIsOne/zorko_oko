import CoreImage.CIFilterBuiltins

/// Эффект, готовый к рендеру: файлы проверены и загружены. Равенство — по описанию: файлы эффекта в библиотеке
/// не меняются, меняются только имя, область и параметры.
public struct LoadedEffect: Equatable, Identifiable, Sendable {
    private enum Body: Sendable {
        case format(any EffectFormat, any EffectContent, any EffectStage)
        case group([LoadedEffect])
    }

    public private(set) var effect: CustomEffect
    private var body: Body

    init(_ effect: CustomEffect, format: any EffectFormat, content: any EffectContent) {
        self.effect = effect
        body = .format(format, content, Self.stage(of: effect, format: format, content: content))
    }

    init(_ effect: CustomEffect, group: [LoadedEffect]) {
        self.effect = effect
        body = .group(group)
    }

    public static func == (lhs: LoadedEffect, rhs: LoadedEffect) -> Bool {
        lhs.effect == rhs.effect
    }

    public var id: UUID { effect.id }

    /// Что нужно от источника, вместе с маской для области и вложенными эффектами.
    public var capabilities: EffectCapabilities {
        let own: EffectCapabilities = switch body {
        case .format(_, let content, _): content.capabilities
        case .group(let effects): effects.reduce(into: []) { $0.formUnion($1.capabilities) }
        }
        return effect.area == .frame ? own : own.union(.personMask)
    }

    /// Что сказать при импорте, вместе с вложенными эффектами.
    public var notices: [String] {
        switch body {
        case .format(_, let content, _): content.notices
        case .group(let effects): effects.flatMap(\.notices)
        }
    }

    /// Ползунки эффекта; у группы их нет.
    public var parameters: [EffectParameter] {
        guard case .format(let format, let content, _) = body else {
            return []
        }
        return format.parameters + content.parameters
    }

    /// Почему эффект перестал работать на ходу; у группы — причина первого такого вложенного.
    public var failure: EffectError? {
        switch body {
        case .format(_, _, let stage): stage.failure
        case .group(let effects): effects.lazy.compactMap(\.failure).first
        }
    }

    /// Что это: название формата или состав группы.
    public var summary: String {
        switch body {
        case .format(let format, _, _): format.title
        case .group(let effects): effects.map(\.effect.name).joined(separator: " + ")
        }
    }

    /// Тот же загруженный эффект с новым именем, областью или параметрами. Файлы и вложенные эффекты — прежние.
    public func updated(with effect: CustomEffect) -> LoadedEffect {
        var updated = self
        updated.effect = effect
        if case .format(let format, let content, _) = body, effect.content != self.effect.content {
            updated.body = .format(format, content, Self.stage(of: effect, format: format, content: content))
        }
        return updated
    }

    /// Тот же эффект с чистого листа: прошлая причина отказа забыта (его снова включили).
    public func restarted() -> LoadedEffect {
        var restarted = self
        switch body {
        case .format(let format, let content, _):
            restarted.body = .format(format, content, Self.stage(of: effect, format: format, content: content))
        case .group(let effects):
            restarted.body = .group(effects.map { $0.restarted() })
        }
        return restarted
    }

    public func apply(to frame: EffectFrame) -> CIImage {
        let extent = frame.image.extent
        let result: CIImage
        switch body {
        case .format(_, _, let stage):
            result = stage.apply(to: frame).cropped(to: extent)
        case .group(let effects):
            result = effects.reduce(into: frame) { $0.image = $1.apply(to: $0) }.image
        }
        guard effect.area != .frame else {
            return result
        }
        // Маски ещё нет — кадр как есть.
        guard let mask = frame.mask else {
            return frame.image
        }
        let blend = CIFilter.blendWithRedMask()
        blend.inputImage = effect.area == .person ? result : frame.image
        blend.backgroundImage = effect.area == .person ? frame.image : result
        blend.maskImage = mask
        return blend.outputImage?.cropped(to: extent) ?? frame.image
    }
}

// MARK: - Private

private extension LoadedEffect {
    static func stage(of effect: CustomEffect, format: any EffectFormat, content: any EffectContent) -> any EffectStage {
        var values: [String: Double] = [:]
        if case .format(let reference) = effect.content {
            for parameter in format.parameters + content.parameters {
                values[parameter.id] = parameter.value(in: reference.parameters)
            }
        }
        return content.stage(parameters: values)
    }
}

/// Включённые эффекты по порядку: каждый получает кадр после предыдущего. Эффект, которому источник не даёт
/// нужного, пропускается целиком.
public struct CustomEffectChain: Equatable, Sendable {
    public var effects: [LoadedEffect]

    public init(_ effects: [LoadedEffect] = []) {
        self.effects = effects
    }

    /// Эффекты, которым хватает возможностей источника.
    public func active(available: EffectCapabilities) -> [LoadedEffect] {
        effects.filter { available.isSuperset(of: $0.capabilities) }
    }

    /// Что нужно работающим эффектам.
    public func capabilities(available: EffectCapabilities) -> EffectCapabilities {
        active(available: available).reduce(into: []) { $0.formUnion($1.capabilities) }
    }

    public func apply(to frame: EffectFrame, available: EffectCapabilities) -> CIImage {
        active(available: available).reduce(into: frame) { $0.image = $1.apply(to: $0) }.image
    }
}
