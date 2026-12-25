import Foundation
import Testing
@testable import SiriVoiceCore

private func convert(_ text: String, _ rules: [DictionaryRule]) throws -> String {
    try TextConverter([PronunciationDictionary(id: "t", rules: rules)]).convert(text)
}

@Suite struct DictionaryTests {
    @Test func exactMatchesOnlyIndependentWords() throws {
        let rules = [DictionaryRule(from: "API", to: "エーピーアイ"), DictionaryRule(from: "XG", to: "エックスジー")]
        #expect(try convert("APIとXGの話。", rules) == "エーピーアイとエックスジーの話。")
        #expect(try convert("RAPID APIs XG2", rules) == "RAPID APIs XG2")
        #expect(try convert("今日中に今日は", [DictionaryRule(from: "今日", to: "きょう")]) == "今日中にきょうは")
    }
    @Test func partialMatchesInsideWords() throws {
        #expect(try convert("RAPID APIs", [DictionaryRule(from: "API", to: "[x]", match: .partial)]) == "R[x]D [x]s")
    }
    @Test func regexUsesCaptureGroups() throws {
        #expect(try convert("v1.2とv3.4", [DictionaryRule(from: #"v(\d+)\.(\d+)"#, to: "バージョン$1てん$2", match: .regex)]) == "バージョン1てん2とバージョン3てん4")
        #expect(try convert("abc", [DictionaryRule(from: "x*", to: "!", match: .regex)]) == "abc")
    }
    @Test func literalReplacementIsNotTreatedAsTemplate() throws {
        #expect(try convert("円", [DictionaryRule(from: "円", to: "$1\\")]) == "$1\\")
    }
    @Test func caseSensitivity() throws {
        #expect(try convert("NASNE nasne", [DictionaryRule(from: "nasne", to: "ナスネ")]) == "ナスネ ナスネ")
        #expect(try convert("NASNE nasne", [DictionaryRule(from: "nasne", to: "ナスネ", caseSensitive: true)]) == "NASNE ナスネ")
    }
    @Test func priorityThenLengthThenOrder() throws {
        let short = DictionaryRule(from: "API", to: "短"), long = DictionaryRule(from: "API Gateway", to: "長")
        #expect(try convert("API Gateway", [short, long]) == "長")
        #expect(try convert("API Gateway", [DictionaryRule(from: "API", to: "短", priority: 1), long]) == "短 Gateway")
        #expect(try convert("API", [short, DictionaryRule(from: "API", to: "後")]) == "短")
    }
    @Test func replacementsAreNotReplacedAgain() throws {
        #expect(try convert("AB B", [DictionaryRule(from: "AB", to: "B"), DictionaryRule(from: "B", to: "C")]) == "B C")
    }
    @Test func disabledRulesAndDictionaries() throws {
        #expect(try convert("API", [DictionaryRule(from: "API", to: "x", enabled: false)]) == "API")
        let store = temporaryStore()
        try store.upsert(PronunciationDictionary(id: "off", enabled: false, rules: [DictionaryRule(from: "API", to: "x")]))
        #expect(try store.converter(ids: nil).convert("API") == "API")
        #expect(try store.converter(ids: ["off"]).convert("API") == "x")
        #expect(try store.converter(ids: []).convert("API") == "API")
        #expect(throws: EngineError.self) { try store.converter(ids: ["none"]) }
    }
    @Test func previewListsEveryWord() throws {
        let c = try TextConverter([PronunciationDictionary(id: "d", rules: [DictionaryRule(from: "XG", to: "エックスジー")])])
        let r = try c.preview("😀XGと、nasnebianです。")
        #expect(r.original == "😀XGと、nasnebianです。" && r.converted == "😀エックスジーと、nasnebianです。")
        let source = r.original as NSString
        #expect(r.words.allSatisfy { source.substring(with: NSRange(location: $0.location, length: $0.length)) == $0.original })
        let xg = try #require(r.words.first { $0.original == "XG" })
        #expect(xg.location == 2 && xg.reading == "エックスジー" && xg.source == .dictionary && xg.dictionary == "d" && xg.rule == "XG")
        #expect(r.words.contains { $0.original == "nasnebian" && $0.source == .none && $0.reading == "nasnebian" })
        #expect(!r.words.contains { "、。".contains($0.original) })
        #expect(try c.preview("").words.isEmpty)
    }
    @Test func readingFixesOnlyThatPlace() throws {
        let c = try TextConverter([PronunciationDictionary(id: "d", rules: [DictionaryRule(from: "nasne", to: "ナスネ", match: .partial)])])
        let text = "nasneをnasnebianにします。nasnebianです。"
        #expect(try c.convert(text) == "ナスネをナスネbianにします。ナスネbianです。")
        let fix = Reading(location: 6, length: 9, reading: "ナスネビアン", original: "nasnebian")
        #expect(try c.convert(text, readings: [fix]) == "ナスネをナスネビアンにします。ナスネbianです。")
        let word = try #require(try c.preview(text, readings: [fix]).words.first { $0.location == 6 })
        #expect(word.source == .manual && word.reading == "ナスネビアン" && word.dictionary == nil)
        // 指定した読みは、辞書で再び置き換わらない。同じ文字列なら辞書を外す指定、空なら読まない指定になる。
        #expect(try c.convert(text, readings: [Reading(location: 0, length: 5, reading: "nasne")]).hasPrefix("nasneを"))
        #expect(try c.convert(text, readings: [Reading(location: 0, length: 6, reading: "")]).hasPrefix("ナスネbian"))
    }
    private func pieces(_ text: String, _ ranges: [(Int, Int)], readings: [Reading] = [], silence: Double? = nil) throws -> [TextConverter.Piece] {
        let c = try TextConverter([PronunciationDictionary(id: "d", rules: [DictionaryRule(from: "API Gateway", to: "ゲート")])])
        return try c.pieces(text, readings: readings, ranges: ranges.map { SpeechRange(location: $0.0, length: $0.1, settings: SpeechSettings(rate: 2, postSilence: silence)) })
    }
    @Test func rangesSplitAfterConversion() throws {
        #expect(try pieces("今日はとても良い。", [(3, 3)]).map(\.text) == ["今日は", "とても", "良い。"])
        #expect(try pieces("今日はとても良い。", [(3, 3)]).map(\.settings.rate) == [nil, 2, nil])
        #expect(try pieces("abc", []).map(\.text) == ["abc"])
        #expect(try pieces("", []).map(\.text) == [""])
        // 置き換えた語は途中で分けない。範囲が語の一部だけでも、語全体に設定が効く。
        #expect(try pieces("このAPI Gatewayです", [(2, 3)]).map(\.text) == ["この", "ゲート", "です"])
        #expect(try pieces("このAPI Gatewayです", [(6, 8)]).map(\.text) == ["この", "ゲートで", "す"])
        #expect(try pieces("このAPI Gatewayです", [(0, 4), (5, 2)]).map(\.settings.rate) == [2, nil])
    }
    @Test func punctuationStaysWithItsWord() throws {
        #expect(try pieces("本当に行く？", [(3, 2)]).map(\.text) == ["本当に", "行く？"])
        #expect(try pieces("「はい」と", [(1, 2)]).map(\.text) == ["「はい」", "と"])
        #expect(try pieces("行く？って", [(0, 2)]).map(\.text) == ["行く？", "って"])
        let comma = try pieces("まず、次に", [(2, 1)], silence: 1.5)
        #expect(comma.map(\.text) == ["まず、", "次に"] && comma[0].settings.postSilence == 1.5)
        #expect(try pieces("……", [(0, 1)]).map(\.text) == ["……"])
    }
    @Test func invalidRangesAreRejected() {
        for r in [[(-1, 1)], [(0, 0)], [(0, 9)], [(0, 2), (1, 1)], [(Int.max, Int.max)]] { #expect(throws: EngineError.self) { try pieces("abc", r) } }
    }
    @Test func previewWordsCanBeSentBack() throws {
        let c = try TextConverter([]), text = "foobarとnasnebianを東京で使う。"
        let fixes = try c.preview(text).words.filter { ["foobar", "nasnebian"].contains($0.original) }
            .map { Reading(location: $0.location, length: $0.length, reading: "<\($0.original)>", original: $0.original) }
        #expect(try c.convert(text, readings: fixes.reversed()) == "<foobar>と<nasnebian>を東京で使う。")
    }
    @Test(arguments: [
        [Reading(location: -1, length: 1, reading: "x")], [Reading(location: 0, length: 0, reading: "x")], [Reading(location: 3, length: 9, reading: "x")],
        [Reading(location: Int.max, length: Int.max, reading: "x")], [Reading(location: 0, length: 1, reading: "x")],
        [Reading(location: 2, length: 2, reading: "x"), Reading(location: 3, length: 1, reading: "y")], [Reading(location: 2, length: 1, reading: "x", original: "ず")],
    ]) func invalidReadingsAreRejected(readings: [Reading]) throws {
        #expect(throws: EngineError.self) { try TextConverter([]).convert("😀あいう", readings: readings) }
        #expect(throws: EngineError.self) { try SpeechRequest(segments: [SpeechSegment(text: "😀あいう", readings: readings)]).resolvedSegments() }
    }
    @Test func slowRegexIsStopped() throws {
        #expect(throws: EngineError.self) { try convert(String(repeating: "a", count: 40) + "!", [DictionaryRule(from: "(a+)+$", to: "", match: .regex)]) }
    }
    @Test func storeRoundTripAndValidation() throws {
        let store = temporaryStore()
        #expect(try store.load().dictionaries.isEmpty)
        try store.upsert(PronunciationDictionary(id: "a", rules: [DictionaryRule(from: "x", to: "y")]))
        try store.upsert(PronunciationDictionary(id: "b", rules: []))
        try store.upsert(PronunciationDictionary(id: "a", name: "更新", rules: []))
        #expect(try store.load().dictionaries.map(\.name) == ["更新", "b"])
        try store.remove(id: "a")
        #expect(throws: EngineError.self) { try store.remove(id: "a") }
        #expect(throws: EngineError.self) { try store.upsert(PronunciationDictionary(id: "../x", rules: [])) }
        #expect(throws: EngineError.self) { try store.upsert(PronunciationDictionary(id: "r", rules: [DictionaryRule(from: "(", to: "", match: .regex)])) }
        // 手で壊したファイルを、登録操作で上書きして消さない。
        try Data("{壊れた".utf8).write(to: store.url)
        #expect(throws: EngineError.self) { try store.upsert(PronunciationDictionary(id: "c", rules: [])) }
        #expect(try Data(contentsOf: store.url) == Data("{壊れた".utf8))
    }
    @Test func concurrentUpdatesAreNotLost() async throws {
        let store = temporaryStore()
        try await withThrowingTaskGroup(of: Void.self) { g in
            for i in 0..<20 { g.addTask { try DictionaryStore(directory: store.url.deletingLastPathComponent()).upsert(PronunciationDictionary(id: "d\(i)", rules: [])) } }
            try await g.waitForAll()
        }
        #expect(try store.load().dictionaries.count == 20)
    }
    private func temporaryStore() -> DictionaryStore {
        DictionaryStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("sirivoice-test-\(UUID().uuidString)"))
    }
}

