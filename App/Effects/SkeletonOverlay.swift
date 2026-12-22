import SwiftUI
import ZorkoApp
import ZorkoCore
import ZorkoGestures

/// Превью «Скелет» для отладки жестов (только в окне, в звонок не идёт): кости и точки рук, плечи, шея и нос,
/// рамка активной зоны, у каждой руки — форма, пальцы, уверенность и глубина, внизу — удержание и почему
/// жест не сработал. Рука в зоне — зелёная, вне зоны — оранжевая, слишком маленькая — серая.
///
/// Пока в звонок идёт вебка, руки видит Kinect, и его точки с превью вебки не совпадают: тогда скелет рисуется
/// во врезке в углу — на уменьшенном кадре самого Kinect. У зеркального превью скелет и врезка отражены,
/// подписи — нет.
struct SkeletonOverlay: View {
    let viewModel: GesturesViewModel

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                if viewModel.showsSensorInset {
                    sensorInset(width: geometry.size.width * 0.38)
                        .padding(6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                } else {
                    skeleton(crop: PreviewCrop(inputSize: viewModel.inputSize, mirrored: viewModel.mirrorsPreview),
                             size: geometry.size)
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

    /// Зона, тело и руки; `crop` — перевод из долей кадра Kinect в доли того, на чём рисуем.
    func skeleton(crop: PreviewCrop, size: CGSize) -> some View {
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
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    /// Врезка: кадр Kinect целиком (4:3) и скелет на нём.
    func sensorInset(width: CGFloat) -> some View {
        let size = CGSize(width: width, height: width * 3 / 4)
        return ZStack(alignment: .topLeading) {
            if let image = viewModel.sensorImage {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: size.width, height: size.height)
                    .scaleEffect(x: viewModel.mirrorsPreview ? -1 : 1, y: 1)
            } else {
                Color.black
            }
            skeleton(crop: PreviewCrop(inputSize: .zero, mirrored: viewModel.mirrorsPreview), size: size)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(0.6), lineWidth: 1))
    }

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
