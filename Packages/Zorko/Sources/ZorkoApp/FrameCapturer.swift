import ZorkoProcessing

/// Снимок живого кадра из конвейера. На Kinect на это время включается глубина, даже если эффектам она не нужна.
@MainActor
public final class FrameCapturer: FrameCapturing {
    private let pipeline: FramePipeline
    private let effects: EffectsController
    private var active = 0

    public init(pipeline: FramePipeline, effects: EffectsController) {
        self.pipeline = pipeline
        self.effects = effects
    }

    public func captureFrame() async -> CapturedFrame? {
        active += 1
        effects.captureNeedsDepth = true
        defer {
            active -= 1
            effects.captureNeedsDepth = active > 0
        }
        let pipeline = pipeline
        return await withCheckedContinuation { continuation in
            pipeline.captureFrame { continuation.resume(returning: $0) }
        }
    }
}
