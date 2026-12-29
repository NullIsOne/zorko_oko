import CoreGraphics
import Foundation
import Testing
import ZorkoCore
@testable import ZorkoVision

/// Синтетическая голова: точки лица на объёмной модели, повёрнутые и спроецированные в кадр. Единица модели —
/// расстояние между глазами.
struct FakeHead {
    static let size = CGSize(width: 640, height: 480)
    static let eyeDistance = 60.0

    var center = CGPoint(x: 320, y: 260)
    var leftEye = 0.32
    var rightEye = 0.32
    var gaze = CGPoint.zero
    var mouth = 0.0
    var brow = 0.45
    var roll = 0.0
    var yaw = 0.0
    var pitch = 0.0
    /// Vision назвал глаза наоборот.
    var swapsEyes = false

    var points: FacePoints {
        let left = eye(-0.5, leftEye), right = eye(0.5, rightEye)
        let leftPupil = project(-0.5 + gaze.x * 0.25, gaze.y * 0.25), rightPupil = project(0.5 + gaze.x * 0.25, gaze.y * 0.25)
        return FacePoints(box: box, leftEye: swapsEyes ? right : left, rightEye: swapsEyes ? left : right,
                          leftPupil: swapsEyes ? rightPupil : leftPupil, rightPupil: swapsEyes ? leftPupil : rightPupil,
                          leftBrow: [project(-0.7, brow), project(-0.3, brow)], rightBrow: [project(0.3, brow), project(0.7, brow)],
                          innerLips: [project(-0.3, -1.2), project(0, -1.2 + mouth / 2), project(0.3, -1.2), project(0, -1.2 - mouth / 2)],
                          nose: project(0, -0.6, 0.5))
    }

    var box: CGRect {
        CGRect(x: (center.x - 65) / Self.size.width, y: (center.y - 100) / Self.size.height,
               width: 130 / Self.size.width, height: 145 / Self.size.height)
    }

    var measures: FaceMeasures? { FaceMeasures(points, size: Self.size) }

    /// Точка модели (x вправо, y вверх, z к камере) → доли кадра.
    func project(_ x: Double, _ y: Double, _ z: Double = 0) -> CGPoint {
        let tilted = (y: y * cos(pitch) + z * sin(pitch), z: z * cos(pitch) - y * sin(pitch))
        let turned = x * cos(yaw) + tilted.z * sin(yaw)
        let point = CGPoint(x: turned * cos(roll) - tilted.y * sin(roll), y: turned * sin(roll) + tilted.y * cos(roll))
        return CGPoint(x: (center.x + point.x * Self.eyeDistance) / Self.size.width,
                       y: (center.y + point.y * Self.eyeDistance) / Self.size.height)
    }

    private func eye(_ x: Double, _ ratio: Double) -> [CGPoint] {
        [project(x - 0.25, 0), project(x, ratio * 0.25), project(x + 0.25, 0), project(x, -ratio * 0.25)]
    }
}

@Suite struct FaceMeasuresTests {
    @Test func calmFace() throws {
        let face = try #require(FakeHead().measures)
        #expect(abs(face.leftEye - 0.32) < 0.01 && abs(face.rightEye - 0.32) < 0.01)
        #expect(abs(face.yaw) < 0.01 && abs(face.roll) < 0.01 && face.mouth < 0.01)
        #expect(abs(try #require(face.gaze).x) < 0.01)
    }

    /// Повороты считаются со знаком: плюс — против часовой, вправо и вверх.
    @Test(arguments: [-0.4, 0.4])
    func turns(angle: Double) throws {
        #expect(abs(try #require(FakeHead(roll: angle).measures).roll - angle) < 0.01)
        #expect(abs(try #require(FakeHead(yaw: angle).measures).yaw - angle) < 0.05)
        let calm = try #require(FakeHead().measures).pitch
        #expect(abs(try #require(FakeHead(pitch: angle).measures).pitch - calm - angle) < 0.15)
    }

    /// Наклон и поворот головы не открывают рот и не поднимают брови.
    @Test func turnKeepsExpression() throws {
        let calm = try #require(FakeHead(mouth: 0.3).measures)
        for head in [FakeHead(mouth: 0.3, roll: 0.5), FakeHead(mouth: 0.3, yaw: 0.5)] {
            let face = try #require(head.measures)
            #expect(abs(face.mouth - calm.mouth) < 0.02)
            let brow = try #require(face.brow), calmBrow = try #require(calm.brow)
            #expect(abs(brow - calmBrow) < 0.03)
        }
    }

    /// Левый глаз — левая сторона кадра, как бы его ни назвал Vision.
    @Test(arguments: [false, true])
    func eyesBySideOfFrame(swapped: Bool) throws {
        let face = try #require(FakeHead(leftEye: 0.05, swapsEyes: swapped).measures)
        #expect(face.leftEye < 0.1 && face.rightEye > 0.3)
    }

