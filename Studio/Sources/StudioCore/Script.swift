import Foundation

public struct StudioError: Error, LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// nil の項目は、上位(範囲 → 文章 → 台本全体 → 標準値)の設定に従う。
public struct SpeechSettings: Codable, Equatable, Sendable {
    public var rate: Double?
    public var pitch: Double?
    public var volume: Double?
    public var preSilence: Double?
    public var postSilence: Double?
    /// 次の行までの間隔。前後の無音とは別に足す。文章と台本全体にだけ付けられる。
    public var gapAfter: Double?
    public init(rate: Double? = nil, pitch: Double? = nil, volume: Double? = nil, preSilence: Double? = nil, postSilence: Double? = nil, gapAfter: Double? = nil) {
        self.rate = rate; self.pitch = pitch; self.volume = volume; self.preSilence = preSilence; self.postSilence = postSilence; self.gapAfter = gapAfter
    }
    public var isEmpty: Bool { self == SpeechSettings() }
}

/// 文章の一部分だけに付ける設定。位置は UTF-16 単位。
public struct StyledRange: Codable, Equatable, Sendable {
    public var location: Int
    public var length: Int
    public var settings: SpeechSettings
    public init(location: Int, length: Int, settings: SpeechSettings) { self.location = location; self.length = length; self.settings = settings }
    public var range: NSRange { NSRange(location: location, length: length) }
}

/// 文章の 1 か所だけに付ける読み。空文字列は「読まない」。
public struct Reading: Codable, Equatable, Sendable {
    public var location: Int
    public var length: Int
    public var original: String
    public var reading: String
    public init(location: Int, length: Int, original: String, reading: String) {
        self.location = location; self.length = length; self.original = original; self.reading = reading
    }
    public var range: NSRange { NSRange(location: location, length: length) }
}

