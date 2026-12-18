import Foundation
import Testing
import ZorkoCore
import ZvonkoInput
import ZvonkoProcessing
import ZvonkoTestSupport
@testable import ZvonkoKit

/// Голова «в кадре» для тестов.
final class FixedHead: HeadDirectionProvider, @unchecked Sendable {
    var headDegrees: Double? = 20
}

@MainActor
@Suite struct BeamViewModelTests {
    @Test func describesDirection() {
        #expect(AudioViewModel.describe(0.4) == "прямо")
        #expect(AudioViewModel.describe(20.3) == "20° вправо")
        #expect(AudioViewModel.describe(-35) == "35° влево")
    }

    /// «За мной» без картинки (Zvonko) недоступен; с положением головы — выбирается и сохраняется.
    @Test func followMeNeedsHeadDirection() {
        let fixture = AudioFixture()
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        let model = AudioViewModel(audio: fixture.audio)
        #expect(model.beamMode == .straight)
        model.beamMode = .followMe
        #expect(model.beamMode == .straight)

        fixture.audio.controller.headDirection = FixedHead()
        model.beamMode = .followMe
        #expect(model.beamMode == .followMe)
        #expect(fixture.settings.processing.beamMode == .followMe)
    }

    /// Направление показываем только у массива микрофонов (4 канала).
    @Test func directionOnlyForMicArray() async {
        let fixture = AudioFixture()
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        let model = AudioViewModel(audio: fixture.audio)
        fixture.last?.emit(AudioInputFormat(deviceName: "USB Audio Device", deviceUID: "usb", channelCount: 1, sampleRate: 48000))
        fixture.last?.emit(.running)
        #expect(await eventuallyAudio { model.isRunning })
        #expect(!model.isMicArray)
        #expect(model.directionText == "Направление есть только у микрофонов Kinect")
    }
}
