import Foundation

public struct DictionaryRule: Codable, Equatable, Sendable {
    public enum Match: String, Codable, Sendable {
        /// 前後に同じ種類の文字が続かない、独立した語だけに一致する。
        case exact
        /// 語の途中でも一致する。
        case partial
        case regex
    }
    public var from: String
    public var to: String
    public var match: Match
    public var priority: Int
    public var caseSensitive: Bool
    public var enabled: Bool
    enum CodingKeys: String, CodingKey, CaseIterable { case from, to, match, priority, caseSensitive, enabled }

    public init(from: String, to: String, match: Match = .exact, priority: Int = 0, caseSensitive: Bool = false, enabled: Bool = true) {
        self.from = from; self.to = to; self.match = match; self.priority = priority; self.caseSensitive = caseSensitive; self.enabled = enabled
    }
    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(decoder, CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        from = try c.decode(String.self, forKey: .from)
        to = try c.decode(String.self, forKey: .to)
        match = try c.decodeIfPresent(Match.self, forKey: .match) ?? .exact
        priority = try c.decodeIfPresent(Int.self, forKey: .priority) ?? 0
        caseSensitive = try c.decodeIfPresent(Bool.self, forKey: .caseSensitive) ?? false
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}

public struct PronunciationDictionary: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var enabled: Bool
    public var rules: [DictionaryRule]
    enum CodingKeys: String, CodingKey, CaseIterable { case id, name, enabled, rules }

    public init(id: String, name: String? = nil, enabled: Bool = true, rules: [DictionaryRule]) {
        self.id = id; self.name = name ?? id; self.enabled = enabled; self.rules = rules
    }
    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(decoder, CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        rules = try c.decode([DictionaryRule].self, forKey: .rules)
    }
    func validate() throws {
        guard id.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil else {
            throw EngineError(.dictionaryInvalid, "辞書の id は半角英数字と - _ の 64 文字以内にしてください: \(id)")
        }
        for r in rules {
            guard !r.from.isEmpty else { throw EngineError(.dictionaryInvalid, "辞書「\(id)」に from が空の項目があります") }
            if r.match == .regex, (try? NSRegularExpression(pattern: r.from)) == nil {
                throw EngineError(.dictionaryInvalid, "辞書「\(id)」の正規表現が正しくありません: \(r.from)")
            }
        }
    }
}

public struct DictionaryFile: Codable, Equatable, Sendable {
    public var version = 1
    public var dictionaries: [PronunciationDictionary] = []
    public init() {}
}

/// 辞書と読みの指定を適用した結果。
public struct Conversion: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable {
        /// 文章のその箇所だけに付けた読み。
        case manual
        case dictionary
        /// 何も適用されていない。読み方は Siri に任せる。
        case none
    }
    /// 読みを個別に直せる単位。`location` `length` `original` は、そのまま `Reading` の指定に使える。
    public struct Word: Codable, Equatable, Sendable {
        public let location: Int
        public let length: Int
        public let original: String
        public let reading: String
        public let source: Source
        public var dictionary: String?
        public var rule: String?
    }
    public let original: String
    public let converted: String
    /// 句読点と空白を除く、文章中のすべての単語。
    public let words: [Word]
}

/// 適用の順序:
/// 0. 箇所ごとの読み(Reading)を最優先で確定する。その範囲に重なる辞書の一致は使わない。
/// 1. すべての規則を「元の文章」に対して照合する(置換の結果を、別の規則が再び置換することはない)。
/// 2. 一致した範囲が重なったら、優先度(priority)が高い → 一致が長い → 辞書の並び順 → 規則の並び順、で 1 つだけ採用する。
public struct TextConverter: Sendable {
    private struct Rule: @unchecked Sendable {  // NSRegularExpression は変更されず、スレッド安全
        let rule: DictionaryRule, dictionary: String, order: Int, regex: NSRegularExpression?
    }
    private let rules: [Rule]
    private static let timeLimit: TimeInterval = 2

    init(_ dictionaries: [PronunciationDictionary]) throws {
        var list: [Rule] = []
        for d in dictionaries {
            for r in d.rules where r.enabled {
                let regex = r.match == .regex ? try NSRegularExpression(pattern: r.from, options: r.caseSensitive ? [] : .caseInsensitive) : nil
                list.append(Rule(rule: r, dictionary: d.id, order: list.count, regex: regex))
            }
        }
        rules = list
    }