    @Test func brokenPoints() {
        var points = FakeHead().points
        points.leftEye = []
        #expect(FaceMeasures(points, size: FakeHead.size) == nil)
        points.leftEye = points.rightEye
        #expect(FaceMeasures(points, size: FakeHead.size) == nil)
    }
}

@Suite struct FaceDepthPoseTests {
    /// Плоскость поперёк взгляда с наклоном: глубина в кадре 640×480 на расстоянии около 800 мм.
    static func depth(yaw: Double, pitch: Double, holes: Int = 0) -> DepthFrame {
        let focal = FaceDepthPose.focalLength * 640
        var values = [UInt16](repeating: 0, count: 640 * 480)
        for row in 0 ..< 480 {
            for column in 0 ..< 640 where holes == 0 || (row + column) % holes == 0 {
                let x = (Double(column) + 0.5 - 320) / focal, y = (240 - Double(row) - 0.5) / focal
                values[row * 640 + column] = UInt16(min(max(800 / (1 - tan(yaw) * x - tan(pitch) * y), 0), 4000))
            }
        }
        return DepthFrame(width: 640, height: 480, millimeters: values)
    }

    @Test func planeGivesTurn() throws {
        let pose = try #require(FaceDepthPose(Self.depth(yaw: 0.3, pitch: -0.2), box: FakeHead().box))
        #expect(abs(pose.yaw - 0.3) < 0.03)
        #expect(abs(pose.pitch + 0.2) < 0.03)
    }

    /// Глубины почти нет (ИК-тень, край кадра) — не выдумываем.
    @Test func holesGiveNothing() {
        #expect(FaceDepthPose(Self.depth(yaw: 0, pitch: 0, holes: 4), box: FakeHead().box) == nil)
        #expect(FaceDepthPose(Self.depth(yaw: 0, pitch: 0), box: CGRect(x: 0.9, y: 0.9, width: 0.4, height: 0.4)) == nil)
    }
}

@Suite struct AvatarRigTrackTests {
    /// Кадры 30 к/с, Vision — каждый второй.
    static func play(_ track: inout AvatarRigTrack, _ head: FakeHead?, from start: Double, seconds: Double,
                     depth: FaceDepthPose? = nil) -> AvatarRig? {
        var rig: AvatarRig?
        for frame in 0 ..< Int(seconds * 30) {
            let now = start + Double(frame) / 30
            if frame % 2 == 0 {
                track.update(head?.measures, depth: depth, now: now)
            }
            rig = track.current(now: now)
        }
        return rig
    }

    /// Отдельно, потому что `current(now:)` меняет трек, а макросы проверок такого не допускают.
    static func rig(_ track: inout AvatarRigTrack, now: Double) throws -> AvatarRig {
        let rig = track.current(now: now)
        return try #require(rig)
    }

    @Test func calmFaceIsNeutral() throws {
        var track = AvatarRigTrack()
        let rig = try #require(Self.play(&track, FakeHead(), from: 0, seconds: 1))
        #expect(rig.leftEyeOpen > 0.95 && rig.rightEyeOpen > 0.95 && rig.opacity == 1)
        #expect(rig.mouthOpen < 0.05 && abs(rig.browRaise) < 0.05 && abs(rig.pitch) < 0.02 && abs(rig.yaw) < 0.02)
    }

    @Test func expressions() throws {
        var track = AvatarRigTrack()
        _ = Self.play(&track, FakeHead(), from: 0, seconds: 2)
        let head = FakeHead(leftEye: 0.06, gaze: CGPoint(x: 0.4, y: 0), mouth: 0.5, brow: 0.55)
        let rig = try #require(Self.play(&track, head, from: 2, seconds: 0.4))
        #expect(rig.leftEyeOpen < 0.1 && rig.rightEyeOpen > 0.9)
        #expect(rig.mouthOpen > 0.8 && rig.browRaise > 0.5 && rig.gaze.x > 0.7)
    }

    /// Узкие глаза — не закрытые: мерка открытого глаза подстраивается под человека.
    @Test func narrowEyesAreOpen() throws {
        var track = AvatarRigTrack()
        let rig = try #require(Self.play(&track, FakeHead(leftEye: 0.22, rightEye: 0.22), from: 0, seconds: 10))
        #expect(rig.leftEyeOpen > 0.8)
        let blink = try #require(Self.play(&track, FakeHead(leftEye: 0.05, rightEye: 0.05), from: 10, seconds: 0.2))
        #expect(blink.leftEyeOpen < 0.1)
    }

    /// Взгляд при закрытых глазах — прежний, а не случайный.
    @Test func closedEyesKeepGaze() throws {
        var track = AvatarRigTrack()
        _ = Self.play(&track, FakeHead(gaze: CGPoint(x: 0.4, y: 0)), from: 0, seconds: 1)
        let closed = FakeHead(leftEye: 0.03, rightEye: 0.03, gaze: CGPoint(x: -0.4, y: 0))
        #expect(try #require(Self.play(&track, closed, from: 1, seconds: 0.3)).gaze.x > 0.7)
    }

