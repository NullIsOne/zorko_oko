import CoreImage
import Foundation
import Testing
import ZorkoCore
import ZorkoEffectLUT
import ZorkoEffects
import ZorkoProcessing
import ZorkoShaderCompiler
import ZorkoTestSupport
@testable import ZorkoApp

/// Выдуманный формат: приложение получает его только через реестр.
struct BlankFormat: EffectFormat {
    struct Content: EffectContent, EffectStage {
        var failure: EffectError?

        func stage(parameters _: [String: Double]) -> any EffectStage {
            self
        }

        func apply(to frame: EffectFrame) -> CIImage {
            CIImage(color: .white).cropped(to: frame.image.extent)
        }
    }

    var id = "test.blank"
    let version = 1
    var title = "Белый лист"
    let importTypes = ["blank"]
    var failure: EffectError?

    func resources(from file: EffectFile) throws -> [String: EffectFile] {
        guard !file.data.isEmpty else {
            throw EffectError.invalidContent("пустой файл")
        }
        return ["blank": EffectFile(name: "file.blank", data: file.data)]
    }

    func load(_: [String: Data]) throws -> any EffectContent {
        Content(failure: failure)
    }
}

/// Аватар: ядро и библиотека узнают его по формату, а не по рисованию.
struct BlankAvatarFormat: AvatarFormat {
    struct Renderer: AvatarRenderer {
        func render(_: AvatarRig, size _: CGSize) -> CIImage? { nil }
    }

    var id = "test.avatar"
    let version = 1
    let title = "Аватар"
    var importTypes = ["avatar"]

    func resources(from file: EffectFile) throws -> [String: EffectFile] {
        ["avatar": EffectFile(name: "file.\(importTypes[0])", data: file.data)]
    }

    func makeRenderer(_: [String: Data]) throws -> any AvatarRenderer {
        Renderer()
    }
}

private final class FakeCapture: FrameCapturing {
    var frame: CapturedFrame?

    func captureFrame() async -> CapturedFrame? {
        frame
    }
}

@MainActor
private final class LibraryFixture {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zorko-effects-\(UUID().uuidString)")
    let settings = SettingsStore(defaults: makeTestDefaults())
    let capture = FakeCapture()
    let chain = Box(CustomEffectChain())

    var directory: URL { folder.appendingPathComponent("Effects") }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    func library(_ registry: EffectFormatRegistry = EffectFormatRegistry([BlankFormat(), LUTFormat()])) async -> EffectLibrary {
        let library = EffectLibrary(settings: settings, registry: registry, directory: directory, capture: capture) { [chain] in
            chain.value = $0
        }
        library.start()
        await library.waitUntilLoaded()
        return library
    }

