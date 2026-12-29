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
        return effect.area == .frame || !supportsArea ? own : own.union(.personMask)
    }

    /// Действует ли область: у группы — хотя бы на один вложенный эффект.
    public var supportsArea: Bool {
        switch body {
        case .format(let format, _, _): format.supportsArea
        case .group(let effects): effects.contains(where: \.supportsArea)
        }
    }

    /// Аватар — сам эффект или вложенный.
    public var isAvatar: Bool {
        switch body {
        case .format(let format, _, _): format.isAvatar
        case .group(let effects): effects.contains(where: \.isAvatar)
        }
    }

    /// Рисует вместо человека целую фигуру — сам или вложенный эффект.
    public var replacesPerson: Bool {
        switch body {
        case .format(_, let content, let stage): content.replacesPerson && stage.failure == nil
        case .group(let effects): effects.contains(where: \.replacesPerson)
        }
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
        apply(to: frame, within: [])
    }

    /// Аватары с телом на этом кадре — сам эффект или вложенные.
    func figures(in frame: EffectFrame) -> [AvatarFigure] {
        switch body {
        case .format(_, _, let stage):
            replacesPerson ? stage.figure(in: frame).map { [AvatarFigure(effect: effect, image: $0)] } ?? [] : []
        case .group(let effects):
            effects.flatMap { $0.figures(in: frame) }
        }
    }
}

// MARK: - Private

private extension LoadedEffect {
    /// Внутри есть эффект, которому область не подходит.
    var hasUnlimited: Bool {
        switch body {
        case .format(let format, _, _): !format.supportsArea
        case .group(let effects): effects.contains(where: \.hasUnlimited)
        }
    }

    /// `outer` — области групп, внутри которых стоит эффект, если группа не может применить их сама.
    func apply(to frame: EffectFrame, within outer: [CustomEffect.Area]) -> CIImage {
        let areas = [effect.area] + outer
        let result: CIImage
        switch body {
        case .format(let format, _, let stage):
            // Аватар с телом уже нарисован для маски — второй раз не рисуем.
            let figure = frame.figures.first { $0.effect == effect }?.image
            result = (figure?.composited(over: frame.image) ?? stage.apply(to: frame)).cropped(to: frame.image.extent)
            guard format.supportsArea else {
                return result
            }
        case .group(let effects) where hasUnlimited:
            // Аватар в группе не режется, поэтому область группы достаётся каждому из остальных отдельно.
            return effects.reduce(into: frame) { $0.image = $1.apply(to: $0, within: areas) }.image
        case .group(let effects):
            result = effects.reduce(into: frame) { $0.image = $1.apply(to: $0) }.image
        }
        return areas.reduce(result) { Self.limit($0, to: $1, over: frame) }
    }

    /// Эффект только в своей области, вне её — прежний кадр.
    static func limit(_ result: CIImage, to area: CustomEffect.Area, over frame: EffectFrame) -> CIImage {
        guard area != .frame else {
            return result
        }
        // Маски ещё нет — кадр как есть.
        guard let mask = frame.mask else {
            return frame.image
        }
        let blend = CIFilter.blendWithRedMask()
        blend.inputImage = area == .person ? result : frame.image
        blend.backgroundImage = area == .person ? frame.image : result
        blend.maskImage = mask
        return blend.outputImage?.cropped(to: frame.image.extent) ?? frame.image
    }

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

    /// Кадр для эффектов цепочки. Аватар с телом рисуется заранее: его силуэт вместо маски человека нужен всем эффектам,
    /// где бы он ни стоял, а сам он ложится на кадр на своём месте.
    public func prepared(_ frame: EffectFrame, available: EffectCapabilities) -> EffectFrame {
        let needs = capabilities(available: available)
        return frame.replacingPerson(with: active(available: available).flatMap { $0.figures(in: frame) },
                                     needsSilhouette: !needs.isDisjoint(with: [.personMask, .depth]))
    }

    public func apply(to frame: EffectFrame, available: EffectCapabilities) -> CIImage {
        active(available: available).reduce(into: prepared(frame, available: available)) { $0.image = $1.apply(to: $0) }.image
    }
}
