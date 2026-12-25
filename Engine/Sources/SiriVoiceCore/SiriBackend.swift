import AVFoundation
import Foundation
@preconcurrency import SiriTTSService

/// 声の一覧を 30 秒だけ覚える。声を入れたらすぐ使えるよう、空の一覧は覚えず、探した声が無いときは 1 回だけ取り直す。
final class VoiceList<Voice>: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: (voices: [Voice], at: Date)?

    func clear() { lock.withLock { kept = nil } }
    func all(_ fetch: () throws -> [Voice]) rethrows -> [Voice] {
        if let k = lock.withLock({ kept }), Date().timeIntervalSince(k.at) < 30 { return k.voices }
        let voices = try fetch()
        lock.withLock { kept = voices.isEmpty ? nil : (voices, Date()) }
        return voices
    }
    func find(_ fetch: () throws -> [Voice], _ pick: ([Voice]) -> Voice?) rethrows -> Voice? {
        if let voice = pick(try all(fetch)) { return voice }
        clear()
        return pick(try all(fetch))
    }
}

/// 非公開 API に触れる唯一の場所。macOS の更新で壊れたら、このファイルと PrivateInterfaces だけを直す。
final class SiriBackend: @unchecked Sendable {
    private static let framework = "/System/Library/PrivateFrameworks/SiriTTSService.framework/SiriTTSService"
    private static let requiredSymbols = [
        "$s14SiriTTSService13DaemonSessionC10synthesize7request9didFinishyAA16SynthesisRequestC_ys5Error_pSgctFTj",
        "$s14SiriTTSService13DaemonSessionC16downloadedVoices8matching5replyyAA14SynthesisVoiceCSg_ySayAHGctFTj",
        "$s14SiriTTSService13DaemonSessionC6cancel7requestyAA11BaseRequestC_tFTj",
        "$s14SiriTTSService13DaemonSessionCMa",
        "$s14SiriTTSService14SynthesisVoiceC4nameSSSgvgTj", "$s14SiriTTSService14SynthesisVoiceC7versionSivgTj",
        "$s14SiriTTSService14SynthesisVoiceC8assetKeySSvgTj", "$s14SiriTTSService14SynthesisVoiceC8languageSSvgTj",
        "$s14SiriTTSService14SynthesisVoiceCMa", "$s14SiriTTSService14SynthesisVoiceCMn",
        "$s14SiriTTSService16SynthesisContextC16didGenerateAudioyAA0G4DataCcSgvsTj",
        "$s14SiriTTSService16SynthesisContextC4rateSfvsTj",
        "$s14SiriTTSService16SynthesisRequestC16synthesisContextAA0cF0CvgTj",
        "$s14SiriTTSService16SynthesisRequestC4text5voiceACSS_AA0C5VoiceCtcfc",
        "$s14SiriTTSService16SynthesisRequestCMa",
        "$s14SiriTTSService9AudioDataC05audioD010Foundation0D0VvgTj",
        "$s14SiriTTSService9AudioDataC18packetDescriptions10Foundation0D0VvgTj",
        "$s14SiriTTSService9AudioDataC4asbdSo0C22StreamBasicDescriptionVvgTj",
    ]
    /// 起動ごとに 1 回だけ調べる。nil なら利用できる。
    private static let incompatibility: String? = {
        guard let handle = dlopen(framework, RTLD_LAZY) else { return "この macOS には SiriTTSService がありません" }
        let missing = requiredSymbols.filter { dlsym(handle, $0) == nil }
        return missing.isEmpty ? nil : "この macOS の SiriTTSService には互換性がありません(不足 \(missing.count) 件)"
    }()

    /// macOS 26 には `invokeDaemon` が無い。最初の要求でデーモンが動くので、あるときだけ呼ぶ。
    private static let canInvokeDaemon = dlopen(framework, RTLD_LAZY).map { dlsym($0, "$s14SiriTTSService13DaemonSessionC06invokeC0SbyFTj") != nil } ?? false

    private let lock = NSLock()
    private var session: DaemonSession?
    private let list = VoiceList<SynthesisVoice>()
    /// デーモンへの合成要求は 1 つずつ行う。
    private let turn = DispatchSemaphore(value: 1)

