import CoreMediaIO
import Foundation
import ZorkoShared

/// Провайдер расширения: одна камера «Zorko Camera».
final class ProviderSource: NSObject, CMIOExtensionProviderSource, @unchecked Sendable {
    private let clientQueue: DispatchQueue?
    private let deviceSource = DeviceSource(localizedName: ZorkoIdentity.cameraName)
    private(set) lazy var provider = CMIOExtensionProvider(source: self, clientQueue: clientQueue)

    init(clientQueue: DispatchQueue?) {
        self.clientQueue = clientQueue
        super.init()
        do {
            try provider.addDevice(deviceSource.device)
        } catch {
            fatalError("Не удалось добавить устройство: \(error.localizedDescription)")
        }
    }

    func connect(to _: CMIOExtensionClient) throws {}

    func disconnect(from _: CMIOExtensionClient) {}

    var availableProperties: Set<CMIOExtensionProperty> {
        [.providerManufacturer]
    }

    func providerProperties(forProperties properties: Set<CMIOExtensionProperty>) throws
        -> CMIOExtensionProviderProperties
    {
        let providerProperties = CMIOExtensionProviderProperties(dictionary: [:])
        if properties.contains(.providerManufacturer) {
            providerProperties.manufacturer = ZorkoIdentity.manufacturer
        }
        return providerProperties
    }

    func setProviderProperties(_: CMIOExtensionProviderProperties) throws {}
}
