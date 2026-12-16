import CoreMediaIO
import Foundation

/// Поток, который видят приложения звонков (источник кадров).
final class SourceStream: NSObject, CMIOExtensionStreamSource, @unchecked Sendable {
    private unowned let device: DeviceSource
    private let streamFormats: [CMIOExtensionStreamFormat]
    private let localizedName: String
    private let streamID: UUID
    private(set) lazy var stream = CMIOExtensionStream(localizedName: localizedName, streamID: streamID,
                                                       direction: .source, clockType: .hostTime, source: self)
    private(set) var activeFormatIndex: Int = 0

    init(localizedName: String, streamID: UUID, formats: [CMIOExtensionStreamFormat], device: DeviceSource) {
        self.device = device
        self.streamFormats = formats
        self.localizedName = localizedName
        self.streamID = streamID
        super.init()
    }

    var formats: [CMIOExtensionStreamFormat] { streamFormats }

    var availableProperties: Set<CMIOExtensionProperty> {
        [.streamActiveFormatIndex, .streamFrameDuration]
    }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws
        -> CMIOExtensionStreamProperties
    {
        let streamProperties = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) {
            streamProperties.activeFormatIndex = activeFormatIndex
        }
        if properties.contains(.streamFrameDuration) {
            streamProperties.frameDuration = DeviceSource.frameDuration
        }
        return streamProperties
    }

    func setStreamProperties(_ streamProperties: CMIOExtensionStreamProperties) throws {
        if let index = streamProperties.activeFormatIndex, streamFormats.indices.contains(index) {
            activeFormatIndex = index
            device.sourceFormatChanged(index)
        }
    }

    func authorizedToStartStream(for _: CMIOExtensionClient) -> Bool { true }

    func startStream() throws { device.startSource() }

    func stopStream() throws { device.stopSource() }
}

/// Поток, в который хост-приложение пишет готовые кадры (sink). Хост — обычный CMIO-клиент.
final class SinkStream: NSObject, CMIOExtensionStreamSource, @unchecked Sendable {
    private unowned let device: DeviceSource
    private let streamFormats: [CMIOExtensionStreamFormat]
    private let localizedName: String
    private let streamID: UUID
    private(set) lazy var stream = CMIOExtensionStream(localizedName: localizedName, streamID: streamID,
                                                       direction: .sink, clockType: .hostTime, source: self)
    private(set) var client: CMIOExtensionClient?

    init(localizedName: String, streamID: UUID, formats: [CMIOExtensionStreamFormat], device: DeviceSource) {
        self.device = device
        self.streamFormats = formats
        self.localizedName = localizedName
        self.streamID = streamID
        super.init()
    }

    var formats: [CMIOExtensionStreamFormat] { streamFormats }

    var availableProperties: Set<CMIOExtensionProperty> {
        [.streamActiveFormatIndex, .streamFrameDuration, .streamSinkBufferQueueSize,
         .streamSinkBuffersRequiredForStartup, .streamSinkBufferUnderrunCount, .streamSinkEndOfData]
    }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws
        -> CMIOExtensionStreamProperties
    {
        let streamProperties = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) { streamProperties.activeFormatIndex = 0 }
        if properties.contains(.streamFrameDuration) { streamProperties.frameDuration = DeviceSource.frameDuration }
        if properties.contains(.streamSinkBufferQueueSize) { streamProperties.sinkBufferQueueSize = 2 }
        if properties.contains(.streamSinkBuffersRequiredForStartup) { streamProperties.sinkBuffersRequiredForStartup = 1 }
        return streamProperties
    }

    func setStreamProperties(_: CMIOExtensionStreamProperties) throws {}

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
        self.client = client
        return true
    }

    func startStream() throws {
        guard let client else { throw NSError(domain: "io.github.nullisone.zorkooko.camera", code: 1) }
        device.startSink(client: client)
    }

    func stopStream() throws {
        device.stopSink()
        client = nil
    }
}
