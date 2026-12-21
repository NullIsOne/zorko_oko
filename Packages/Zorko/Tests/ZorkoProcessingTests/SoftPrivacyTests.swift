import CoreGraphics
import CoreImage
import Foundation
import Testing
import ZorkoCore
import ZorkoTestSupport
@testable import ZorkoProcessing

/// Мягкая приватность: глаза и рот поверх силуэта.
@Suite struct SoftPrivacyTests {
    /// Синтетическое лицо: глаза — квадратики, рот — плоский прямоугольник (доли кадра).
    let face = FaceFeatures(
        leftEye: [CGPoint(x: 0.35, y: 0.62), CGPoint(x: 0.42, y: 0.62), CGPoint(x: 0.42, y: 0.66), CGPoint(x: 0.35, y: 0.66)],
        rightEye: [CGPoint(x: 0.58, y: 0.62), CGPoint(x: 0.65, y: 0.62), CGPoint(x: 0.65, y: 0.66), CGPoint(x: 0.58, y: 0.66)],
        lips: [CGPoint(x: 0.43, y: 0.37), CGPoint(x: 0.57, y: 0.37), CGPoint(x: 0.57, y: 0.46), CGPoint(x: 0.43, y: 0.46)]
    )
    let size = CGSize(width: 64, height: 48)

    func gray(_ image: CIImage) -> [UInt8] {
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        var pixels = [UInt8](repeating: 0, count: 64 * 48 * 4)
        context.render(image, toBitmap: &pixels, rowBytes: 64 * 4, bounds: CGRect(origin: .zero, size: size),
                       format: .RGBA8, colorSpace: nil)
        return stride(from: 0, to: pixels.count, by: 4).map { pixels[$0] }
    }

    /// Пиксель (x, y) в координатах Core Image (начало снизу); bitmap идёт сверху вниз.
    func value(_ pixels: [UInt8], x: Int, y: Int) -> UInt8 { pixels[(47 - y) * 64 + x] }

    @Test func maskCoversEyesAndMouth() throws {
        let pixels = gray(try #require(FaceFeatureMask.image(face, size: size, mouthOpen: 0)))
        #expect(value(pixels, x: 24, y: 30) > 200)  // левый глаз
        #expect(value(pixels, x: 39, y: 30) > 200)  // правый глаз
        #expect(value(pixels, x: 32, y: 20) > 200)  // рот
        #expect(value(pixels, x: 5, y: 5) < 20)     // остальное
    }

    /// Громкая речь открывает рот: белого в маске больше.
    @Test func mouthOpensWithLoudness() throws {
        let closed = gray(try #require(FaceFeatureMask.image(face, size: size, mouthOpen: 0))).filter { $0 > 128 }.count
        let open = gray(try #require(FaceFeatureMask.image(face, size: size, mouthOpen: 1))).filter { $0 > 128 }.count
        #expect(open > closed)
    }

    @Test func requirementsAskForLandmarks() {
        var settings = EffectSettings()
        settings.privacy = .silhouette
        #expect(!EffectsConfiguration(settings: settings).requirements.contains(.faceLandmarks))
        settings.showFaceFeatures = true
        #expect(EffectsConfiguration(settings: settings).requirements.contains(.faceLandmarks))
        settings.privacy = .off
        #expect(!EffectsConfiguration(settings: settings).requirements.contains(.faceLandmarks))
        settings.privacy = .hologram
        #expect(EffectsConfiguration(settings: settings, sourceHasDepth: true).requirements == [.depth, .faceLandmarks])
    }

    /// Силуэт с мягкой приватностью: на месте глаза виден настоящий кадр, остальное человека — цвет силуэта.
    @Test func silhouetteShowsEyes() throws {
        let frame = try SyntheticFrames.make(width: 64, height: 48) { _, _ in (50, 50, 200) }
        var settings = EffectSettings()
        settings.privacy = .silhouette
        settings.showFaceFeatures = true
        settings.silhouetteColor = EffectSettings.RGB(red: 0, green: 1, blue: 0)
        let input = VideoFrame(pixelBuffer: frame, personMask: personMask(), face: face)
        let output = try #require(EffectProcessor().process(input, configuration: EffectsConfiguration(settings: settings)))
        // Глаз — x 24, y 30 снизу = строка 17 сверху: настоящий (синий) кадр. Плечо — x 32, строка 40: силуэт.
        let eye = try SyntheticFrames.pixel(output, 24, 17)
        let body = try SyntheticFrames.pixel(output, 32, 40)
        #expect(eye[2] > 150 && eye[1] < 150, "глаз \(eye)")
        #expect(body[1] > 200 && body[2] < 60, "тело \(body)")

        // Без переключателя глаз тоже залит силуэтом.
        settings.showFaceFeatures = false
        let plain = try #require(EffectProcessor().process(input, configuration: EffectsConfiguration(settings: settings)))
        #expect(try SyntheticFrames.pixel(plain, 24, 17)[1] > 200)
    }
}
