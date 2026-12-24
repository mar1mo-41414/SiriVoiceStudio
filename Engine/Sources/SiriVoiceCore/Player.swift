import AudioToolbox
import Foundation

/// 既定の出力機器へ、届いた順に再生する。
public final class PlaybackSink: PCMSink, @unchecked Sendable {
    /// 合成は再生よりずっと速いので、先行しすぎてメモリを使わないようここで待たせる。
    private static let maximumAhead = Engine.sampleRate * 30
    private let cond = NSCondition()
    private var queue: AudioQueueRef?
    private var pending = 0, played = 0, started = false, paused = false, stopped = false

    public init() throws {
        var format = AudioStreamBasicDescription(
            mSampleRate: Double(Engine.sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        let status = AudioQueueNewOutputWithDispatchQueue(&queue, &format, 0, DispatchQueue(label: "sirivoice.playback")) { [weak self] queue, buffer in
            let frames = Int(buffer.pointee.mAudioDataByteSize) / 2
            AudioQueueFreeBuffer(queue, buffer)
            guard let self else { return }
            self.cond.lock(); self.pending -= frames; self.played += frames; self.cond.broadcast(); self.cond.unlock()
        }
        guard status == noErr, queue != nil else { throw EngineError(.outputFailed, "音声出力を開始できません(\(status))") }
    }
    deinit { if let queue { AudioQueueDispose(queue, true) } }

    public var playedSeconds: Double { cond.lock(); defer { cond.unlock() }; return Double(played) / Double(Engine.sampleRate) }

    public func waitForCapacity(_ cancel: CancelToken) throws {
        cond.lock(); defer { cond.unlock() }
        while pending > Self.maximumAhead, !stopped {
            try cancel.check()
            cond.wait(until: Date() + 0.1)
        }
    }
    public func write(_ samples: [Int16]) throws {
        guard !samples.isEmpty, let queue else { return }
        cond.lock(); defer { cond.unlock() }
        guard !stopped else { throw EngineError(.cancelled, "再生が停止されました") }
        var buffer: AudioQueueBufferRef?
        let size = samples.count * 2
        guard AudioQueueAllocateBuffer(queue, UInt32(size), &buffer) == noErr, let buffer else { throw EngineError(.outputFailed, "音声バッファを確保できません") }
        samples.withUnsafeBytes { buffer.pointee.mAudioData.copyMemory(from: $0.baseAddress!, byteCount: size) }
        buffer.pointee.mAudioDataByteSize = UInt32(size)
        guard AudioQueueEnqueueBuffer(queue, buffer, 0, nil) == noErr else {
            AudioQueueFreeBuffer(queue, buffer)
            throw EngineError(.outputFailed, "音声を出力できません")
        }
        pending += samples.count
        if !started, !paused { try start(queue) }
    }
    private func start(_ queue: AudioQueueRef) throws {
        let status = AudioQueueStart(queue, nil)
        guard status == noErr else { throw EngineError(.outputFailed, "音声を再生できません(\(status))") }
        started = true
    }
    /// 最後まで鳴り終わるのを待つ。
    public func finish(_ cancel: CancelToken) throws {
        // バッファの返却は発音より少し早いので、末尾に短い無音を足して音切れを防ぐ。
        try write([Int16](repeating: 0, count: Engine.sampleRate / 4))
        cond.lock(); defer { cond.unlock() }
        while pending > 0, !stopped { try cancel.check(); cond.wait(until: Date() + 0.1) }
    }
    public func pause() {
        cond.lock(); defer { cond.unlock() }
        paused = true
        if started, let queue { AudioQueuePause(queue); started = false }
    }
    public func resume() throws {
        cond.lock(); defer { cond.unlock() }
        paused = false
        if !started, pending > 0, let queue { try start(queue) }
    }
    public func stop() {
        cond.lock(); stopped = true; cond.broadcast(); cond.unlock()
        // 停止処理は残りのバッファの返却を伴うため、ロックの外で呼ぶ。
        if let queue { AudioQueueStop(queue, true) }
    }
}

/// 裏で進む再生を 1 つだけ管理する。新しい再生を始めると、前の再生は止まる。
public final class Player: @unchecked Sendable {
    public enum State: String, Codable, Sendable { case idle, playing, paused, finished, stopped, failed }
    public struct Status: Codable, Sendable {
        public var id: String?
        public var state: State = .idle
        public var position: Double = 0
        /// 今読んでいる区間の番号(0 から)。
        public var segment: Int?
        public var error: String?
    }
    private final class Job: @unchecked Sendable {
        let id = UUID().uuidString.lowercased(), cancel = CancelToken(), sink: PlaybackSink
        private let lock = NSLock()
        private var starts: [Double] = []
        init(_ s: PlaybackSink) { sink = s }
        func segmentStarted(at seconds: Double) { lock.withLock { starts.append(seconds) } }
        func segment(at position: Double) -> Int? { lock.withLock { starts.lastIndex { $0 <= position } } }
    }
    private let lock = NSLock()
    private let synthesizer: Synthesizer
    private var job: Job?, last = Status()
    public init(_ synthesizer: Synthesizer) { self.synthesizer = synthesizer }

    public func play(_ request: SpeechRequest) throws -> Status {
        try synthesizer.validate(request)
        let new = Job(try PlaybackSink())
        let old = lock.withLock { let o = job; job = new; last = Status(id: new.id, state: .playing); return o }
        old?.cancel.cancel(); old?.sink.stop()
        Thread.detachNewThread { [self] in
            var state = State.finished, message: String?
            do {
                try synthesizer.render(request, to: new.sink, cancel: new.cancel) { _, start in new.segmentStarted(at: start) }
                try new.sink.finish(new.cancel)
            } catch let e {
                state = (e as? EngineError)?.code == .cancelled ? .stopped : .failed
                if state == .failed { message = e.localizedDescription }
            }
            let position = new.sink.playedSeconds
            new.sink.stop()
            lock.withLock {
                guard job === new else { return }
                last = Status(id: new.id, state: state, position: position, error: message)
                job = nil
            }
        }
        return status
    }
    public var status: Status {
        lock.withLock {
            guard let job else { return last }
            var s = last; s.position = job.sink.playedSeconds; s.segment = job.segment(at: s.position); return s
        }
    }
    private func current() throws -> Job {
        guard let j = lock.withLock({ job }) else { throw EngineError(.notPlaying, "再生中の音声がありません") }
        return j
    }
    public func pause() throws -> Status { let j = try current(); j.sink.pause(); set(.paused, j); return status }
    public func resume() throws -> Status { let j = try current(); try j.sink.resume(); set(.playing, j); return status }
    private func set(_ state: State, _ j: Job) { lock.withLock { if job === j { last.state = state } } }
    /// 再生していなければ何もしない。
    @discardableResult public func stop() -> Status {
        let j = lock.withLock { () -> Job? in
            guard let j = job else { return nil }
            last = Status(id: j.id, state: .stopped, position: j.sink.playedSeconds); job = nil; return j
        }
        j?.cancel.cancel(); j?.sink.stop()
        return status
    }
}
