import Foundation
import Testing
import ZorkoCore
import ZvonkoInput
import ZvonkoTestSupport
@testable import ZvonkoKit

/// Системная громкость микрофона: показываем, предупреждаем, меняем только по ползунку.
@MainActor
@Suite struct MicrophoneVolumeTests {
    func openHeadset(_ fixture: AudioFixture) async {
        fixture.last?.emit(AudioInputFormat(deviceName: "USB Audio Device", deviceUID: "usb-headset", channelCount: 1,
                                            sampleRate: 48000))
        _ = await eventuallyAudio { fixture.audio.microphoneVolume.deviceUID == "usb-headset" }
    }

    /// Zoom убавил гарнитуру до трети — в окне «Звук» видно 33% и подсказка; сами громкость не трогаем.
    @Test func lowSystemVolumeIsShown() async {
        let fixture = AudioFixture()
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        await openHeadset(fixture)
        let model = AudioViewModel(audio: fixture.audio)
        #expect(model.hasSystemVolume)
        #expect(model.systemVolumeText == "33%")
        #expect(model.systemVolumeHint == "Громкость микрофона в macOS — 33%. Zoom и другие приложения могут её менять")
        #expect(fixture.inputVolume.sets.isEmpty)
    }

    /// Другое приложение подвинуло громкость — ползунок следует; на максимуме подсказки нет.
    @Test func followsExternalChanges() async {
        let fixture = AudioFixture()
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        await openHeadset(fixture)
        fixture.inputVolume.externalChange(1, deviceUID: "usb-headset")
        let model = AudioViewModel(audio: fixture.audio)
        #expect(model.systemVolume == 1)
        #expect(model.systemVolumeHint == nil)
        #expect(fixture.inputVolume.sets.isEmpty)
    }

    /// Ползунок пользователя меняет системную громкость.
    @Test func sliderSetsVolume() async {
        let fixture = AudioFixture()
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        await openHeadset(fixture)
        let model = AudioViewModel(audio: fixture.audio)
        model.systemVolume = 0.8
        #expect(fixture.inputVolume.sets == [0.8])
        #expect(abs(model.systemVolume - 0.8) < 0.001)
    }

    /// У устройства нет громкости (вебка) — ползунка нет; микрофон закрылся — громкость сброшена.
    @Test func deviceWithoutVolume() async {
        let fixture = AudioFixture()
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        fixture.last?.emit(AudioInputFormat(deviceName: "GENERAL WEBCAM", deviceUID: "webcam", channelCount: 1,
                                            sampleRate: 16000))
        #expect(await eventuallyAudio { fixture.audio.microphoneVolume.deviceUID == "webcam" })
        let model = AudioViewModel(audio: fixture.audio)
        #expect(!model.hasSystemVolume)
        #expect(model.systemVolumeHint == nil)
        model.systemVolume = 0.5
        #expect(fixture.inputVolume.sets.isEmpty)
    }
}
