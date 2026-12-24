import Foundation
import Testing
@testable import StudioCore

private let fast = SpeechSettings(rate: 2), high = SpeechSettings(pitch: 1.2)
private func R(_ a: Int, _ n: Int) -> NSRange { NSRange(location: a, length: n) }

@Suite struct EditingTests {
    /// 「今日は[とても]良い天気」の「とても」に設定と読みが付いた文章。
    private var sample: Segment {
        Segment(text: "今日はとても良い天気", ranges: [StyledRange(location: 3, length: 3, settings: fast)], readings: [Reading(location: 3, length: 3, original: "とても", reading: "トテモ")])
    }
    private func check(_ s: Segment) throws { try s.validate(1) }

    @Test func editBeforeAndAfter() throws {
        var s = sample
        s.replaceText(in: R(0, 0), with: "さて、")
        #expect(s.text == "さて、今日はとても良い天気" && s.ranges[0].range == R(6, 3) && s.readings[0].range == R(6, 3))
        s.replaceText(in: R(0, 3), with: "")
        s.replaceText(in: R(6, 2), with: "わるい")
        #expect(s.text == "今日はとてもわるい天気" && s.ranges[0].range == R(3, 3) && s.readings.count == 1)
        try check(s)
    }
    @Test func typingAtEdges() throws {
        var s = sample
        s.replaceText(in: R(3, 0), with: "a"); #expect(s.ranges[0].range == R(4, 3) && s.readings[0].range == R(4, 3))
        s = sample
        s.replaceText(in: R(6, 0), with: "a"); #expect(s.ranges[0].range == R(3, 3) && s.readings[0].range == R(3, 3))
        try check(s)
    }
    @Test func editInsideKeepsRangeButDropsReading() throws {
        var s = sample
        s.replaceText(in: R(4, 1), with: "っても")
        #expect(s.text == "今日はとっても" + "も良い天気" && s.ranges[0].range == R(3, 5) && s.readings.isEmpty)
        s = sample
        s.replaceText(in: R(3, 3), with: "かなり")
        #expect(s.ranges.isEmpty && s.readings.isEmpty)
        try check(s)
    }
    @Test func editAcrossEdges() throws {
        var s = sample
        s.replaceText(in: R(1, 3), with: "X")  // 「日はと」→ X
        #expect(s.text == "今Xても良い天気" && s.ranges[0].range == R(2, 2) && s.readings.isEmpty)
        s = sample
        s.replaceText(in: R(5, 2), with: "YZ")  // 「も良」→ YZ
        #expect(s.text == "今日はとてYZい天気" && s.ranges[0].range == R(3, 2))
        s = sample
        s.replaceText(in: R(0, 10), with: "")
        #expect(s.text.isEmpty && s.ranges.isEmpty && s.readings.isEmpty)
    }
    /// 無作為な編集を繰り返しても、位置が文章の外に出たり重なったりしないこと。
    @Test func randomEditsStayConsistent() throws {
        var g = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            var s = Segment(text: "今日はとても良い天気です")
            for _ in 0..<30 {
                let n = s.length, a = Int.random(in: 0...n, using: &g), len = Int.random(in: 0...(n - a), using: &g)
                switch Int.random(in: 0..<4, using: &g) {
                case 0: s.replaceText(in: R(a, min(len, 3)), with: ["", "あ", "いう", "漢字だよ"].randomElement(using: &g)!)
                case 1: s.set([\.rate, \.pitch, \.volume, \.preSilence, \.postSilence].randomElement(using: &g)!, to: [nil, 0.5, 1.5].randomElement(using: &g)!, in: R(a, len))
                case 2: s.setReading(["", "ヨミ"].randomElement(using: &g)!, for: R(a, len))
                default: let (x, y) = s.split(at: a); try check(x); try check(y); let text = s.text; s = x; s.append(y); #expect(s.text == text)
                }
                try check(s)
                #expect(s.ranges.allSatisfy { !$0.settings.isEmpty })
            }
        }
    }
    @Test func splitAndJoin() throws {
        let (a, b) = sample.split(at: 4)
        #expect(a.text == "今日はと" && b.text == "ても良い天気" && a.id != b.id)
        #expect(a.ranges[0].range == R(3, 1) && b.ranges[0].range == R(0, 2) && a.readings.isEmpty && b.readings.isEmpty)
        var joined = a; joined.append(b)
        #expect(joined.text == sample.text && joined.ranges == sample.ranges)
    }
    /// 行間は、分けたら最後の部分に付き、つなげたら後ろの文章のものになる。
    @Test func gapStaysAtTheEnd() throws {
        let s = Segment(text: "一つ目。二つ目。三つ目。", settings: SpeechSettings(rate: 2, gapAfter: 1.5))
        let (a, b) = s.split(at: 4)
        #expect(a.settings == fast && b.settings.gapAfter == 1.5)
        #expect(s.sentences().map(\.settings.gapAfter) == [nil, nil, 1.5])
        var joined = s; joined.append(Segment(text: "四", settings: SpeechSettings(gapAfter: 0)))
        #expect(joined.settings.gapAfter == 0)
        let script = Script(settings: SpeechSettings(gapAfter: 2), segments: [s])
        #expect(try Script(data: script.data()) == script)
        let bad = Script(segments: [Segment(text: "あい", ranges: [StyledRange(location: 0, length: 1, settings: SpeechSettings(gapAfter: 1))])])
        #expect(throws: StudioError.self) { try Script(data: bad.data()) }
    }
}

