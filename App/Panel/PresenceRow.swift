import SwiftUI
import ZorkoApp
import ZorkoCore

/// Строка «Скоро вернусь» в панели: состояние и кнопка «Я отошёл / Я здесь».
struct PresenceRow: View {
    let presence: PresenceController

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Circle().fill(presence.state.isAway ? Color.orange : Color.green).frame(width: 8, height: 8)
            Text("Собеседники видят").fontWeight(.medium)
            Spacer()
            Text(stateText)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Button(presence.state.isAway ? "Я здесь" : "Я отошёл") {
                presence.toggleManual()
            }
            .controlSize(.small)
        }
        .font(.callout)
    }
}

// MARK: - Private

private extension PresenceRow {
    var stateText: String {
        switch presence.state {
        case .here: "меня"
        case .away(.manual): "«Скоро вернусь»"
        case .away(.automatic): "«Скоро вернусь» (авто)"
        }
    }
}

#if DEBUG
/// Отладочный слой превью (только в окне, не в звонок): рамка, по которой решается присутствие,
/// состояние и таймер до перехода.
struct PresenceDebugOverlay: View {
    let presence: PresenceController
    /// Размер кадра источника: рамка Vision — в его долях, а превью показывает кадр, обрезанный до 16:9.
    let inputSize: CGSize

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                if let box = presence.lastBox.map(visible) {
                    Rectangle()
                        .stroke(Color.yellow, lineWidth: 1.5)
                        .frame(width: box.width * geometry.size.width, height: box.height * geometry.size.height)
                        .offset(x: box.minX * geometry.size.width, y: box.minY * geometry.size.height)
                }
                Text(label)
                    .font(.caption2.monospacedDigit())
                    .padding(3)
                    .background(.black.opacity(0.6))
                    .foregroundStyle(.yellow)
            }
        }
        .allowsHitTesting(false)
    }

    /// Рамка в долях кадра источника → в долях превью (кадрирование по центру до 16:9).
    func visible(_ box: CGRect) -> CGRect {
        guard inputSize.width > 0, inputSize.height > 0 else {
            return box
        }
        let crop = FrameGeometry.aspectFillCrop(sourceWidth: Int(inputSize.width), sourceHeight: Int(inputSize.height),
                                                targetWidth: 16, targetHeight: 9)
        let x = crop.minX / inputSize.width, y = crop.minY / inputSize.height
        let width = crop.width / inputSize.width, height = crop.height / inputSize.height
        return CGRect(x: (box.minX - x) / width, y: (box.minY - y) / height,
                      width: box.width / width, height: box.height / height)
    }

    var label: String {
        let state = presence.state.isAway ? "ушёл" : "здесь"
        guard presence.isAutomatic else {
            return "\(state) · авто выкл"
        }
        let timer = presence.secondsToTransition.map { String(format: " · %.1f с", $0) } ?? ""
        return "\(state)\(timer)"
    }
}
#endif
