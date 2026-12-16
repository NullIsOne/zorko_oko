import CLibFreenect
import Foundation

/// Индикатор записи на светодиоде Kinect.
///
/// На 1473 libfreenect управляет светодиодом через аудиочасть, и у прошивки только четыре состояния:
/// выключен, зелёный, красный, мигает зелёным (`fnusb_set_led_alt` в libfreenect 0.7.5). Жёлтый там
/// подменяется зелёным, а «мигает красным и жёлтым» — выключением. Поэтому мигание красным делаем сами:
/// красный и выключено по очереди.
public enum KinectIndicator: Sendable, Equatable {
    /// Камера свободна (или индикатор выключен в настройках): ровный зелёный.
    case idle
    /// Камеру читает приложение звонка: мигает красным.
    case recording
}

/// Ведёт светодиод на потоке Kinect, в том же цикле, что и наклон, поэтому команды не пересекаются.
/// Пишет в устройство только при смене цвета: два раза в секунду при мигании, ни разу в покое.
struct KinectIndicatorDriver {
    static let blinkInterval: TimeInterval = 0.5

    private var target: KinectIndicator?
    private var lastToggleAt: TimeInterval = 0
    private var redIsOn = false

    mutating func set(_ indicator: KinectIndicator, device: OpaquePointer, now: TimeInterval) {
        guard indicator != target else {
            return
        }
        target = indicator
        switch indicator {
        case .idle:
            send(LED_GREEN, device: device)
        case .recording:
            redIsOn = true
            lastToggleAt = now
            send(LED_RED, device: device)
        }
    }

    /// Вызывать в каждом проходе цикла событий.
    mutating func tick(device: OpaquePointer, now: TimeInterval) {
        guard target == .recording, now - lastToggleAt >= Self.blinkInterval else {
            return
        }
        lastToggleAt = now
        redIsOn.toggle()
        send(redIsOn ? LED_RED : LED_OFF, device: device)
    }

    /// Перед закрытием устройства: светодиод не должен остаться красным.
    mutating func reset(device: OpaquePointer) {
        target = nil
        send(LED_GREEN, device: device)
    }
}

// MARK: - Private

private extension KinectIndicatorDriver {
    func send(_ option: freenect_led_options, device: OpaquePointer) {
        _ = freenect_set_led(device, option)
    }
}
