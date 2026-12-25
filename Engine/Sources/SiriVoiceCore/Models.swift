import Foundation

public enum Engine {
    public static let version = "0.5.2"
    public static let sampleRate = 48_000
    public static let defaultVoice = "sakura"
    public static let defaultLanguage = "ja-JP"
    public static let noVoicesMessage = "Siri 音声が導入されていません。システム設定の Siri で声を選び、ダウンロードが終わるまで待ってください(インターネット接続が必要です)"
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
    /// 次の区間までの間隔。前後の無音とは別に足す。次の区間が無ければ使わない。
    public var gapAfter: Double?
    enum CodingKeys: String, CodingKey, CaseIterable { case rate, pitch, volume, preSilence, postSilence, gapAfter }

    public init(rate: Double? = nil, pitch: Double? = nil, volume: Double? = nil, preSilence: Double? = nil, postSilence: Double? = nil, gapAfter: Double? = nil) {
        self.rate = rate; self.pitch = pitch; self.volume = volume; self.preSilence = preSilence; self.postSilence = postSilence; self.gapAfter = gapAfter
    }
    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(decoder, CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rate = try c.decodeIfPresent(Double.self, forKey: .rate)
        pitch = try c.decodeIfPresent(Double.self, forKey: .pitch)
        volume = try c.decodeIfPresent(Double.self, forKey: .volume)
        preSilence = try c.decodeIfPresent(Double.self, forKey: .preSilence)
        postSilence = try c.decodeIfPresent(Double.self, forKey: .postSilence)
        gapAfter = try c.decodeIfPresent(Double.self, forKey: .gapAfter)
    }

    public static let limits: [(name: String, range: ClosedRange<Double>, path: KeyPath<SpeechSettings, Double?>)] = [
        ("rate", 0.25...4, \.rate), ("pitch", 0.5...2, \.pitch), ("volume", 0...4, \.volume),
        ("preSilence", 0...60, \.preSilence), ("postSilence", 0...60, \.postSilence),
        ("gapAfter", 0...60, \.gapAfter),
    ]
    func validate() throws {
        for (name, range, path) in Self.limits {
            if let v = self[keyPath: path], !range.contains(v) {
                throw EngineError(.invalidRequest, "\(name) は \(range.lowerBound)〜\(range.upperBound) で指定してください: \(v)")
            }
        }
    }
}

/// 文章の 1 か所だけに付ける読み。辞書より優先し、この結果が辞書で置き換わることはない。
public struct Reading: Codable, Equatable, Sendable {
    /// 元の文章での位置(UTF-16 単位)。
    public var location: Int
    public var length: Int
    /// 読み上げる文字列。元と同じ文字列なら「辞書を適用しない」、空なら「読まない」という意味になる。
    public var reading: String
    /// 指定した位置にあるはずの文字列。文章の編集で位置がずれたことに気づくための確認用。
    public var original: String?
    enum CodingKeys: String, CodingKey, CaseIterable { case location, length, reading, original }

    public init(location: Int, length: Int, reading: String, original: String? = nil) {
        self.location = location; self.length = length; self.reading = reading; self.original = original
    }
    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(decoder, CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        location = try c.decode(Int.self, forKey: .location)
        length = try c.decode(Int.self, forKey: .length)
        reading = try c.decode(String.self, forKey: .reading)
        original = try c.decodeIfPresent(String.self, forKey: .original)
    }

    /// 位置の順に並べて返す。範囲の誤りや重なりはエラーにする。
    static func validated(_ list: [Reading], in text: String) throws -> [Reading] {
        let source = text as NSString, sorted = list.sorted { $0.location < $1.location }
        var end = 0
        for r in sorted {
            guard r.location >= 0, r.length > 0, r.location <= source.length, r.length <= source.length - r.location else {
                throw EngineError(.invalidRequest, "読みの位置が文章の範囲外です(location \(r.location)、length \(r.length))")
            }
            let range = NSRange(location: r.location, length: r.length)
            guard r.location >= end else { throw EngineError(.invalidRequest, "読みの範囲が重なっています(location \(r.location))") }
            guard source.rangeOfComposedCharacterSequences(for: range) == range else {
                throw EngineError(.invalidRequest, "読みの範囲が文字の途中で切れています(location \(r.location))")
            }
            let actual = source.substring(with: range)
            if let expected = r.original, expected != actual {
                throw EngineError(.invalidRequest, "読みの位置がずれています(location \(r.location): 「\(expected)」のはずが「\(actual)」)")
            }
            end = NSMaxRange(range)
        }
        return sorted
    }
}