    /// Между запусками Vision лицо едет плавно, а не прыжками.
    @Test func movesSmoothly() throws {
        var track = AvatarRigTrack()
        track.update(FakeHead().measures, depth: nil, now: 0)
        let start = try Self.rig(&track, now: 0).faceRect.minX
        track.update(FakeHead(center: CGPoint(x: 352, y: 260)).measures, depth: nil, now: 0.066)
        let steps = [0.066, 0.1, 0.133, 0.166].compactMap { track.current(now: $0)?.faceRect.minX }
        #expect(steps.count == 4 && steps == steps.sorted())
        #expect(steps[0] < start + 0.05 && steps[3] > start + 0.03)
        #expect(zip(steps, steps.dropFirst()).allSatisfy { $1 - $0 < 0.03 })
    }

    /// Дрожание рамки и точек меньше порога голову не двигает; настоящее движение начинается от порога, без скачка.
    @Test func jitterIsIgnored() throws {
        var track = AvatarRigTrack()
        let calm = try #require(Self.play(&track, FakeHead(), from: 0, seconds: 1))
        // Ширина рамки — 130 точек, порог — 2,6 точки и 0,02 рад.
        for (index, side) in [1.0, -1, 1, 1, -1].enumerated() {
            let head = FakeHead(center: CGPoint(x: 320 + 2 * side, y: 260 - 2 * side), roll: 0.015 * side)
            let rig = try #require(Self.play(&track, head, from: 1 + Double(index) / 5, seconds: 0.2))
            #expect(abs(rig.faceRect.midX - calm.faceRect.midX) < 1e-6 && abs(rig.faceRect.midY - calm.faceRect.midY) < 1e-6)
            #expect(abs(rig.roll - calm.roll) < 1e-6)
        }
        let nudge = FakeHead(center: CGPoint(x: 324, y: 260), roll: 0.03)
        let rig = try #require(Self.play(&track, nudge, from: 2, seconds: 2))
        let shift = (rig.faceRect.midX - calm.faceRect.midX) * FakeHead.size.width
        #expect(shift > 1 && shift < 1.8 && rig.roll > 0.005 && rig.roll < 0.012)
    }

    /// Поза для шеи идёт туда же, куда голова, но медленнее и без рывка; появилось лицо — сразу на месте.
    @Test func slowPoseLagsBehind() throws {
        var track = AvatarRigTrack()
        let calm = try #require(Self.play(&track, FakeHead(), from: 0, seconds: 1))
        let start = try #require(calm.slowPose)
        #expect(abs(start.faceRect.midX - calm.faceRect.midX) < 0.001 && abs(start.roll) < 0.01)
        let moved = FakeHead(center: CGPoint(x: 384, y: 260), roll: 0.4)
        let soon = try #require(Self.play(&track, moved, from: 1, seconds: 0.25)), slow = try #require(soon.slowPose)
        #expect(soon.roll > 0.3 && slow.roll > 0.05 && slow.roll < 0.2)
        let path = (head: soon.faceRect.midX - start.faceRect.midX, body: slow.faceRect.midX - start.faceRect.midX)
        #expect(path.head > 0.07 && path.body > 0.02 && path.body < 0.06)
        let later = try #require(Self.play(&track, moved, from: 1.25, seconds: 3)), caught = try #require(later.slowPose)
        #expect(abs(caught.faceRect.midX - later.faceRect.midX) < 0.002 && abs(caught.roll - later.roll) < 0.01)
    }

    /// Лицо пропало: поза держится полсекунды, гаснет и исчезает.
    @Test func lostFaceFades() throws {
        var track = AvatarRigTrack()
        let last = try #require(Self.play(&track, FakeHead(mouth: 0.5), from: 0, seconds: 1))
        #expect(try Self.rig(&track, now: 1.4).opacity == 1)
        let fading = try Self.rig(&track, now: 1.7)
        #expect(fading.opacity > 0 && fading.opacity < 1 && abs(fading.mouthOpen - last.mouthOpen) < 0.05)
        #expect(track.current(now: 2.1) == nil)
        track.update(FakeHead().measures, depth: nil, now: 3)
        #expect(try Self.rig(&track, now: 3.1).opacity < 1)
    }

    /// Глубина уточняет поворот: берётся среднее с точками лица.
    @Test func depthRefinesYaw() throws {
        var track = AvatarRigTrack()
        let rig = try #require(Self.play(&track, FakeHead(yaw: 0.2), from: 0, seconds: 1,
                                         depth: FaceDepthPose(FaceDepthPoseTests.depth(yaw: 0.4, pitch: 0), box: FakeHead().box)))
        #expect(abs(rig.yaw - 0.3) < 0.05)
    }
}
