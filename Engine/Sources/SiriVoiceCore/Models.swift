import Foundation

public enum Engine {
    public static let version = "0.2.0"
    public static let sampleRate = 48_000
    public static let defaultVoice = "sakura"
    public static let defaultLanguage = "ja-JP"
}

/// 利用者に見せるエラー。`code` は API の利用側が判別に使う固定の文字列。
public struct EngineError: Error, LocalizedError, Equatable {
    public enum Code: String, Sendable {
        case invalidRequest = "invalid_request"
        case voiceNotFound = "voice_not_found"
        case engineUnavailable = "engine_unavailable"
        case synthesisFailed = "synthesis_failed"
        case voiceSubstituted = "voice_substituted"
        case nothingToSpeak = "nothing_to_speak"
        case cancelled
        case dictionaryInvalid = "dictionary_invalid"
        case dictionaryNotFound = "dictionary_not_found"
        case notPlaying = "not_playing"
        case outputFailed = "output_failed"
    }
    public let code: Code
    public let message: String
    public init(_ code: Code, _ message: String) { self.code = code; self.message = message }
    public var errorDescription: String? { message }
}

public final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    private let probe: (() -> Bool)?
    /// `probe` は接続の切断など、外部の中止条件を調べる処理。
    public init(probe: (() -> Bool)? = nil) { self.probe = probe }
    public func cancel() { lock.withLock { flag = true } }
    public var isCancelled: Bool {
        if lock.withLock({ flag }) { return true }
        if probe?() == true { cancel(); return true }
        return false
    }
    public func check() throws { if isCancelled { throw EngineError(.cancelled, "中止されました") } }
}

struct AnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// 綴りの誤った項目が黙って無視されるのを防ぐ。
func rejectUnknownKeys<K: CodingKey & CaseIterable>(_ decoder: Decoder, _ keys: K.Type) throws {
    let known = Set(K.allCases.map(\.stringValue))
    let unknown = try decoder.container(keyedBy: AnyKey.self).allKeys.map(\.stringValue).filter { !known.contains($0) }
    guard unknown.isEmpty else {
        throw EngineError(.invalidRequest, "不明な項目があります: \(unknown.sorted().joined(separator: ", "))")
    }
}

/// 省略した項目(nil)は、要求全体の設定、それも無ければ標準値になる。
public struct SpeechSettings: Codable, Equatable, Sendable {
    public var rate: Double?
    public var pitch: Double?
    public var volume: Double?
    public var preSilence: Double?
    public var postSilence: Double?
    enum CodingKeys: String, CodingKey, CaseIterable { case rate, pitch, volume, preSilence, postSilence }

    public init(rate: Double? = nil, pitch: Double? = nil, volume: Double? = nil, preSilence: Double? = nil, postSilence: Double? = nil) {
        self.rate = rate; self.pitch = pitch; self.volume = volume; self.preSilence = preSilence; self.postSilence = postSilence
    }
    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(decoder, CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rate = try c.decodeIfPresent(Double.self, forKey: .rate)
        pitch = try c.decodeIfPresent(Double.self, forKey: .pitch)
        volume = try c.decodeIfPresent(Double.self, forKey: .volume)
        preSilence = try c.decodeIfPresent(Double.self, forKey: .preSilence)
        postSilence = try c.decodeIfPresent(Double.self, forKey: .postSilence)
    }

    public static let limits: [(name: String, range: ClosedRange<Double>, path: KeyPath<SpeechSettings, Double?>)] = [
        ("rate", 0.25...4, \.rate), ("pitch", 0.5...2, \.pitch), ("volume", 0...4, \.volume),
        ("preSilence", 0...60, \.preSilence), ("postSilence", 0...60, \.postSilence),
    ]
    func validate() throws {
        for (name, range, path) in Self.limits {
            if let v = self[keyPath: path], !range.contains(v) {
                throw EngineError(.invalidRequest, "\(name) は \(range.lowerBound)〜\(range.upperBound) で指定してください: \(v)")
            }
        }
    }
}

