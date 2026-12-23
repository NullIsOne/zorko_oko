import Foundation
import ZorkoCore

/// Офлайн-прогон распознавателя по «Записи жестов для разбора»: тот же код, что вживую, с порогами записи
/// или своими. Считает срабатывания по жестам и отказы по причинам; на записи обычного разговора
/// срабатываний должно быть 0, на записи жестов — не меньше 9 из 10.
public enum GestureReplay {
    /// Отказ с подробностями для отчёта: сколько держалась поза и насколько ладонь была ближе тела.
    public struct NearMiss: Sendable, Equatable {
        public var rejection: GestureRejection
        /// Самое большое «ладонь ближе тела» за позу, м; nil — глубины не было.
        public var maximumAhead: Double?
    }

    /// Сколько предмет на ладони был на руке (время по часам записи) и раздавили ли его кулаком.
    public struct Carried: Sendable, Equatable {
        public var start: Double
        public var end: Double
        public var crushed = false
    }

    public struct Report: Sendable, Equatable {
        public var frames = 0
        public var duration = 0.0
        /// Время первого кадра: в отчёте время отказов — от начала записи.
        public var start = 0.0
        /// Сработавшие жесты по `GestureCandidate.label`.
        public var fired: [String: Int] = [:]
        public var events: [GestureEvent] = []
        public var nearMisses: [NearMiss] = []
        /// Если бы всю запись шло рисование: сколько линий провело бы перо и сколько раз включался бы ластик
        /// (кулак в зоне). На записи обычного разговора стираний должно быть 0.
        public var penStrokes = 0
        public var erases = 0
        /// Предмет на ладони: от появления до того, как убран или раздавлен.
        public var carried: [Carried] = []

        /// Отказы по жесту и причине.
        public var rejected: [String: [GestureBlock: Int]] {
            nearMisses.reduce(into: [:]) { result, miss in
                result[miss.rejection.candidate.label, default: [:]][miss.rejection.reason, default: 0] += 1
            }
        }

        public var firedTotal: Int { fired.values.reduce(0, +) }
    }

    public static func run(_ recording: GestureRecording, configuration: GestureConfiguration? = nil,
                           zone: any ActiveZone = DepthActiveZone()) -> Report {
        var recognizer = GestureRecognizer(configuration: configuration ?? recording.configuration, zone: zone)
        var report = Report(frames: recording.frames.count, duration: recording.duration,
                            start: recording.frames.first?.observation.time ?? 0)
        var episode: (label: String, ahead: Double?)?
        var closedAhead: Double?
        var pen = AirPen()
        var penWasDown = false
        var erasing = false
        var carrying = false
        for frame in recording.frames {
            let step = recognizer.process(frame.observation)
            _ = pen.process(step)
            if pen.state.eraser != nil, !erasing {
                report.erases += 1
            }
            erasing = pen.state.eraser != nil
            if pen.state.isDown, !penWasDown {
                report.penStrokes += 1
            }
            penWasDown = pen.state.isDown
            let label = step.pose?.label
            let ahead = step.hands.filter { $0.shape != nil }.compactMap(\.ahead).max()
            if let current = episode, current.label == label {
                episode = (current.label, [current.ahead, ahead].compactMap { $0 }.max())
            } else {
                // Отказ по позе приходит, когда поза кончилась (иногда через несколько кадров), — с её глубиной.
                if let current = episode {
                    closedAhead = current.ahead
                }
                episode = label.map { ($0, ahead) }
            }
            track(step, carried: &report.carried, carrying: &carrying)
            for event in step.events {
                report.fired[event.candidate.label, default: 0] += 1
                report.events.append(event)
            }
            report.nearMisses += step.rejections.map { NearMiss(rejection: $0, maximumAhead: closedAhead) }
        }
        return report
    }

    /// Отчёт текстом: срабатывания, отказы по причинам и самые близкие к срабатыванию позы.
    public static func text(_ report: Report, title: String, holdTime: Double = GestureConfiguration.defaultHoldTime) -> String {
        var lines = ["## \(title)", String(format: "%d кадров, %.0f с", report.frames, report.duration)]
        lines.append("Сработало: \(report.firedTotal)" + (report.fired.isEmpty ? "" : " — " + format(report.fired)))
        lines.append("При рисовании: линий \(report.penStrokes), стираний \(report.erases)")
        if !report.carried.isEmpty {
            let spans = report.carried.map { span in
                String(format: "%.1f–%.1f с", span.start - report.start, span.end - report.start)
                    + (span.crushed ? " (раздавлен)" : "")
            }
            lines.append("Предмет на руке: " + spans.joined(separator: ", "))
        }
        for (label, reasons) in report.rejected.sorted(by: { $0.key < $1.key }) {
            // При равных счётах — по названию причины: отчёт одинаков от запуска к запуску.
            let parts = reasons.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.label < $1.key.label }
                .map { "\($0.key.label) \($0.value)" }
            lines.append("Отсечено \(label): \(parts.joined(separator: ", "))")
        }
        let close = report.nearMisses.filter { $0.rejection.duration >= holdTime }
            .sorted { ($0.maximumAhead ?? -1) > ($1.maximumAhead ?? -1) }.prefix(10)
        if !close.isEmpty {
            lines.append("Почти дотянули (поза держалась не меньше удержания):")
            for miss in close {
                let ahead = miss.maximumAhead.map { String(format: ", ладонь ближе тела на %.0f см", $0 * 100) } ?? ""
                let timing = String(format: "%.1f с: ", miss.rejection.time - report.start)
                let duration = String(format: " %.2f с — ", miss.rejection.duration)
                lines.append("  " + timing + miss.rejection.candidate.label + duration + miss.rejection.reason.label + ahead)
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

// MARK: - Private

private extension GestureReplay {
    /// Предмет на руке в этом шаге — продлить отрезок или начать новый; раздавлен — закрыть отрезок пометкой.
    /// `carrying` — был ли предмет на руке в прошлом шаге.
    static func track(_ step: GestureStep, carried: inout [Carried], carrying: inout Bool) {
        if step.crushed != nil, carrying, !carried.isEmpty {
            carried[carried.count - 1].end = step.time
            carried[carried.count - 1].crushed = true
            carrying = false
            return
        }
        let now = step.held?.gesture == .palmItem
        if now, carrying, !carried.isEmpty {
            carried[carried.count - 1].end = step.time
        } else if now {
            carried.append(Carried(start: step.time, end: step.time))
        }
        carrying = now
    }

    static func format(_ counts: [String: Int]) -> String {
        counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
    }
}