@Suite struct DifferenceTests {
    private func diff(_ old: String, _ new: String, _ caret: Int) -> String { let d = TextEdit.difference(from: old, to: new, caret: caret); return "\(d.range.location),\(d.range.length),\(d.replacement)" }
    @Test func caretDecidesAmbiguousEdits() {
        #expect(diff("ああ", "あああ", 1) == "0,0,あ" && diff("ああ", "あああ", 3) == "2,0,あ")
        #expect(diff("ああ", "あ", 0) == "0,1," && diff("ああ", "あ", 1) == "1,1,")
        #expect(diff("abc", "aXYc", 3) == "1,1,XY" && diff("", "あ", 1) == "0,0,あ" && diff("abc", "", 0) == "0,3,")
        #expect(diff("😀", "😁", 2) == "0,2,😁" && diff("a😀b", "a😀😀b", 5) == "3,0,😀")
    }
    @Test func randomEditsReproduceTheText() {
        for _ in 0..<2000 {
            let old = String((0..<Int.random(in: 0...8)).map { _ in "あい😀a".randomElement()! })
            let starts = Array(old.indices) + [old.endIndex], i = starts.randomElement()!, j = starts.filter { $0 >= i }.randomElement()!
            let inserted = ["", "あ", "い😀", "aa"].randomElement()!, new = old.replacingCharacters(in: i..<j, with: inserted)
            let d = TextEdit.difference(from: old, to: new, caret: old[..<i].utf16.count + inserted.utf16.count)
            #expect((old as NSString).replacingCharacters(in: d.range, with: d.replacement) == new)
        }
    }
    @Test func sentencesKeepSettings() {
        var s = Segment(text: "一つ目。 二つ目！\n三つ目", settings: SpeechSettings(rate: 2, preSilence: 1, postSilence: 3))
        s.set(\.pitch, to: 1.2, in: R(5, 2)); s.setReading("サン", for: R(10, 1))
        let p = s.sentences()
        #expect(p.map(\.text) == ["一つ目。", "二つ目！", "三つ目"] && p[0].id == s.id && p[1].ranges.first?.range == R(0, 2) && p[2].readings.first?.range == R(0, 1))
        #expect(p.map(\.settings.preSilence) == [1, nil, nil] && p.map(\.settings.postSilence) == [nil, nil, 3] && p.allSatisfy { $0.settings.rate == 2 })
        #expect(Segment(text: "一つ").sentences().count == 1)
    }
}