    private struct Replacement { let range: NSRange, text: String, rule: Rule? }

    /// 読み上げる文字列だけを求める。
    public func convert(_ text: String, readings: [Reading] = []) throws -> String {
        Self.apply(try replacements(text, readings), to: text as NSString)
    }

    /// 同じ設定で読み上げる、ひと続きの部分。
    struct Piece: Equatable { var text: String; var settings: SpeechSettings }

    /// 文章全体に辞書を適用してから、範囲ごとの設定に沿って分ける。必ず 1 つ以上を返す。
    /// 置き換えられた語は途中で分けず、その語に最初に触れた範囲の設定で読む。
    func pieces(_ text: String, readings: [Reading], ranges: [SpeechRange]) throws -> [Piece] {
        let source = text as NSString, replaced = try replacements(text, readings)
        var pieces: [Piece] = [], position = 0
        func add(until end: Int, _ settings: SpeechSettings) {
            guard end > position else { return }
            let part = replaced.filter { $0.range.location >= position && NSMaxRange($0.range) <= end }
            pieces.append(Piece(text: Self.apply(part, to: source, from: position, until: end), settings: settings))
            position = end
        }
        for r in try SpeechRange.validated(ranges, in: text) {
            let composed = source.rangeOfComposedCharacterSequences(for: NSRange(location: r.location, length: r.length))
            var start = composed.location, end = NSMaxRange(composed)
            for word in replaced {
                if word.range.location < start, start < NSMaxRange(word.range) { start = word.range.location }
                if word.range.location < end, end < NSMaxRange(word.range) { end = NSMaxRange(word.range) }
            }
            add(until: max(start, position), .init())
            add(until: end, r.settings)
        }
        add(until: source.length, .init())
        return Self.attachPunctuation(pieces)
    }

    /// 「？」などの記号だけが切り離されると語尾の抑揚が失われるため、前(先頭なら次)の部分に付ける。
    private static func attachPunctuation(_ pieces: [Piece]) -> [Piece] {
        func sum(_ values: Double?...) -> Double? { let v = values.compactMap { $0 }; return v.isEmpty ? nil : v.reduce(0, +) }
        var result: [Piece] = [], leading: Piece?
        for var piece in pieces {
            if !result.isEmpty {
                let marks = piece.text.prefix { "。、！？!?，,．…」』）)】”’".contains($0) }
                if marks.count < piece.text.count {
                    result[result.count - 1].text += marks
                    piece.text.removeFirst(marks.count)
                }
            }
            if !piece.text.contains(where: { $0.isLetter || $0.isNumber }) {
                // 記号に付けた無音(読点の間を延ばすなど)は、くっつけた先に引き継ぐ。
                let silence = (piece.settings.preSilence, piece.settings.postSilence)
                if var last = result.popLast() {
                    last.text += piece.text
                    last.settings.postSilence = sum(last.settings.postSilence, silence.0, silence.1)
                    result.append(last)
                } else {
                    leading = Piece(text: (leading?.text ?? "") + piece.text, settings: .init(preSilence: sum(leading?.settings.preSilence, silence.0, silence.1)))
                }
                continue
            }
            if let l = leading {
                piece.text = l.text + piece.text
                piece.settings.preSilence = sum(l.settings.preSilence, piece.settings.preSilence)
                leading = nil
            }
            result.append(piece)
        }
        if result.isEmpty { return [leading ?? Piece(text: "", settings: .init())] }
        return result
    }

    /// 編集画面での確認と修正のために、単語ごとの内訳も求める。
    public func preview(_ text: String, readings: [Reading] = []) throws -> Conversion {
        let source = text as NSString, accepted = try replacements(text, readings)
        var words: [Conversion.Word] = [], position = 0
        func plain(until end: Int) {
            for r in Self.wordRanges(in: source, NSRange(location: position, length: end - position)) {
                let s = source.substring(with: r)
                words.append(.init(location: r.location, length: r.length, original: s, reading: s, source: .none))
            }
        }
        for r in accepted {
            plain(until: r.range.location)
            words.append(.init(location: r.range.location, length: r.range.length, original: source.substring(with: r.range), reading: r.text,
                               source: r.rule == nil ? .manual : .dictionary, dictionary: r.rule?.dictionary, rule: r.rule?.rule.from))
            position = NSMaxRange(r.range)
        }
        plain(until: source.length)
        return Conversion(original: text, converted: Self.apply(accepted, to: source), words: words)
    }

