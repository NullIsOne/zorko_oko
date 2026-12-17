import Testing
import ZorkoCore

@Suite struct RetryPolicyTests {
    let policy = RetryPolicy.kinect

    @Test func quickRetriesThenWaitForDevice() {
        #expect(policy.delay(beforeAttempt: 1) == 0)
        #expect(policy.delay(beforeAttempt: 2) == 0.5)
        #expect(policy.delay(beforeAttempt: 4) == 2)
        #expect(policy.delay(beforeAttempt: 5) == policy.devicePollInterval)
        #expect(policy.maxQuickAttempts == 4)
        #expect(!policy.isWaitingForDevice(beforeAttempt: 4))
        #expect(policy.isWaitingForDevice(beforeAttempt: 5))
    }

    @Test func watchdog() {
        #expect(!policy.isStalled(now: 2.5, startedAt: 0, lastFrameAt: nil))
        #expect(policy.isStalled(now: 3.5, startedAt: 0, lastFrameAt: nil))
        #expect(!policy.isStalled(now: 11.5, startedAt: 0, lastFrameAt: 10))
        #expect(policy.isStalled(now: 12.5, startedAt: 0, lastFrameAt: 10))
    }
}
