import Foundation
import Testing
import ZorkoTestSupport
@testable import ZorkoApp

@Suite struct NightAutomationTests {
    let colorAuto = NightAutomation.Context(autoSwitch: true, nightMode: false, isKinect: true, isInfrared: false)
    let nightAuto = NightAutomation.Context(autoSwitch: true, nightMode: true, isKinect: true, isInfrared: true)

    /// Весь цикл: темно → ночной режим сам; через 30 с замер цветом; светло дважды подряд → ночной режим выключен.
    @Test func fullCycleDarkThenBright() {
        var night = NightAutomation()
        #expect(night.colorBrightness(0.05, context: colorAuto, now: 0).isEmpty)
        #expect(night.colorBrightness(0.05, context: colorAuto, now: 3.1) == [.turnNightOn])
        #expect(night.nightTurnedOn(now: 3.1).isEmpty)

        #expect(night.tick(context: nightAuto, now: 20).isEmpty)
        #expect(night.tick(context: nightAuto, now: 33.2) == [.sampleColor])
        // Пока замер идёт, второй не запускается.
        #expect(night.tick(context: nightAuto, now: 34).isEmpty)
        #expect(night.colorSample(0.3, context: nightAuto, now: 34).isEmpty)
        #expect(night.lastTransition == .brightCandidate)
        // Подтверждающий замер — через 3 с.
        #expect(night.tick(context: nightAuto, now: 36).isEmpty)
        #expect(night.tick(context: nightAuto, now: 37.1) == [.sampleColor])
        #expect(night.colorSample(0.25, context: nightAuto, now: 37.5) == [.turnNightOff])
        #expect(night.lastTransition == .brightConfirmed)
    }

    /// Один светлый замер (например, мигнул монитор) ночной режим не выключает.
    @Test func singleBrightSampleRejected() {
        var night = NightAutomation()
        _ = night.nightTurnedOn(now: 0)
        #expect(night.tick(context: nightAuto, now: 30) == [.sampleColor])
        #expect(night.colorSample(0.4, context: nightAuto, now: 30.5).isEmpty)
        #expect(night.tick(context: nightAuto, now: 33.6) == [.sampleColor])
        #expect(night.colorSample(0.05, context: nightAuto, now: 34).isEmpty)
        #expect(night.lastTransition == .brightRejected)
        // Следующий замер — снова через 30 с.
        #expect(night.tick(context: nightAuto, now: 60).isEmpty)
        #expect(night.tick(context: nightAuto, now: 64.1) == [.sampleColor])
    }

    /// Между порогами (0,12…0,18) ничего не происходит: зазор против дребезга.
    @Test func hysteresisBetweenThresholds() {
        var night = NightAutomation()
        _ = night.nightTurnedOn(now: 0)
        _ = night.tick(context: nightAuto, now: 30)
        #expect(night.colorSample(0.15, context: nightAuto, now: 30.5).isEmpty)
        #expect(night.lastTransition == nil)

        var color = NightAutomation()
        let hint = NightAutomation.Context(autoSwitch: false, nightMode: false, isKinect: true, isInfrared: false)
        _ = color.colorBrightness(0.05, context: hint, now: 0)
        #expect(color.colorBrightness(0.05, context: hint, now: 3.5) == [.showDarkHint])
        #expect(color.colorBrightness(0.15, context: hint, now: 4).isEmpty)
        #expect(color.darkHint)
        #expect(color.colorBrightness(0.2, context: hint, now: 5) == [.hideDarkHint])
    }

    /// Без автопереключения замеров цветом нет — в звонке ничего не замирает.
    @Test func noSamplingWithoutAutoSwitch() {
        var night = NightAutomation()
        let manual = NightAutomation.Context(autoSwitch: false, nightMode: true, isKinect: true, isInfrared: true)
        _ = night.nightTurnedOn(now: 0)
        #expect(night.tick(context: manual, now: 100).isEmpty)
    }

    /// Замер не вернулся — через 5 с считается неудачным, следующий через 30 с.
    @Test func sampleTimeoutAndFailure() {
        var night = NightAutomation()
        _ = night.nightTurnedOn(now: 0)
        #expect(night.tick(context: nightAuto, now: 30) == [.sampleColor])
        #expect(night.tick(context: nightAuto, now: 36).isEmpty)
        #expect(night.lastTransition == .sampleFailed)
        #expect(night.tick(context: nightAuto, now: 66.1) == [.sampleColor])
        #expect(night.colorSample(nil, context: nightAuto, now: 66.5).isEmpty)
        #expect(night.tick(context: nightAuto, now: 96.6) == [.sampleColor])
    }
}

@MainActor
@Suite struct NightAutoOffControllerTests {
    /// Через контроллер: замер цветом Kinect «светло» дважды → ночной режим выключен, Kinect снова в цвете.
    @Test func controllerTurnsNightOffWhenBright() async {
        let fixture = EffectsFixture()
        fixture.effects.settings.nightAutoSwitch = true
        fixture.effects.sourceChanged(hasDepth: true, isInfrared: true)
        fixture.effects.settings.nightMode = true
        fixture.kinect.colorBrightness = 0.4
        let start = ProcessInfo.processInfo.systemUptime
        fixture.effects.checkNight(now: start + 31)
        #expect(await eventually { fixture.kinect.colorSamples == 1 })
        // Подтверждение — через 3 с после первого замера (время замера — «сейчас»).
        try? await Task.sleep(for: .milliseconds(50))
        fixture.effects.checkNight(now: ProcessInfo.processInfo.systemUptime + 3.1)
        #expect(await eventually { !fixture.effects.settings.nightMode })
        #expect(fixture.kinect.colorSamples == 2)
    }
}