    private static func apply(_ list: [Replacement], to source: NSString, from start: Int = 0, until end: Int? = nil) -> String {
        var output = "", position = start
        for r in list {
            output += source.substring(with: NSRange(location: position, length: r.range.location - position)) + r.text
            position = NSMaxRange(r.range)
        }
        return output + source.substring(with: NSRange(location: position, length: (end ?? source.length) - position))
    }

    private static func wordRanges(in source: NSString, _ range: NSRange) -> [NSRange] {
        guard range.length > 0, let tokenizer = CFStringTokenizerCreate(nil, source, CFRange(location: range.location, length: range.length),
                                                                        kCFStringTokenizerUnitWord, Locale(identifier: "ja_JP") as CFLocale) else { return [] }
        var result: [NSRange] = []
        while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
            let r = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            result.append(NSRange(location: r.location, length: r.length))
        }
        return result
    }

    /// 採用する置き換えを、位置の順に返す。
    private func replacements(_ text: String, _ readings: [Reading]) throws -> [Replacement] {
        let manual = try Reading.validated(readings, in: text)
        struct Candidate { let range: NSRange, replacement: String, rule: Rule }
        let source = text as NSString
        var candidates: [Candidate] = []
        for r in rules {
            if let regex = r.regex {
                // 極端に遅い正規表現でエンジン全体が止まらないようにする。
                let limit = Date() + Self.timeLimit
                var expired = false
                regex.enumerateMatches(in: text, options: .reportProgress, range: NSRange(location: 0, length: source.length)) { m, _, stop in
                    if Date() > limit { expired = true; stop.pointee = true; return }
                    guard let m, m.range.length > 0 else { return }
                    candidates.append(Candidate(range: m.range, replacement: regex.replacementString(for: m, in: text, offset: 0, template: r.rule.to), rule: r))
                }
                if expired { throw EngineError(.dictionaryInvalid, "正規表現の処理に時間がかかりすぎます(辞書「\(r.dictionary)」: \(r.rule.from))") }
            } else {
                var start = 0
                while start < source.length {
                    let found = source.range(of: r.rule.from, options: r.rule.caseSensitive ? [] : .caseInsensitive,
                                             range: NSRange(location: start, length: source.length - start))
                    guard found.location != NSNotFound, found.length > 0 else { break }
                    if r.rule.match == .partial || Self.isWholeWord(found, in: source) {
                        candidates.append(Candidate(range: found, replacement: r.rule.to, rule: r))
                        start = NSMaxRange(found)
                    } else {
                        start = NSMaxRange(source.rangeOfComposedCharacterSequence(at: found.location))
                    }
                }
            }
        }
        candidates.sort {
            if $0.rule.rule.priority != $1.rule.rule.priority { return $0.rule.rule.priority > $1.rule.rule.priority }
            if $0.range.length != $1.range.length { return $0.range.length > $1.range.length }
            if $0.rule.order != $1.rule.order { return $0.rule.order < $1.rule.order }
            return $0.range.location < $1.range.location
        }
        var used = IndexSet(), accepted: [Replacement] = []
        for r in manual {
            used.insert(integersIn: r.location..<(r.location + r.length))
            accepted.append(Replacement(range: NSRange(location: r.location, length: r.length), text: r.reading, rule: nil))
        }
        for c in candidates {
            let range = c.range.location..<NSMaxRange(c.range)
            guard !used.intersects(integersIn: range) else { continue }
            used.insert(integersIn: range)
            accepted.append(Replacement(range: c.range, text: c.replacement, rule: c.rule))
        }
        return accepted.sorted { $0.range.location < $1.range.location }
    }

    private enum Script { case latin, kanji, katakana, hiragana, other }
    private static func script(_ s: String) -> Script {
        guard let u = s.unicodeScalars.first?.value else { return .other }
        switch u {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F, 0xFF10...0xFF19, 0xFF21...0xFF3A, 0xFF41...0xFF5A: return .latin
        case 0x3005, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF: return .kanji
        case 0x30A1...0x30FA, 0x30FC...0x30FF, 0xFF66...0xFF9F: return .katakana
        case 0x3041...0x309F: return .hiragana
        default: return .other
        }
    }
    /// 日本語には語の区切りが無いので、文字の種類(英数字・漢字・カタカナ・ひらがな)の変わり目を区切りとみなす。
    private static func isWholeWord(_ range: NSRange, in s: NSString) -> Bool {
        func character(_ i: Int) -> Script { script(s.substring(with: s.rangeOfComposedCharacterSequence(at: i))) }
        if range.location > 0 {
            let inside = character(range.location)
            if inside != .other, character(range.location - 1) == inside { return false }
        }
        let end = NSMaxRange(range)
        if end < s.length {
            let inside = character(end - 1)
            if inside != .other, character(end) == inside { return false }
        }
        return true
    }
}

