import Foundation
import ZorkoCore

/// Отвод звука для распознавания речи: то же, что уходит в Zvonko Microphone после чистки и эхоподавления
/// (голоса собеседников из колонок не распознаются), но до смены голоса, моно 16 кГц.
///
/// Конвейер только копирует кусок и отдаёт его на свою очередь отвода: пересчёт частоты и распознавание
/// не задерживают звук звонка. Пока отвод не подключён к конвейеру (`AudioPipeline.speechTap == nil`),
/// звук не копируется.
public final class SpeechAudioTap: @unchecked Sendable {
    /// Частота звука для распознавания.
    public static let sampleRate: Double = 16000

    public enum Event: Sendable, Equatable {
        /// Кусок звука 16 кГц моно.
        case samples([Float])
        /// Звук прервался: сменился или пропал микрофон (конвейер начат заново).
        case restart
    }

    private let queue = DispatchQueue(label: "io.github.nullisone.zorkooko.speech-tap", qos: .userInitiated)
    private let handler: @Sendable (Event) -> Void
    // Только на `queue`.
    private var resampler = AudioResampler(inputRate: AudioSinkFormat.sampleRate, outputRate: SpeechAudioTap.sampleRate)

    /// `handler` зовётся на очереди отвода по порядку.
    public init(handler: @escaping @Sendable (Event) -> Void) {
        self.handler = handler
    }

    /// Кусок после обработки, моно 48 кГц (`AudioSinkFormat`). Зовёт конвейер на своём потоке: только копия.
    public func push(_ samples: [Float]) {
        queue.async { [self] in
            let converted = resampler.process(samples)
            if !converted.isEmpty {
                handler(.samples(converted))
            }
        }
    }

    /// Звук прервался.
    public func restart() {
        queue.async { [self] in
            resampler = AudioResampler(inputRate: AudioSinkFormat.sampleRate, outputRate: Self.sampleRate)
            handler(.restart)
        }
    }

    /// Дождаться, пока всё отданное обработано (для тестов и остановки).
    public func drain() {
        queue.sync {}
    }
}