    private func connect() throws -> DaemonSession {
        if let reason = Self.incompatibility { throw EngineError(.engineUnavailable, reason) }
        return try lock.withLock {
            if let session { return session }
            guard daemonIsRegistered() else {
                throw EngineError(.engineUnavailable, "Siri の音声サービスが動いていません。この Mac の画面にログインしてから使ってください")
            }
            let s = DaemonSession()
            guard !Self.canInvokeDaemon || s.invokeDaemon() else { throw EngineError(.engineUnavailable, "Siri の音声サービス(sirittsd)に接続できません") }
            session = s
            return s
        }
    }
    private func reset() { lock.withLock { session = nil }; list.clear() }

    private func fetchVoices() throws -> [SynthesisVoice] {
        final class Reply: @unchecked Sendable { let lock = NSLock(); var voices: [SynthesisVoice] = [] }
        let session = try connect(), reply = Reply(), done = DispatchSemaphore(value: 0)
        session.downloadedVoices(matching: nil) { v in reply.lock.withLock { reply.voices = v }; done.signal() }
        guard done.wait(timeout: .now() + 15) == .success else {
            reset()
            throw EngineError(.engineUnavailable, "Siri の音声一覧を取得できません(応答なし)")
        }
        // 表現型音声(fmvoice)は英語専用で、Apple のツールを名乗らないと使えないため対象外とする。
        let voices = reply.lock.withLock { reply.voices }.filter { !$0.assetKey.contains(":fmvoice:") }
        if voices.isEmpty { reset() }  // 声が無かったときの接続は使い回さず、次は最初から調べ直す。
        return voices
    }

    func voices() throws -> [VoiceInfo] {
        try list.all(fetchVoices).map {
            VoiceInfo(id: $0.assetKey, name: $0.name ?? $0.assetKey, language: $0.language, version: $0.version,
                      isDefault: $0.language == Engine.defaultLanguage && $0.name?.lowercased() == Engine.defaultVoice)
        }.sorted { ($0.language, $0.name, $0.version) < ($1.language, $1.name, $1.version) }
    }

    /// 名前か ID で音声を選ぶ。見つからないときに別の声で代用することはない。
    func resolveVoice(name: String?, language: String?) throws -> SynthesisVoice {
        let wanted = name ?? Engine.defaultVoice
        let voice = try list.find(fetchVoices) { all in
            if let exact = all.first(where: { $0.assetKey == wanted }) { return exact }
            let named = all.filter { $0.name?.caseInsensitiveCompare(wanted) == .orderedSame && (language == nil || $0.language == language) }
            let preferred = named.filter { $0.language == Engine.defaultLanguage }
            return (preferred.isEmpty ? named : preferred).max { $0.version < $1.version }
        }
        guard let voice else {
            throw EngineError(.voiceNotFound, "導入済みの Siri 音声に「\(wanted)」\(language.map { "(\($0))" } ?? "")がありません。システム設定の Siri で音声を導入してください")
        }
        return voice
    }

    /// 1 塊を合成し、届いた順に `emit` を呼び出し元のスレッドで呼ぶ。戻り値は出力したサンプル数。
    func synthesize(_ text: String, voice: SynthesisVoice, rate: Double, cancel: CancelToken, emit: ([Int16]) throws -> Void) throws -> Int {
        while turn.wait(timeout: .now() + 0.1) != .success { try cancel.check() }
        let release = Once { [turn] in turn.signal() }
        defer { release.run() }
        try cancel.check()

        let session = try connect(), stream = ChunkStream()
        let request = SynthesisRequest(text: text, voice: voice)
        // デーモンは同じ要求にキャッシュ済みの非可逆圧縮音声を返す。聴感に影響しない範囲で速度をずらし、毎回 PCM を得る。
        request.synthesisContext.rate = Float(rate * (1 + Double.random(in: -0.0005...0.0005)))
        request.synthesisContext.didGenerateAudio = { stream.add($0) }
        if request.responds(to: NSSelectorFromString("setDidReportInstrument:")) {
            let callback: @convention(block) (NSObject) -> Void = { object in
                func read(_ key: String) -> String? {
                    guard object.responds(to: NSSelectorFromString(key)), let v = object.value(forKey: key) else { return nil }
                    return "\(v)"
                }
                stream.report(voice: read("voice"), fallback: read("neuralFallback"))
            }
            request.setValue(callback, forKey: "didReportInstrument")
        }
        session.synthesize(request: request) { stream.finish($0); release.run() }

        var total = 0, lastProgress = Date()
        do {
            while true {
                try cancel.check()
                switch try stream.next(timeout: 0.1) {
                case .samples(let s): total += s.count; lastProgress = Date(); try emit(s)
                case .waiting:
                    if Date().timeIntervalSince(lastProgress) > 30 {
                        throw EngineError(.synthesisFailed, "Siri の音声サービスが 30 秒間応答しませんでした")
                    }
                case .end:
                    if total > 0 { try verify(stream.waitForReport(), voice) }
                    return total
                }
            }
        } catch {
            session.cancel(request: request)
            // 中止の完了を待たずに次の要求を出すと混線しうる。応答がなければ接続を作り直す。
            if !stream.waitUntilFinished(timeout: 2) { reset() }
            if (error as? EngineError)?.code == .synthesisFailed { reset() }
            throw error
        }
    }

