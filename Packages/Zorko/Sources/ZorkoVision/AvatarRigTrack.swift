import CoreGraphics
import Foundation
import ZorkoCore

/// Мимика аватара между запусками Vision: подстраивается под лицо («спокойно» у каждого своё), сглаживает и держит
/// последнюю позу. Без лица поза держится `holdTime`, потом аватар плавно гаснет. Не потокобезопасен.
struct AvatarRigTrack: Sendable {
    static let holdTime: TimeInterval = 0.5
    static let fadeIn: TimeInterval = 0.2
    static let fadeOut: TimeInterval = 0.5
    /// За сколько секунд сглаживание проходит 63 % пути: глаза моргают быстро, голова — не дрожит.
    static let eyeTime: TimeInterval = 0.03
    static let mouthTime: TimeInterval = 0.04
    static let browTime: TimeInterval = 0.08
    static let headTime: TimeInterval = 0.12
    /// Шея и тело идут за уже сглаженной головой: трогаются и останавливаются без рывка.
    static let bodyTime: TimeInterval = 0.25
    /// Дрожание рамки и точек Vision, которое голову не двигает: место — в размерах лица, углы — в радианах.
    static let stillShift = 0.02
    static let stillSize = 0.03
    static let stillAngle = 0.02
    /// Как быстро привыкаем к «спокойному» положению: сначала быстро, потом медленно.
    static let firstBaselineTime: TimeInterval = 1
    static let baselineTime: TimeInterval = 20
    /// Лицо прыгнуло дальше (в ширинах лица) — это другое лицо, ставим сразу.
    static let jump = 1.0
    static let maximumAngle = 0.9

    /// Медленное среднее: что для этого лица «спокойно».
    private struct Baseline {
        var value: Double?

        mutating func offset(_ sample: Double, elapsed: TimeInterval, age: TimeInterval) -> Double {
            guard let old = value else {
                value = sample
                return 0
            }
            let time = min(AvatarRigTrack.firstBaselineTime + age, AvatarRigTrack.baselineTime)
            let updated = old + (sample - old) * (1 - exp(-elapsed / time))
            value = updated
            return sample - updated
        }
    }

    private var target: AvatarRig?
    private var shown: AvatarRig?
    private var shownAt: TimeInterval = 0
    private var firstSeenAt: TimeInterval = 0
    private var lastSeenAt: TimeInterval?
    /// Высота открытого глаза к ширине у этого человека.
    private var openEye = Self.startingOpenEye
    private var brow = Baseline()
    private var pitch = Baseline()
    private var depthPitch = Baseline()

    /// Лицо из запуска Vision; nil — не нашлось.
    mutating func update(_ face: FaceMeasures?, depth: FaceDepthPose?, now: TimeInterval) {
        guard let face else {
            return
        }
        if isLost(now: now) || isJump(to: face.box) {
            reset()
            firstSeenAt = now
        }
        let elapsed = min(max(now - (lastSeenAt ?? now), 0), 1), age = now - firstSeenAt
        lastSeenAt = now
        adaptEyes(face, elapsed: elapsed)
        let left = openness(face.leftEye), right = openness(face.rightEye)
        var rig = AvatarRig(faceRect: face.box, leftEyeOpen: left, rightEyeOpen: right)
        // У закрытого глаза зрачок — выдумка Vision: взгляд остаётся прежним.
        if let gaze = face.gaze, max(left, right) > 0.4 {
            rig.gaze = CGPoint(x: Self.signed(gaze.x / 0.45), y: Self.signed(gaze.y / 0.3))
        } else {
            rig.gaze = target?.gaze ?? .zero
        }
        rig.mouthOpen = Self.unit((face.mouth - 0.04) / 0.5)
        rig.browRaise = face.brow.map { Self.signed(brow.offset($0, elapsed: elapsed, age: age) / 0.1) } ?? 0
        rig.roll = face.roll
        var yaw = face.yaw, tilt = pitch.offset(face.pitch, elapsed: elapsed, age: age)
        if let depth {
            yaw = (yaw + depth.yaw) / 2
            tilt = (tilt + depthPitch.offset(depth.pitch, elapsed: elapsed, age: age)) / 2
        }
        rig.yaw = Self.angle(yaw)
        rig.pitch = Self.angle(tilt)
        target = target.map { Self.steady(rig, after: $0) } ?? rig
    }

    /// Мимика к моменту `now` — вызывается на каждый кадр, чаще, чем считает Vision.
    mutating func current(now: TimeInterval) -> AvatarRig? {
        guard let target, let lastSeenAt, !isLost(now: now) else {
            return nil
        }
        var rig = shown.map { Self.blend($0, target, elapsed: max(now - shownAt, 0)) } ?? target
        shown = rig
        shownAt = now
        let appear = Self.unit((now - firstSeenAt) / Self.fadeIn)
        rig.opacity = min(appear, 1 - Self.unit((now - lastSeenAt - Self.holdTime) / Self.fadeOut))
        return rig
    }

