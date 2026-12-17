// swift-tools-version: 6.0
import PackageDescription

// Модули Zorko Oko (ROADMAP, «Архитектура модулей»). Три уровня:
//   ZorkoApp — сервисы и сборка конвейера (UI живёт в таргете приложения);
//   ZorkoInput (+ ZorkoInputKinect), ZorkoOutput, ZorkoVision, ZorkoProcessing — друг от друга не зависят;
//   ZorkoCore — общие типы, его же подключает расширение камеры.
// SPM не даёт импортировать модуль, от которого таргет не зависит, поэтому правило проверяется при сборке.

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
        .library(name: "ZorkoOutput", targets: ["ZorkoOutput"]),
        .library(name: "ZorkoVision", targets: ["ZorkoVision"]),
        .library(name: "ZorkoProcessing", targets: ["ZorkoProcessing"]),
        .library(name: "ZorkoApp", targets: ["ZorkoApp"]),
    ],
    targets: [
        .systemLibrary(
            name: "CLibFreenect",
            pkgConfig: "libfreenect",
            providers: [.brew(["libfreenect"])]
        ),

        // Уровень 3: общие типы.
        .target(name: "ZorkoCore"),

        // Уровень 2: модули одного уровня, зависят только от ZorkoCore.
        .target(name: "ZorkoInput", dependencies: ["ZorkoCore"]),
        .target(
            name: "ZorkoInputKinect",
            dependencies: ["ZorkoInput", "ZorkoCore", "CLibFreenect"],
            linkerSettings: homebrewLib
        ),
        .target(name: "ZorkoOutput", dependencies: ["ZorkoCore"]),
        .target(name: "ZorkoVision", dependencies: ["ZorkoCore"]),
        .target(name: "ZorkoProcessing", dependencies: ["ZorkoCore"]),

        // Уровень 1: сервисы приложения и сборка конвейера.
        .target(
            name: "ZorkoApp",
            dependencies: ["ZorkoCore", "ZorkoInput", "ZorkoInputKinect", "ZorkoOutput", "ZorkoVision", "ZorkoProcessing"]
        ),

        // Фейки и синтетические кадры для тестов.
        .target(name: "ZorkoTestSupport", dependencies: ["ZorkoCore", "ZorkoInput"], path: "Tests/Support"),

        .testTarget(name: "ZorkoCoreTests", dependencies: ["ZorkoCore", "ZorkoTestSupport"]),
        .testTarget(name: "ZorkoInputTests", dependencies: ["ZorkoInput", "ZorkoTestSupport"]),
        .testTarget(name: "ZorkoInputKinectTests", dependencies: ["ZorkoInputKinect", "ZorkoTestSupport"]),
        .testTarget(name: "ZorkoOutputTests", dependencies: ["ZorkoOutput", "ZorkoTestSupport"]),
        .testTarget(name: "ZorkoVisionTests", dependencies: ["ZorkoVision", "ZorkoTestSupport"]),
        .testTarget(name: "ZorkoProcessingTests", dependencies: ["ZorkoProcessing", "ZorkoTestSupport"]),
        .testTarget(name: "ZorkoAppTests", dependencies: ["ZorkoApp", "ZorkoTestSupport"]),
    ]
)
