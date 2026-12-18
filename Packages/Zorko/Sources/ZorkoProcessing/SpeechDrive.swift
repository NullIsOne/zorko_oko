import Foundation
import ZorkoCore

/// Что звук даёт эффектам приватности в кадре: `pulse` — громкость речи 0…1 (силуэт пульсирует контуром,
/// голограмма светится ярче), `flash` — вспышка на пике (контур стилизации).
public struct SpeechPulse: Sendable, Equatable {
    public var pulse: Double
    public var flash: Double
    /// «Яркость» речи 0…1 (шипящие — ближе к 1): голограмма делает волну короче и чаще.
    public var tone: Double

    public init(pulse: Double = 0, flash: Double = 0, tone: Double = 0) {
        self.pulse = pulse
        self.flash = flash
        self.tone = tone
    }

    public static let silent = SpeechPulse()
}

/// Громкость звука (`AudioLevel` из звуковой части, после чистки и автоусиления) → `SpeechPulse`.
/// Работает только по речи (`isSpeaking`), иначе плавно гаснет. Вспышка — резкий рост пика выше огибающей,
/// гаснет за `flashDecay`. Задержка от звука до картинки — один кадр плюс период громкости (1/30 с).
public struct SpeechDrive: Sendable {
    /// Нижняя и верхняя граница громкости речи для пульса, dBFS (после автоусиления речь около −20).
    public static let quietDB: Float = -45
    public static let loudDB: Float = -12
    /// Пик выше огибающей на столько dB — вспышка.
    public static let flashMarginDB: Float = 6
    public static let flashDecay: TimeInterval = 0.25
    public static let release: TimeInterval = 0.15

    private var pulse = 0.0
    private var flash = 0.0
    private var tone = 0.0
    private var updatedAt: TimeInterval?

    public init() {}

    /// Новая громкость в момент `now`.
    public mutating func update(_ level: AudioLevel, now: TimeInterval) {
        decay(to: now)
        guard level.isSpeaking else {
            return
        }
        let range = Self.loudDB - Self.quietDB
        let target = Double(min(max((level.envelopeDB - Self.quietDB) / range, 0), 1))
        // Рост сразу, спад — плавно (`decay`).
        pulse = max(pulse, target)
        tone += (Double(level.brightness) - tone) * 0.5
        if level.peakDB > level.envelopeDB + Self.flashMarginDB {
            flash = 1
        }
    }

    /// Значения для кадра в момент `now`.
    public mutating func current(now: TimeInterval) -> SpeechPulse {
        decay(to: now)
        return SpeechPulse(pulse: pulse, flash: flash, tone: tone)
    }

    mutating func decay(to now: TimeInterval) {
        if let updatedAt, now > updatedAt {
            let dt = now - updatedAt
            pulse *= exp(-dt / Self.release)
            flash *= exp(-dt / Self.flashDecay)
        }
        updatedAt = now
    }
}
