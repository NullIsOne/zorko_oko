import Foundation
import Testing
import ZorkoCore
@testable import ZvonkoProcessing

/// Направление звука для окна «Звук»: не прыгает от выбросов и шума, держится в паузах и плавно гаснет.
@Suite struct DirectionTrackerTests {
    /// Речь с 20°: каждая третья оценка — выброс на ±60° (отражение), точка остаётся у 20°.
    @Test func outliersDoNotMoveTheDot() throws {
        var tracker = DirectionTracker()
        var shown: SoundDirection?
        for step in 0 ..< 200 {
            let estimate = step % 3 == 0
                ? SoundDirection(degrees: step % 2 == 0 ? 60 : -60, confidence: 0.5)
                : SoundDirection(degrees: 20 + Double(step % 5) - 2, confidence: 0.6)
            shown = tracker.update(step % 3 == 2 ? nil : estimate, speaking: true, duration: 0.01)
            if step > 50 {
                let degrees = try #require(shown).degrees
                #expect(abs(degrees - 20) < 6, "шаг \(step): \(degrees)")
            }
        }
    }

    /// Без речи и при слабой уверенности оценки не принимаются: в тихой комнате точки нет.
    @Test func quietRoomShowsNothing() {
        var tracker = DirectionTracker()
        for step in 0 ..< 100 {
            let noisy = SoundDirection(degrees: Double(step * 37 % 180) - 90, confidence: 0.8)
            #expect(tracker.update(noisy, speaking: false, duration: 0.01) == nil)
            #expect(tracker.update(SoundDirection(degrees: 10, confidence: 0.1), speaking: true, duration: 0.01) == nil)
        }
    }

    /// После речи направление держится, потом плавно гаснет и пропадает.
    @Test func holdsThenFades() throws {
        var tracker = DirectionTracker()
        for _ in 0 ..< 20 {
            _ = tracker.update(SoundDirection(degrees: -30, confidence: 0.7), speaking: true, duration: 0.01)
        }
        var shown: SoundDirection?
        for _ in 0 ..< 100 { // 1 с паузы
            shown = tracker.update(nil, speaking: false, duration: 0.01)
        }
        #expect(abs(try #require(shown).degrees + 30) < 1)
        #expect(try #require(shown).confidence == 1)
        for _ in 0 ..< 130 { // ещё 1,3 с: гаснет
            shown = tracker.update(nil, speaking: false, duration: 0.01)
        }
        let fading = try #require(shown).confidence
        #expect(fading > 0 && fading < 1)
        for _ in 0 ..< 200 {
            shown = tracker.update(nil, speaking: false, duration: 0.01)
        }
        #expect(shown == nil)
    }
}