@Suite struct SplitterTests {
    @Test func groupsSentencesWithinLimit() {
        let chunks = TextSplitter.split("一つ目。二つ目！三つ目？", limit: 8)
        #expect(chunks.map(\.text) == ["一つ目。二つ目！", "三つ目？"])
        #expect(chunks.allSatisfy { $0.boundary == .sentence })
    }
    @Test func keepsClosingBracketsAndDecimals() {
        #expect(TextSplitter.split("「はい。」と言った。円周率は3.14です。", limit: 5).map(\.text).contains { $0.hasPrefix("」") } == false)
        #expect(TextSplitter.split("値は3.14です。", limit: 9).count == 1)
    }
    @Test func splitsLongSentenceWithoutLosingText() {
        let text = String(repeating: "あいうえお、", count: 100)
        let chunks = TextSplitter.split(text)
        #expect(chunks.map(\.text).joined() == text)
        #expect(chunks.allSatisfy { $0.text.count <= TextSplitter.maximumLength })
        let solid = String(repeating: "あ", count: 450)
        #expect(TextSplitter.split(solid).map(\.text.count) == [200, 200, 50])
    }
    @Test func unfinishedTextHasNoPause() {
        #expect(TextSplitter.split("今日は").last?.boundary == TextChunk.Boundary.none)
        #expect(TextSplitter.split("今日は。").last?.boundary == .sentence)
        #expect(TextSplitter.split(" \n ").isEmpty)
    }
}