    /// 別の声や簡易版で合成された音声を、成功として返さない。
    private func verify(_ report: (voice: String?, fallback: String?), _ voice: SynthesisVoice) throws {
        guard let used = report.voice else { throw EngineError(.voiceSubstituted, "実際に使われた音声を確認できませんでした") }
        let fields = used.components(separatedBy: ", ")
        let expected = ["language: \(voice.language)", "name: \(voice.name ?? "")", "version: \(voice.version)"]
        guard expected.allSatisfy(fields.contains), report.fallback == "0" else {
            throw EngineError(.voiceSubstituted, "指定と違う音声で合成されました(要求: \(voice.assetKey)、実際: \(used))")
        }
    }
}

@_silgen_name("bootstrap_look_up") private func bootstrapLookUp(_ bootstrap: mach_port_t, _ name: UnsafePointer<CChar>, _ service: UnsafeMutablePointer<mach_port_t>) -> kern_return_t

/// sirittsd は、ユーザーが画面にログインすると登録される。登録前に声の一覧を頼むと、エラーではなく空の一覧が返り、
/// 声が入っていない場合と区別できないため、先に調べる。
private func daemonIsRegistered() -> Bool {
    var port = mach_port_t(MACH_PORT_NULL)
    guard bootstrapLookUp(bootstrap_port, "com.apple.sirittsd", &port) == KERN_SUCCESS else { return false }
    mach_port_deallocate(mach_task_self_, port)
    return true
}

/// 複数の経路から呼ばれても 1 回だけ実行する。
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var action: (() -> Void)?
    init(_ action: @escaping () -> Void) { self.action = action }
    func run() { lock.withLock { let a = action; action = nil; return a }?() }
}

/// デーモンの通知スレッドから、合成を待つスレッドへ音声を渡す。
private final class ChunkStream: @unchecked Sendable {
    enum Item { case samples([Int16]), waiting, end }
    private let cond = NSCondition()
    private var queue: [[Int16]] = [], partial = Data()
    private var compressed = Data(), packets: [AudioStreamPacketDescription] = [], compressedFormat: AudioStreamBasicDescription?
    private var finished = false, failure: Error?, reported = false
    private var voice: String?, fallback: String?

