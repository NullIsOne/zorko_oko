import Foundation
import Testing
import ZorkoCore
import ZvonkoInput
import ZvonkoProcessing
import ZvonkoTestSupport
@testable import ZvonkoKit

/// Опора эхоподавления: запись системного звука запускается и останавливается вместе с эхоподавлением.
@MainActor
@Suite struct EchoReferenceTests {
    @Test func followsEchoSetting() {
        let fixture = AudioFixture()
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        // По умолчанию эхоподавление включено — опора пишется.
        #expect(fixture.echoSource.isRunning)
        let model = AudioViewModel(audio: fixture.audio)
        #expect(model.echoAvailable)

        model.echoCancellation = false
        #expect(!fixture.echoSource.isRunning)
        #expect(fixture.settings.processing.echoCancellation == false)
        #expect(fixture.audio.echoReference.state == .off)

        model.echoCancellation = true
        #expect(fixture.echoSource.isRunning)
    }

    /// Звук из динамиков дошёл — «слышим звук», и конвейер начинает вычитать эхо.
    @Test func signalReachesPipeline() async {
        let fixture = AudioFixture()
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        #expect(fixture.audio.echoReference.state == .running(signal: false))
        fixture.echoSource.emit(SyntheticAudio.sine(amplitude: 0.3, sampleRate: 48000, channels: 2))
        #expect(fixture.audio.controller.processor.pipeline.isEchoCancelling)
        #expect(await eventuallyAudio(timeout: 3) { fixture.audio.echoReference.state == .running(signal: true) })
    }

    /// macOS без process tap — честно «эхоподавления нет».
    @Test func unavailableWithoutTap() {
        let controller = EchoReferenceController(pipeline: AudioPipeline(), makeSource: nil)
        #expect(controller.state == .unavailable)
        controller.start()
        #expect(controller.state == .unavailable)
        #expect(controller.statusText == "Нужна macOS 14.2 или новее — эхоподавления нет")
    }

    @Test func tapFailureIsShown() {
        let source = FakeEchoReference()
        source.failure = CocoaError(.featureUnsupported)
        let controller = EchoReferenceController(pipeline: AudioPipeline(), makeSource: { source })
        controller.start()
        guard case .failed = controller.state else {
            Issue.record("ожидали ошибку, а состояние \(String(describing: controller.state))")
            return
        }
    }
}
