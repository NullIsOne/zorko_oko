import SwiftUI
import ZorkoApp
import ZorkoCore
import ZorkoGestures

/// Превью «Скелет» для отладки жестов (только в окне, в звонок не идёт): кости и точки рук, плечи, шея и нос,
/// рамка активной зоны, у каждой руки — форма, пальцы, уверенность и глубина, внизу — удержание и почему
/// жест не сработал. Рука в зоне — зелёная, вне зоны — оранжевая, слишком маленькая — серая.
struct SkeletonOverlay: View {
    let viewModel: GesturesViewModel

    var body: some View {
        GeometryReader { geometry in
            let crop = PreviewCrop(inputSize: viewModel.inputSize)
            let size = geometry.size
            ZStack(alignment: .topLeading) {
                if let step = viewModel.step {
                    if let region = step.zoneRegion.map(crop.rect) {
                        Rectangle()
                            .stroke(Color.cyan.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .frame(width: region.width * size.width, height: region.height * size.height)
                            .offset(x: region.minX * size.width, y: region.minY * size.height)
                    }
                    if let body = step.body {
                        bodyPath(body, crop: crop, size: size)
                            .stroke(Color.cyan, lineWidth: 1.5)
                    }
                    ForEach(step.hands.indices, id: \.self) { index in
                        hand(step.hands[index], crop: crop, size: size)
                    }
                }
                Text(viewModel.skeletonStatus)
                    .font(.caption2.monospacedDigit())
                    .padding(3)
                    .background(.black.opacity(0.6))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Private

private extension SkeletonOverlay {
    /// Кости руки: от запястья по каждому пальцу и поперёк ладони.
    static let bones: [[HandPose.Joint]] = HandPose.Finger.allCases.map { [.wrist] + $0.joints }
        + [[.indexMCP, .middleMCP, .ringMCP, .littleMCP]]

    func color(_ hand: HandReading) -> Color {
        if hand.tooSmall {
            return .gray
        }
        return hand.zone.isInside ? .green : .orange
    }

    func hand(_ hand: HandReading, crop: PreviewCrop, size: CGSize) -> some View {
        let color = color(hand)
        let place = { (point: BodyPoint) in
            let visible = crop.point(point.cgPoint)
            return CGPoint(x: visible.x * size.width, y: visible.y * size.height)
        }
        let wrist = place(hand.pose[.wrist])
        return ZStack(alignment: .topLeading) {
            Path { path in
                for bone in Self.bones {
                    let points = bone.map { hand.pose[$0] }.filter(\.isFound).map(place)
                    guard let first = points.first else {
                        continue
                    }
                    path.move(to: first)
                    points.dropFirst().forEach { path.addLine(to: $0) }
                }
            }
            .stroke(color, lineWidth: 1.5)
            Path { path in
                for point in hand.pose.points where point.isFound {
                    path.addEllipse(in: CGRect(origin: place(point), size: .zero).insetBy(dx: -1.5, dy: -1.5))
                }
            }
            .fill(color)
            Text(GesturesViewModel.label(for: hand))
                .font(.system(size: 9).monospacedDigit())
                .padding(2)
                .background(.black.opacity(0.6))
                .foregroundStyle(color)
                .fixedSize()
                .offset(x: wrist.x - 20, y: wrist.y + 4)
        }
    }

    /// Линия плеч, шея и нос.
    func bodyPath(_ body: BodyAnchors, crop: PreviewCrop, size: CGSize) -> Path {
        let place = { (point: BodyPoint) in
            let visible = crop.point(point.cgPoint)
            return CGPoint(x: visible.x * size.width, y: visible.y * size.height)
        }
        return Path { path in
            let shoulders = [body.leftShoulder, body.rightShoulder].filter(\.isFound).map(place)
            if shoulders.count == 2 {
                path.move(to: shoulders[0])
                path.addLine(to: shoulders[1])
            }
            for point in [body.leftShoulder, body.rightShoulder, body.neck, body.nose] where point.isFound {
                path.addEllipse(in: CGRect(origin: place(point), size: .zero).insetBy(dx: -2.5, dy: -2.5))
            }
        }
    }
}