@Suite struct RangeTests {
    @Test func overlappingSelectionsKeepOtherSettings() {
        var s = Segment(text: "0123456789")
        s.set(\.rate, to: 2, in: R(2, 4)); s.set(\.pitch, to: 1.2, in: R(4, 4))
        #expect(s.ranges == [StyledRange(location: 2, length: 2, settings: fast), StyledRange(location: 4, length: 2, settings: SpeechSettings(rate: 2, pitch: 1.2)), StyledRange(location: 6, length: 2, settings: high)])
        #expect(s.value(\.rate, in: R(2, 4)) == (2, false) && s.value(\.rate, in: R(0, 4)).mixed && s.value(\.rate, in: R(8, 2)) == (nil, false))
        s.set(\.pitch, to: nil, in: R(0, 10)); #expect(s.ranges == [StyledRange(location: 2, length: 4, settings: fast)])
        s.set(\.rate, to: nil, in: R(0, 10)); #expect(s.ranges.isEmpty)
    }
    @Test func silenceIsInsertedOnce() {
        var s = Segment(text: "0123456789")
        s.set(\.rate, to: 2, in: R(3, 2)); s.set(\.preSilence, to: 1, in: R(2, 5)); s.set(\.postSilence, to: 0.5, in: R(2, 5))
        #expect(s.ranges.compactMap(\.settings.preSilence) == [1] && s.ranges.compactMap(\.settings.postSilence) == [0.5])
        #expect(s.value(\.preSilence, in: R(2, 5)).value == 1 && s.value(\.postSilence, in: R(2, 5)).value == 0.5)
    }
    @Test func readingReplacesOverlap() {
        var s = Segment(text: "nasnebianです")
        s.setReading("ナスネ", for: R(0, 5)); s.setReading("ナスネビアン", for: R(0, 9))
        #expect(s.readings == [Reading(location: 0, length: 9, original: "nasnebian", reading: "ナスネビアン")])
        s.setReading(nil, for: R(0, 9)); #expect(s.readings.isEmpty)
    }
}

