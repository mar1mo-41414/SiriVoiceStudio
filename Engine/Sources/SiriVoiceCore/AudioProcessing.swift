import AVFoundation

/// Siri のエンジンは音程と音量の指定を無視するため、合成後の音声を加工して実現する。
enum AudioProcessing {
    /// 音量を掛ける。戻り値は上限を超えたサンプル数。
    static func applyGain(_ gain: Double, to samples: inout [Int16]) -> Int {
        guard gain != 1 else { return 0 }
        var clipped = 0
        for i in samples.indices {
            let v = (Double(samples[i]) * gain).rounded()
            if v > 32767 { samples[i] = 32767; clipped += 1 } else if v < -32768 { samples[i] = -32768; clipped += 1 } else { samples[i] = Int16(v) }
        }
        return clipped
    }

    /// 長さを変えずに音程だけを変える(ratio 2.0 = 1 オクターブ上)。出力の長さは入力と同じ。
    static func shiftPitch(_ samples: [Int16], ratio: Double) throws -> [Int16] {
        guard ratio != 1, !samples.isEmpty else { return samples }
        let failure = EngineError(.synthesisFailed, "音程の変更に失敗しました")
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(Engine.sampleRate), channels: 1),
              let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { throw failure }
        input.frameLength = AVAudioFrameCount(samples.count)
        for i in samples.indices { input.floatChannelData![0][i] = Float(samples[i]) / 32768 }

        let engine = AVAudioEngine(), player = AVAudioPlayerNode(), effect = AVAudioUnitTimePitch()
        effect.pitch = Float(1200 * log2(ratio))
        engine.attach(player); engine.attach(effect)
        engine.connect(player, to: effect, format: format)
        engine.connect(effect, to: engine.mainMixerNode, format: format)
        let block: AVAudioFrameCount = 4096
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: block)
        try engine.start()
        defer { player.stop(); engine.stop() }
        player.scheduleBuffer(input, completionHandler: nil)
        player.play()

        // 加工には処理遅延があるので、その分を先頭から捨てて元の位置に合わせる。
        var skip = Int((effect.auAudioUnit.latency * format.sampleRate).rounded())
        guard let out = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: block) else { throw failure }
        var result: [Float] = []
        result.reserveCapacity(samples.count)
        while result.count < samples.count {
            guard try engine.renderOffline(block, to: out) == .success, out.frameLength > 0 else { throw failure }
            for i in 0..<Int(out.frameLength) where result.count < samples.count {
                if skip > 0 { skip -= 1; continue }
                result.append(out.floatChannelData![0][i] * 32768)
            }
        }
        // 加工すると音量が最大 3 割ほど下がるので、元の音量に合わせる。音が割れない範囲にとどめる。
        let before = samples.reduce(0.0) { $0 + Double($1) * Double($1) }, after = result.reduce(0.0) { $0 + Double($1) * Double($1) }
        let peak = result.reduce(Float(0)) { max($0, abs($1)) }
        let gain = after > 0 ? min(Float((before / after).squareRoot()), max(1, 32767 / max(peak, 1))) : 1
        return result.map { Int16(max(-32768, min(32767, ($0 * gain).rounded()))) }
    }
}

/// 音声の出力先。
public protocol PCMSink: AnyObject {
    /// 次の塊を合成する前に呼ばれる。再生が追いつくまで待つために使う。
    func waitForCapacity(_ cancel: CancelToken) throws
    func write(_ samples: [Int16]) throws
}
public extension PCMSink { func waitForCapacity(_ cancel: CancelToken) throws {} }

/// 少しずつ書き出す WAV。完成するまで本来のファイル名には置かない。
public final class WAVFileSink: PCMSink {
    private let destination: URL, temporary: URL, handle: FileHandle
    private var bytes = 0, done = false

    public init(url: URL) throws {
        destination = url
        temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).partial")
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            throw EngineError(.outputFailed, "出力先がフォルダです: \(url.path)")
        }
        guard FileManager.default.createFile(atPath: temporary.path, contents: Self.header(dataBytes: 0)),
              let h = FileHandle(forWritingAtPath: temporary.path) else {
            throw EngineError(.outputFailed, "ファイルを作成できません: \(url.path)")
        }
        handle = h
        try handle.seekToEnd()
    }
    deinit { if !done { try? handle.close(); try? FileManager.default.removeItem(at: temporary) } }

    public func write(_ samples: [Int16]) throws {
        guard bytes + samples.count * 2 <= Int(UInt32.max) - 36 else { throw EngineError(.outputFailed, "WAV の上限(約 4GB)を超えました") }
        do { try handle.write(contentsOf: littleEndianData(samples)) } catch { throw EngineError(.outputFailed, "書き込みに失敗しました: \(error.localizedDescription)") }
        bytes += samples.count * 2
    }
    public func finish() throws {
        do {
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: Self.header(dataBytes: bytes))
            try handle.close()
        } catch { throw EngineError(.outputFailed, "書き込みに失敗しました: \(error.localizedDescription)") }
        guard rename(temporary.path, destination.path) == 0 else { throw EngineError(.outputFailed, "ファイルを保存できません: \(destination.path)") }
        done = true
    }

    static func header(dataBytes: Int) -> Data {
        var d = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        d += Data("RIFF".utf8); u32(36 + dataBytes); d += Data("WAVEfmt ".utf8); u32(16); u16(1); u16(1)
        u32(Engine.sampleRate); u32(Engine.sampleRate * 2); u16(2); u16(16); d += Data("data".utf8); u32(dataBytes)
        return d
    }
}

/// 生の PCM を任意の書き込み先へ流す。
public final class PCMStreamSink: PCMSink {
    private let output: (Data) throws -> Void
    public init(_ output: @escaping (Data) throws -> Void) { self.output = output }
    public func write(_ samples: [Int16]) throws { try output(littleEndianData(samples)) }
}

/// 再生しながら保存するときなど、複数の出力先へ同じ音声を渡す。
public final class TeeSink: PCMSink {
    private let sinks: [PCMSink]
    public init(_ sinks: [PCMSink]) { self.sinks = sinks }
    public func waitForCapacity(_ cancel: CancelToken) throws { for s in sinks { try s.waitForCapacity(cancel) } }
    public func write(_ samples: [Int16]) throws { for s in sinks { try s.write(samples) } }
}

func littleEndianData(_ samples: [Int16]) -> Data { samples.withUnsafeBytes { Data($0) } }  // Apple シリコンはリトルエンディアン
