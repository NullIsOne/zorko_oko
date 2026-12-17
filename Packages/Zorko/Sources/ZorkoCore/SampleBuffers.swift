import CoreMedia
import CoreVideo

public enum SampleBuffers {
    /// Обернуть кадр в CMSampleBuffer с временем хоста `time`.
    public static func make(_ pixelBuffer: CVPixelBuffer, time: CMTime,
                            duration: CMTime = CMTime(value: 1, timescale: CMTimeScale(OutputFormat.frameRate)))
        -> CMSampleBuffer?
    {
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault,
                                                           imageBuffer: pixelBuffer,
                                                           formatDescriptionOut: &format) == noErr,
              let format else { return nil }
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault,
                                                       imageBuffer: pixelBuffer,
                                                       formatDescription: format,
                                                       sampleTiming: &timing,
                                                       sampleBufferOut: &sampleBuffer) == noErr
        else { return nil }
        return sampleBuffer
    }

    public static var hostTimeNow: CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }

    public static func nanoseconds(_ time: CMTime) -> UInt64 {
        UInt64(max(0, CMTimeGetSeconds(time)) * 1_000_000_000)
    }
}