    func add(_ chunk: AudioData) {
        let data = chunk.audioData, f = chunk.asbd, descriptions = chunk.packetDescriptions
        guard !data.isEmpty else { return }
        cond.lock(); defer { cond.signal(); cond.unlock() }
        let native = f.mFormatID == kAudioFormatLinearPCM && f.mSampleRate == Double(Engine.sampleRate) && f.mChannelsPerFrame == 1
            && f.mBitsPerChannel == 16 && f.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0 && f.mFormatFlags & kAudioFormatFlagIsBigEndian == 0
        if native, compressedFormat == nil {
            partial.append(data)
            let n = partial.count / 2
            var out = [Int16](repeating: 0, count: n)
            _ = out.withUnsafeMutableBytes { partial.copyBytes(to: $0, from: partial.startIndex..<(partial.startIndex + n * 2)) }
            partial = Data(partial.suffix(partial.count - n * 2))
            if n > 0 { queue.append(out) }
        } else if f.mFormatID == kAudioFormatOpus, f.mSampleRate == Double(Engine.sampleRate), f.mChannelsPerFrame == 1 {
            let size = MemoryLayout<AudioStreamPacketDescription>.stride
            for i in 0..<(descriptions.count / size) {
                var d = AudioStreamPacketDescription()
                let start = descriptions.startIndex + i * size
                _ = withUnsafeMutableBytes(of: &d) { descriptions.copyBytes(to: $0, from: start..<(start + size)) }
                guard d.mStartOffset >= 0, Int(d.mStartOffset) + Int(d.mDataByteSize) <= data.count else {
                    failure = EngineError(.synthesisFailed, "圧縮音声のデータが壊れています"); return
                }
                d.mStartOffset += Int64(compressed.count)
                packets.append(d)
            }
            compressedFormat = f
            compressed.append(data)
        } else {
            failure = EngineError(.synthesisFailed, "未対応の音声形式が返りました(形式 \(f.mFormatID)、\(f.mSampleRate) Hz)")
        }
    }
    func report(voice: String?, fallback: String?) {
        cond.lock(); self.voice = voice; self.fallback = fallback; reported = true; cond.broadcast(); cond.unlock()
    }
    func finish(_ error: Error?) {
        cond.lock(); defer { cond.broadcast(); cond.unlock() }
        if let error, failure == nil { failure = EngineError(.synthesisFailed, "Siri の音声合成に失敗しました: \(error.localizedDescription)") }
        if failure == nil, let f = compressedFormat {
            do { queue.append(try decodeOpus(compressed, packets, f)) } catch { failure = error }
        }
        finished = true
    }
    func next(timeout: TimeInterval) throws -> Item {
        cond.lock(); defer { cond.unlock() }
        if queue.isEmpty, !finished, failure == nil { cond.wait(until: Date() + timeout) }
        if let failure { throw failure }
        if !queue.isEmpty { return .samples(queue.removeFirst()) }
        return finished ? .end : .waiting
    }
    func waitForReport() -> (voice: String?, fallback: String?) {
        cond.lock(); defer { cond.unlock() }
        let limit = Date() + 2
        while !reported, cond.wait(until: limit) {}
        return (voice, fallback)
    }
    func waitUntilFinished(timeout: TimeInterval) -> Bool {
        cond.lock(); defer { cond.unlock() }
        let limit = Date() + timeout
        while !finished, cond.wait(until: limit) {}
        return finished
    }
}

private func decodeOpus(_ data: Data, _ packets: [AudioStreamPacketDescription], _ description: AudioStreamBasicDescription) throws -> [Int16] {
    var asbd = description
    guard let largest = packets.map({ Int($0.mDataByteSize) }).max(), let format = AVAudioFormat(streamDescription: &asbd),
          let pcm = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: asbd.mSampleRate, channels: 1, interleaved: true),
          let converter = AVAudioConverter(from: format, to: pcm),
          let out = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(packets.count * 5760 + 48_000))
    else { throw EngineError(.synthesisFailed, "圧縮音声を復号できません") }
    let input = AVAudioCompressedBuffer(format: format, packetCapacity: AVAudioPacketCount(packets.count), maximumPacketSize: largest)
    var offset = 0
    data.withUnsafeBytes { src in
        for (i, p) in packets.enumerated() {
            memcpy(input.data + offset, src.baseAddress! + Int(p.mStartOffset), Int(p.mDataByteSize))
            input.packetDescriptions![i] = .init(mStartOffset: Int64(offset), mVariableFramesInPacket: p.mVariableFramesInPacket, mDataByteSize: p.mDataByteSize)
            offset += Int(p.mDataByteSize)
        }
    }
    input.byteLength = UInt32(offset)
    input.packetCount = AVAudioPacketCount(packets.count)
    var sent = false, error: NSError?
    let status = converter.convert(to: out, error: &error) { _, state in
        if sent { state.pointee = .endOfStream; return nil }
        sent = true; state.pointee = .haveData; return input
    }
    guard status != .error, out.frameLength > 0, let samples = out.int16ChannelData else { throw EngineError(.synthesisFailed, "圧縮音声を復号できません") }
    return Array(UnsafeBufferPointer(start: samples[0], count: Int(out.frameLength)))
}
