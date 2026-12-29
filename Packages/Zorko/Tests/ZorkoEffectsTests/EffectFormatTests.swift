import CoreImage
import Foundation
import Testing
import ZorkoCore
@testable import ZorkoEffects

func toneFile(_ value: String) -> EffectFile {
    EffectFile(name: "мой тон.tone", data: Data(value.utf8))
}

/// Загруженный эффект «тон» без файлов на диске.
func tone(_ value: Double, area: CustomEffect.Area = .frame, needs: EffectCapabilities = []) throws -> LoadedEffect {
    let registry = EffectFormatRegistry([ToneFormat(needs: needs)])
    var (effect, files) = try registry.importFile(toneFile("\(value)"))
    effect.area = area
    return try EffectPackage(effect: effect, files: files).load(registry)
}

/// Новый формат = новый тип и регистрация: весь путь без правок ядра.
@Suite struct NewFormatTests {
    let registry = EffectFormatRegistry([ToneFormat(), DoubleFormat()])

    @Test func fakeFormatGoesAllTheWay() throws {
        // Импорт файла.
        let (package, loaded) = try EffectPackage.open(toneFile("0.25"), registry: registry)
        #expect(package.effect.name == "мой тон")
        #expect(loaded.parameters.map(\.id) == ["scale"])
        #expect(loaded.summary == "Тон")
        // Экспорт и импорт обратно.
        let archive = EffectFile(name: "x.zorkoeffect", data: try package.archive())
        let (copy, again) = try EffectPackage.open(archive, registry: registry)
        #expect(copy == package)
        // Рендер в цепочке.
        let image = CustomEffectChain([again]).apply(to: EffectFrame(image: Render.gray(0.25)), available: [])
        #expect(abs(Render.red(image, x: 4, y: 4) - 0.5) < 0.01)
    }

    /// Формат не зарегистрирован: понятная ошибка, а не падение.
    @Test func unknownFormatIsReported() throws {
        let package = try EffectPackage.open(toneFile("0.25"), registry: registry).package
        let archive = EffectFile(name: "x.zorkoeffect", data: try package.archive())
        #expect(throws: EffectError.unknownFormat("test.tone")) {
            try EffectPackage.open(archive, registry: EffectFormatRegistry([DoubleFormat()]))
        }
        #expect(EffectError.unknownFormat("test.tone").localizedDescription.contains("test.tone"))
        #expect(throws: EffectError.unsupportedFile("tone")) {
            try EffectPackage.open(toneFile("1"), registry: EffectFormatRegistry())
        }
    }

    /// Причину отказа даёт сам формат.
    @Test func formatRejectsContent() {
        #expect(throws: EffectError.invalidContent("в файле не число")) {
            try registry.importFile(toneFile("много"))
        }
    }

    /// Одно расширение у двух форматов: берётся тот, которому файл подошёл.
    @Test func sharedExtensionPicksSuitableFormat() throws {
        var other = ToneFormat()
        other.id = "test.other"
        other.importTypes = ["double"]
        let shared = EffectFormatRegistry([other, DoubleFormat()])
        let effect = try shared.importFile(EffectFile(name: "a.double", data: Data("не число".utf8))).effect
        #expect(effect.references.map(\.id) == ["test.double"])
    }

    /// Пользователь выбрал, каким форматом открыть файл: область и начальные значения — от этого формата.
    @Test func chosenFormatIsUsed() throws {
        var other = ToneFormat()
        other.id = "test.other"
        other.defaultArea = .background
        other.suggested = ["scale": 2]
        let shared = EffectFormatRegistry([ToneFormat(), other])
        #expect(shared.formats(importing: "TONE").map(\.id) == ["test.tone", "test.other"])
        let first = try EffectPackage.open(toneFile("0.1"), registry: shared).package.effect
        #expect(first.references.first?.id == "test.tone")
        #expect(first.area == .frame)
        #expect(first.references.first?.parameters == [:])
        let chosen = try EffectPackage.open(toneFile("0.1"), registry: shared, as: "test.other").package.effect
        #expect(chosen.references.first?.id == "test.other")
        #expect(chosen.area == .background)
        #expect(chosen.references.first?.parameters == ["scale": 2])
        // Готовый эффект знает свой формат сам.
        let package = EffectPackage(effect: chosen, files: ["value.tone": Data("0.1".utf8)])
        let file = EffectFile(name: "x.zorkoeffect", data: try package.archive())
        #expect(try EffectPackage.open(file, registry: shared, as: "test.tone").package.effect == chosen)
    }

    /// Выбор из списка: целый номер варианта в пределах списка.
    @Test func optionsAreWholeNumbers() {
        let parameter = EffectParameter(id: "mode", title: "Как", options: ["а", "б", "в"], defaultOption: 1)
        #expect(parameter.value(in: [:]) == 1)
        #expect(parameter.value(in: ["mode": 1.7]) == 2)
        #expect(parameter.value(in: ["mode": 9]) == 2)
        #expect(parameter.value(in: ["mode": -1]) == 0)
    }

    /// Что сказал формат, видно и у составного эффекта.
    @Test func noticesReachGroup() throws {
        var format = ToneFormat()
        format.notices = ["уменьшено"]
        let registry = EffectFormatRegistry([format])
        let package = try EffectPackage.open(toneFile("0.1"), registry: registry).package
        #expect(try EffectPackage.group([package, package], name: "Набор").load(registry).notices == ["уменьшено", "уменьшено"])
    }

    /// Повторная регистрация заменяет формат.
    @Test func registrationReplacesSameID() throws {
        var registry = registry
        var newer = ToneFormat()
        newer.version = 2
        registry.register(newer)
        #expect(registry.formats.count == 2)
        #expect(try registry.format("test.tone").version == 2)
    }

    /// Эффект старой версии формата переводит сам формат; новее, чем понимает приложение, — отказ.
    @Test func formatVersions() throws {
        var reference = CustomEffect.FormatReference(id: "test.tone", version: 1, parameters: ["scale": 2],
                                                     files: ["tone": "value.tone"])
        var newer = ToneFormat()
        newer.version = 2
        let registry = EffectFormatRegistry([newer])
        let files = ["value.tone": Data("0.25".utf8)]
        let loaded = try EffectPackage(effect: CustomEffect(name: "a", content: .format(reference)), files: files).load(registry)
        #expect(loaded.effect.references.first?.version == 2)
        #expect(loaded.effect.references.first?.parameters == ["scale": 1])
        reference.version = 3
        #expect(throws: EffectError.newerFormat("Тон")) {
            try EffectPackage(effect: CustomEffect(name: "a", content: .format(reference)), files: files).load(registry)
        }
    }
}

