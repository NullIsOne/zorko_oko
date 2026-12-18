import AVFoundation
import Foundation
import Testing
import ZorkoCore
import ZvonkoInput
import ZvonkoTestSupport
@testable import ZvonkoKit

/// Звук от источника доходит до индикатора: источник → конвейер → громкость на главном потоке.
@MainActor
@Suite struct AudioLevelFlowTests {
    @Test func chunksReachLevelMeter() async {
        let fixture = AudioFixture()
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        let model = AudioViewModel(audio: fixture.audio)
        guard let source = fixture.last else {
            Issue.record("источник не создан")
            return
        }
        source.emit(AudioInputFormat(deviceName: "MacBook Pro Microphone", channelCount: 1, sampleRate: 48000))
        source.emit(.running)
        let amplitude = SyntheticAudio.sineAmplitude(rmsDB: -20)
        for index in 0 ..< 25 {
            source.emit(SyntheticAudio.sine(amplitude: amplitude, startFrame: index * 960, time: Double(index) * 0.02))
        }
        #expect(await eventuallyAudio { abs(model.level.envelopeDB - -20) < 1 })
        #expect(model.meterValue > 0.6)
        #expect(model.levelText == "-20 dB")
        #expect(model.inputDescription == "1 канал · 48 кГц")
        #expect(model.statusText == "Звук идёт")
    }

    /// Громкость наружу не чаще 30 раз в секунду, на каждый 20-мс кусок не выходит.
    @Test func levelIsThrottled() {
        let processor = AudioProcessor()
        let counter = Counter()
        processor.onLevel = { _ in counter.increment() }
        for index in 0 ..< 50 {
            processor.push(SyntheticAudio.sine(startFrame: index * 960, time: Double(index) * 0.02))
        }
        // 1 с звука → около 30 обновлений, а не 50.
        #expect((24 ... 34).contains(counter.value))
    }

    /// Смена источника сбрасывает громкость в тишину.
    @Test func sourceChangeResetsLevel() async {
        let fixture = AudioFixture()
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        fixture.last?.emit(.running)
        for index in 0 ..< 10 {
            fixture.last?.emit(SyntheticAudio.sine(amplitude: 0.5, startFrame: index * 960, time: Double(index) * 0.02))
        }
        #expect(await eventuallyAudio { fixture.audio.controller.level.envelopeDB > -10 })
        fixture.sources.selection = .device(id: "webcam")
        #expect(await eventuallyAudio { fixture.audio.controller.level == .silence })
    }

    /// Нет разрешения «Микрофон» — подсказка только для микрофонов Mac.
    @Test func permissionHint() {
        let fixture = AudioFixture(withKinect: true)
        fixture.permissionStatus = .denied
        fixture.audio.permission.refresh()
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        let model = AudioViewModel(audio: fixture.audio)
        #expect(model.permissionBlocksSource)
        fixture.sources.selection = .kinect
        #expect(!model.permissionBlocksSource)
    }
}

/// Счётчик вызовов с любого потока.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    func increment() {
        lock.withLock { count += 1 }
    }
}
