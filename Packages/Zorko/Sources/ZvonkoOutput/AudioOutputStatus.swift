import Foundation
import ZorkoCore

/// Что показать про вывод звука в звонок — в свой виртуальный микрофон «Zvonko Microphone».
public struct AudioOutputStatus: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        /// Устройства нет в системе: плагин не установлен (или coreaudiod его не загрузил).
        case missing
        /// Устройство есть, подключаемся.
        case connecting
        /// Звук уходит в устройство.
        case sending
    }

    public var state: State
    /// Слушает ли звонок; nil — неизвестно или не подключены.
    public var listened: Bool?

    public init(state: State, listened: Bool? = nil) {
        self.state = state
        self.listened = listened
    }

    /// Состояние по фактам: есть ли устройство и подключён ли вывод.
    public static func evaluate(deviceExists: Bool, connected: Bool, listened: Bool?) -> Self {
        guard deviceExists else {
            return Self(state: .missing)
        }
        guard connected else {
            return Self(state: .connecting)
        }
        return Self(state: .sending, listened: listened)
    }

    public var isSending: Bool { state == .sending }

    /// Какое устройство выбрать в приложении звонка.
    public static let callDeviceName = ZvonkoIdentity.microphoneName

    public var text: String {
        let name = Self.callDeviceName
        switch state {
        case .missing:
            return "«\(name)» не установлен"
        case .connecting:
            return "Подключение…"
        case .sending:
            return listened == true ? "Звонок слушает «\(name)»" : "Звук уходит в «\(name)»"
        }
    }
}