public struct Segment: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var text: String
    public var enabled: Bool
    public var settings: SpeechSettings
    public var ranges: [StyledRange]
    public var readings: [Reading]
    /// 何も読まずに待つ秒数。値がある行は「待つ行」で、文章も設定も持たない。
    public var wait: Double?
    public static let waitLimits = 0.0...600

    public init(id: String = UUID().uuidString.lowercased(), wait: Double) { self.init(id: id); self.wait = wait }
    public init(id: String = UUID().uuidString.lowercased(), text: String = "", enabled: Bool = true, settings: SpeechSettings = .init(),
                ranges: [StyledRange] = [], readings: [Reading] = []) {
        self.id = id; self.text = text; self.enabled = enabled; self.settings = settings; self.ranges = ranges; self.readings = readings
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString.lowercased()
        wait = try c.decodeIfPresent(Double.self, forKey: .wait)
        guard wait == nil else {
            text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
            enabled = true; settings = .init(); ranges = []; readings = []; return
        }
        text = try c.decode(String.self, forKey: .text)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        settings = try c.decodeIfPresent(SpeechSettings.self, forKey: .settings) ?? .init()
        ranges = try c.decodeIfPresent([StyledRange].self, forKey: .ranges) ?? []
        readings = try c.decodeIfPresent([Reading].self, forKey: .readings) ?? []
    }

    public var length: Int { (text as NSString).length }
    public var isWait: Bool { wait != nil }
    public var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    // MARK: 文字の編集

    /// 文字の編集に合わせて、範囲の設定と読みの位置を動かす。`edited` は編集前の文章での範囲。
    public mutating func replaceText(in edited: NSRange, with replacement: String) {
        let delta = (replacement as NSString).length - edited.length, end = NSMaxRange(edited)
        text = (text as NSString).replacingCharacters(in: edited, with: replacement)
        ranges = ranges.compactMap { r in
            var r = r
            let a = r.location, b = NSMaxRange(r.range)
            if end <= a { r.location += delta; return r }
            if edited.location >= b { return r }
            // 編集が範囲に重なる。範囲の中での編集なら伸び縮みし、端をまたぐ編集なら残った部分だけにする。
            let start = edited.location > a ? a : (edited.location == a && end < b ? a : edited.location + (replacement as NSString).length)
            let stop = end < b ? b + delta : (edited.location > a ? edited.location : start)
            r.location = start; r.length = stop - start
            return r.length > 0 ? r : nil
        }
        readings = readings.compactMap { r in
            var r = r
            if end <= r.location { r.location += delta; return r }
            return edited.location >= NSMaxRange(r.range) ? r : nil  // 読みを付けた文字が変わったら、その読みは無効
        }
        normalize()
    }

    /// 2 つに分ける。範囲の設定は両側に引き継ぎ、分割位置をまたぐ読みは捨てる。
    public func split(at position: Int) -> (Segment, Segment) {
        var first = slice(NSRange(location: 0, length: position)), second = slice(NSRange(location: position, length: length - position))
        first.id = id
        first.settings.postSilence = nil; first.settings.gapAfter = nil; second.settings.preSilence = nil
        return (first, second)
    }

    /// 一部分だけを取り出す。試聴や書き出しにも使う。
    public func slice(_ part: NSRange) -> Segment {
        var s = Segment(text: (text as NSString).substring(with: part), enabled: enabled, settings: settings)
        s.ranges = ranges.compactMap { r in
            let common = NSIntersectionRange(r.range, part)
            return common.length == 0 ? nil : StyledRange(location: common.location - part.location, length: common.length, settings: r.settings)
        }
        s.readings = readings.compactMap { r in
            guard r.location >= part.location, NSMaxRange(r.range) <= NSMaxRange(part) else { return nil }
            return Reading(location: r.location - part.location, length: r.length, original: r.original, reading: r.reading)
        }
        return s
    }

    public mutating func append(_ other: Segment) {
        let offset = length
        text += other.text
        ranges += other.ranges.map { StyledRange(location: $0.location + offset, length: $0.length, settings: $0.settings) }
        readings += other.readings.map { Reading(location: $0.location + offset, length: $0.length, original: $0.original, reading: $0.reading) }
        settings.postSilence = other.settings.postSilence; settings.gapAfter = other.settings.gapAfter
        normalize()
    }

    // MARK: 範囲の設定

    /// 選択範囲に設定を付ける(nil で解除)。既存の範囲と重なる部分は、ほかの項目を保ったまま分割する。
    public mutating func set(_ key: WritableKeyPath<SpeechSettings, Double?>, to value: Double?, in selection: NSRange) {
        let selection = NSIntersectionRange(selection, NSRange(location: 0, length: length))
        guard selection.length > 0 else { return }
        var cuts: Set<Int> = [selection.location, NSMaxRange(selection)]
        for r in ranges { cuts.insert(r.location); cuts.insert(NSMaxRange(r.range)) }
        let sorted = cuts.sorted()
        var result: [StyledRange] = []
        for (a, b) in zip(sorted, sorted.dropFirst()) {
            var s = ranges.first { $0.location <= a && b <= NSMaxRange($0.range) }?.settings ?? .init()
            if a >= selection.location, b <= NSMaxRange(selection) {
                // 無音は、選択範囲の最初か最後に 1 回だけ入れる。
                if key == \.preSilence { s[keyPath: key] = a == selection.location ? value : nil }
                else if key == \.postSilence { s[keyPath: key] = b == NSMaxRange(selection) ? value : nil }
                else { s[keyPath: key] = value }
            }
            result.append(StyledRange(location: a, length: b - a, settings: s))
        }
        ranges = result
        normalize()
    }

    /// 選択範囲で共通の値。場所によって違うときは `mixed` が true。
    public func value(_ key: KeyPath<SpeechSettings, Double?>, in selection: NSRange) -> (value: Double?, mixed: Bool) {
        if key == \.preSilence { return (ranges.first { NSLocationInRange(selection.location, $0.range) }.flatMap { $0.location == selection.location ? $0.settings[keyPath: key] : nil }, false) }
        if key == \.postSilence { return (ranges.first { NSMaxRange($0.range) == NSMaxRange(selection) }?.settings[keyPath: key], false) }
        var values: [Double?] = [], covered = 0
        for r in ranges {
            let n = NSIntersectionRange(r.range, selection).length
            if n > 0 { values.append(r.settings[keyPath: key]); covered += n }
        }
        if covered < selection.length { values.append(nil) }
        let first = values.first ?? nil
        return values.allSatisfy { $0 == first } ? (first, false) : (nil, true)
    }

    public mutating func setReading(_ reading: String?, for selection: NSRange) {
        guard selection.length > 0, NSMaxRange(selection) <= length else { return }
        readings.removeAll { NSIntersectionRange($0.range, selection).length > 0 }
        if let reading {
            readings.append(Reading(location: selection.location, length: selection.length, original: (text as NSString).substring(with: selection), reading: reading))
        }
        normalize()
    }
    public func reading(at selection: NSRange) -> Reading? { readings.first { $0.range == selection } }

    /// 並べ替え、空の設定の除去、同じ設定が隣り合う範囲の結合を行う。
    private mutating func normalize() {
        readings.sort { $0.location < $1.location }
        var merged: [StyledRange] = []
        for r in ranges.sorted(by: { $0.location < $1.location }) where !r.settings.isEmpty && r.length > 0 {
            if let last = merged.last, NSMaxRange(last.range) == r.location, last.settings == r.settings,
               r.settings.preSilence == nil, r.settings.postSilence == nil { merged[merged.count - 1].length += r.length } else { merged.append(r) }
        }
        ranges = merged
    }

    func validate(_ number: Int) throws {
        func bad(_ what: String) -> StudioError { StudioError("\(number) 番目の文章の\(what)が正しくありません") }
        if let wait { guard Self.waitLimits.contains(wait), text.isEmpty else { throw StudioError("\(number) 番目の待つ行が正しくありません") } }
        var end = 0
        for r in ranges.sorted(by: { $0.location < $1.location }) {
            guard r.location >= end, r.length > 0, r.location <= length, r.length <= length - r.location, r.settings.gapAfter == nil else { throw bad("範囲の設定") }
            end = NSMaxRange(r.range)
        }
        end = 0
        for r in readings.sorted(by: { $0.location < $1.location }) {
            guard r.location >= end, r.length > 0, r.location <= length, r.length <= length - r.location,
                  (text as NSString).substring(with: r.range) == r.original else { throw bad("読みの位置") }
            end = NSMaxRange(r.range)
        }
    }
}

