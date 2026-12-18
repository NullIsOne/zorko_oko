import CoreAudio
import Foundation
import Testing
import ZorkoCore
import ZvonkoProcessing
import ZvonkoTestSupport
@testable import ZvonkoOutput

/// Путь вебки целиком: моно 16 кГц → конвейер (48 кГц) → вывод в устройство стерео. Уровень по пути не теряется:
/// моно раскладывается в оба канала как есть (без −3/−6 дБ), ресемплинг громкость не меняет.
@Suite struct MonoToStereoPathTests {
    /// Колбэк устройства на `frames` кадров стерео (два неперемежённых буфера, как у AUHAL).
    func render(_ sink: DeviceAudioSink, frames: Int) -> (left: [Float], right: [Float]) {
        let left = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        let right = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        defer {
            left.deallocate()
            right.deallocate()
            free(list.unsafeMutablePointer)
        }
        list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: UnsafeMutableRawPointer(left))
        list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: UnsafeMutableRawPointer(right))
        sink.render(list.unsafeMutablePointer, frames: frames)
        return (Array(UnsafeBufferPointer(start: left, count: frames)), Array(UnsafeBufferPointer(start: right, count: frames)))
    }

    func rmsDB(_ samples: [Float]) -> Float {
        AudioLevelMeter.measure(samples).rmsDB
    }

    @Test func webcamMono16kReachesStereo48kWithoutLoss() {
        let pipeline = AudioPipeline(settings: .off)
        let sink = DeviceAudioSink(deviceName: "Test", deviceUID: "zvonko.tests.stereo", listenedDeviceUID: nil)
        pipeline.sink = sink
        let amplitude = SyntheticAudio.sineAmplitude(rmsDB: -20)
        var left: [Float] = []
        var right: [Float] = []
        var sourceLevel = AudioLevel.silence
        // 1 с звука кусками по 20 мс (320 кадров при 16 кГц); устройство забирает по 10 мс, как AUHAL.
        for index in 0 ..< 50 {
            let chunk = SyntheticAudio.sine(frequency: 440, amplitude: amplitude, duration: 0.02, sampleRate: 16000,
                                            channels: 1, startFrame: index * 320)
            sourceLevel = pipeline.process(chunk)
            for _ in 0 ..< 2 {
                let out = render(sink, frames: 480)
                left += out.left
                right += out.right
            }
        }
        #expect(left == right)
        // Отрезаем набор запаса в начале, сравниваем установившийся звук.
        let steadyLeft = Array(left.suffix(24000))
        #expect(abs(rmsDB(steadyLeft) - -20) < 0.3)
        #expect(abs(sourceLevel.envelopeDB - -20) < 0.5)
        #expect(sink.stats.underruns <= 2)
    }

    /// Стерео-источник с одинаковыми каналами сводится в моно без потери уровня.
    @Test func stereoSourceKeepsLevel() {
        let pipeline = AudioPipeline(settings: .off)
        let sink = FakeAudioSink()
        pipeline.sink = sink
        for index in 0 ..< 25 {
            pipeline.process(SyntheticAudio.sine(amplitude: SyntheticAudio.sineAmplitude(rmsDB: -12), sampleRate: 48000,
                                                 channels: 2, startFrame: index * 960))
        }
        #expect(abs(rmsDB(sink.samples) - -12) < 0.1)
    }
}
