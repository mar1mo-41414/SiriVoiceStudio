import Foundation

/// 辞書の適用 → 分割 → 合成 → 後処理 → 出力、の流れをまとめる。
public final class Synthesizer: @unchecked Sendable {
    /// Siri が文と文の間に置く無音の実測値(速度 1.0)。分割してつなぐときに補う。
    static let sentencePause = 0.28
    static let clausePause = 0.15

    private let backend = SiriBackend()
    public let dictionaries: DictionaryStore
    public init(dictionaries: DictionaryStore) { self.dictionaries = dictionaries }

    public func voices() throws -> [VoiceInfo] { try backend.voices() }

    /// 時間のかかる処理を始める前に、要求の誤りだけを調べる。
    public func validate(_ request: SpeechRequest) throws {
        _ = try request.resolvedSegments()
        _ = try dictionaries.converter(ids: request.dictionaries)
        _ = try backend.resolveVoice(name: request.voice, language: request.language)
    }

    @discardableResult
    public func render(_ request: SpeechRequest, to sink: PCMSink, cancel: CancelToken) throws -> SynthesisSummary {
        let segments = try request.resolvedSegments()
        let converter = try dictionaries.converter(ids: request.dictionaries)
        let voice = try backend.resolveVoice(name: request.voice, language: request.language)
        var summary = SynthesisSummary(voice: voice.assetKey), written = 0, spoken = false

        func silence(_ seconds: Double) throws {
            var left = Int((seconds * Double(Engine.sampleRate)).rounded())
            while left > 0 {
                try cancel.check()
                let n = min(left, Engine.sampleRate)
                try sink.write([Int16](repeating: 0, count: n)); written += n; left -= n
            }
        }

        // 直前の区間のあとに、まだ出力していない「自然な間」。次の区間が無ければ捨てる。
        var pendingPause = 0.0
        for segment in segments {
            let own = segment.settings, base = request.settings
            let rate = own.rate ?? base.rate ?? 1, pitch = own.pitch ?? base.pitch ?? 1, volume = own.volume ?? base.volume ?? 1
            let pre = own.preSilence ?? base.preSilence, post = own.postSilence ?? base.postSilence
            let converted = try converter.convert(segment.text, readings: segment.readings)
            // 無音の長さが明示されていれば、自然な間は足さない。
            try silence(pre ?? pendingPause)
            pendingPause = 0

            let chunks = TextSplitter.split(converted)
            var gap = 0.0
            for chunk in chunks {
                try cancel.check()
                try sink.waitForCapacity(cancel)
                var buffered: [Int16] = [], started = false
                let count = try backend.synthesize(chunk.text, voice: voice, rate: rate, cancel: cancel) { part in
                    if !started { started = true; try silence(gap) }
                    if pitch != 1 { buffered += part; return }  // 音程の変更は塊全体に対して行う
                    var out = part
                    summary.clippedSamples += AudioProcessing.applyGain(volume, to: &out)
                    try sink.write(out); written += out.count
                }
                if count == 0 {
                    // 「……」のような記号だけの文は、Siri も何も読まない。
                    if chunk.text.contains(where: { $0.isLetter || $0.isNumber }) {
                        throw EngineError(.synthesisFailed, "音声が返りませんでした: \(chunk.text.prefix(30))")
                    }
                    continue
                }
                if pitch != 1 {
                    var out = try AudioProcessing.shiftPitch(buffered, ratio: pitch)
                    summary.clippedSamples += AudioProcessing.applyGain(volume, to: &out)
                    try sink.write(out); written += out.count
                }
                spoken = true
                switch chunk.boundary {
                case .sentence: gap = Self.sentencePause / rate
                case .clause: gap = Self.clausePause / rate
                case .none: gap = 0
                }
            }
            if let post { try silence(post) } else { pendingPause = gap }
        }
        guard spoken else { throw EngineError(.nothingToSpeak, "読み上げられる文字がありません") }
        summary.duration = Double(written) / Double(Engine.sampleRate)
        return summary
    }
}
