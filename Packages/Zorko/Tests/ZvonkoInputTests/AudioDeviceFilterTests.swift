import Testing
import ZorkoCore
@testable import ZvonkoInput

@Suite struct AudioDeviceFilterTests {
    let builtIn = AudioDeviceInfo(id: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone", manufacturer: "Apple Inc.")
    let headset = AudioDeviceInfo(id: "headset-uid", name: "AirPods Pro", manufacturer: "Apple Inc.")
    let webcam = AudioDeviceInfo(id: "webcam-uid", name: "GENERAL WEBCAM", manufacturer: "Unknown")

    /// Свои виртуальные устройства — не источники, иначе звук пойдёт по кругу.
    @Test func excludesOwnDevices() {
        let own = [
            AudioDeviceInfo(id: ZvonkoIdentity.microphoneUID, name: ZvonkoIdentity.microphoneName),
            AudioDeviceInfo(id: ZvonkoIdentity.feedUID, name: ZvonkoIdentity.feedName),
            AudioDeviceInfo(id: "renamed", name: "Мой микрофон", manufacturer: ZvonkoIdentity.manufacturer),
        ]
        for device in own {
            #expect(AudioDeviceFilter.isOwnOutput(device), "\(device.name)")
        }
        #expect(AudioDeviceFilter.filtered(own + [builtIn, webcam]) == [builtIn, webcam])
    }

    @Test func excludesDevicesWithoutInput() {
        let speakers = AudioDeviceInfo(id: "speakers", name: "MacBook Pro Speakers", inputChannels: 0)
        #expect(AudioDeviceFilter.filtered([speakers, builtIn]) == [builtIn])
    }

    @Test func resolvesRequestedDevice() {
        let available = [builtIn, headset, webcam]
        #expect(AudioDeviceFilter.resolve(requested: "webcam-uid", defaultUID: builtIn.id, available: available) == webcam)
        // Выбранный микрофон отключён — открыть нечего, ждём его, а не подменяем другим.
        #expect(AudioDeviceFilter.resolve(requested: "gone", defaultUID: builtIn.id, available: available) == nil)
    }

    @Test func resolvesSystemDefault() {
        let available = [builtIn, headset]
        #expect(AudioDeviceFilter.resolve(requested: nil, defaultUID: headset.id, available: available) == headset)
        // По умолчанию в macOS стоит наш же микрофон (его нет среди доступных) — берём первый настоящий.
        #expect(AudioDeviceFilter.resolve(requested: nil, defaultUID: ZvonkoIdentity.microphoneUID,
                                          available: available) == builtIn)
        #expect(AudioDeviceFilter.resolve(requested: nil, defaultUID: nil, available: available) == builtIn)
        #expect(AudioDeviceFilter.resolve(requested: nil, defaultUID: nil, available: []) == nil)
    }

    @Test func formatSummary() {
        #expect(AudioInputFormat(deviceName: "Mic", channelCount: 1, sampleRate: 48000).summary == "1 канал · 48 кГц")
        #expect(AudioInputFormat(deviceName: "Mic", channelCount: 2, sampleRate: 44100).summary == "2 канала · 44.1 кГц")
        #expect(AudioInputFormat(deviceName: "Kinect", channelCount: 4, sampleRate: 16000).summary == "4 канала · 16 кГц")
        #expect(AudioInputFormat(deviceName: "Interface", channelCount: 8, sampleRate: 96000).summary == "8 каналов · 96 кГц")
    }

    @Test func chunkGeometry() {
        let chunk = AudioChunk(samples: [Float](repeating: 0, count: 960 * 2), channelCount: 2, sampleRate: 48000)
        #expect(chunk.frameCount == 960)
        #expect(abs(chunk.duration - 0.02) < 1e-9)
    }
}
