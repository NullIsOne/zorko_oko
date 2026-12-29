// swift-tools-version: 6.0
import PackageDescription

// Модули Zorko Oko (ROADMAP, «Архитектура модулей»). Три уровня:
//   ZorkoApp — сервисы и сборка конвейера (UI живёт в таргете приложения), связывает звук и картинку;
//   ZvonkoKit — сборка звуковой части, её же подключит приложение Zvonko только со звуком;
//   ZorkoInput (+ ZorkoInputKinect), ZorkoOutput, ZorkoVision, ZorkoProcessing, ZorkoGestures — картинка,
//   ZvonkoInput, ZvonkoProcessing, ZvonkoOutput, ZvonkoSpeech — звук; модули одного уровня друг от друга не зависят,
//   звук не зависит от картинки и наоборот;
//   ZorkoEffects — ядро своих эффектов (протоколы форматов, цепочка, пакет), лежит под ZorkoProcessing; каждый формат —
//   свой модуль ZorkoEffect*, тяжёлые зависимости подключаются только к нему;
//   ZorkoCore — общие типы, его же подключает расширение камеры.
// SPM не даёт импортировать модуль, от которого таргет не зависит, поэтому правило проверяется при сборке.
// Отделяемость звука дополнительно проверяет ZvonkoOnlyTests (ModuleBoundaryTests).

/// libfreenect из Homebrew. Xcode из GUI не всегда находит pkg-config, поэтому путь задан явно.
/// В рантайме дилибы берутся из ZorkoOko.app/Contents/Frameworks (scripts/embed-libfreenect.sh).
let homebrewLib: [LinkerSetting] = [.unsafeFlags(["-L/opt/homebrew/lib"])]