public struct SpeechSegment: Codable, Equatable, Sendable {
    public var text: String
    public var settings: SpeechSettings
    enum CodingKeys: String, CodingKey, CaseIterable { case text, settings }
    public init(text: String, settings: SpeechSettings = .init()) { self.text = text; self.settings = settings }
    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(decoder, CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        settings = try c.decodeIfPresent(SpeechSettings.self, forKey: .settings) ?? .init()
    }
}

public struct SpeechRequest: Codable, Equatable, Sendable {
    public enum Format: String, Codable, Sendable { case wav, pcm }
    public var text: String?
    public var segments: [SpeechSegment]?
    public var voice: String?
    public var language: String?
    public var settings: SpeechSettings
    /// nil = 有効な辞書すべて、[] = 辞書なし、それ以外 = 指定した ID だけ。
    public var dictionaries: [String]?
    public var format: Format
    enum CodingKeys: String, CodingKey, CaseIterable { case text, segments, voice, language, settings, dictionaries, format }

    public init(text: String? = nil, segments: [SpeechSegment]? = nil, voice: String? = nil, language: String? = nil,
                settings: SpeechSettings = .init(), dictionaries: [String]? = nil, format: Format = .wav) {
        self.text = text; self.segments = segments; self.voice = voice; self.language = language
        self.settings = settings; self.dictionaries = dictionaries; self.format = format
    }
    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(decoder, CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        segments = try c.decodeIfPresent([SpeechSegment].self, forKey: .segments)
        voice = try c.decodeIfPresent(String.self, forKey: .voice)
        language = try c.decodeIfPresent(String.self, forKey: .language)
        settings = try c.decodeIfPresent(SpeechSettings.self, forKey: .settings) ?? .init()
        dictionaries = try c.decodeIfPresent([String].self, forKey: .dictionaries)
        format = try c.decodeIfPresent(Format.self, forKey: .format) ?? .wav
    }

    /// 検証済みの区間の並び。
    func resolvedSegments() throws -> [SpeechSegment] {
        try settings.validate()
        let list: [SpeechSegment]
        switch (text, segments) {
        case (let t?, nil): list = [SpeechSegment(text: t)]
        case (nil, let s?): list = s
        default: throw EngineError(.invalidRequest, "text と segments のどちらか一方を指定してください")
        }
        for s in list { try s.settings.validate() }
        guard list.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw EngineError(.nothingToSpeak, "テキストが空です")
        }
        return list
    }
}

public struct VoiceInfo: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let language: String
    public let version: Int
    public let isDefault: Bool
}

public struct SynthesisSummary: Codable, Sendable {
    public var voice: String
    public var duration: Double = 0
    public var sampleRate = Engine.sampleRate
    /// 音量を上げた結果、上限を超えて歪んだサンプル数。
    public var clippedSamples = 0
}

public func decodeJSON<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
    do { return try JSONDecoder().decode(type, from: data) } catch let e as EngineError { throw e } catch let e as DecodingError {
        let detail: String
        func path(_ c: DecodingError.Context) -> String {
            let p = c.codingPath.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".")
            return p.isEmpty ? "最上位" : p
        }
        switch e {
        case .typeMismatch(_, let c): detail = "\(path(c)) の型が違います"
        case .valueNotFound(_, let c): detail = "\(path(c)) の値がありません"
        case .keyNotFound(let k, let c): detail = "\(path(c)) に \(k.stringValue) がありません"
        case .dataCorrupted(let c): detail = c.codingPath.isEmpty ? "JSON の書式が正しくありません" : "\(path(c)) の値が不正です"
        @unknown default: detail = "JSON を読めません"
        }
        throw EngineError(.invalidRequest, detail)
    }
}

public func encodeJSON<T: Encodable>(_ value: T, pretty: Bool = false) throws -> Data {
    let e = JSONEncoder()
    e.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
    return try e.encode(value)
}
