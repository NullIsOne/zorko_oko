import AppKit
import SwiftUI

@main
struct ZorkoOkoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            PanelView()
                .environment(model)
        } label: {
            MenuBarLabel()
                .environment(model)
        }
        .menuBarExtraStyle(.window)

        Window("Zorko Oko — настройка", id: OnboardingView.windowID) {
            OnboardingView()
                .environment(model)
        }
        .windowResizability(.contentSize)

        Window("Эффекты", id: EffectsView.windowID) {
            EffectsView(viewModel: model.effects, gestures: model.gestures, subtitles: model.subtitles, posture: model.posture,
                        placeholders: model.container.placeholders)
        }
        .windowResizability(.contentSize)

        Window("Звук", id: AudioView.windowID) {
            AudioView(viewModel: model.audio)
        }
        .windowResizability(.contentSize)
    }
}

/// Значок в строке меню. Заодно запускает модель и при необходимости открывает мастер:
/// метка отрисовывается сразу при старте, в отличие от содержимого панели.
private struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var started = false

    var body: some View {
        icon
            .task {
                guard !started else {
                    return
                }
                started = true
                AppDelegate.model = model
                model.start()
                #if DEBUG
                PanelSnapshot.scheduleIfRequested(model: model)
                // Для замеров нагрузки: `-ZorkoMeasureWindows YES` сразу открывает окна «Эффекты» и «Звук».
                if UserDefaults.standard.bool(forKey: "ZorkoMeasureWindows") {
                    openWindow(id: EffectsView.windowID)
                    openWindow(id: AudioView.windowID)
                }
                #endif
                if OnboardingView.shouldShow(model) {
                    openWindow(id: OnboardingView.windowID)
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
    }
}

// MARK: - Private

private extension MenuBarLabel {
    /// Глаз, а пока поза плохая — оранжевый сидящий человек.
    @ViewBuilder
    var icon: some View {
        if model.container.posture.isAlerting, let slouching = Self.slouchingIcon {
            Image(nsImage: slouching)
        } else {
            Image(systemName: model.cameraConnected ? "eye.fill" : "eye")
        }
    }

    /// Строка меню рисует символы одним цветом; чтобы остался акцент, картинка — не шаблон.
    static let slouchingIcon: NSImage? = {
        let image = NSImage(systemSymbolName: "figure.seated.side", accessibilityDescription: "Zorko Oko: выпрямитесь")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold).applying(.init(paletteColors: [.systemOrange])))
        image?.isTemplate = false
        return image
    }()
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var model: AppModel?

    func applicationWillTerminate(_: Notification) {
        MainActor.assumeIsolated { Self.model?.shutdown() }
    }
}
