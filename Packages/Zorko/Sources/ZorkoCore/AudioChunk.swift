import Foundation

/// Кусок звука от источника: Float32, каналы чередуются (L R L R …), своя частота. Источники приводят к нему
/// всё, что дают устройства (Int16 вебки, Int32 Kinect, Float32 микрофона Mac), дальше конвейер работает
/// только с ним.
public struct AudioChunk: Sendable {
    /// Сэмплы `frameCount × channelCount`, каналы чередуются.
    public let samples: [Float]
    public let channelCount: Int
    public let sampleRate: Double
    /// Время первого сэмпла по часам хоста, с.
    public let time: TimeInterval

    public init(samples: [Float], channelCount: Int, sampleRate: Double,
                time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        precondition(channelCount > 0, "Нужен хотя бы один канал")
        self.samples = samples
        self.channelCount = channelCount
        self.sampleRate = sampleRate
        self.time = time
    }

    /// Сколько сэмплов на канал.
    public var frameCount: Int { samples.count / channelCount }

    public var duration: TimeInterval { sampleRate > 0 ? Double(frameCount) / sampleRate : 0 }
}

/// Громкость для индикатора в панели и для эффектов картинки (приватность в такт речи, 0.3 шаг 7).
/// Это всё, что звук отдаёт видео: связывает их только приложение, через этот тип.
public struct AudioLevel: Sendable, Equatable {
    /// Ниже — тишина.
    public static let floorDB: Float = -90
    public static let silence = AudioLevel(envelopeDB: floorDB, peakDB: floorDB, isSpeaking: false)

    /// Сглаженная громкость (огибающая RMS), dBFS.
    public var envelopeDB: Float
    /// Пик последнего куска, dBFS.
    public var peakDB: Float
    /// Похоже на речь: огибающая держится выше порога (с гистерезисом).
    public var isSpeaking: Bool
    /// «Яркость» звука 0…1: много высоких (шипящие, «с», «ш») — ближе к 1, гласные и гул — к 0.
    /// По частоте переходов через ноль, сглажено. Для голограммы в такт речи.
    public var brightness: Float

    public init(envelopeDB: Float, peakDB: Float, isSpeaking: Bool, brightness: Float = 0) {
        self.envelopeDB = envelopeDB
        self.peakDB = peakDB
        self.isSpeaking = isSpeaking
        self.brightness = brightness
    }

    /// Нижняя граница индикатора: тише −60 dBFS полоска пустая.
    public static let meterRangeDB: ClosedRange<Float> = -60 ... 0

    /// 0…1 для полоски индикатора.
    public var meterValue: Double { Self.meterValue(envelopeDB) }

    public var peakMeterValue: Double { Self.meterValue(peakDB) }

    public static func meterValue(_ decibels: Float) -> Double {
        let range = meterRangeDB
        let clamped = min(max(decibels, range.lowerBound), range.upperBound)
        return Double((clamped - range.lowerBound) / (range.upperBound - range.lowerBound))
    }
}