@Suite struct RequestTests {
    private func decode(_ s: String) throws -> SpeechRequest { try decodeJSON(SpeechRequest.self, from: Data(s.utf8)) }
    @Test func gapBelongsToWholeSegments() throws {
        func resolve(_ json: String) throws -> [SpeechSegment] { try decodeJSON(SpeechRequest.self, from: Data(json.utf8)).resolvedSegments() }
        #expect(try resolve(#"{"settings":{"gapAfter":1},"segments":[{"text":"あ","settings":{"gapAfter":0}},{"text":"い"}]}"#).map(\.settings.gapAfter) == [0, nil])
        for bad in [#"{"text":"あ","settings":{"gapAfter":-1}}"#, #"{"segments":[{"text":"あ","settings":{"gapAfter":61}}]}"#, #"{"segments":[{"text":"あ","ranges":[{"location":0,"length":1,"settings":{"gapAfter":1}}]}]}"#] {
            #expect(throws: EngineError.self) { _ = try resolve(bad) }
        }
    }
    @Test func waitingSegments() throws {
        let r = try decode(#"{"segments":[{"text":"あ"},{"wait":2.5},{"wait":0},{"text":"い"}]}"#)
        #expect(try r.resolvedSegments().map(\.wait) == [nil, 2.5, 0, nil])
        #expect(try decodeJSON(SpeechRequest.self, from: encodeJSON(r)) == r)
        for bad in [#"{"text":"あ"},{"wait":-1}"#, #"{"text":"あ"},{"wait":601}"#, #"{"text":"あ","wait":1}"#, #"{"text":"あ"},{"wait":1,"settings":{}}"#, #"{"text":"あ"},{"wait":"1"}"#, #"{"text":"あ"},{"wait":null}"#] {
            #expect(throws: EngineError.self) { try decode(#"{"segments":[\#(bad)]}"#).resolvedSegments() }
        }
        do { _ = try decode(#"{"segments":[{"wait":1}]}"#).resolvedSegments(); Issue.record("待つだけでは合成できない") } catch let e as EngineError { #expect(e.code == .nothingToSpeak) }
    }
    @Test func rejectsMistakes() throws {
        #expect(throws: EngineError.self) { try decode(#"{"text":"a","settings":{"speed":2}}"#) }
        #expect(throws: EngineError.self) { try decode(#"{"text":1}"#) }
        #expect(throws: EngineError.self) { try decode("{") }
        #expect(throws: EngineError.self) { try decode("{}").resolvedSegments() }
        #expect(throws: EngineError.self) { try decode(#"{"text":"a","segments":[]}"#).resolvedSegments() }
        #expect(throws: EngineError.self) { try decode(#"{"text":"  "}"#).resolvedSegments() }
        #expect(throws: EngineError.self) { try decode(#"{"text":"a","settings":{"rate":9}}"#).resolvedSegments() }
        #expect(try decode(#"{"segments":[{"text":"a","settings":{"rate":2}}]}"#).resolvedSegments().first?.settings.rate == 2)
    }
}

@Suite struct AudioTests {
    @Test func gainClips() {
        var s: [Int16] = [100, -100, 20000]
        #expect(AudioProcessing.applyGain(2, to: &s) == 1)
        #expect(s == [200, -200, 32767])
    }
    @Test(arguments: [0.5, 0.8, 1.25, 2.0]) func pitchShiftKeepsLengthAndTiming(ratio: Double) throws {
        // 0.5 秒の無音のあとに 300Hz の音。高さだけが変わり、鳴り始めの位置は変わらないこと。
        let sr = Engine.sampleRate
        let input = (0..<(sr * 2)).map { i in i < sr / 2 ? Int16(0) : Int16(8000 * sin(2 * .pi * 300 * Double(i) / Double(sr))) }
        let out = try AudioProcessing.shiftPitch(input, ratio: ratio)
        #expect(out.count == input.count)
        let tail = out[(sr)..<(sr * 3 / 2)]
        let crossings = zip(tail, tail.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        #expect(abs(Double(crossings) / 0.5 - 300 * ratio) < 300 * ratio * 0.03)
        func rms(_ s: ArraySlice<Int16>) -> Double { (s.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(s.count)).squareRoot() }
        #expect(abs(rms(out[...]) / rms(input[...]) - 1) < 0.02, "音程を変えても音量は変わらない")
        let onset = out.firstIndex { abs(Int($0)) > 2000 } ?? 0
        #expect(abs(onset - sr / 2) < sr / 20)
    }
    @Test func wavIsValidAndAtomic() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sirivoice-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        do { let abandoned = try WAVFileSink(url: url); try abandoned.write([1, 2]) }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let sink = try WAVFileSink(url: url)
        try sink.write([1, -2, 3]); try sink.finish()
        let d = try Data(contentsOf: url)
        #expect(d.count == 50 && d[0..<4] == Data("RIFF".utf8) && d[40] == 6 && d[4] == 42)
        #expect(Array(d[44...]) == [1, 0, 0xFE, 0xFF, 3, 0])
    }
}

@Suite struct HTTPTests {
    @Test func parsesAndRejects() throws {
        let (m, p, h) = try HTTPConnection.parseHead(Data("GET /v1/status?x=1 HTTP/1.1\r\nHost: localhost:1\r\nX: a:b".utf8))
        #expect(m == "GET" && p == "/v1/status" && h["host"] == "localhost:1" && h["x"] == "a:b")
        #expect(throws: HTTPConnection.Failure.self) { try HTTPConnection.parseHead(Data("bad".utf8)) }
        #expect(throws: HTTPConnection.Failure.self) { try HTTPConnection.parseHead(Data("GET / HTTP/1.1\r\nHost: a\r\nHost: b".utf8)) }
        func r(_ h: [String: String]) -> String? { HTTPServer.rejection(HTTPRequest(method: "GET", path: "/", headers: h, body: Data()), port: 5) }
        #expect(r(["host": "127.0.0.1:5"]) == nil)
        #expect(r(["host": "evil.example:5"]) != nil && r([:]) != nil)
        #expect(r(["host": "localhost:5", "origin": "https://evil.example"]) != nil)
    }
}

@Suite struct VoiceListTests {
    /// 声を入れたら、30 秒待たずに次の要求から使えること。
    @Test func newVoicesAppearImmediately() {
        let list = VoiceList<String>()
        var installed: [String] = [], fetches = 0
        func fetch() -> [String] { fetches += 1; return installed }
        func find(_ name: String) -> String? { list.find(fetch) { $0.first { $0 == name } } }
        #expect(list.all(fetch).isEmpty)
        installed = ["hattori"]
        #expect(list.all(fetch) == ["hattori"] && find("sakura") == nil)
        installed = ["hattori", "sakura"]
        #expect(find("sakura") == "sakura")
        fetches = 0
        #expect(list.all(fetch).count == 2 && find("hattori") == "hattori" && fetches == 0)
    }
}
