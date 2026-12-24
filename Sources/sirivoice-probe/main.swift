// Phase 1 検証プログラム: SiriTTSService(非公開)で Siri 音声を合成し、再生・WAV 保存する。
// 実際に使われた音声をデーモンの報告で確認し、別の声への置き換えは失敗として扱う。
import AVFoundation
import Foundation
@preconcurrency import SiriTTSService

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("エラー: \(message)\n".utf8))
    exit(1)
}

let usage = """
使い方:
  sirivoice-probe voices
  sirivoice-probe say [-v 音声名] [-l ja-JP] [--rate 1.0] [--pitch 1.0] [--volume 1.0]
                      [--prosody pitch|range|duration|energy|tilt=数値] [-o 出力.wav] [--play] [--] テキスト
テキスト省略時は標準入力から読む。-o も --play も無い場合は再生する。
"""

final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var _pcm = Data(), _format: AudioStreamBasicDescription?, _problem: String?
    private var _packets: [AudioStreamPacketDescription] = []
    private var _error: Error?, _reports: [String: String] = [:], _chunks = 0, _firstAudio: Date?
    func add(_ chunk: AudioData) {
        lock.withLock {
            let data = chunk.audioData, f = chunk.asbd
            if data.isEmpty { return }
            if _firstAudio == nil { _firstAudio = Date() }
            _chunks += 1
            if let old = _format, old.mFormatID != f.mFormatID || old.mSampleRate != f.mSampleRate
                || old.mFormatFlags != f.mFormatFlags || old.mBytesPerFrame != f.mBytesPerFrame {
                _problem = "合成途中で音声形式が変わりました"
            }
            _format = f
            if f.mFormatID != kAudioFormatLinearPCM {
                // 圧縮形式ではパケットの位置をバッファ全体での位置に直して蓄積する。
                let size = MemoryLayout<AudioStreamPacketDescription>.stride, raw = chunk.packetDescriptions
                if raw.isEmpty || raw.count % size != 0 { _problem = "圧縮音声のパケット情報が不正です" }
                for i in 0..<(raw.count / size) {
                    var d = AudioStreamPacketDescription()
                    _ = withUnsafeMutableBytes(of: &d) { raw.copyBytes(to: $0, from: (raw.startIndex + i * size)..<(raw.startIndex + (i + 1) * size)) }
                    if d.mStartOffset < 0 || Int(d.mStartOffset) + Int(d.mDataByteSize) > data.count { _problem = "圧縮音声のパケット範囲が不正です"; break }
                    d.mStartOffset += Int64(_pcm.count)
                    _packets.append(d)
                }
            }
            _pcm.append(data)
        }
    }
    func report(_ values: [String: String]) { lock.withLock { _reports.merge(values) { $1 } } }
    func setError(_ e: Error?) { lock.withLock { _error = e } }
    var packets: [AudioStreamPacketDescription] { lock.withLock { _packets } }
    var snapshot: (pcm: Data, format: AudioStreamBasicDescription?, problem: String?, error: Error?,
                   reports: [String: String], chunks: Int, first: Date?) {
        lock.withLock { (_pcm, _format, _problem, _error, _reports, _chunks, _firstAudio) }
    }
}

func installedVoices(_ session: DaemonSession) -> [SynthesisVoice] {
    final class Reply: @unchecked Sendable { var voices: [SynthesisVoice] = [] }
    let reply = Reply(), done = DispatchSemaphore(value: 0)
    session.downloadedVoices(matching: nil) { reply.voices = $0; done.signal() }
    guard done.wait(timeout: .now() + 15) == .success else { fail("音声一覧の取得がタイムアウトしました") }
    return reply.voices.sorted { $0.assetKey < $1.assetKey }
}

var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first, ["voices", "say"].contains(command) else { print(usage); exit(2) }
args.removeFirst()

let session = DaemonSession()
guard session.invokeDaemon() else { fail("sirittsd に接続できません") }
let voices = installedVoices(session)

if command == "voices" {
    for v in voices { print("\(v.language)\t\(v.name ?? "-")\tv\(v.version)\t\(v.assetKey)") }
    exit(0)
}

var name = "sakura", language = "ja-JP", output: String?, play = false, words: [String] = []
var prosody: [String: Float] = [:]
let prosodyKeys = ["pitch": "neuralSentencePitch", "range": "neuralSentencePitchRange", "duration": "neuralSentenceDuration",
                   "energy": "neuralSentenceEnergy", "tilt": "neuralSentenceTilt"]
