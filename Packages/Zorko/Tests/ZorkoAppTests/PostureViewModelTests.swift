import Foundation
import Testing
import ZorkoVision
@testable import ZorkoApp

@MainActor
@Suite(.timeLimit(.minutes(1))) struct PostureViewModelTests {
    @Test func statusAndHints() async {
        let fixture = await PostureFixture(enabled: false, reference: nil)
        let viewModel = PostureViewModel(controller: fixture.controller)
        #expect(viewModel.statusText == "выкл")
        #expect(viewModel.hint == nil)

        viewModel.enabled = true
        fixture.sit(PostureFixture.straight, seconds: 2)
        #expect(viewModel.statusText == "нет эталона")
        #expect(viewModel.hint?.contains("Запомнить") == true)
        viewModel.remember()
        #expect(viewModel.isCapturing)
        #expect(viewModel.hint == nil)
        fixture.sit(PostureFixture.straight, seconds: 5)
        #expect(viewModel.statusText == "ровно")
        #expect(viewModel.hint == nil)
        fixture.sit(PostureFixture.slouch, seconds: 35)
        #expect(viewModel.statusText == "сутулюсь")
        fixture.controller.kinectTiltChanged()
        #expect(viewModel.hint?.contains("Наклон") == true)
        fixture.sit(nil, seconds: 5)
        viewModel.remember()
        fixture.sit(nil, seconds: 5)
        #expect(viewModel.hint?.contains("лица не видно") == true)
    }

    /// Настройки из окна сохраняются.
    @Test func settingsPersist() async {
        let fixture = await PostureFixture()
        let viewModel = PostureViewModel(controller: fixture.controller)
        viewModel.sensitivity = .low
        viewModel.reminderMinutes = 20
        #expect(fixture.store.posture.sensitivity == .low)
        #expect(fixture.store.posture.reminderMinutes == 20)
    }

    /// «Напомнить сейчас»: уведомление и значок без сутулости и даже в звонке; значок сам возвращается.
    @Test func remindNow() async {
        let fixture = await PostureFixture()
        fixture.sit(PostureFixture.straight, seconds: 5)
        fixture.controller.microphoneListened = true
        PostureViewModel(controller: fixture.controller).remindNow()
        #expect(fixture.notifier.reminders == 1)
        fixture.sit(PostureFixture.straight, seconds: 5)
        #expect(fixture.controller.isAlerting)
        fixture.sit(PostureFixture.straight, seconds: 6)
        #expect(!fixture.controller.isAlerting)
    }

    /// Запись: положения с разметкой, только с той камеры, с которой начали; прогон даёт то же, что вживую.
    @Test func recording() async throws {
        let fixture = await PostureFixture()
        let viewModel = PostureViewModel(controller: fixture.controller)
        viewModel.startRecording()
        fixture.sit(PostureFixture.straight, seconds: 10)
        viewModel.recordingLabel = .slouching
        fixture.sit(PostureFixture.slouch, seconds: 40)
        #expect(viewModel.isRecording)
        viewModel.stopRecording()
        #expect(!viewModel.isRecording)
        let recording = try #require(viewModel.pendingRecording)
        #expect(recording.frames.count == 100)
        #expect(recording.frames.last?.label == .slouching)
        #expect(recording.frames.last?.state == .bad)
        let report = PostureReplay.run(recording)
        #expect(report.accuracy > 0.9)
        #expect(report.slouches.first?.delay != nil)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zorko-posture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        viewModel.savePendingRecording(to: folder)
        #expect(!viewModel.hasPendingRecording)
        let file = try #require(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        #expect(try PostureRecording.decode(try Data(contentsOf: file)).frames == recording.frames)
    }

    /// Без эталона запись не начинается.
    @Test func recordingNeedsReference() async {
        let fixture = await PostureFixture(reference: nil)
        let viewModel = PostureViewModel(controller: fixture.controller)
        #expect(!viewModel.canRecord)
        viewModel.startRecording()
        #expect(!viewModel.isRecording)
        #expect(viewModel.recordingMessage != nil)
    }

    /// График — в долях порога, за последние две минуты.
    @Test func debugPoints() async throws {
        let fixture = await PostureFixture()
        let viewModel = PostureViewModel(controller: fixture.controller)
        fixture.sit(PostureFixture.slouch, seconds: 200)
        let last = try #require(viewModel.debugPoints.last)
        #expect(last.age == 0)
        #expect(abs(last.drop - 1.6) < 1e-9)
        #expect((viewModel.debugPoints.first?.age ?? 999) <= PostureController.historyTime)
        #expect(viewModel.debugDeviation.contains("см"))
    }

    /// Отказ в уведомлениях: в окне — ссылка на настройки.
    @Test func deniedNotifications() async {
        let fixture = await PostureFixture(access: .denied)
        let viewModel = PostureViewModel(controller: fixture.controller)
        #expect(viewModel.notificationsDenied)
        viewModel.enabled = false
        #expect(!viewModel.notificationsDenied)
    }
}
