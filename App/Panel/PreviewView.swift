import SwiftUI

/// Живое превью того, что уходит в виртуальную камеру.
/// Размер задан явно: окно MenuBarExtra меряет содержимое до первого кадра, и превью
/// с одним `.aspectRatio` схлопывалось в узкую полоску.
struct PreviewView: View {
    static let width: CGFloat = 312
    static let height: CGFloat = width * 9 / 16

    let image: CGImage?

    var body: some View {
        ZStack {
            Rectangle().fill(.black)
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Text("Нет кадров").foregroundStyle(.secondary)
            }
        }
        .frame(width: Self.width, height: Self.height)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