/// 辞書の JSON ファイル。手で編集しても次の要求から反映されるよう、毎回読み込む。
public final class DictionaryStore: @unchecked Sendable {
    public let url: URL
    public init(directory: URL) { url = directory.appendingPathComponent("dictionaries.json") }

    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/SiriVoiceEngine")
    }

    public func load() throws -> DictionaryFile {
        guard FileManager.default.fileExists(atPath: url.path) else { return DictionaryFile() }
        let file: DictionaryFile
        do { file = try decodeJSON(DictionaryFile.self, from: try Data(contentsOf: url)) } catch {
            throw EngineError(.dictionaryInvalid, "辞書ファイルを読めません(\(url.path)): \(error.localizedDescription)")
        }
        guard file.version == 1 else { throw EngineError(.dictionaryInvalid, "未対応の辞書ファイルです(version \(file.version))") }
        guard Set(file.dictionaries.map(\.id)).count == file.dictionaries.count else {
            throw EngineError(.dictionaryInvalid, "辞書の id が重複しています(\(url.path))")
        }
        for d in file.dictionaries { try d.validate() }
        return file
    }

    /// 同じ id があれば置き換え、無ければ末尾に足す。
    public func upsert(_ dictionary: PronunciationDictionary) throws {
        try dictionary.validate()
        try update { file in
            if let i = file.dictionaries.firstIndex(where: { $0.id == dictionary.id }) { file.dictionaries[i] = dictionary } else { file.dictionaries.append(dictionary) }
        }
    }
    public func remove(id: String) throws {
        try update { file in
            guard let i = file.dictionaries.firstIndex(where: { $0.id == id }) else { throw EngineError(.dictionaryNotFound, "辞書「\(id)」がありません") }
            file.dictionaries.remove(at: i)
        }
    }

    public func converter(ids: [String]?) throws -> TextConverter {
        if ids?.isEmpty == true { return try TextConverter([]) }
        let all = try load().dictionaries
        guard let ids else { return try TextConverter(all.filter(\.enabled)) }
        return try TextConverter(ids.map { id in
            guard let d = all.first(where: { $0.id == id }) else { throw EngineError(.dictionaryNotFound, "辞書「\(id)」がありません") }
            return d
        })
    }

    /// CLI と HTTP サーバーが同時に書いても、変更が失われないようにする。
    private func update(_ change: (inout DictionaryFile) throws -> Void) throws {
        let directory = url.deletingLastPathComponent()
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) } catch {
            throw EngineError(.outputFailed, "辞書の保存先を作れません: \(directory.path)")
        }
        let fd = open(directory.appendingPathComponent(".dictionaries.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw EngineError(.outputFailed, "辞書の保存先に書き込めません: \(directory.path)") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw EngineError(.outputFailed, "辞書ファイルをロックできません") }
        var file = try load()
        try change(&file)
        do { try encodeJSON(file, pretty: true).write(to: url, options: .atomic) } catch {
            throw EngineError(.outputFailed, "辞書を保存できません: \(error.localizedDescription)")
        }
    }
}