let package = Package(
    name: "Zorko",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ZorkoCore", targets: ["ZorkoCore"]),
        .library(name: "ZorkoInput", targets: ["ZorkoInput"]),
        .library(name: "ZorkoInputKinect", targets: ["ZorkoInputKinect"]),
        .library(name: "ZorkoKinectDevice", targets: ["ZorkoKinectDevice"]),
        .library(name: "ZorkoOutput", targets: ["ZorkoOutput"]),
        .library(name: "ZorkoVision", targets: ["ZorkoVision"]),
        .library(name: "ZorkoProcessing", targets: ["ZorkoProcessing"]),
        .library(name: "ZorkoEffects", targets: ["ZorkoEffects"]),
        .library(name: "ZorkoEffectLUT", targets: ["ZorkoEffectLUT"]),
        .library(name: "ZorkoEffectImage", targets: ["ZorkoEffectImage"]),
        .library(name: "ZorkoEffectFilters", targets: ["ZorkoEffectFilters"]),
        .library(name: "ZorkoEffectShader", targets: ["ZorkoEffectShader"]),
        .library(name: "ZorkoEffectAvatar2D", targets: ["ZorkoEffectAvatar2D"]),
        .library(name: "ZorkoShaderCompiler", targets: ["ZorkoShaderCompiler"]),
        .library(name: "ZorkoGestures", targets: ["ZorkoGestures"]),
        .library(name: "ZorkoApp", targets: ["ZorkoApp"]),
        .library(name: "ZvonkoInput", targets: ["ZvonkoInput"]),
        .library(name: "ZvonkoInputKinect", targets: ["ZvonkoInputKinect"]),
        .library(name: "ZvonkoProcessing", targets: ["ZvonkoProcessing"]),
        .library(name: "ZvonkoOutput", targets: ["ZvonkoOutput"]),
        .library(name: "ZvonkoSpeech", targets: ["ZvonkoSpeech"]),
        .library(name: "ZvonkoKit", targets: ["ZvonkoKit"]),
    ],
    targets: [
        .systemLibrary(
            name: "CLibFreenect",
            pkgConfig: "libfreenect",
            providers: [.brew(["libfreenect"])]
        ),

        // Уровень 3: общие типы.
        .target(name: "ZorkoCore"),

        // Общее устройство Kinect для картинки и звука: одно открытое устройство libfreenect с повторами,
        // мотором и светодиодом. Им пользуются ZorkoInputKinect (видео) и ZvonkoInputKinect (микрофоны).
        .target(
            name: "ZorkoKinectDevice",
            dependencies: ["ZorkoCore", "CLibFreenect"],
            linkerSettings: homebrewLib
        ),

        // Ядро своих эффектов: о конкретных форматах не знает, их регистрирует ZorkoApp.
        .target(name: "ZorkoEffects", dependencies: ["ZorkoCore"]),
        // Форматы эффектов: каждый — свой модуль поверх ядра.
        .target(name: "ZorkoEffectLUT", dependencies: ["ZorkoEffects"]),
        .target(name: "ZorkoEffectImage", dependencies: ["ZorkoEffects"]),
        .target(name: "ZorkoEffectFilters", dependencies: ["ZorkoEffects"]),
        .target(name: "ZorkoEffectShader", dependencies: ["ZorkoEffects", "ZorkoShaderCompiler"]),
        // Аватар из картинок; чтение и уменьшение картинок — как у форматов из одной картинки.
        .target(name: "ZorkoEffectAvatar2D", dependencies: ["ZorkoCore", "ZorkoEffects", "ZorkoEffectImage"]),
        // Компиляция чужих шейдеров: XPC-сервис (цель ZorkoShaderService) и его клиент. Ни от чего не зависит:
        // в сервис не должно попасть ничего лишнего.
        .target(name: "ZorkoShaderCompiler"),

        // Уровень 2: модули одного уровня, зависят только от ZorkoCore (ZorkoProcessing — ещё от ядра эффектов).
        .target(name: "ZorkoInput", dependencies: ["ZorkoCore"]),
        .target(
            name: "ZorkoInputKinect",
            dependencies: ["ZorkoInput", "ZorkoCore", "ZorkoKinectDevice", "CLibFreenect"],
            linkerSettings: homebrewLib
        ),
        .target(name: "ZorkoOutput", dependencies: ["ZorkoCore"]),
        .target(name: "ZorkoVision", dependencies: ["ZorkoCore"]),
        .target(name: "ZorkoProcessing", dependencies: ["ZorkoCore", "ZorkoEffects"]),
        // Жесты: форма руки, активная зона, распознавание. Чистый Swift без Vision — всё тестируется на синтетике.
        .target(name: "ZorkoGestures", dependencies: ["ZorkoCore"]),

        // Сторонний C-код звука (BSD): шумоподавление RNNoise. Предупреждения чужого кода не показываем.
        .target(
            name: "CRNNoise",
            exclude: ["COPYING", "README.md"],
            cSettings: [.unsafeFlags(["-w"])]
        ),
        // Сторонний C-код звука (BSD): эхоподавление SpeexDSP (MDF и препроцессор остаточного эха).
        .target(
            name: "CSpeexDSP",
            exclude: ["COPYING", "README.md"],
            cSettings: [.define("FLOATING_POINT"), .define("USE_SMALLFT"), .define("EXPORT", to: ""), .unsafeFlags(["-w"])]
        ),

        // Уровень 2, звук: без видео, Vision и Core Image.
        .target(name: "ZvonkoInput", dependencies: ["ZorkoCore"]),
        .target(
            name: "ZvonkoInputKinect",
            dependencies: ["ZvonkoInput", "ZorkoCore", "ZorkoKinectDevice", "CLibFreenect"],
            linkerSettings: homebrewLib
        ),
        .target(name: "ZvonkoProcessing", dependencies: ["ZorkoCore", "CRNNoise", "CSpeexDSP"]),
        .target(name: "ZvonkoOutput", dependencies: ["ZorkoCore"]),
        // Речь: распознавание на устройстве (Apple Speech) и автоопределение ru/en для субтитров.
        .target(name: "ZvonkoSpeech"),

        // Общие сервисы звука: сборка звуковой части для Zorko Oko и будущего Zvonko.
        .target(name: "ZvonkoKit", dependencies: ["ZorkoCore", "ZvonkoInput", "ZvonkoProcessing", "ZvonkoOutput"]),

        // Уровень 1: сервисы приложения и сборка конвейера.
        .target(
            name: "ZorkoApp",
            dependencies: ["ZorkoCore", "ZorkoInput", "ZorkoInputKinect", "ZorkoOutput", "ZorkoVision", "ZorkoProcessing",
                           "ZorkoEffects", "ZorkoEffectLUT", "ZorkoEffectImage", "ZorkoEffectFilters",
                           "ZorkoEffectShader", "ZorkoEffectAvatar2D", "ZorkoShaderCompiler", "ZorkoGestures",
                           "ZorkoKinectDevice", "ZvonkoKit", "ZvonkoInputKinect", "ZvonkoProcessing", "ZvonkoSpeech"]
        ),

        // Фейки и синтетические кадры и звук для тестов.
        .target(name: "ZorkoTestSupport", dependencies: ["ZorkoCore", "ZorkoInput"], path: "Tests/Support"),
        .target(name: "ZvonkoTestSupport", dependencies: ["ZorkoCore", "ZvonkoInput", "ZvonkoSpeech"],
                path: "Tests/ZvonkoSupport"),

        .testTarget(name: "ZorkoCoreTests", dependencies: ["ZorkoCore", "ZorkoTestSupport"]),
        .testTarget(name: "ZorkoInputTests", dependencies: ["ZorkoInput", "ZorkoTestSupport"]),
        .testTarget(name: "ZorkoInputKinectTests", dependencies: ["ZorkoInputKinect", "ZorkoTestSupport"]),
        .testTarget(name: "ZorkoOutputTests", dependencies: ["ZorkoOutput", "ZorkoTestSupport"]),
        .testTarget(name: "ZorkoVisionTests", dependencies: ["ZorkoVision", "ZorkoTestSupport"]),
        .testTarget(name: "ZorkoProcessingTests", dependencies: ["ZorkoProcessing", "ZorkoTestSupport"]),
        .testTarget(name: "ZorkoEffectsTests", dependencies: ["ZorkoEffects", "ZorkoTestSupport"]),
        // Обработчик кадра — чтобы проверять LUT на настоящем пути кадра.
        .testTarget(name: "ZorkoEffectLUTTests", dependencies: ["ZorkoEffectLUT", "ZorkoEffects", "ZorkoProcessing", "ZorkoTestSupport"]),
        .testTarget(name: "ZorkoEffectImageTests",
                    dependencies: ["ZorkoEffectImage", "ZorkoEffects", "ZorkoProcessing", "ZorkoTestSupport"]),
        .testTarget(name: "ZorkoEffectFiltersTests",
                    dependencies: ["ZorkoEffectFilters", "ZorkoEffects", "ZorkoProcessing", "ZorkoTestSupport"]),
        .testTarget(name: "ZorkoEffectShaderTests",
                    dependencies: ["ZorkoEffectShader", "ZorkoShaderCompiler", "ZorkoEffects", "ZorkoProcessing", "ZorkoTestSupport"]),
        .testTarget(name: "ZorkoEffectAvatar2DTests",
                    dependencies: ["ZorkoEffectAvatar2D", "ZorkoEffectShader", "ZorkoShaderCompiler", "ZorkoEffects", "ZorkoProcessing",
                                   "ZorkoTestSupport"]),
        .testTarget(name: "ZorkoGesturesTests", dependencies: ["ZorkoGestures", "ZorkoTestSupport"]),
        .testTarget(
            name: "ZorkoAppTests",
            dependencies: ["ZorkoApp", "ZorkoEffects", "ZorkoEffectLUT", "ZorkoShaderCompiler", "ZorkoGestures", "ZorkoTestSupport",
                           "ZvonkoTestSupport"]
        ),
        .testTarget(name: "ZvonkoInputTests", dependencies: ["ZvonkoInput", "ZvonkoTestSupport"]),
        .testTarget(name: "ZvonkoInputKinectTests", dependencies: ["ZvonkoInputKinect", "ZvonkoProcessing", "ZvonkoTestSupport"]),
        .testTarget(name: "ZvonkoProcessingTests", dependencies: ["ZvonkoProcessing", "ZvonkoTestSupport"]),
        .testTarget(name: "ZvonkoOutputTests", dependencies: ["ZvonkoOutput", "ZvonkoTestSupport"]),
        // Речь: выбор языка на фейках; разведка распознавания (этап 0.6, шаг 1) — только по запросу.
        .testTarget(name: "ZvonkoSpeechTests", dependencies: ["ZvonkoSpeech", "ZvonkoTestSupport"]),
        // Звуковая часть целиком без картинки: если в звук протащат видео, Vision или Core Image, упадёт здесь.
        .testTarget(
            name: "ZvonkoOnlyTests",
            dependencies: ["ZvonkoKit", "ZvonkoInput", "ZvonkoProcessing", "ZvonkoOutput", "ZvonkoTestSupport"]
        ),
    ]
)