/// 台本。ファイルにはこのまま JSON で保存する。
public struct Script: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let fileExtension = "sirivoice"

    public var version: Int
    public var title: String
    public var voice: String
    public var language: String
    public var settings: SpeechSettings
    /// nil = 有効な辞書すべて、それ以外 = 指定した ID の辞書だけ。
    public var dictionaries: [String]?
    public var segments: [Segment]

    public init(title: String = "名称未設定", voice: String = "sakura", language: String = "ja-JP", settings: SpeechSettings = .init(),
                dictionaries: [String]? = nil, segments: [Segment] = [Segment()]) {
        version = Self.currentVersion
        self.title = title; self.voice = voice; self.language = language; self.settings = settings
        self.dictionaries = dictionaries; self.segments = segments
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "名称未設定"
        voice = try c.decodeIfPresent(String.self, forKey: .voice) ?? "sakura"
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? "ja-JP"
        settings = try c.decodeIfPresent(SpeechSettings.self, forKey: .settings) ?? .init()
        dictionaries = try c.decodeIfPresent([String].self, forKey: .dictionaries)
        segments = try c.decode([Segment].self, forKey: .segments)
    }

    public init(data: Data) throws {
        struct Version: Decodable { let version: Int }
        let decoder = JSONDecoder()
        guard let v = try? decoder.decode(Version.self, from: data) else { throw StudioError("SiriVoice の台本ではありません") }
        guard v.version <= Self.currentVersion else { throw StudioError("新しい版の SiriVoice Studio で作られた台本なので開けません(version \(v.version))") }
        do { self = try decoder.decode(Script.self, from: data) } catch { throw StudioError("台本の内容が壊れています") }
        var ids = Set<String>()
        for i in segments.indices {
            try segments[i].validate(i + 1)
            if !ids.insert(segments[i].id).inserted { segments[i].id = UUID().uuidString.lowercased(); ids.insert(segments[i].id) }
        }
        if segments.isEmpty { segments = [Segment()] }
    }
    public func data() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try e.encode(self)
    }

    /// エンジンに渡す要求。無効な文章と空の文章は含めず、待つ行は含める。
    public func request(for segments: [Segment], format: String = "wav") -> SpeechRequest {
        SpeechRequest(voice: voice, language: language, settings: settings, dictionaries: dictionaries, segments: segments.filter(\.isPlayed).map {
            $0.isWait ? .init(wait: $0.wait) : .init(text: $0.text, settings: $0.settings, ranges: $0.ranges, readings: $0.readings)
        }, format: format)
    }
}

extension Segment {
    public var isSpoken: Bool { enabled && !isBlank }
    /// 再生と書き出しに含める行。
    public var isPlayed: Bool { isSpoken || isWait }
}

