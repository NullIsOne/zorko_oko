import CoreAudio
import Testing
import ZorkoCore
@testable import ZvonkoOutput

@Suite struct AudioOutputStatusTests {
    /// Пишем в скрытый вход плагина, звонок выбирает «Zvonko Microphone», слушает ли он — видно по нему.
    @Test func ownMicrophoneDevices() {
        let own = DeviceAudioSink.zvonkoMicrophone()
        #expect(own.deviceUID == ZvonkoIdentity.feedUID)
        #expect(own.listenedDeviceUID == ZvonkoIdentity.microphoneUID)
        #expect(AudioOutputStatus.callDeviceName == "Zvonko Microphone")
    }

    @Test func statusFromFacts() {
        let missing = AudioOutputStatus.evaluate(deviceExists: false, connected: false, listened: nil)
        #expect(missing.state == .missing)
        #expect(missing.text == "«Zvonko Microphone» не установлен")

        let connecting = AudioOutputStatus.evaluate(deviceExists: true, connected: false, listened: true)
        #expect(connecting.state == .connecting)
        #expect(connecting.listened == nil)

        let sending = AudioOutputStatus.evaluate(deviceExists: true, connected: true, listened: false, hasSignal: true)
        #expect(sending.text == "Звук уходит в «Zvonko Microphone»")
        let listened = AudioOutputStatus.evaluate(deviceExists: true, connected: true, listened: true, hasSignal: true)
        #expect(listened.text == "Звонок слушает «Zvonko Microphone»")
        // Подключены, но устройство получает тишину — так и говорим.
        let silent = AudioOutputStatus.evaluate(deviceExists: true, connected: true, listened: nil)
        #expect(silent.isSending && !silent.hasSignal)
        #expect(silent.text == "«Zvonko Microphone» подключён · сейчас тишина")
    }
}

/// Буфер вывода без устройства: колбэк устройства вызываем сами.
@Suite struct DeviceAudioSinkTests {
    /// Один буфер моно на `frames` кадров, как у AUHAL с неперемежённым форматом.
    func render(_ sink: DeviceAudioSink, frames: Int, channels: Int = 2) -> [[Float]] {
        let memory = (0 ..< channels).map { _ in
            let pointer = UnsafeMutablePointer<Float>.allocate(capacity: frames)
            pointer.initialize(repeating: -1, count: frames)
            return pointer
        }
        let list = AudioBufferList.allocate(maximumBuffers: channels)
        defer {
            memory.forEach { $0.deallocate() }
            free(list.unsafeMutablePointer)
        }
        for channel in 0 ..< channels {
            list[channel] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4),
                                        mData: UnsafeMutableRawPointer(memory[channel]))
        }
        sink.render(list.unsafeMutablePointer, frames: frames)
        return memory.map { Array(UnsafeBufferPointer(start: $0, count: frames)) }
    }

    func write(_ sink: DeviceAudioSink, value: Float, frames: Int) {
        let samples = [Float](repeating: value, count: frames)
        samples.withUnsafeBufferPointer { sink.write($0) }
    }

    /// Пока в буфере меньше 15 мс, в звонок идёт тишина; набрали — идёт звук во все каналы.
    @Test func primesBeforePlaying() {
        let sink = DeviceAudioSink(deviceName: "Test", deviceUID: "test", listenedDeviceUID: nil)
        write(sink, value: 0.5, frames: 480)
        #expect(render(sink, frames: 256)[0].allSatisfy { $0 == 0 })

        write(sink, value: 0.5, frames: 480)
        let out = render(sink, frames: 256)
        #expect(out[0].allSatisfy { $0 == 0.5 })
        #expect(out[1] == out[0])
    }

    /// Источник не успел — тишина, пропуск считается.
    @Test func underrunCounted() {
        let sink = DeviceAudioSink(deviceName: "Test", deviceUID: "test", listenedDeviceUID: nil)
        write(sink, value: 0.25, frames: 800)
        _ = render(sink, frames: 512)
        let out = render(sink, frames: 512)
        #expect(out[0][0] == 0.25)
        #expect(out[0][511] == 0)
        #expect(sink.stats.underruns == 1)
    }

    /// Писатель обогнал вывод больше чем на 60 мс — старое выбрасывается, задержка возвращается к 15 мс.
    @Test func dropsWhenTooFarBehind() {
        let sink = DeviceAudioSink(deviceName: "Test", deviceUID: "test", listenedDeviceUID: nil)
        write(sink, value: 0.1, frames: 4800)
        _ = render(sink, frames: 128)
        #expect(sink.stats.dropped == 4800 - 720)
        #expect(sink.stats.bufferedMs < 15)
    }

    @Test func notConnectedWithoutDevice() {
        let sink = DeviceAudioSink(deviceName: "Нет", deviceUID: "zvonko.tests.no-such-device", listenedDeviceUID: nil)
        #expect(!sink.connectIfNeeded())
        #expect(!sink.isConnected)
        #expect(sink.isListened == nil)
    }
}