    func file(_ name: String, _ text: String = "x") throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// Добавить файлы с подтверждением.
    func add(_ names: String..., to library: EffectLibrary) async throws {
        for name in names {
            await library.open([try file("\(name).blank")])
            await library.confirmImport()
        }
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct EffectLibraryTests {
    private let fixture = LibraryFixture()

    /// Импорт: до «Добавить» ничего не меняется, после — копия файла, включён и в цепочке; переживает перезапуск.
    @Test func importAddsAfterConfirmation() async throws {
        let library = await fixture.library()
        let source = try fixture.file("Мой.blank")
        await library.open([source])
        let pending = try #require(library.pending)
        #expect(pending.name == "Мой")
        #expect(pending.isTestCard)
        #expect(pending.preview != nil)
        #expect(library.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.directory.path))

        library.renamePending("Лист")
        await library.confirmImport()
        #expect(library.pending == nil)
        #expect(library.items.map(\.effect.name) == ["Лист"])
        #expect(fixture.chain.value.effects.count == 1)

        try FileManager.default.removeItem(at: source)
        let restarted = await fixture.library()
        #expect(restarted.items == library.items)
        #expect(fixture.chain.value.effects.map(\.effect.name) == ["Лист"])
    }

    @Test func cancelLeavesNothing() async throws {
        let library = await fixture.library()
        await library.open([try fixture.file("a.blank")])
        await library.cancelImport()
        #expect(library.pending == nil)
        #expect(library.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.directory.path))
    }

    /// Живой кадр есть — превью на нём.
    @Test func previewUsesLiveFrame() async throws {
        fixture.capture.frame = CapturedFrame(frame: VideoFrame(pixelBuffer: try SyntheticFrames.bars(width: 64, height: 36)),
                                              configuration: EffectsConfiguration())
        let library = await fixture.library()
        await library.open([try fixture.file("a.blank")])
        #expect(library.pending?.isTestCard == false)
        #expect(library.pending?.preview != nil)
    }

    /// Битый файл — причина в окне, цепочка прежняя; следующий файл из той же пачки открывается.
    @Test func brokenFileIsReported() async throws {
        let library = await fixture.library()
        try await fixture.add("a", to: library)
        await library.open([try fixture.file("broken.cube", "LUT_3D_SIZE 5")])
        #expect(library.pending == nil)
        #expect(library.errorMessage?.contains("от 17 до 65") == true)
        #expect(fixture.chain.value.effects.count == 1)
        await library.open([try fixture.file("empty.blank", ""), try fixture.file("b.blank")])
        #expect(library.errorMessage == "пустой файл")
        #expect(library.pending?.name == "b")
    }

    /// Файл подходит нескольким форматам: выбор меняет превью, но не имя и не лист.
    @Test func pendingFormatCanBeChosen() async throws {
        let library = await fixture.library(EffectFormatRegistry([BlankFormat(), BlankFormat(id: "test.second", title: "Второй")]))
        await library.open([try fixture.file("a.blank"), try fixture.file("b.blank")])
        library.renamePending("Лист")
        #expect(library.pendingFormats.map(\.title) == ["Белый лист", "Второй"])
        let id = library.pending?.id
        #expect(library.pending?.format == "test.blank")
        await library.choosePendingFormat("test.second")
        #expect(library.pending?.format == "test.second")
        #expect(library.pending?.name == "Лист")
        #expect(library.pending?.id == id)
        #expect(library.pending?.preview != nil)
        await library.confirmImport()
        #expect(library.items.first?.effect.references.map(\.id) == ["test.second"])
        #expect(library.pending?.name == "b")
    }

    /// Эффект отказал на ходу: выключен, причина видна и после включения забывается; выбор переживает перезапуск.
    @Test func failedEffectIsStopped() async throws {
        let library = await fixture.library()
        try await fixture.add("a", "b", to: library)
        let id = library.items[0].id
        library.stop(id, because: .tooSlow(milliseconds: 12.3, limit: 8))
        #expect(library.items.map(\.isEnabled) == [false, true])
        #expect(library.items[0].stopReason == "Выключен. Слишком медленный: 12 мс на кадр, можно до 8")
        #expect(fixture.chain.value.effects.map(\.effect.name) == ["b"])
        #expect(fixture.settings.customEffects.enabled == [library.items[1].id])
        library.setEnabled(true, for: id)
        #expect(library.items[0].stopReason == nil)
        #expect(fixture.chain.value.effects.count == 2)
        // Уже выключенный повторно не трогаем: запоздалый отказ не должен оставить причину.
        library.setEnabled(false, for: id)
        library.stop(id, because: .unreadable)
        #expect(library.items[0].stopReason == nil)
    }

    /// Шаг, который сломался уже на превью, в библиотеку не попадает.
    @Test func brokenOnPreviewIsRefused() async throws {
        let library = await fixture.library(EffectFormatRegistry([BlankFormat(failure: .invalidContent("завис"))]))
        await library.open([try fixture.file("a.blank")])
        #expect(library.pending == nil)
        #expect(library.errorMessage == "завис")
    }

    /// Формат один — выбирать нечего; у встроенного примера он тоже уже выбран.
    @Test func noChoiceForSingleFormat() async throws {
        let library = await fixture.library(AppContainer.effectFormats(shaders: LocalShaderCompiler()))
        let sample = try #require(library.samples.first { $0.format == "image.texture" })
        await library.open(sample)
        #expect(library.pending?.format == "image.texture")
        #expect(library.pendingFormats.isEmpty)
        await library.confirmImport()
        #expect(library.items.first?.effect.area == .background)
    }

    /// «Новогодний» добавляется из примеров: четыре ползунка, глубина не обязательна.
    @Test(.enabled(if: LocalShaderCompiler.isSupported, "нужны динамические библиотеки Metal"))
    func newYearSampleIsAdded() async throws {
        let library = await fixture.library(AppContainer.effectFormats(shaders: LocalShaderCompiler()))
        await library.open(try #require(library.samples.first { $0.title == "Новогодний" }))
        await library.confirmImport()
        let item = try #require(library.items.first)
        #expect(item.effect.name == "Новогодний")
        #expect(item.loaded?.parameters.map(\.title) == ["Густота снега", "Скорость снега", "Скорость мигания", "Яркость гирлянды"])
        #expect(item.loaded?.capabilities == .personMask)
    }

    /// Несколько файлов сразу показываются по одному.
    @Test func filesAreQueued() async throws {
        let library = await fixture.library()
        await library.open([try fixture.file("a.blank"), try fixture.file("b.blank")])
        #expect(library.pending?.name == "a")
        await library.confirmImport()
        #expect(library.pending?.name == "b")
        await library.cancelImport()
        #expect(library.items.map(\.effect.name) == ["a"])
    }

    @Test func orderEnablingAndNamesPersist() async throws {
        let library = await fixture.library()
        try await fixture.add("a", "b", "c", to: library)
        let ids = library.items.map(\.id)
        library.move(ids[2], to: ids[0])
        #expect(library.items.map(\.effect.name) == ["c", "a", "b"])
        library.move(ids[2], to: ids[0])
        #expect(library.items.map(\.effect.name) == ["a", "c", "b"])
        library.setEnabled(false, for: ids[2])
        library.rename(ids[1], to: "  бэ ")
        library.rename(ids[0], to: "   ")
        library.setArea(.person, for: ids[0])
        #expect(fixture.chain.value.effects.map(\.effect.name) == ["a", "бэ"])
        #expect(fixture.chain.value.effects.first?.capabilities == .personMask)
        let restarted = await fixture.library()
        #expect(restarted.items == library.items)
    }

    /// Одинаковые файлы добавляются отдельными эффектами с разными именами.
    @Test func sameFileTwice() async throws {
        let library = await fixture.library()
        try await fixture.add("a", "a", to: library)
        #expect(library.items.map(\.effect.name) == ["a", "a 2"])
        #expect(Set(library.items.map(\.id)).count == 2)
    }

    @Test func removeDeletesFiles() async throws {
        let library = await fixture.library()
        try await fixture.add("a", to: library)
        library.remove(library.items[0].id)
        #expect(library.items.isEmpty)
        #expect(fixture.chain.value.effects.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)
    }

    /// Экспорт и импорт обратно дают тот же эффект с параметрами и областью.
    @Test func exportRoundTrip() async throws {
        let library = await fixture.library()
        await library.open(try #require(library.samples.first))
        await library.confirmImport()
        let id = library.items[0].id
        let strength = try #require(library.items[0].loaded?.parameters.first)
        library.setParameter(strength, to: 0.4, for: id)
        library.setArea(.background, for: id)
        let url = fixture.folder.appendingPathComponent("вечер.zorkoeffect")
        library.export(id, to: url)
        #expect(library.errorMessage == nil)
        await library.open([url])
        await library.confirmImport()
        #expect(library.items.count == 2)
        #expect(library.items[1].effect.content == library.items[0].effect.content)
        #expect(library.items[1].effect.area == .background)
    }

    /// Составной эффект из включённых: исходные выключаются, вид задаёт группа.
    @Test func groupEnabledEffects() async throws {
        let library = await fixture.library()
        try await fixture.add("a", to: library)
        #expect(!library.canGroup)
        try await fixture.add("b", to: library)
        library.groupEnabled(name: "Набор")
        #expect(library.items.map(\.isEnabled) == [false, false, true])
        #expect(library.items.last?.loaded?.summary == "a + b")
        let restarted = await fixture.library()
        #expect(restarted.items == library.items)
        #expect(fixture.chain.value.effects.map(\.effect.name) == ["Набор"])
    }

    /// Эффект неизвестного формата и испорченное описание: причина в списке, остальные работают, файлы не трогаем.
    @Test func damagedEffectsStayWithReason() async throws {
        let library = await fixture.library()
        try await fixture.add("a", "b", to: library)
        let broken = library.items[0].id
        let description = fixture.directory.appendingPathComponent("\(broken.uuidString)/effect.json")
        try Data("{".utf8).write(to: description)
        let restarted = await fixture.library()
        #expect(restarted.items[0].failure?.contains("повреждено") == true)
        #expect(restarted.items[1].failure == nil)
        #expect(fixture.chain.value.effects.map(\.effect.name) == ["b"])
        restarted.rename(broken, to: "новое")
        #expect(try Data(contentsOf: description) == Data("{".utf8))

        let withoutFormat = await fixture.library(EffectFormatRegistry([LUTFormat()]))
        #expect(withoutFormat.items[1].effect.name == "b")
        #expect(withoutFormat.items[1].failure?.contains("test.blank") == true)
        #expect(fixture.chain.value.effects.isEmpty)
    }

    /// Описание, исправленное руками на путь наружу, файлов за папкой не читает.
    @Test func pathsOutsideFolderAreRejected() async throws {
        let id = UUID()
        let folder = fixture.directory.appendingPathComponent(id.uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: fixture.directory.appendingPathComponent("secret.blank"))
        let reference = CustomEffect.FormatReference(id: "test.blank", version: 1, files: ["blank": "../secret.blank"])
        let effect = CustomEffect(id: id, name: "a", content: .format(reference))
        try EffectDescription.encode(effect).write(to: folder.appendingPathComponent("effect.json"))
        let library = await fixture.library()
        #expect(library.items.first?.failure?.contains("Небезопасный путь") == true)
    }
}

/// Включён может быть только один аватар, какого бы формата он ни был.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct OnlyAvatarTests {
    private let fixture = LibraryFixture()

    /// Белый лист и два формата аватаров, как 2D и 3D.
    private let registry = EffectFormatRegistry([BlankFormat(), BlankAvatarFormat(),
                                                 BlankAvatarFormat(id: "test.avatar3d", importTypes: ["avatar3d"])])

    private func library(adding names: String...) async throws -> EffectLibrary {
        let library = await fixture.library(registry)
        for name in names {
            await library.open([try fixture.file(name)])
            await library.confirmImport()
        }
        return library
    }

    private func enabled(_ library: EffectLibrary) -> [String] {
        library.items.filter(\.isEnabled).map(\.effect.name)
    }

    /// Добавленный или включённый аватар выключает прежний, другого формата тоже; остальные эффекты не трогаются.
    @Test func newAvatarReplacesPrevious() async throws {
        let library = try await library(adding: "лист.blank", "а.avatar", "б.avatar3d", "второй.blank")
        #expect(enabled(library) == ["лист", "б", "второй"])
        library.setEnabled(true, for: library.items[1].id)
        #expect(enabled(library) == ["лист", "а", "второй"])
        #expect(fixture.chain.value.effects.map(\.effect.name) == ["лист", "а", "второй"])
        #expect(library.items[2].stopReason == nil && library.errorMessage == nil)
        // Обычный эффект аватар не выключает, а выключенный аватар прежний не возвращает.
        library.setEnabled(false, for: library.items[0].id)
        library.setEnabled(true, for: library.items[0].id)
        #expect(enabled(library) == ["лист", "а", "второй"])
        library.setEnabled(false, for: library.items[1].id)
        #expect(enabled(library) == ["лист", "второй"])
        let restarted = await fixture.library(registry)
        #expect(restarted.items == library.items)
    }

    /// Сохранены два включённых аватара — остаётся первый по порядку, и это сразу сохраняется.
    @Test func savedAvatarsAreReduced() async throws {
        let library = try await library(adding: "а.avatar", "лист.blank", "б.avatar3d", "в.avatar")
        library.move(library.items[2].id, to: library.items[0].id)
        #expect(library.items.map(\.effect.name) == ["б", "а", "лист", "в"])
        fixture.settings.customEffects.enabled = Set(library.items.map(\.id))
        let restarted = await fixture.library(registry)
        #expect(enabled(restarted) == ["б", "лист"])
        #expect(fixture.chain.value.effects.map(\.effect.name) == ["б", "лист"])
        #expect(fixture.settings.customEffects.enabled == Set(restarted.items.filter(\.isEnabled).map(\.id)))
        #expect(fixture.settings.customEffects.order == library.items.map(\.id))
    }

    /// Набор с аватаром — тоже аватар.
    @Test func groupCountsAsAvatar() async throws {
        let library = try await library(adding: "лист.blank", "а.avatar")
        library.groupEnabled(name: "Набор")
        #expect(library.errorMessage == nil && enabled(library) == ["Набор"])
        library.setEnabled(true, for: library.items[0].id)
        library.setEnabled(true, for: library.items[1].id)
        #expect(enabled(library) == ["лист", "а"])
        library.setEnabled(true, for: library.items[2].id)
        #expect(enabled(library) == ["лист", "Набор"])
    }

    /// Набор с двумя аватарами не импортируется, даже если они вложены глубже; прежний аватар остаётся включён.
    @Test func groupWithTwoAvatarsIsRefused() async throws {
        let library = try await library(adding: "а.avatar")
        let packages = try ["avatar", "avatar3d"].map {
            try EffectPackage.open(EffectFile(name: "x.\($0)", data: Data("x".utf8)), registry: registry).package
        }
        let nested = EffectPackage.group([packages[0], EffectPackage.group([packages[1]], name: "Внутри")], name: "Два")
        for package in [EffectPackage.group(packages, name: "Два"), nested] {
            #expect(throws: EffectError.severalAvatars) { try package.load(registry) }
            let url = try fixture.file("Два.zorkoeffect")
            try package.archive().write(to: url)
            await library.open([url])
            #expect(library.pending == nil && library.errorMessage?.contains("несколько аватаров") == true)
        }
        #expect(enabled(library) == ["а"])
    }

    /// Все аватары приложения узнаются по формату, встроенный «Кот» — тоже.
    @Test func catIsAvatar() throws {
        let registry = AppContainer.effectFormats(shaders: LocalShaderCompiler())
        let cat = try #require(registry.samples.first { $0.title == "Кот" })
        #expect(try EffectPackage.open(cat.makeFile(), registry: registry).loaded.isAvatar)
        #expect(registry.formats.filter(\.isAvatar).map(\.id) == ["avatar.sprites"])
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct EffectLibraryContainerTests {
    /// Сборка приложения: зарегистрированный формат проходит от файла до кадра в камере, ядро о нём не знает.
    /// На время снимка у Kinect включается глубина.
    @Test func effectReachesCamera() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zorko-effects-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let kinect = FakeKinect(), sink = FakeFrameSink()
        let container = AppContainer(settings: SettingsStore(defaults: makeTestDefaults()),
                                     permissions: PermissionsService(readCameraStatus: { .authorized }),
                                     sink: sink, kinectDevice: kinect, makeCamera: { _ in FakeVideoSource() }, listCameras: { [] },
                                     audio: makeTestAudio(), analyzer: nil, effectsDirectory: folder.appendingPathComponent("Effects"),
                                     effectFormats: EffectFormatRegistry([BlankFormat()]))
        container.start()
        defer { container.shutdown() }
        kinect.emit(.running)
        let file = folder.appendingPathComponent("a.blank")
        try Data("x".utf8).write(to: file)
        // Кадров нет — превью на рисованном.
        await container.effectLibrary.open([file])
        #expect(container.effectLibrary.pending?.isTestCard == true)
        #expect(!kinect.depthEnabled)
        await container.effectLibrary.confirmImport()
        #expect(container.effects.configuration.hasCustomEffects)
        #expect(container.effects.configuration.requirements.isEmpty)

        kinect.emit(VideoFrame(pixelBuffer: try SyntheticFrames.bars(width: 640, height: 480)))
        // До кадра в камеру могла уйти заглушка, поэтому ждём белый кадр, а не любой.
        #expect(await eventually {
            sink.lastBuffer.flatMap { try? SyntheticFrames.pixel($0, 100, 500) } == [255, 255, 255]
        })
    }
}

/// Не на главном потоке: примеры LUT в отладочной сборке готовятся секунды, а другие тесты его ждут.
@Suite struct AppEffectFormatsTests {
    /// Все форматы приложения: id не повторяются, каждый пример открывается и переживает экспорт.
    @Test func everySampleSurvivesExport() throws {
        let registry = AppContainer.effectFormats(shaders: LocalShaderCompiler())
        #expect(Set(registry.formats.map(\.id)).count == registry.formats.count)
        #expect(Set(registry.samples.map(\.id)).count == registry.samples.count)
        for sample in registry.samples {
            let package = try EffectPackage.open(sample.makeFile(), registry: registry, as: sample.format).package
            let file = EffectFile(name: "x.zorkoeffect", data: try package.archive())
            #expect(try EffectPackage.open(file, registry: registry).package == package, "\(sample.title)")
        }
    }
}