var rate: Float = 1, pitch: Float = 1, volume: Float = 1
func next(_ option: String) -> String {
    guard !args.isEmpty else { fail("\(option) に値がありません") }
    return args.removeFirst()
}
func number(_ option: String) -> Float {
    let s = next(option)
    guard let v = Float(s), v.isFinite, v >= 0 else { fail("\(option) の値が不正です: \(s)") }
    return v
}
while !args.isEmpty {
    let a = args.removeFirst()
    switch a {
    case "-v": name = next(a)
    case "-l": language = next(a)
    case "-o": output = next(a)
    case "--rate": rate = number(a)
    case "--pitch": pitch = number(a)
    case "--volume": volume = number(a)
    case "--prosody":
        let parts = next(a).split(separator: "=").map(String.init)
        guard parts.count == 2, let key = prosodyKeys[parts[0]], let v = Float(parts[1]), v.isFinite else { fail("--prosody の値が不正です") }
        prosody[key] = v
    case "--play": play = true
    case "--": words += args; args = []
    default:
        if a.hasPrefix("-") { fail("不明なオプション: \(a)\n\(usage)") }
        words.append(a)
    }
}
var text = words.joined(separator: " ")
if text.isEmpty { text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) }
text = text.trimmingCharacters(in: .whitespacesAndNewlines)
guard !text.isEmpty else { fail("テキストが空です") }

let matches = voices.filter {
    $0.language == language && $0.name?.caseInsensitiveCompare(name) == .orderedSame && !$0.assetKey.contains(":fmvoice:")
}
guard let voice = matches.max(by: { $0.version < $1.version }) else {
    fail("導入済みの Siri 音声に \(language) / \(name) がありません(voices で確認してください)")
}

let box = Box(), finished = DispatchSemaphore(value: 0)
let request = SynthesisRequest(text: text, voice: voice)
request.synthesisContext.rate = rate
request.synthesisContext.pitch = pitch
request.synthesisContext.volume = volume
if !prosody.isEmpty {
    guard request.synthesisContext.responds(to: NSSelectorFromString("prosodyProperties")),
          let object = request.synthesisContext.value(forKey: "prosodyProperties") as? NSObject else { fail("この macOS では prosody を指定できません") }
    for (key, v) in prosody {
        guard object.responds(to: NSSelectorFromString("set" + key.prefix(1).uppercased() + key.dropFirst() + ":")) else { fail("\(key) は未対応です") }
        object.setValue(v, forKey: key)
    }
}
request.synthesisContext.didGenerateAudio = { box.add($0) }
// 実際に使われた音声の報告を受け取る(Objective-C 側にだけ見えるプロパティ)。
if request.responds(to: NSSelectorFromString("setDidReportInstrument:")) {
    let callback: @convention(block) (NSObject) -> Void = { object in
        var values: [String: String] = [:]
        var type: AnyClass? = Swift.type(of: object)
        while let c = type, c != NSObject.self {
            var n: UInt32 = 0
            if let list = class_copyPropertyList(c, &n) {
                for i in 0..<Int(n) {
                    let key = String(cString: property_getName(list[i]))
                    if object.responds(to: NSSelectorFromString(key)), let v = object.value(forKey: key) { values[key] = "\(v)" }
                }
                free(list)
            }
            type = class_getSuperclass(c)
        }
        box.report(values)
    }
    request.setValue(callback, forKey: "didReportInstrument")
}
let started = Date()
session.synthesize(request: request) { box.setError($0); finished.signal() }
guard finished.wait(timeout: .now() + 300) == .success else {
    session.cancel(request: request)
    fail("合成がタイムアウトしました")
}
let elapsed = Date().timeIntervalSince(started)
Thread.sleep(forTimeInterval: 0.2)  // 完了通知の後に届く報告を待つ
let r = box.snapshot
if let e = r.error { fail("合成に失敗しました: \(e)") }
if let p = r.problem { fail(p) }
guard var asbd = r.format, !r.pcm.isEmpty else { fail("音声データが返りませんでした") }