@Suite struct EffectChainTests {
    func apply(_ effects: [LoadedEffect], to image: CIImage, mask: CIImage? = nil,
               available: EffectCapabilities = .personMask) -> CIImage {
        CustomEffectChain(effects).apply(to: EffectFrame(image: image, mask: mask), available: available)
    }

    func double() throws -> LoadedEffect {
        try EffectPackage.open(EffectFile(name: "a.double", data: Data()), registry: EffectFormatRegistry([DoubleFormat()])).loaded
    }

    /// Порядок важен: (0,2 + 0,1) × 2 против 0,2 × 2 + 0,1.
    @Test func orderMatters() throws {
        let tone = try tone(0.1), double = try double()
        let image = Render.gray(0.2)
        #expect(abs(Render.red(apply([tone, double], to: image), x: 4, y: 4) - 0.6) < 0.01)
        #expect(abs(Render.red(apply([double, tone], to: image), x: 4, y: 4) - 0.5) < 0.01)
    }

    /// Область: человек слева, фон справа; маски ещё нет — кадр не меняется.
    @Test func areaUsesMask() throws {
        let image = Render.gray(0.2)
        let person = apply([try tone(0.5, area: .person)], to: image, mask: Render.leftMask)
        #expect(abs(Render.red(person, x: 2, y: 8) - 0.7) < 0.01)
        #expect(abs(Render.red(person, x: 13, y: 8) - 0.2) < 0.01)
        let background = apply([try tone(0.5, area: .background)], to: image, mask: Render.leftMask)
        #expect(abs(Render.red(background, x: 2, y: 8) - 0.2) < 0.01)
        #expect(abs(Render.red(background, x: 13, y: 8) - 0.7) < 0.01)
        let noMask = apply([try tone(0.5, area: .person)], to: image)
        #expect(abs(Render.red(noMask, x: 2, y: 8) - 0.2) < 0.01)
    }

    /// Составной эффект: свой порядок внутри и своя область поверх областей вложенных.
    @Test func groupHasOrderAndArea() throws {
        let registry = EffectFormatRegistry([ToneFormat(), DoubleFormat()])
        let packages = try [toneFile("0.1"), EffectFile(name: "a.double", data: Data())].map {
            try EffectPackage.open($0, registry: registry).package
        }
        var group = EffectPackage.group(packages, name: "Набор")
        #expect(Set(group.files.keys) == ["1/value.tone", "2/a.double"])
        group.effect.area = .person
        // Через файл — тот же составной эффект.
        let file = EffectFile(name: "x.zorkoeffect", data: try group.archive())
        let loaded = try EffectPackage.open(file, registry: registry).loaded
        #expect(loaded.effect == group.effect)
        #expect(loaded.capabilities == .personMask)
        #expect(loaded.summary == "мой тон + a")
        let result = apply([loaded], to: Render.gray(0.2), mask: Render.leftMask)
        #expect(abs(Render.red(result, x: 2, y: 8) - 0.6) < 0.01)
        #expect(abs(Render.red(result, x: 13, y: 8) - 0.2) < 0.01)
    }

