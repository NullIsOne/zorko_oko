import Foundation
import os

/// Кольцевой буфер Float32 для звука между потоками: один пишет, другой читает. Каналы чередуются.
///
/// Память выделяется один раз в `init`, запись и чтение — копии под коротким `os_unfair_lock` (он отдаёт
/// приоритет владельцу), поэтому буфер можно трогать из потока реального времени Core Audio.
/// Переполнение: самые старые кадры выбрасываются. Опустошение: недостающее читается тишиной.
public final class AudioRingBuffer: @unchecked Sendable {
    public let capacity: Int
    public let channelCount: Int

    private let storage: UnsafeMutablePointer<Float>
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    // Под `lock`: индексы в кадрах, растут без переполнения на практике (Int64 при 48 кГц — миллионы лет).
    private var readIndex = 0
    private var writeIndex = 0
    private var lockedOverflows = 0
    private var lockedUnderflows = 0

    /// `capacity` — в кадрах (сэмплах на канал).
    public init(capacity: Int, channelCount: Int = 1) {
        precondition(capacity > 0 && channelCount > 0)
        self.capacity = capacity
        self.channelCount = channelCount
        storage = .allocate(capacity: capacity * channelCount)
        storage.initialize(repeating: 0, count: capacity * channelCount)
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
    }

    deinit {
        storage.deallocate()
        lock.deallocate()
    }

    /// Сколько кадров можно прочитать.
    public var available: Int { withLock { writeIndex - readIndex } }

    /// Сколько раз выбрасывали старое из-за переполнения и сколько раз не хватило кадров на чтение.
    public var overflows: Int { withLock { lockedOverflows } }
    public var underflows: Int { withLock { lockedUnderflows } }

    /// Записать `frames` кадров. Не влезает — выбрасываются самые старые.
    public func write(_ samples: UnsafePointer<Float>, frames: Int) {
        guard frames > 0 else {
            return
        }
        // Больше ёмкости — нужен только хвост.
        let skipped = max(0, frames - capacity)
        let count = frames - skipped
        let source = samples + skipped * channelCount
        withLock {
            copyIn(source, at: writeIndex, frames: count)
            writeIndex += count
            if writeIndex - readIndex > capacity {
                readIndex = writeIndex - capacity
                lockedOverflows += 1
            }
        }
    }

    public func write(_ samples: [Float]) {
        samples.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress {
                write(base, frames: buffer.count / channelCount)
            }
        }
    }

    /// Прочитать до `frames` кадров; чего нет — тишина. Возвращает, сколько кадров было настоящих.
    @discardableResult
    public func read(into output: UnsafeMutablePointer<Float>, frames: Int) -> Int {
        guard frames > 0 else {
            return 0
        }
        let got = withLock { () -> Int in
            let count = min(frames, writeIndex - readIndex)
            copyOut(output, from: readIndex, frames: count)
            readIndex += count
            if count < frames {
                lockedUnderflows += 1
            }
            return count
        }
        if got < frames {
            (output + got * channelCount).update(repeating: 0, count: (frames - got) * channelCount)
        }
        return got
    }

    public func read(frames: Int) -> [Float] {
        [Float](unsafeUninitializedCapacity: frames * channelCount) { buffer, count in
            if let base = buffer.baseAddress {
                read(into: base, frames: frames)
            }
            count = frames * channelCount
        }
    }

    /// Оставить только `keeping` самых свежих кадров (держим задержку, когда писатель обогнал читателя).
    /// Возвращает, сколько выброшено.
    @discardableResult
    public func discard(keeping: Int) -> Int {
        withLock {
            let extra = writeIndex - readIndex - max(0, keeping)
            guard extra > 0 else {
                return 0
            }
            readIndex += extra
            return extra
        }
    }

    public func reset() {
        withLock {
            readIndex = writeIndex
            lockedOverflows = 0
            lockedUnderflows = 0
        }
    }
}

// MARK: - Private

private extension AudioRingBuffer {
    func withLock<T>(_ body: () -> T) -> T {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return body()
    }

    /// Копия в кольцо с кадра `index` (с переходом через край).
    func copyIn(_ source: UnsafePointer<Float>, at index: Int, frames: Int) {
        let start = index % capacity
        let first = min(frames, capacity - start)
        (storage + start * channelCount).update(from: source, count: first * channelCount)
        if frames > first {
            storage.update(from: source + first * channelCount, count: (frames - first) * channelCount)
        }
    }

    func copyOut(_ output: UnsafeMutablePointer<Float>, from index: Int, frames: Int) {
        guard frames > 0 else {
            return
        }
        let start = index % capacity
        let first = min(frames, capacity - start)
        output.update(from: storage + start * channelCount, count: first * channelCount)
        if frames > first {
            (output + first * channelCount).update(from: storage, count: (frames - first) * channelCount)
        }
    }
}