/// 区間の中の一部分だけに適用する設定。省略した項目は区間の設定に従う。
public struct SpeechRange: Codable, Equatable, Sendable {
    /// 元の文章での位置(UTF-16 単位)。
    public var location: Int
    public var length: Int
    public var settings: SpeechSettings
    enum CodingKeys: String, CodingKey, CaseIterable { case location, length, settings }
    public init(location: Int, length: Int, settings: SpeechSettings) { self.location = location; self.length = length; self.settings = settings }
    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(decoder, CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        location = try c.decode(Int.self, forKey: .location)
        length = try c.decode(Int.self, forKey: .length)
        settings = try c.decode(SpeechSettings.self, forKey: .settings)
    }
    static func validated(_ list: [SpeechRange], in text: String) throws -> [SpeechRange] {
        let length = (text as NSString).length, sorted = list.sorted { $0.location < $1.location }
        var end = 0
        for r in sorted {
            guard r.location >= 0, r.length > 0, r.location <= length, r.length <= length - r.location else {
                throw EngineError(.invalidRequest, "範囲の設定が文章の外を指しています(location \(r.location)、length \(r.length))")
            }
            guard r.location >= end else { throw EngineError(.invalidRequest, "範囲の設定が重なっています(location \(r.location))") }
            guard r.settings.gapAfter == nil else { throw EngineError(.invalidRequest, "gapAfter は区間の間隔なので、範囲には指定できません(location \(r.location))") }
            try r.settings.validate()
            end = r.location + r.length
        }
        return sorted
    }
}

public struct SpeechSegment: Codable, Equatable, Sendable {
    public var text: String
    public var settings: SpeechSettings
    public var readings: [Reading]
    public var ranges: [SpeechRange]
    /// 何も読まずに待つ秒数。指定した区間には、文章も設定も付けられない。
    public var wait: Double?
    public static let waitLimits = 0.0...600
    enum CodingKeys: String, CodingKey, CaseIterable { case text, settings, readings, ranges, wait }
    public init(text: String, settings: SpeechSettings = .init(), readings: [Reading] = [], ranges: [SpeechRange] = []) {
        self.text = text; self.settings = settings; self.readings = readings; self.ranges = ranges
    }
    public init(wait: Double) { self.init(text: ""); self.wait = wait }
    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(decoder, CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let wait = try c.decodeIfPresent(Double.self, forKey: .wait) {
            guard c.allKeys.count == 1 else { throw EngineError(.invalidRequest, "wait を指定した区間には、ほかの項目を指定できません") }
            self.init(wait: wait); return
        }
        self.init(text: try c.decode(String.self, forKey: .text), settings: try c.decodeIfPresent(SpeechSettings.self, forKey: .settings) ?? .init(),
                  readings: try c.decodeIfPresent([Reading].self, forKey: .readings) ?? [], ranges: try c.decodeIfPresent([SpeechRange].self, forKey: .ranges) ?? [])
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if let wait { try c.encode(wait, forKey: .wait); return }
        try c.encode(text, forKey: .text); try c.encode(settings, forKey: .settings)
        try c.encode(readings, forKey: .readings); try c.encode(ranges, forKey: .ranges)
    }
    func validate() throws {
        if let wait, !Self.waitLimits.contains(wait) {
            throw EngineError(.invalidRequest, "wait は \(Self.waitLimits.lowerBound)〜\(Self.waitLimits.upperBound) で指定してください: \(wait)")
        }
        try settings.validate(); _ = try Reading.validated(readings, in: text); _ = try SpeechRange.validated(ranges, in: text)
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
        for s in list { try s.validate() }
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