func pcmBuffer() -> AVAudioPCMBuffer {
    guard let format = AVAudioFormat(streamDescription: &asbd) else { fail("未知の音声形式です") }
    if asbd.mFormatID == kAudioFormatLinearPCM {
        guard asbd.mBytesPerFrame > 0 else { fail("PCM の形式が不正です") }
        let frames = AVAudioFrameCount(r.pcm.count / Int(asbd.mBytesPerFrame))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { fail("音声バッファを作れません") }
        buffer.frameLength = frames
        r.pcm.withUnsafeBytes { src in
            let dst = buffer.mutableAudioBufferList.pointee.mBuffers
            memcpy(dst.mData!, src.baseAddress!, min(Int(dst.mDataByteSize), src.count))
        }
        return buffer
    }
    // 同じ文の再合成では、デーモンのキャッシュから Opus が返る。
    let packets = box.packets
    guard asbd.mFormatID == kAudioFormatOpus, let largest = packets.map({ Int($0.mDataByteSize) }).max(),
          let pcm = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: asbd.mSampleRate, channels: asbd.mChannelsPerFrame, interleaved: true),
          let converter = AVAudioConverter(from: format, to: pcm) else { fail("未対応の音声形式です: formatID=\(asbd.mFormatID)") }
    let input = AVAudioCompressedBuffer(format: format, packetCapacity: AVAudioPacketCount(packets.count), maximumPacketSize: largest)
    var offset = 0
    r.pcm.withUnsafeBytes { src in
        for (i, p) in packets.enumerated() {
            memcpy(input.data + offset, src.baseAddress! + Int(p.mStartOffset), Int(p.mDataByteSize))
            input.packetDescriptions![i] = .init(mStartOffset: Int64(offset), mVariableFramesInPacket: p.mVariableFramesInPacket, mDataByteSize: p.mDataByteSize)
            offset += Int(p.mDataByteSize)
        }
    }
    input.byteLength = UInt32(offset)
    input.packetCount = AVAudioPacketCount(packets.count)
    let perPacket = max(asbd.mFramesPerPacket, 5760)  // Opus の 1 パケットは最長 120ms
    guard let out = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(packets.count) * perPacket + 48000) else { fail("音声バッファを作れません") }
    var sent = false, error: NSError?
    let status = converter.convert(to: out, error: &error) { _, state in
        if sent { state.pointee = .endOfStream; return nil }
        sent = true; state.pointee = .haveData; return input
    }
    guard status != .error, out.frameLength > 0 else { fail("Opus の復号に失敗しました: \(String(describing: error))") }
    return out
}
let buffer = pcmBuffer()
let format = buffer.format
func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
let seconds = Double(buffer.frameLength) / format.sampleRate
log("要求した音声 : \(voice.assetKey)")
log("使われた音声 : \(r.reports["voice"] ?? "(報告なし)")")
log(String(format: "形式 : %.0f Hz / %d ch / %@", asbd.mSampleRate, asbd.mChannelsPerFrame, asbd.mFormatID == kAudioFormatLinearPCM ? "PCM" : "Opus(キャッシュ)"))
log(String(format: "長さ %.2f 秒 / 合成 %.2f 秒 / 最初の音声まで %.2f 秒 / %d チャンク", seconds, elapsed, r.first.map { $0.timeIntervalSince(started) } ?? -1, r.chunks))
if ProcessInfo.processInfo.environment["PROBE_DEBUG"] != nil {
    for (k, v) in r.reports.sorted(by: { $0.key < $1.key }) { log("  \(k) = \(v)") }
}
// 報告が無い、または要求と違う場合は成功扱いにしない。
guard let used = r.reports["voice"] else { fail("実際に使われた音声の報告がなく、確認できません") }
let usedFields = used.components(separatedBy: ", ")
for expected in ["language: \(voice.language)", "name: \(voice.name ?? "")", "type: neural", "version: \(voice.version)"]
where !usedFields.contains(expected) {
    fail("別の音声に置き換えられました: 要求=\(voice.assetKey) / 実際=\(used)")
}
if r.reports["neuralFallback"] != "0" { fail("ニューラル音声が簡易版に切り替えられました") }

func write(_ url: URL) throws {
    let file = try AVAudioFile(forWriting: url, settings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: asbd.mSampleRate,
        AVNumberOfChannelsKey: asbd.mChannelsPerFrame, AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
    ], commonFormat: format.commonFormat, interleaved: format.isInterleaved)
    try file.write(from: buffer)
}
do {
    if let output { try write(URL(fileURLWithPath: output)); log("保存 : \(output)") }
    if play || output == nil {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("sirivoice-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: temp) }
        try write(temp)
        let player = try AVAudioPlayer(contentsOf: temp)
        guard player.play() else { fail("再生を開始できません") }
        while player.isPlaying { Thread.sleep(forTimeInterval: 0.05) }
    }
} catch { fail("出力に失敗しました: \(error)") }