    /// Нужного нет у источника: эффект пропускается, остальные работают, причина понятна.
    @Test func unavailableEffectIsSkipped() throws {
        let depth = try tone(0.5, needs: .depth), plain = try tone(0.1)
        let chain = CustomEffectChain([depth, plain])
        #expect(chain.active(available: .personMask) == [plain])
        #expect(chain.capabilities(available: .personMask).isEmpty)
        #expect(chain.capabilities(available: [.personMask, .depth]) == .depth)
        let image = chain.apply(to: EffectFrame(image: Render.gray(0.2)), available: .personMask)
        #expect(abs(Render.red(image, x: 4, y: 4) - 0.3) < 0.01)
        #expect(depth.capabilities.subtracting(.personMask).missingReason?.contains("Kinect") == true)
        #expect(EffectCapabilities().missingReason == nil)
    }

    /// Параметр меняет вид без повторной загрузки; значения вне ползунка обрезаются, мусор — по умолчанию.
    @Test func parametersAreClamped() throws {
        let loaded = try tone(0.1)
        func value(_ scale: Double) -> Double {
            var effect = loaded.effect
            if case .format(var reference) = effect.content {
                reference.parameters = ["scale": scale]
                effect.content = .format(reference)
            }
            return Render.red(apply([loaded.updated(with: effect)], to: Render.gray(0.2)), x: 4, y: 4)
        }
        #expect(abs(value(2) - 0.4) < 0.01)
        #expect(abs(value(100) - 0.4) < 0.01)
        #expect(abs(value(-1) - 0.2) < 0.01)
        #expect(abs(value(.nan) - 0.3) < 0.01)
    }

    /// Вложенность и число форматов ограничены.
    @Test func groupLimits() throws {
        let registry = EffectFormatRegistry([DoubleFormat()])
        let one = CustomEffect(name: "a", content: .format(.init(id: "test.double", version: 1)))
        let nested = (0 ..< EffectFormatRegistry.maximumDepth).reduce(one) { effect, _ in
            CustomEffect(name: "g", content: .group([effect]))
        }
        let wide = CustomEffect(name: "g", content: .group(Array(repeating: one, count: EffectFormatRegistry.maximumFormats + 1)))
        for effect in [nested, wide] {
            #expect(throws: EffectError.tooComplex) {
                try registry.load(effect) { _ in Data() }
            }
        }
    }
}

