import Foundation
import Observation
import ZorkoCore
import ZvonkoInput

/// Пункт выбора микрофона.
public struct AudioSourceOption: Hashable, Identifiable, Sendable {
    public let selection: AudioSourceSelection
    public let title: String

    public var id: AudioSourceSelection { selection }

    public init(selection: AudioSourceSelection, title: String) {
        self.selection = selection
        self.title = title
    }
}

/// Модель окна «Звук» и строки микрофона в панели: выбор источника, уровень, состояние, разрешение.
/// Зависимости через `init`, без SwiftUI — её же возьмёт приложение Zvonko.
@MainActor @Observable
public final class AudioViewModel {
    public static let deniedHint = "Микрофонам Mac нужно разрешение «Микрофон»"

    @ObservationIgnored private let audio: AudioContainer

    public init(audio: AudioContainer) {
        self.audio = audio
    }

    public var selection: AudioSourceSelection {
        get { audio.sources.selection }
        set { audio.sources.selection = newValue }
    }

    /// «Как камера», «По умолчанию в macOS», Kinect (если есть звук Kinect), микрофоны Mac и отключённый выбранный.
    public var options: [AudioSourceOption] {
        let sources = audio.sources
        var options = [AudioSourceOption(selection: .followCamera, title: "Как камера"),
                       AudioSourceOption(selection: .systemDefault, title: "По умолчанию в macOS")]
        if sources.kinectAvailable {
            options.append(AudioSourceOption(selection: .kinect, title: "Kinect"))
        }
        options += sources.devices.map { AudioSourceOption(selection: .device(id: $0.id), title: $0.name) }
        if sources.selectedDeviceMissing, case .device(let id) = sources.selection {
            options.append(AudioSourceOption(selection: .device(id: id), title: "Отключённый микрофон"))
        }
        return options
    }

    public var state: CaptureState { audio.sources.state }
    public var isRunning: Bool { state == .running }
    public var statusText: String { AudioSourceManager.statusText(state) }

    /// Что слушаем на самом деле: для «как камера» и «по умолчанию» — конкретное устройство.
    public var sourceName: String { audio.sources.sourceName }

    /// «MacBook Pro Microphone · 1 канал · 48 кГц» — что реально приходит.
    public var inputDescription: String {
        guard isRunning, let format = audio.sources.inputFormat else {
            return "—"
        }
        return format.summary
    }

    public var level: AudioLevel { audio.controller.level }
    public var meterValue: Double { isRunning ? level.meterValue : 0 }
    public var isSpeaking: Bool { isRunning && level.isSpeaking }

    /// «−32 dB» для подписи у индикатора.
    public var levelText: String {
        guard isRunning, level.envelopeDB > AudioLevel.floorDB else {
            return "—"
        }
        return String(format: "%.0f dB", level.envelopeDB)
    }

    /// Слушаем микрофон Mac, а разрешения нет: показываем, где включить.
    public var permissionBlocksSource: Bool {
        guard case .system = audio.sources.resolved else {
            return false
        }
        return audio.permission.isDenied
    }

    public var permissionStatusText: String { audio.permission.statusText }

    public func openPermissionSettings() {
        audio.permission.request()
    }

    /// Панель или окно открылись: свежий список микрофонов и статус разрешения.
    public func refresh() {
        audio.sources.refreshDevices()
        audio.permission.refresh()
    }
}
