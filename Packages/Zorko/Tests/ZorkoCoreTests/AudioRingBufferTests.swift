import Testing
@testable import ZorkoCore

@Suite struct AudioRingBufferTests {
    func ramp(_ range: Range<Int>) -> [Float] { range.map(Float.init) }

    @Test func writeThenReadInOrder() {
        let ring = AudioRingBuffer(capacity: 8)
        ring.write(ramp(0 ..< 5))
        #expect(ring.available == 5)
        #expect(ring.read(frames: 3) == [0, 1, 2])
        #expect(ring.read(frames: 2) == [3, 4])
        #expect(ring.available == 0)
    }

    /// Запись и чтение через край кольца.
    @Test func wrapsAround() {
        let ring = AudioRingBuffer(capacity: 8)
        ring.write(ramp(0 ..< 6))
        _ = ring.read(frames: 6)
        ring.write(ramp(6 ..< 12))
        #expect(ring.read(frames: 6) == ramp(6 ..< 12))
    }

    /// Опустошение: чего нет — тишина, счётчик растёт.
    @Test func underflowReadsSilence() {
        let ring = AudioRingBuffer(capacity: 8)
        ring.write([1, 2])
        #expect(ring.read(frames: 4) == [1, 2, 0, 0])
        #expect(ring.underflows == 1)
        #expect(ring.read(frames: 2) == [0, 0])
    }

    /// Переполнение: выбрасываются самые старые кадры.
    @Test func overflowDropsOldest() {
        let ring = AudioRingBuffer(capacity: 4)
        ring.write(ramp(0 ..< 3))
        ring.write(ramp(3 ..< 6))
        #expect(ring.overflows == 1)
        #expect(ring.read(frames: 4) == [2, 3, 4, 5])
        // Кусок больше кольца — остаётся хвост.
        ring.write(ramp(0 ..< 10))
        #expect(ring.read(frames: 4) == [6, 7, 8, 9])
    }

    /// Разные размеры блоков у писателя и читателя: поток не теряется и не путается.
    @Test func mismatchedBlockSizes() {
        let ring = AudioRingBuffer(capacity: 64)
        var written = 0
        var read: [Float] = []
        let writes = [7, 13, 1, 30, 5, 17, 9]
        let reads = [10, 3, 25, 11, 8, 20, 5]
        for (w, r) in zip(writes, reads) {
            ring.write(ramp(written ..< written + w))
            written += w
            read += ring.read(frames: min(r, ring.available))
        }
        read += ring.read(frames: ring.available)
        #expect(read == ramp(0 ..< written))
    }

    @Test func stereoFramesStayTogether() {
        let ring = AudioRingBuffer(capacity: 4, channelCount: 2)
        ring.write([1, -1, 2, -2, 3, -3])
        #expect(ring.available == 3)
        #expect(ring.read(frames: 2) == [1, -1, 2, -2])
    }

    @Test func discardKeepsNewest() {
        let ring = AudioRingBuffer(capacity: 16)
        ring.write(ramp(0 ..< 10))
        #expect(ring.discard(keeping: 3) == 7)
        #expect(ring.read(frames: 3) == [7, 8, 9])
        #expect(ring.discard(keeping: 3) == 0)
    }
}
