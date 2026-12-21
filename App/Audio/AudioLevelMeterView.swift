import SwiftUI

/// Полоска громкости: огибающая залита, пик — тонкая черта. Зелёная, пока говорят, иначе серая;
/// у самого верха — оранжевая (близко к перегрузу).
struct AudioLevelMeterView: View {
    let value: Double
    let peak: Double
    let speaking: Bool

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.2))
                Capsule()
                    .fill(fill)
                    .frame(width: geometry.size.width * value)
                Rectangle()
                    .fill(Color.primary.opacity(0.5))
                    .frame(width: 2)
                    .offset(x: max(0, geometry.size.width * peak - 2))
                    .opacity(peak > 0 ? 1 : 0)
            }
        }
        .frame(height: 6)
        .animation(.linear(duration: 0.05), value: value)
        .accessibilityLabel("Уровень микрофона")
        .accessibilityValue("\(Int(value * 100))%")
    }
}

// MARK: - Private

private extension AudioLevelMeterView {
    var fill: Color {
        if value > 0.9 {
            return .orange
        }
        return speaking ? .green : .secondary
    }
}