    mutating func reset() {
        self = AvatarRigTrack()
    }
}

// MARK: - Private

private extension AvatarRigTrack {
    static let startingOpenEye = 0.32
    static let openEyeRange = 0.2 ... 0.5

    static func unit(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }

    static func signed(_ value: Double) -> Double {
        min(max(value, -1), 1)
    }

    static func angle(_ value: Double) -> Double {
        min(max(value, -maximumAngle), maximumAngle)
    }

    /// Мёртвая зона: поза стоит, пока лицо не уйдёт от неё дальше порога, а потом идёт следом на расстоянии порога.
    /// Так дрожание отсекается, а настоящее движение начинается без скачка.
    static func steady(_ new: AvatarRig, after old: AvatarRig) -> AvatarRig {
        func hold(_ from: Double, _ next: Double, _ still: Double) -> Double {
            from + follow(next - from, still)
        }
        func follow(_ step: Double, _ still: Double) -> Double {
            step - min(max(step, -still), still)
        }
        let box = new.faceRect, last = old.faceRect
        let width = hold(last.width, box.width, box.width * stillSize), height = hold(last.height, box.height, box.height * stillSize)
        let middle = CGPoint(x: hold(last.midX, box.midX, box.width * stillShift), y: hold(last.midY, box.midY, box.height * stillShift))
        var rig = new
        rig.faceRect = CGRect(x: middle.x - width / 2, y: middle.y - height / 2, width: width, height: height)
        // Наклон — по короткой дуге.
        rig.roll = old.roll + follow(remainder(new.roll - old.roll, 2 * .pi), stillAngle)
        rig.yaw = hold(old.yaw, new.yaw, stillAngle)
        rig.pitch = hold(old.pitch, new.pitch, stillAngle)
        return rig
    }

    static func blend(_ old: AvatarRig, _ new: AvatarRig, elapsed: TimeInterval) -> AvatarRig {
        func mix(_ from: Double, _ target: Double, _ time: TimeInterval) -> Double {
            from + (target - from) * (1 - exp(-elapsed / time))
        }
        /// Углы — по короткой дуге.
        func turn(_ from: Double, _ target: Double, _ time: TimeInterval = headTime) -> Double {
            from + remainder(target - from, 2 * .pi) * (1 - exp(-elapsed / time))
        }
        func move(_ from: AvatarRig.Pose, to target: AvatarRig.Pose, _ time: TimeInterval) -> AvatarRig.Pose {
            let box = from.faceRect, next = target.faceRect
            return AvatarRig.Pose(
                faceRect: CGRect(x: mix(box.minX, next.minX, time), y: mix(box.minY, next.minY, time),
                                 width: mix(box.width, next.width, time), height: mix(box.height, next.height, time)),
                roll: turn(from.roll, target.roll, time)
            )
        }
        let pose = move(old.pose, to: new.pose, headTime)
        return AvatarRig(
            faceRect: pose.faceRect,
            leftEyeOpen: mix(old.leftEyeOpen, new.leftEyeOpen, eyeTime),
            rightEyeOpen: mix(old.rightEyeOpen, new.rightEyeOpen, eyeTime),
            gaze: CGPoint(x: mix(old.gaze.x, new.gaze.x, eyeTime), y: mix(old.gaze.y, new.gaze.y, eyeTime)),
            mouthOpen: mix(old.mouthOpen, new.mouthOpen, mouthTime), browRaise: mix(old.browRaise, new.browRaise, browTime),
            roll: pose.roll, yaw: turn(old.yaw, new.yaw), pitch: turn(old.pitch, new.pitch),
            slowPose: move(old.slowPose ?? old.pose, to: pose, bodyTime)
        )
    }

    func isLost(now: TimeInterval) -> Bool {
        lastSeenAt.map { now - $0 >= Self.holdTime + Self.fadeOut } ?? true
    }

    func isJump(to box: CGRect) -> Bool {
        guard let old = target?.faceRect, old.width > 0 else {
            return false
        }
        return hypot(box.midX - old.midX, box.midY - old.midY) > old.width * Self.jump
    }

    /// Самый открытый глаз поднимает мерку сразу наполовину, а опускается она медленно: моргание её почти не трогает.
    mutating func adaptEyes(_ face: FaceMeasures, elapsed: TimeInterval) {
        let widest = max(face.leftEye, face.rightEye)
        let share = widest > openEye ? 0.5 : 1 - exp(-elapsed / Self.baselineTime)
        openEye = min(max(openEye + (widest - openEye) * share, Self.openEyeRange.lowerBound), Self.openEyeRange.upperBound)
    }

    /// Закрытый глаз у Vision — не ноль, а примерно треть открытого.
    func openness(_ ratio: Double) -> Double {
        Self.unit((ratio / openEye - 0.4) / 0.45)
    }
}
