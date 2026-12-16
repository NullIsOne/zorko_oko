// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ZorkoCore",
    platforms: [.macOS(.v14)],
    products: [
        // Общие константы и геометрия кадра: без libfreenect, подключается и в расширение камеры.
        .library(name: "ZorkoShared", targets: ["ZorkoShared"]),
        // Источники кадров и рендер: только для хост-приложения.
        .library(name: "ZorkoCore", targets: ["ZorkoCore"]),
    ],
    targets: [
        .systemLibrary(
            name: "CLibFreenect",
            pkgConfig: "libfreenect",
            providers: [.brew(["libfreenect"])]
        ),
        .target(name: "ZorkoShared"),
        .target(
            name: "ZorkoCore",
            dependencies: ["ZorkoShared", "CLibFreenect"],
            linkerSettings: [
                // Xcode из GUI не всегда находит pkg-config, поэтому путь Homebrew задан явно.
                // В рантайме дилибы берутся из ZorkoOko.app/Contents/Frameworks (scripts/embed-libfreenect.sh).
                .unsafeFlags(["-L/opt/homebrew/lib"]),
            ]
        ),
        .testTarget(name: "ZorkoCoreTests", dependencies: ["ZorkoCore", "ZorkoShared"]),
    ]
)
