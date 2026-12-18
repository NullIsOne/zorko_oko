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
        #expect(AudioDeviceFilter.usable(own + [builtIn, webcam]) == [builtIn, webcam])
    }

    @Test func excludesDevicesWithoutInput() {
        let speakers = AudioDeviceInfo(id: "speakers", name: "MacBook Pro Speakers", inputChannels: 0)
        #expect(AudioDeviceFilter.usable([speakers, builtIn]) == [builtIn])
    }

    /// Список владельца: из него остаются только настоящие микрофоны под их системными именами.
    @Test func ownersDeviceList() {
        let usb = AudioDeviceInfo(id: "usb-audio", name: "USB Audio Device")
        let aggregate = AudioDeviceInfo(id: "CADefaultDeviceAggregate-19744-1", name: "CADefaultDeviceAggregate-19744-1",
                                        kind: .systemPrivate)
        let zoom = AudioDeviceInfo(id: "zoom.us.zoomaudiodevice.001", name: "ZoomAudioDevice", manufacturer: "zoom.us",
                                   kind: .virtual)
        let teams = AudioDeviceInfo(id: "MSLoopbackDriverDevice_UID", name: "Microsoft Teams Audio", kind: .virtual)
        let blackHole = AudioDeviceInfo(id: "BlackHole2ch_UID", name: "BlackHole 2ch", kind: .virtual)
        let all = [usb, webcam, aggregate, zoom, teams, blackHole]

        #expect(AudioDeviceFilter.listed(all) == [usb, webcam])
        // По переключателю «Показать виртуальные устройства» — с виртуальными устройствами других приложений.
        #expect(AudioDeviceFilter.listed(all, includeVirtual: true) == [usb, webcam, zoom, teams, blackHole])
        #expect(AudioDeviceFilter.usable(all) == [usb, webcam, zoom, teams, blackHole])
    }

    /// Приватный агрегат AVAudioEngine отсекается и по имени, даже если Core Audio не сказал, что он приватный.
    @Test func privateAggregateByName() {
        let aggregate = AudioDeviceInfo(id: "CADefaultDeviceAggregate-555-2", name: "CADefaultDeviceAggregate-555-2")
        #expect(AudioDeviceFilter.isSystemPrivate(aggregate))
        #expect(AudioDeviceFilter.usable([aggregate]).isEmpty)
        let userAggregate = AudioDeviceInfo(id: "my-aggregate", name: "Студия", kind: .virtual)
        #expect(!AudioDeviceFilter.isSystemPrivate(userAggregate))
    }

    /// Виртуальное устройство можно выбрать явно, но «по умолчанию» берётся только настоящий микрофон.
    @Test func defaultNeverVirtual() {
        let zoom = AudioDeviceInfo(id: "zoom", name: "ZoomAudioDevice", kind: .virtual)
        #expect(AudioDeviceFilter.resolve(requested: nil, defaultUID: "zoom", available: [zoom, builtIn]) == builtIn)
        #expect(AudioDeviceFilter.resolve(requested: "zoom", defaultUID: nil, available: [zoom, builtIn]) == zoom)
        #expect(AudioDeviceFilter.resolve(requested: nil, defaultUID: nil, available: [zoom]) == nil)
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
