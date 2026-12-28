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

    /// Отказ в уведомлениях: в окне — ссылка на настройки.
    @Test func deniedNotifications() async {
        let fixture = await PostureFixture(access: .denied)
        let viewModel = PostureViewModel(controller: fixture.controller)
        #expect(viewModel.notificationsDenied)
        viewModel.enabled = false
        #expect(!viewModel.notificationsDenied)
    }
}