@Suite struct AvatarFormatTests {
    /// Место аватара в цепочке: без мимики недоступен, с ней рисуется поверх кадра на месте лица.
    @Test func avatarUsesRig() throws {
        let registry = EffectFormatRegistry([SquareAvatarFormat()])
        let avatar = try EffectPackage.open(EffectFile(name: "a.square", data: Data()), registry: registry).loaded
        #expect(avatar.capabilities == .avatarRig)
        #expect(avatar.capabilities.missingReason != nil)
        let chain = CustomEffectChain([avatar])
        #expect(chain.active(available: [.personMask, .face, .depth]).isEmpty)
        var frame = EffectFrame(image: Render.gray(0.2))
        #expect(abs(Render.red(chain.apply(to: frame, available: .avatarRig), x: 8, y: 8) - 0.2) < 0.01)
        frame.avatarRig = AvatarRig(faceRect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        let image = chain.apply(to: frame, available: .avatarRig)
        #expect(Render.red(image, x: 8, y: 8) > 0.99)
        #expect(abs(Render.red(image, x: 1, y: 1) - 0.2) < 0.01)
    }

    /// Область аватару не подходит: какая бы ни сохранилась, он целый и маски не просит — сам и в группе. Остальных
    /// в группе её область по-прежнему ограничивает.
    @Test(arguments: CustomEffect.Area.allCases)
    func avatarIgnoresArea(area: CustomEffect.Area) throws {
        let registry = EffectFormatRegistry([SquareAvatarFormat(), ToneFormat()])
        var package = try EffectPackage.open(EffectFile(name: "a.square", data: Data()), registry: registry).package
        package.effect.area = area
        let avatar = try package.load(registry)
        #expect(!avatar.supportsArea)
        #expect(avatar.capabilities == .avatarRig)
        var frame = EffectFrame(image: Render.gray(0.2))
        frame.avatarRig = AvatarRig(faceRect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        // Квадрат аватара — на границе маски: половина на человеке, половина на фоне. Маски может и не быть.
        for mask in [nil, Render.leftMask] {
            frame.mask = mask
            let image = avatar.apply(to: frame)
            #expect(Render.red(image, x: 5, y: 8) > 0.99 && Render.red(image, x: 10, y: 8) > 0.99)
        }
        var group = EffectPackage.group([try EffectPackage.open(toneFile("0.5"), registry: registry).package, package], name: "Набор")
        group.effect.area = area
        let nested = EffectPackage.group([group], name: "Набор в наборе")
        for loaded in [try group.load(registry), try nested.load(registry)] {
            #expect(loaded.supportsArea)
            let image = loaded.apply(to: frame)
            #expect(Render.red(image, x: 5, y: 8) > 0.99 && Render.red(image, x: 10, y: 8) > 0.99)
            #expect(abs(Render.red(image, x: 1, y: 8) - (area == .background ? 0.2 : 0.7)) < 0.01)
            #expect(abs(Render.red(image, x: 14, y: 8) - (area == .person ? 0.2 : 0.7)) < 0.01)
        }
    }

    /// Размер и плавное появление — общие для всех аватаров, рендер о них не знает.
    @Test func scaleAndOpacityAreCommon() throws {
        let registry = EffectFormatRegistry([SquareAvatarFormat()])
        let avatar = try EffectPackage.open(EffectFile(name: "a.square", data: Data()), registry: registry).loaded
        #expect(avatar.parameters.map(\.id) == ["scale"])
        var frame = EffectFrame(image: Render.gray(0.2))
        frame.avatarRig = AvatarRig(faceRect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), opacity: 0.5)
        #expect(abs(Render.red(avatar.apply(to: frame), x: 8, y: 8) - 0.6) < 0.02)
        frame.avatarRig?.opacity = 1
        var effect = avatar.effect
        effect.content = .format(.init(id: "test.avatar", version: 1, parameters: ["scale": 2]))
        #expect(Render.red(avatar.updated(with: effect).apply(to: frame), x: 1, y: 1) > 0.99)
    }
}

/// Аватар с телом заменяет человека в маске для остальных эффектов. Человек — левая половина кадра 16×16, аватар —
/// квадрат 8×8 в правой, без пересечения: x 8…16, y 4…12.
@Suite struct AvatarSilhouetteTests {
    let format = SquareAvatarFormat(hasBody: true)

    func chain(_ area: CustomEffect.Area, avatarFirst: Bool, format: SquareAvatarFormat? = nil, grouped: Bool = false) throws -> CustomEffectChain {
        let registry = EffectFormatRegistry([format ?? self.format, ToneFormat()])
        var tone = try EffectPackage.open(EffectFile(name: "a.tone", data: Data("-0.5".utf8)), registry: registry).package
        tone.effect.area = area
        let avatar = try EffectPackage.open(EffectFile(name: "a.square", data: Data()), registry: registry).package
        let packages = avatarFirst ? [avatar, tone] : [tone, avatar]
        return CustomEffectChain(grouped ? [try EffectPackage.group(packages, name: "Набор").load(registry)]
            : try packages.map { try $0.load(registry) })
    }

    func frame(opacity: Double = 1) -> EffectFrame {
        EffectFrame(image: Render.gray(0.6), mask: Render.leftMask,
                    avatarRig: AvatarRig(faceRect: CGRect(x: 0.5, y: 0.25, width: 0.5, height: 0.5), opacity: opacity))
    }

    /// «Фон» не закрывает аватар, где бы эффект ни стоял, а настоящий человек — уже фон.
    @Test(arguments: [true, false], [true, false])
    func backgroundKeepsAvatar(avatarFirst: Bool, grouped: Bool) throws {
        let image = try chain(.background, avatarFirst: avatarFirst, grouped: grouped)
            .apply(to: frame(), available: [.personMask, .avatarRig])
        #expect(Render.red(image, x: 12, y: 8) > 0.99)
        #expect(abs(Render.red(image, x: 3, y: 8) - 0.1) < 0.01 && abs(Render.red(image, x: 12, y: 1) - 0.1) < 0.01)
    }

