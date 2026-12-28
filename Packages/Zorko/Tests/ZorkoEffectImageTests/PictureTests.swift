import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import ZorkoEffects
@testable import ZorkoEffectImage

/// Картинка для тестов: `draw` рисует в sRGB, начало координат внизу.
func makePicture(_ width: Int, _ height: Int, type: UTType = .png, orientation: Int = 1,
                 _ draw: (CGContext) -> Void) throws -> Data {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: space,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    draw(context)
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
    let image = try #require(context.makeImage())
    CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
}

func fill(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> (CGContext) -> Void {
    { context in
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha))
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
    }
}

@Suite struct PictureTests {
    @Test(arguments: [UTType.png, .jpeg, .heic])
    func readsFileTypes(type: UTType) throws {
        let picture = try Picture(try makePicture(300, 200, type: type, fill(1, 0.5, 0)))
        #expect(picture.size == CGSize(width: 300, height: 200))
        #expect(picture.reducedFrom == nil)
        #expect(!picture.hasTransparency)
        #expect(!picture.isHollow)
    }

    /// Картинка с телефона: метка поворота применяется.
    @Test func appliesOrientation() throws {
        let picture = try Picture(try makePicture(300, 200, type: .jpeg, orientation: 6, fill(1, 0, 0)))
        #expect(picture.size == CGSize(width: 200, height: 300))
    }

    /// Больше 4096 точек — уменьшается с сохранением пропорций и предупреждением.
    @Test func reducesLargePicture() throws {
        let format = OverlayFormat()
        let file = EffectFile(name: "a.png", data: try makePicture(6000, 3000, fill(0, 0, 1)))
        let loaded = try EffectPackage.open(file, registry: EffectFormatRegistry([format])).loaded
        #expect(loaded.notices == ["Картинка 6000×3000 уменьшена до 4096×2048"])
        let small = EffectFile(name: "a.png", data: try makePicture(40, 30, fill(0, 0, 1)))
        #expect(try EffectPackage.open(small, registry: EffectFormatRegistry([format])).loaded.notices.isEmpty)
    }

    /// Огромная картинка отклоняется по размеру, до распаковки пикселей.
    @Test func rejectsHugePicture() throws {
        let context = try #require(CGContext(data: nil, width: 12000, height: 9000, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let data = PictureSample.png(try #require(context.makeImage()))
        #expect(throws: EffectError.invalidContent("Слишком большая картинка: 12000×9000, можно до 100 мегапикселей")) {
            try Picture(data)
        }
    }

    @Test func rejectsBrokenFiles() throws {
        for data in [Data(), Data("не картинка".utf8)] {
            #expect(throws: EffectError.self) {
                try Picture(data)
            }
        }
        // Чужой тип под видом PNG.
        let tiff = try makePicture(20, 20, type: .tiff, fill(1, 1, 1))
        #expect(throws: EffectError.invalidContent("Это не картинка: подходят PNG, JPEG и HEIC")) {
            try Picture(tiff)
        }
    }

    @Test func seesTransparency() throws {
        let hollow = try Picture(try makePicture(400, 300) { context in
            fill(1, 0, 0)(context)
            context.clear(CGRect(x: 50, y: 50, width: 300, height: 200))
        })
        #expect(hollow.hasTransparency)
        #expect(hollow.isHollow)
        let logo = try Picture(try makePicture(400, 300) { context in
            context.setFillColor(gray: 1, alpha: 1)
            context.fillEllipse(in: CGRect(x: 100, y: 50, width: 200, height: 200))
        })
        #expect(logo.hasTransparency)
        #expect(!logo.isHollow)
    }

    @Test func placementKeepsProportions() {
        let area = CGRect(x: 0, y: 60, width: 640, height: 360), square = CGSize(width: 100, height: 100)
        #expect(Placement().rect(for: square, in: area) == CGRect(x: 140, y: 60, width: 360, height: 360))
        #expect(Placement(fit: .fill).rect(for: square, in: area) == CGRect(x: 0, y: -80, width: 640, height: 640))
        #expect(Placement(fit: .stretch).rect(for: square, in: area) == area)
        // Углы: 0 — левый нижний, 1 — правый верхний, картинка целиком внутри.
        #expect(Placement(scale: 0.5, x: 0, y: 0).rect(for: square, in: area) == CGRect(x: 0, y: 60, width: 180, height: 180))
        #expect(Placement(scale: 0.5, x: 1, y: 1).rect(for: square, in: area) == CGRect(x: 460, y: 240, width: 180, height: 180))
    }

    /// Начальный вид зависит от картинки: рамка и заставка — на весь кадр, логотип — в углу, мелкая текстура — плиткой.
    @Test func suggestsParameters() throws {
        func overlay(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) throws -> [String: Double] {
            OverlayContent(picture: try Picture(try makePicture(width, height, draw))).suggestedParameters
        }
        #expect(try overlay(1280, 720, fill(1, 0, 0)) == ["fit": 1])
        #expect(try overlay(1280, 720) { _ in } == ["fit": 2])
        #expect(try overlay(200, 200, fill(1, 0, 0)) == OverlayContent.logo)
        #expect(TextureContent(picture: try Picture(try makePicture(64, 64, fill(1, 0, 0)))).suggestedParameters == ["mode": 2])
        #expect(TextureContent(picture: try Picture(try makePicture(1280, 720, fill(1, 0, 0)))).suggestedParameters.isEmpty)
    }
}