/// `POST /v1/synthesize` と `/v1/play` の本文。
public struct SpeechRequest: Encodable, Equatable, Sendable {
    /// 文章か、待つ秒数のどちらか一方。nil の項目は送らない。
    public struct Part: Encodable, Equatable, Sendable {
        public var text: String?, settings: SpeechSettings?, ranges: [StyledRange]?, readings: [Reading]?, wait: Double?
    }
    public let voice: String, language: String, settings: SpeechSettings, dictionaries: [String]?, segments: [Part], format: String
}

extension Script {
    /// テキストの 1 行を 1 つの文章にした台本を作る。空の行はとばし、行の前後の空白は除く。設定はすべて標準のまま。
    public init(title: String, text: String) throws {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { throw StudioError("文章がありません") }
        self.init(title: title, segments: lines.map { Segment(text: $0) })
    }
    /// テキストファイルを読む。UTF-8、UTF-16(BOM 付き)、Shift JIS に対応する。
    public init(textFile url: URL) throws {
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw StudioError("ファイルを読めません") }
        let isUTF16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        guard var text = isUTF16 ? String(data: data, encoding: .utf16) : String(data: data, encoding: .utf8) ?? String(data: data, encoding: .shiftJIS) else {
            throw StudioError("文字コードを判別できません。UTF-8 で保存し直してください")
        }
        if text.unicodeScalars.first == "\u{FEFF}" { text.unicodeScalars.removeFirst() }
        try self.init(title: url.deletingPathExtension().lastPathComponent, text: text)
    }
}

public enum SentenceSplitter {
    /// 改行と文末記号で文に分ける。閉じかっこは前の文に含める。
    public static func split(_ text: String) -> [String] {
        let terminators: Set<Character> = ["。", "！", "？", "!", "?"], closers: Set<Character> = ["」", "』", "）", ")", "”", "】"]
        var result: [String] = [], current = "", depth = 0, ended = false
        func flush() {
            let t = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { result.append(t) }
            current = ""; ended = false
        }
        for c in text {
            if c.isNewline { flush(); depth = 0; continue }
            if ended, !terminators.contains(c), !closers.contains(c) { flush() }
            current.append(c)
            // かっこの中の句点では切らない(「はい。」と言った、を 1 文に保つ)。
            if "「『（(“【".contains(c) { depth += 1 } else if closers.contains(c) { depth = max(0, depth - 1) } else if terminators.contains(c), depth == 0 { ended = true }
        }
        flush()
        return result
    }
}

/// 取り消し用に、編集前の台本を丸ごと覚えておく。
public struct History<Value: Equatable> {
    private var undoStack: [Value] = [], redoStack: [Value] = [], lastKey: String?, lastTime = Date.distantPast
    private let limit = 200
    public init() {}
    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    /// 同じ `key` の編集が続くあいだは 1 回分にまとめる。
    public mutating func record(_ before: Value, key: String?, at time: Date = Date()) {
        defer { lastKey = key; lastTime = time }
        redoStack = []
        if let key, key == lastKey, time.timeIntervalSince(lastTime) < 1.5, canUndo { return }
        undoStack.append(before)
        if undoStack.count > limit { undoStack.removeFirst() }
    }
    public mutating func undo(_ current: Value) -> Value? { lastKey = nil; guard let v = undoStack.popLast() else { return nil }; redoStack.append(current); return v }
    public mutating func redo(_ current: Value) -> Value? { lastKey = nil; guard let v = redoStack.popLast() else { return nil }; undoStack.append(current); return v }
    /// 次の編集を、直前の編集とまとめない。
    public mutating func seal() { lastKey = nil }
}

public enum ExportNaming {
    /// ファイル名に使えない文字を除く。
    public static func sanitize(_ name: String) -> String {
        let cleaned = name.map { "/:\\?*\"<>|".contains($0) || $0.isNewline || $0.unicodeScalars.contains { $0.value < 32 } ? "_" : $0 }
        var s = String(cleaned).trimmingCharacters(in: .whitespaces)
        while s.hasPrefix(".") { s.removeFirst() }
        while s.utf8.count > 180 { s.removeLast() }
        return s.isEmpty ? "名称未設定" : s
    }
    /// 文章ごとのファイル名。並べたときに台本の順になる。
    public static func files(base: String, segments: [Segment]) -> [String] {
        let digits = max(3, String(segments.count).count)
        return segments.enumerated().map { i, s in
            let head = String(s.text.filter { !$0.isWhitespace && !"。、！？!?.,".contains($0) }.prefix(12))
            return "\(sanitize("\(base)_\(String(format: "%0\(digits)d", i + 1))\(head.isEmpty ? "" : "_\(head)")")).wav"
        }
    }
}