    /// «Человек» — только силуэт аватара: после аватара эффект на нём, до него — под ним.
    @Test(arguments: [true, false])
    func personIsAvatar(avatarFirst: Bool) throws {
        let image = try chain(.person, avatarFirst: avatarFirst).apply(to: frame(), available: [.personMask, .avatarRig])
        #expect(abs(Render.red(image, x: 12, y: 8) - (avatarFirst ? 0.5 : 1)) < 0.01)
        #expect(abs(Render.red(image, x: 3, y: 8) - 0.6) < 0.01 && abs(Render.red(image, x: 12, y: 1) - 0.6) < 0.01)
    }

    /// Аватар появляется — маска человека так же плавно уступает его силуэту.
    @Test func maskFollowsOpacity() throws {
        let chain = try chain(.background, avatarFirst: true)
        for opacity in [0, 0.25, 0.5, 0.75, 1] {
            let mask = try #require(chain.prepared(frame(opacity: opacity), available: [.personMask, .avatarRig]).mask)
            #expect(mask.extent == Render.extent)
            #expect(abs(Render.red(mask, x: 3, y: 8) - (1 - opacity)) < 0.01, "человек, \(opacity)")
            #expect(abs(Render.red(mask, x: 12, y: 8) - opacity) < 0.01, "аватар, \(opacity)")
            #expect(Render.red(mask, x: 12, y: 1) < 0.01)
        }
    }

    /// Один рендер на кадр: и для маски, и для самого аватара.
    @Test func avatarIsDrawnOnce() throws {
        let chain = try chain(.background, avatarFirst: false)
        format.count.value = 0
        _ = chain.apply(to: frame(), available: [.personMask, .avatarRig])
        #expect(format.count.value == 1)
    }

    /// Голова без тела маску не трогает; лица нет — тоже.
    @Test func headKeepsPersonMask() throws {
        let head = try chain(.background, avatarFirst: true, format: SquareAvatarFormat())
        let image = head.apply(to: frame(), available: [.personMask, .avatarRig])
        #expect(abs(Render.red(image, x: 3, y: 8) - 0.6) < 0.01 && abs(Render.red(image, x: 12, y: 8) - 0.5) < 0.01)
        var lost = frame()
        lost.avatarRig = nil
        let prepared = try chain(.background, avatarFirst: true).prepared(lost, available: [.personMask, .avatarRig])
        let mask = try #require(prepared.mask)
        #expect(prepared.replacement == nil && Render.red(mask, x: 3, y: 8) > 0.99)
    }

    /// Расстояние до аватара — как до лица человека; глубины нет — обычное.
    @Test func distanceIsFromFace() throws {
        let chain = try chain(.background, avatarFirst: true)
        var frame = frame()
        #expect(chain.prepared(frame, available: [.personMask, .avatarRig]).replacement?.distance == 1)
        // Верхняя половина кадра ближе, лицо — в ней.
        frame.depth = DepthFrame(width: 16, height: 16, millimeters: (0 ..< 256).map { $0 < 128 ? 1500 : 3000 })
        frame.avatarRig?.faceRect = CGRect(x: 0.25, y: 0.55, width: 0.3, height: 0.4)
        #expect(chain.prepared(frame, available: [.personMask, .avatarRig]).replacement?.distance == 1.5)
    }
}

@Suite struct EffectBudgetTests {
    /// 30 медленных кадров подряд — отказ; один быстрый начинает счёт заново.
    @Test func slowFramesInRow() {
        let budget = EffectBudget()
        for _ in 0 ..< 29 {
            budget.record(0.012)
        }
        budget.record(0.004)
        for _ in 0 ..< 29 {
            budget.record(0.012)
        }
        #expect(budget.failure == nil)
        budget.record(0.012)
        #expect(budget.failure?.localizedDescription == "Слишком медленный: 12 мс на кадр, можно до 8")
        // Отказ окончательный, пока эффект не включат снова.
        budget.record(0.001)
        #expect(budget.failure != nil)
    }

    /// На границе бюджета — ещё можно.
    @Test func limitItselfIsFine() {
        let budget = EffectBudget()
        for _ in 0 ..< 100 {
            budget.record(EffectBudget.limit)
        }
        #expect(budget.failure == nil)
    }

    /// Очень долгие кадры выключают эффект раньше тридцатого.
    @Test func hugeFramesStopEarlier() {
        let budget = EffectBudget()
        budget.record(0.6)
        #expect(budget.failure == nil)
        budget.record(0.6)
        #expect(budget.failure != nil)
    }

    @Test func firstFailureWins() {
        let budget = EffectBudget()
        budget.fail(.invalidContent("а"))
        budget.fail(.invalidContent("б"))
        #expect(budget.failure == .invalidContent("а"))
    }
}