@Suite struct ScriptTests {
    @Test func roundTripAndDefaults() throws {
        var s = Script(title: "題", settings: fast, segments: [Segment(text: "a", enabled: false), Segment(text: "b", readings: [Reading(location: 0, length: 1, original: "b", reading: "")])])
        s.dictionaries = ["x"]
        #expect(try Script(data: s.data()) == s)
        let minimal = try Script(data: Data(#"{"version":1,"segments":[{"text":"こんにちは。"}]}"#.utf8))
        #expect(minimal.voice == "sakura" && minimal.segments[0].enabled && minimal.dictionaries == nil)
        #expect(try Script(data: Data(#"{"version":1,"segments":[]}"#.utf8)).segments.count == 1)
        let same = try Script(data: Data(#"{"version":1,"segments":[{"id":"a","text":"1"},{"id":"a","text":"2"}]}"#.utf8))
        #expect(Set(same.segments.map(\.id)).count == 2)
    }
    @Test(arguments: [#"{"version":99,"segments":[]}"#, "{}", "x", #"{"version":1,"segments":[{"text":"ab","ranges":[{"location":1,"length":5,"settings":{}}]}]}"#,
                      #"{"version":1,"segments":[{"text":"ab","readings":[{"location":0,"length":1,"original":"z","reading":"y"}]}]}"#])
    func brokenFilesAreRejected(json: String) { #expect(throws: StudioError.self) { try Script(data: Data(json.utf8)) } }

    @Test func requestSkipsSilentSegments() {
        let s = Script(segments: [Segment(text: "a"), Segment(text: "b", enabled: false), Segment(text: "  ")])
        #expect(s.request(for: s.segments).segments.map(\.text) == ["a"])
    }
    @Test func waitingLines() throws {
        let s = Script(settings: SpeechSettings(rate: 2), segments: [Segment(text: "a"), Segment(wait: 2.5), Segment(text: "b", enabled: false)])
        #expect(try Script(data: s.data()) == s)
        #expect(!s.segments[1].isSpoken && s.segments.map(\.isPlayed) == [true, true, false])
        let parts = try JSONSerialization.jsonObject(with: JSONEncoder().encode(s.request(for: s.segments).segments)) as! [[String: Any]]
        #expect(parts.count == 2 && parts[0]["wait"] == nil && parts[0]["text"] as? String == "a")
        #expect(parts[1].count == 1 && parts[1]["wait"] as? Double == 2.5, "待つ行は秒数だけを送る")
        #expect(!String(decoding: try Script(segments: [Segment(text: "a")]).data(), as: UTF8.self).contains("wait"), "ふつうの行の書き方は変えない")
        let hand = try Script(data: Data(#"{"version":1,"segments":[{"text":"a"},{"wait":3,"enabled":false,"settings":{"rate":2}}]}"#.utf8)).segments[1]
        #expect(hand.wait == 3 && hand.isPlayed && hand.settings.isEmpty, "画面に出ない設定は残さない")
        for bad in [#"{"wait":-1}"#, #"{"wait":601}"#, #"{"wait":1,"text":"a"}"#, #"{"wait":"1"}"#, "{}"] {
            #expect(throws: StudioError.self) { try Script(data: Data(#"{"version":1,"segments":[\#(bad)]}"#.utf8)) }
        }
        #expect(Segment(wait: 1).sentences().count == 1)
    }
    @Test func sentences() {
        #expect(SentenceSplitter.split("一。二！？三\n\n四") == ["一。", "二！？", "三", "四"])
        #expect(SentenceSplitter.split("「はい。」と言った。次。") == ["「はい。」と言った。", "次。"])
        #expect(SentenceSplitter.split("値は3.14です") == ["値は3.14です"] && SentenceSplitter.split(" \n").isEmpty)
    }
    @Test func textLinesBecomeSegments() throws {
        let s = try Script(title: "題", text: "一行目。続きも同じ行。\r\n\r\n  \u{3000}字下げ「はい。」\t\n \u{3000}\n句点なし\r最後")
        #expect(s.segments.map(\.text) == ["一行目。続きも同じ行。", "字下げ「はい。」", "句点なし", "最後"])
        #expect(Set(s.segments.map(\.id)).count == 4 && s.segments.allSatisfy { $0.enabled && $0.settings.isEmpty && $0.ranges.isEmpty && $0.readings.isEmpty })
        #expect(s.title == "題" && s.voice == "sakura" && s.settings.isEmpty && s.dictionaries == nil, "設定は標準のまま")
        #expect(try Script(data: s.data()) == s)
        #expect(throws: StudioError("文章がありません")) { try Script(title: "題", text: " \n\n") }
    }
    @Test func textFileEncodings() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("studio-text-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("台本 1.txt"), text = "髙橋さん、①です。\n二行目", bom = Data([0xEF, 0xBB, 0xBF])
        func write(_ d: Data?) throws -> Script { try #require(d).write(to: url); return try Script(textFile: url) }
        for d in [Data(text.utf8), bom + Data(text.utf8), text.data(using: .utf16), text.data(using: .shiftJIS)] {
            let s = try write(d)
            #expect(s.segments.map(\.text) == ["髙橋さん、①です。", "二行目"] && s.title == "台本 1")
        }
        #expect(throws: StudioError.self) { try write(Data()) }
        #expect(throws: StudioError.self) { try write(bom) }
        #expect(throws: StudioError.self) { try write(Data([0x81, 0xFF, 0xFD, 0xFF])) }
        #expect(throws: StudioError("ファイルを読めません")) { try Script(textFile: folder.appendingPathComponent("無い.txt")) }
    }
    @Test func history() {
        var h = History<Int>(); let t = Date()
        h.record(0, key: "a", at: t); h.record(1, key: "a", at: t + 1); h.record(2, key: "b", at: t + 1)
        #expect(h.undo(3) == 2 && h.undo(2) == 0 && h.undo(0) == nil && h.redo(0) == 2 && h.redo(2) == 3)
    }
    @Test func fileNames() {
        #expect(ExportNaming.sanitize("a/b:c") == "a_b_c" && ExportNaming.sanitize("..") == "名称未設定")
        #expect(ExportNaming.files(base: "台本", segments: [Segment(text: "こんにちは。"), Segment(text: "a/b")]) == ["台本_001_こんにちは.wav", "台本_002_a_b.wav"])
    }
}

/// 実際のエンジンを使う。先に Engine のリリースビルドが必要。
@Suite struct EngineClientTests {
    private func client(idle: Int = 60) -> EngineClient {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return EngineClient(executable: root.appendingPathComponent("Engine/.build/release/sirivoice"),
                            dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("studio-test-\(UUID().uuidString)").path, idleTimeout: idle)
    }
    @Test func dictionaryPreviewAndExport() async throws {
        let c = client(); defer { Task { await c.shutdown() } }
        #expect(try await c.voices().contains { $0.isDefault && $0.name == "Sakura" })
        try await c.save(PronunciationDictionary(id: "main", name: "共通", rules: [DictionaryRule(from: "nasne", to: "ナスネ")]))
        #expect(try await c.dictionaries().first?.rules.first?.to == "ナスネ")
        let p = try await c.preview("nasneです", readings: [], dictionaries: nil)
        #expect(p.converted == "ナスネです" && p.words.first?.source == .dictionary)
        // 一部分だけの試聴でも、文章全体の中と同じ読みになること。
        let long = Segment(text: "nasneとnasnebian"), words = try await c.preview(long.text, readings: [], dictionaries: nil).words
        func reading(_ r: NSRange) async throws -> String { let s = long.slice(r, words: words); return try await c.preview(s.text, readings: s.readings, dictionaries: nil).converted }
        #expect(try await reading(R(6, 5)) == "nasne")
        #expect(try await reading(R(0, 6)) == "ナスネと")
        var s = Segment(text: "とても良い。"); s.set(\.pitch, to: 1.2, in: R(0, 3)); s.setReading("ヨイ", for: R(3, 2))
        let script = Script(segments: [s]), url = FileManager.default.temporaryDirectory.appendingPathComponent("studio-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try await c.export(script.request(for: script.segments), to: url).duration > 0.5)
        #expect(try Data(contentsOf: url).prefix(4) == Data("RIFF".utf8))
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o644)
        // 行間は、読まない文章をとばして数え、つないだ音声だけに入る。
        func length(_ segments: [Segment], _ all: SpeechSettings = .init()) async throws -> Double { try await c.export(Script(settings: all, segments: segments).request(for: segments), to: url).duration }
        let one = Segment(text: "一つ目。", settings: SpeechSettings(gapAfter: 2)), off = Segment(text: "読まない。", enabled: false, settings: SpeechSettings(gapAfter: 9)), two = Segment(text: "二つ目。")
        let parts = try await length([one]) + length([two])
        #expect(try await abs(length([one, off, two]) - parts - 2) < 0.1)
        #expect(try await abs(length([two, one], SpeechSettings(gapAfter: 1)) - parts - 1) < 0.1)
        #expect(try await abs(length([one, Segment(wait: 1.5), two]) - parts - 3.5) < 0.1, "行間と待つ時間は足し合わせる")
        #expect(try await abs(length([two, Segment(wait: 1.5), one, Segment(wait: 1)]) - parts - 2.5 - 2) < 0.1, "最後の待つ行も入る")
        await #expect(throws: StudioError.self) { _ = try await c.export(Script(voice: "nobody").request(for: [s]), to: url) }
        try await c.removeDictionary("main")
    }
    @Test func restartsAfterIdleExit() async throws {
        let c = client(idle: 1); defer { Task { await c.shutdown() } }
        _ = try await c.status()
        for _ in 0..<60 where await c.isRunning { try await Task.sleep(for: .milliseconds(100)) }
        #expect(await !c.isRunning)
        #expect(try await c.status().available)
    }
    @Test func doesNotStartAfterShutdown() async throws {
        let c = client()
        _ = try await c.status(); await c.shutdown()
        await #expect(throws: CancellationError.self) { _ = try await c.status() }
        #expect(await !c.isRunning)
    }
    @Test func cancelStopsSynthesis() async throws {
        let c = client(); defer { Task { await c.shutdown() } }
        let script = Script(segments: (1...300).map { Segment(text: "これは\($0)番目の文章です。") }), url = FileManager.default.temporaryDirectory.appendingPathComponent("studio-\(UUID().uuidString).wav")
        let task = Task { try await c.export(script.request(for: script.segments), to: url) }
        for _ in 0..<50 { if try await !c.status().syntheses.isEmpty { break }; try await Task.sleep(for: .milliseconds(50)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        for _ in 0..<60 { if try await c.status().syntheses.isEmpty { break }; try await Task.sleep(for: .milliseconds(50)) }
        #expect(try await c.status().syntheses.isEmpty && !FileManager.default.fileExists(atPath: url.path))
    }
    @Test func missingEngineIsExplained() async {
        await #expect(throws: StudioError.self) { _ = try await EngineClient(executable: URL(fileURLWithPath: "/nonexistent")).status() }
    }
}
