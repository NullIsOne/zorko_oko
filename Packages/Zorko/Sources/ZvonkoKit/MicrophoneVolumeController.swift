import Foundation
import Observation
import ZvonkoInput

/// Системная громкость открытого микрофона для окна «Звук»: показываем её и предупреждаем, если она ниже максимума
/// (громкость составная: что сделали в macOS, то «Zvonko Microphone» уже не поднимет). Сами её не трогаем,
/// меняем только по ползунку пользователя.
@MainActor @Observable
public final class MicrophoneVolumeController {
    /// 0…1; nil — у устройства нет системной громкости (или микрофон не открыт).
    public private(set) var volume: Float?
    public private(set) var isSettable = false
    public private(set) var deviceUID: String?

    @ObservationIgnored private let provider: any InputVolumeProviding
    @ObservationIgnored private var observation: AnyObject?

    public init(provider: any InputVolumeProviding) {
        self.provider = provider
    }

    /// Ниже этого громкость считаем убавленной.
    public static let fullVolume: Float = 0.99

    /// Открылся другой микрофон (или закрылся).
    public func track(deviceUID: String?) {
        guard deviceUID != self.deviceUID else {
            return
        }
        self.deviceUID = deviceUID
        observation = deviceUID.flatMap { uid in
            provider.observeInputVolume(deviceUID: uid) { [weak self] in
                self?.refresh()
            }
        }
        refresh()
    }

    public func refresh() {
        guard let deviceUID else {
            volume = nil
            isSettable = false
            return
        }
        let current = provider.inputVolume(deviceUID: deviceUID)
        if current != volume {
            volume = current
        }
        isSettable = current != nil && provider.canSetInputVolume(deviceUID: deviceUID)
    }

    /// Только по действию пользователя (ползунок в окне «Звук»).
    public func setVolume(_ newVolume: Float) {
        guard let deviceUID, isSettable else {
            return
        }
        provider.setInputVolume(newVolume, deviceUID: deviceUID)
        refresh()
    }

    /// «Громкость микрофона в macOS — 33%. Zoom и другие приложения могут её менять»; nil — на максимуме или нет её.
    public var hint: String? {
        guard let volume, volume < Self.fullVolume else {
            return nil
        }
        return "Громкость микрофона в macOS — \(Int((volume * 100).rounded()))%. Zoom и другие приложения могут её менять"
    }
}
