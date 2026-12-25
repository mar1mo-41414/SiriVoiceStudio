import AppKit
@testable import SiriVoiceStudio
import StudioCore
import SwiftUI
import Testing

/// 実際のウィンドウに編集画面を載せて、キー入力と同じ経路で操作する。
@Suite(.serialized) @MainActor struct EditorTests {
    @MainActor final class Harness {
        let model: AppModel, window: NSWindow
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("studio-app-\(UUID().uuidString)")
        /// 設定も一時フォルダに置き、~/Library/Preferences に残さない。
        var suite: String { folder.appendingPathComponent("preferences").path }
        var document: SiriVoiceStudio.Document { model.current! }

        init(_ segments: [Segment], inspector: Bool = false) throws {
            _ = NSApplication.shared
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            model = AppModel(defaults: UserDefaults(suiteName: folder.appendingPathComponent("preferences").path)!, engine: EngineClient(executable: root.appendingPathComponent("Engine/.build/release/sirivoice"), dataDirectory: folder.path, idleTimeout: 20))
            let file = folder.appendingPathComponent("a.sirivoice")
            try Script(title: "t", settings: SpeechSettings(volume: 0), segments: segments).data().write(to: file)
            model.open([file])
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let d = model.current!
            window.contentView = NSHostingView(rootView: HStack(spacing: 0) { ScriptEditor(document: d); if inspector { InspectorView(document: d).frame(width: 320) } }.environment(model))
            window.layoutIfNeeded(); RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        private func runLoop() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
        /// 画面の更新を進める。メインキューに積まれた処理は、ここで一度譲らないと実行されない。
        func spin(_ seconds: Double = 0.1) async {
            let end = Date(timeIntervalSinceNow: seconds)
            while Date() < end { runLoop(); try? await Task.sleep(for: .milliseconds(5)) }
        }
        /// 条件が成り立つまで待つ。エンジンとの通信も進むよう、メインスレッドは譲る。
        func wait(_ seconds: Double = 10, _ done: () -> Bool) async -> Bool {
            let end = Date(timeIntervalSinceNow: seconds)
            while !done() { if Date() > end { return false }; await spin(0.03) }
            return true
        }
        func all<T: NSView>(_ type: T.Type, in view: NSView? = nil) -> [T] { let v = view ?? window.contentView!; return (v as? T).map { [$0] } ?? v.subviews.flatMap { all(type, in: $0) } }
        func editor(_ text: String) -> SegmentNSTextView { all(SegmentNSTextView.self).first { $0.string == text }! }
        var focused: SegmentNSTextView? { window.firstResponder as? SegmentNSTextView }
        func focus(_ text: String, _ location: Int, _ length: Int = 0) async -> SegmentNSTextView {
            let v = editor(text); window.makeFirstResponder(v); v.setSelectedRange(NSRange(location: location, length: length)); await spin(); return v
        }
        var texts: [String] { document.script.segments.map(\.text) }
        func close() async { model.stop(); await model.shutdown(); window.close(); try? FileManager.default.removeItem(at: folder) }
    }
    private let none = NSRange(location: NSNotFound, length: 0)

    @Test func typingAndUndo() async throws {
        let h = try Harness([Segment(text: "今日は良い天気", ranges: [StyledRange(location: 3, length: 2, settings: SpeechSettings(rate: 2))])])
        let v = await h.focus("今日は良い天気", 3)
        v.insertText("とても", replacementRange: none); await h.spin()
        #expect(h.texts == ["今日はとても良い天気"] && h.document.script.segments[0].ranges[0].location == 6 && h.document.isDirty)
        #expect(v.selectedRange().location == 6)
        #expect(v.textStorage?.attribute(.backgroundColor, at: 6, effectiveRange: nil) != nil && v.textStorage?.attribute(.backgroundColor, at: 5, effectiveRange: nil) == nil)
        h.document.undo(); await h.spin()
        #expect(v.string == "今日は良い天気" && !h.document.isDirty)
        h.document.redo(); await h.spin()
        #expect(v.string == "今日はとても良い天気")
        await h.close()
    }

    /// 変換中に画面が更新されても、入力中の文字を壊さず、確定したときに 1 回だけ反映する。
    @Test func japaneseInputMethod() async throws {
        let h = try Harness([Segment(text: "これはです。", ranges: [StyledRange(location: 3, length: 2, settings: SpeechSettings(rate: 2))])])
        let v = await h.focus("これはです。", 3), id = h.document.script.segments[0].id
        for s in ["か", "かん", "かんじ", "漢字"] {
            v.setMarkedText(s, selectedRange: NSRange(location: (s as NSString).length, length: 0), replacementRange: none)
            h.document.editSegment(id) { $0.settings.rate = Double(s.utf16.count) }  // 変換中に別の設定が変わった場合
            h.document.conversions[id] = nil
            await h.spin()
            #expect(v.hasMarkedText() && v.string == "これは\(s)です。" && h.texts == ["これはです。"])
        }
        v.insertText("漢字", replacementRange: none); await h.spin()
        #expect(!v.hasMarkedText() && h.texts == ["これは漢字です。"] && h.document.script.segments[0].ranges[0].range == NSRange(location: 5, length: 2))
        // 変換を取り消した場合は、何も変わらない。
        v.setMarkedText("あ", selectedRange: NSRange(location: 1, length: 0), replacementRange: none); await h.spin()
        v.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: none); await h.spin()
        #expect(h.texts == ["これは漢字です。"] && v.string == "これは漢字です。")
        await h.close()
    }

    @Test func returnSplitsAndBackspaceJoins() async throws {
        let h = try Harness([Segment(text: "一つ目二つ目"), Segment(text: "最後")])
        (await h.focus("一つ目二つ目", 3)).doCommand(by: #selector(NSResponder.insertNewline(_:))); await h.spin(0.2)
        #expect(h.texts == ["一つ目", "二つ目", "最後"] && h.focused?.string == "二つ目" && h.focused?.selectedRange().location == 0)
        h.focused?.insertText("→", replacementRange: none); await h.spin()
        #expect(h.texts == ["一つ目", "→二つ目", "最後"])
        h.focused?.setSelectedRange(NSRange(location: 0, length: 0))
        h.focused?.doCommand(by: #selector(NSResponder.deleteBackward(_:))); await h.spin(0.2)
        #expect(h.texts == ["一つ目→二つ目", "最後"] && h.focused?.selectedRange().location == 3)
        h.focused?.doCommand(by: #selector(NSResponder.deleteBackward(_:))); await h.spin()
        #expect(h.texts == ["一つ→二つ目", "最後"])
        (await h.focus("最後", 2)).doCommand(by: #selector(NSResponder.insertNewline(_:))); await h.spin(0.2)
        #expect(h.texts == ["一つ→二つ目", "最後", ""] && h.focused?.string == "")
        await h.close()
    }

    /// 手ぶれで少し動いても、番号のクリックで選択できることを実際のマウスイベントで確かめる。
    @Test func clickingTheNumberSelects() async throws {
        let h = try Harness(["a", "b", "c", "d"].map { Segment(id: $0, text: $0) })
        func click(_ text: String) async {
            let e = h.editor(text), r = e.convert(e.bounds, to: nil), p = NSPoint(x: r.minX - 25, y: r.midY)
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
                h.window.sendEvent(NSEvent.mouseEvent(with: t, location: NSPoint(x: p.x + (t == .leftMouseDown ? 0 : 3), y: p.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: h.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseUp ? 0 : 1)!)
                await h.spin()
            }
        }
        h.window.setFrameOrigin(NSPoint(x: -8000, y: -8000)); h.window.orderFrontRegardless()  // 表示されていないとクリックが届かない
        _ = await h.focus("a", 0)
        await click("c"); #expect(h.document.selectedIDs == ["c"] && h.document.focusedID == nil && h.focused == nil)
        await click("a"); #expect(h.document.selectedIDs == ["a"])
        h.document.select("c", extend: true, toggle: false); #expect(h.document.selectedIDs == ["a", "b", "c"])
        h.document.select("b", extend: false, toggle: true); #expect(h.document.selectedIDs == ["a", "c"])
        await h.close()
    }

    @Test func arrowsMoveBetweenSegments() async throws {
        let h = try Harness([Segment(text: "あいう"), Segment(text: "かきく")])
        (await h.focus("あいう", 1)).doCommand(by: #selector(NSResponder.moveDown(_:))); await h.spin(0.2)
        #expect(h.focused?.string == "かきく")
        h.focused?.doCommand(by: #selector(NSResponder.moveUp(_:))); await h.spin(0.2)
        #expect(h.focused?.string == "あいう")
        await h.close()
    }

    @Test func rowHeightFollowsText() async throws {
        let h = try Harness([Segment(text: "短い")])
        let v = await h.focus("短い", 2), before = v.frame.height
        v.insertText(String(repeating: "長い文章です。", count: 30), replacementRange: none); await h.spin(0.3)
        #expect(v.frame.height > before * 2)
        let grown = v.frame.height
        v.setMarkedText(String(repeating: "変換中の文字", count: 40), selectedRange: NSRange(location: 0, length: 0), replacementRange: none); await h.spin(0.3)
        #expect(v.frame.height > grown)
        await h.close()
    }

    /// 文字が欄の幅いっぱいに並び、欄からはみ出したり、次の行に重なったりしていないこと。
    private func expectTidy(_ h: Harness, _ what: String) {
        var bottom = CGFloat.infinity
        for v in h.all(SegmentNSTextView.self).sorted(by: { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }) {
            let c = v.textContainer!, r = v.convert(v.bounds, to: nil)
            v.layoutManager!.ensureLayout(for: c)
            #expect(abs(c.size.width - v.frame.width) < 1, "\(what): 折り返す幅 \(c.size.width) が欄の幅 \(v.frame.width) と違う")
            #expect(v.layoutManager!.usedRect(for: c).height <= v.frame.height, "\(what): 文字が欄からはみ出している")
            #expect(r.maxY <= bottom + 0.5, "\(what): 前の行と重なっている")
            bottom = r.minY
        }
    }
    @Test func layoutSurvivesSettingChanges() async throws {
        let h = try Harness([Segment(text: "おはようございます。もう昼なので、おそようですね。"), Segment(text: String(repeating: "長い文章です。", count: 20)), Segment(text: "")], inspector: true)
        await h.spin(0.3); expectTidy(h, "開いた直後")
        h.document.select(h.document.script.segments[0].id, extend: false, toggle: false)
        h.document.setValue(\.rate, 1.1); await h.spin(0.3); expectTidy(h, "速度を変えた")
        for p in [\SpeechSettings.pitch, \.volume, \.preSilence, \.postSilence, \.gapAfter] { h.document.setValue(p, 1.2) }
        await h.spin(0.3); expectTidy(h, "全部の設定を付けた")
        h.document.setValue(\.rate, nil); h.document.undo(); await h.spin(0.3); expectTidy(h, "取り消した")
        _ = await h.focus(h.texts[1], 2, 5); h.document.setValue(\.rate, 0.7); await h.spin(0.3); expectTidy(h, "一部分だけ変えた")
        for width in [700.0, 1500, 900] { h.window.setContentSize(NSSize(width: width, height: 900)); await h.spin(0.3); expectTidy(h, "ウィンドウの幅を\(width)にした") }
        await h.close()
    }

    @Test func selectedCharactersGetTheirOwnSettings() async throws {
        let h = try Harness([Segment(text: "今日はとても良い"), Segment(text: "次の文章")])
        let v = await h.focus("今日はとても良い", 3, 3), id = h.document.script.segments[0].id
        #expect(h.document.target == .range(id, NSRange(location: 3, length: 3)))
        h.document.setValue(\.rate, 1.5); h.document.setValue(\.pitch, 1.2); await h.spin()
        #expect(h.document.script.segments[0].ranges == [StyledRange(location: 3, length: 3, settings: SpeechSettings(rate: 1.5, pitch: 1.2))])
        #expect(v.selectedRange() == NSRange(location: 3, length: 3) && h.document.value(\.rate).value == 1.5)
        _ = await h.focus("次の文章", 0); await h.spin()
        #expect(h.document.target == .segments([h.document.script.segments[1].id]) && v.selectedRange().length == 0)
        h.document.setValue(\.volume, 0.5)
        #expect(h.document.script.segments.map(\.settings.volume) == [nil, 0.5])
        await h.close()
    }

    /// 右側の一覧で読みを書き換えると、その単語だけが変わること。空にすると戻ること。
    @Test func readingIsEditedInTheWordList() async throws {
        let h = try Harness([Segment(text: "nasneをnasnebianにします。")], inspector: true)
        func field(_ value: String) -> NSTextField? { h.all(NSTextField.self).first { $0.isEditable && $0.stringValue == value } }
        func type(_ text: String, into f: NSTextField) async {
            h.window.makeFirstResponder(f); await h.spin()
            let e = f.currentEditor() as! NSTextView
            e.selectAll(nil); e.insertText(text, replacementRange: none); await h.spin()
            e.doCommand(by: #selector(NSResponder.insertNewline(_:))); await h.spin()
        }
        #expect(await h.wait { field("nasnebian") != nil })
        await type("ナスネビアン", into: try #require(field("nasnebian")))
        #expect(h.document.script.segments[0].readings == [Reading(location: 6, length: 9, original: "nasnebian", reading: "ナスネビアン")])
        let id = h.document.script.segments[0].id
        #expect(await h.wait { h.document.conversions[id]?.converted == "nasneをナスネビアンにします。" })
        #expect(h.texts == ["nasneをnasnebianにします。"], "台本の文章は変わらない")
        #expect(h.editor("nasneをnasnebianにします。").textStorage?.attribute(.underlineColor, at: 6, effectiveRange: nil) as? NSColor == .systemOrange)
        #expect(await h.wait { field("ナスネビアン") != nil })
        await type("", into: try #require(field("ナスネビアン")))
        #expect(h.document.script.segments[0].readings.isEmpty)
        await h.close()
    }

    @Test func dictionaryIsSharedByAllSegments() async throws {
        let h = try Harness([Segment(text: "nasneです。"), Segment(text: "nasneとnasnebian")])
        await h.model.connect()
        let d = h.model.addDictionary("共通")
        h.model.register("nasne", as: "ナスネ", in: d); h.model.register("nasnebian", as: "ナスネビアン", in: d)
        let ids = h.document.script.segments.map(\.id)
        #expect(await h.wait { h.document.conversions[ids[1]]?.converted == "ナスネとナスネビアン" && h.document.conversions[ids[0]]?.converted == "ナスネです。" })
        #expect(h.texts == ["nasneです。", "nasneとnasnebian"])
        await h.close()
    }

    @Test func playbackFollowsSegments() async throws {
        let h = try Harness([Segment(text: "一つ目です。"), Segment(text: "読まない。", enabled: false), Segment(text: "三つ目です。")])
        let ids = h.document.script.segments.map(\.id)
        var seen: [String] = []
        h.model.playAll()
        #expect(await h.wait { if let s = h.model.playback?.segmentID, seen.last != s { seen.append(s) }; return h.model.playback?.status.state == "finished" })
        #expect(seen == [ids[0], ids[2]] && h.model.alert == nil)
        // 続けて押しても、最後に押した再生だけが残る。
        h.model.playAll(); h.model.playWholeSegment(ids[1]); h.model.playWholeSegment(ids[2])
        #expect(await h.wait { h.model.playback?.isActive == true && h.model.playback?.ids == [ids[2]] })
        h.model.togglePause()
        #expect(await h.wait { h.model.playback?.status.state == "paused" })
        h.model.stop()
        #expect(await h.wait { h.model.playback == nil })
        await h.close()
    }

    /// 行間は複数の文章にまとめて付けられ、確かめるときは次に読む文章まで続けて再生する。
    @Test func gapBetweenLines() async throws {
        let h = try Harness(["一つ目です。", "二つ目です。", "読まない。", "四つ目です。"].map { Segment(text: $0, enabled: $0 != "読まない。") }, inspector: true)
        let ids = h.document.script.segments.map(\.id), gap = SettingItem.gap.path
        h.document.selectedIDs = [ids[0], ids[1]]
        h.document.setValue(gap, 0.8); await h.spin()
        #expect(h.document.script.segments.map(\.settings.gapAfter) == [0.8, 0.8, nil, nil] && h.document.script.segments[0].settings.summary == "次の行までの間隔 0.8秒")
        #expect(h.document.value(gap).value == 0.8 && h.document.inherited(gap) == nil)
        h.document.edit { $0.settings.gapAfter = 0.3 }; #expect(h.document.inherited(gap) == 0.3)
        h.document.selectedIDs = [ids[1]]; h.model.playWithNext()
        #expect(await h.wait { h.model.playback?.ids == [ids[1], ids[3]] && h.model.playback?.status.state == "finished" })
        h.document.selectedIDs = [ids[3]]; h.model.playWithNext()
        #expect(await h.wait { h.model.playback?.ids == [ids[3]] && h.model.playback?.status.state == "finished" }, "最後の文章では、その文章だけ")
        h.model.playAll()
        #expect(await h.wait { h.model.playback?.ids == [ids[0], ids[1], ids[3]] && h.model.playback?.status.state == "finished" })
        #expect(h.model.alert == nil)
        await h.close()
    }

    /// 待つ行は秒数だけを持ち、欄に打った値で待つ。文章の設定や読み上げの切り替えは影響しない。
    @Test func waitingLines() async throws {
        let h = try Harness([Segment(text: "一つ目です。"), Segment(text: "二つ目です。")], inspector: true), d = h.document
        func field() -> NSTextField? { h.window.firstResponder.flatMap { ($0 as? NSTextView)?.delegate as? NSTextField } }
        func type(_ text: String, enter: Bool = true) async {
            guard let e = field()?.currentEditor() as? NSTextView else { Issue.record("秒数の欄に移っていない"); return }
            e.selectAll(nil); e.insertText(text, replacementRange: none); await h.spin()
            if enter { e.doCommand(by: #selector(NSResponder.insertNewline(_:))); await h.spin() }
        }
        _ = await h.focus("一つ目です。", 2)
        d.addWait(); await h.spin(0.3)
        #expect(d.script.segments.map(\.wait) == [nil, 1, nil] && h.focused == nil && field()?.stringValue == "1")
        let ids = d.script.segments.map(\.id), wait = ids[1]
        #expect(d.target == .waits([wait]) && h.all(NSTextField.self).filter(\.isEditable).map(\.stringValue) == ["1", "1"], "値の欄は、行の中と右側の待つ時間だけ")
        await type("2.5"); #expect(d.segment(wait)?.wait == 2.5)
        await type("３"); #expect(d.segment(wait)?.wait == 3, "全角の数字")
        await type("9999"); #expect(d.segment(wait)?.wait == 600)
        await type(""); #expect(d.segment(wait)?.wait == 600)
        await type("0.4"); #expect(d.segment(wait)?.wait == 0.4)

        d.selectedIDs = Set(ids); await h.spin()
        #expect(d.target == .segments([ids[0], ids[2]]))
        d.setValue(\.volume, 0); #expect(d.value(\.volume).value == 0 && d.segment(wait)?.settings.isEmpty == true)

        (await h.focus("一つ目です。", 6)).doCommand(by: #selector(NSResponder.moveDown(_:))); await h.spin(0.2)
        #expect(h.focused?.string == "二つ目です。", "↓ は次の文章に移る")
        h.focused?.setSelectedRange(NSRange(location: 0, length: 0)); h.focused?.doCommand(by: #selector(NSResponder.deleteBackward(_:))); await h.spin()
        #expect(d.script.segments.map(\.id) == ids && h.texts == ["一つ目です。", "", "二つ目です。"], "待つ行にはつながらない")
        d.selectedIDs = [wait]; d.addSegment(); await h.spin(0.2)
        #expect(d.script.segments.count == 4 && h.focused?.string == "")
        h.focused?.doCommand(by: #selector(NSResponder.deleteBackward(_:))); await h.spin(0.2)
        #expect(d.script.segments.map(\.id) == ids && d.target == .waits([wait]), "空の行は消える")

        // 打っただけで確定していない秒数も、再生に使う。
        await type("0.7", enter: false); h.model.playAll()
        #expect(d.segment(wait)?.wait == 0.7)
        var seen: [String] = []
        #expect(await h.wait { if let s = h.model.playback?.segmentID, seen.last != s { seen.append(s) }; return h.model.playback?.status.state == "finished" })
        #expect(seen == ids, "待っている間は、待つ行を再生中として示す")
        d.selectedIDs = [ids[0]]; h.model.playWithNext()
        #expect(await h.wait { h.model.playback?.ids == ids && h.model.playback?.status.state == "finished" })
        #expect(h.model.alert == nil)
        d.selectedIDs = [wait]; h.model.playSelection()
        #expect(await h.wait { h.model.alert != nil }, "待つ行だけでは再生しない"); h.model.alert = nil

        #expect(h.model.save() && (try Script(data: Data(contentsOf: d.url!))) == d.script)
        d.undo(); #expect(d.segment(wait)?.wait != 0.7)
        await h.close()
    }

    @Test func savingAndReopening() async throws {
        let h = try Harness([Segment(text: "元の文章")])
        h.document.editSegment(h.document.script.segments[0].id) { $0.text = "変えた文章"; $0.settings.rate = 1.3 }
        let item = h.model.items[0]
        #expect(h.model.isDirty(item) && h.model.save() && !h.model.isDirty(item))
        let again = AppModel(defaults: UserDefaults(suiteName: h.suite)!, engine: h.model.engine)
        #expect(again.current?.script == h.document.script && again.items.count == 1, "次に起動したとき、最後の台本が開く")
        try FileManager.default.removeItem(at: item.url!)
        let missing = AppModel(defaults: UserDefaults(suiteName: h.suite)!, engine: h.model.engine)
        let gone = try #require(missing.items.first { $0.url != nil })
        #expect(missing.isMissing(gone) && missing.current?.isEmpty == true)
        missing.open(gone.id)
        #expect(missing.alert != nil)
        await h.close()
    }

    @Test func scriptFromTextFile() async throws {
        let h = try Harness([Segment(text: "前の台本")]), m = h.model, file = h.folder.appendingPathComponent("朝の挨拶.txt")
        try Data("おはようございます。今日も一日。\n\n次の行\n".utf8).write(to: file)
        m.newScript()
        #expect(m.current?.isEmpty == true && m.current?.isDirty == false && m.items.count == 2)
        m.createScript(fromText: file)
        let d = try #require(m.current)
        #expect(d.script.title == "朝の挨拶" && h.texts == ["おはようございます。今日も一日。", "次の行"] && m.items.count == 2, "空の台本は置き換わる")
        #expect(d.url == nil && d.isDirty && m.isDirty(m.items[0]), "保存するまでは未保存として扱う")
        let target = h.folder.appendingPathComponent("朝の挨拶.sirivoice")
        try d.save(to: target)
        let written = try Script(data: Data(contentsOf: target))
        #expect(!d.isDirty && written == d.script)
        #expect(try String(contentsOf: file, encoding: .utf8).hasPrefix("おはよう"), "元のテキストは変えない")

        try Data("\n".utf8).write(to: file)
        m.createScript(fromText: file)
        #expect(m.alert?.contains("文章がありません") == true && m.current === d, "作れないときは、開いている台本のまま")
        m.alert = nil
        await h.close()
    }

    /// 設定した保存先は、台本と音声で別々に効き、書き出しの画面で別の場所を選んでも変わらない。
    @Test func defaultFolders() async throws {
        let h = try Harness([Segment(text: "文章")]), m = h.model, beside = h.document.url!.deletingLastPathComponent()
        func make(_ name: String) throws -> URL { let u = h.folder.appendingPathComponent(name, isDirectory: true); try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }
        func path(_ s: AppModel.StartFolder) -> String? { s.url?.standardizedFileURL.path }
        let scripts = try make("台本 置き場"), audio = try make("音声"), other = try make("別の場所")
        let unsaved = SiriVoiceStudio.Document(id: UUID(), script: Script(), url: nil)

        #expect(m.folders.isEmpty && path(m.saveFolder(for: h.document)) == beside.path && path(m.exportFolder(for: h.document)) == beside.path, "指定なしなら台本のある場所")
        #expect(m.saveFolder(for: unsaved) == .init() && m.exportFolder(for: unsaved) == .init())
        m.rememberExportFolder(other)
        #expect(path(m.exportFolder(for: unsaved)) == other.path, "指定なしなら前回書き出した場所")

        m.setFolder(.script, scripts)
        #expect(path(m.saveFolder(for: unsaved)) == scripts.path && path(m.saveFolder(for: h.document)) == scripts.path)
        #expect(path(m.exportFolder(for: unsaved)) == other.path, "台本の設定は音声に影響しない")
        m.setFolder(.audio, audio); m.rememberExportFolder(other)
        #expect(path(m.exportFolder(for: unsaved)) == audio.path, "書き出しの画面で別の場所を選んでも、次は設定した場所に戻る")

        let again = AppModel(defaults: UserDefaults(suiteName: h.suite)!, engine: m.engine)
        #expect(path(again.saveFolder(for: unsaved)) == scripts.path && path(again.exportFolder(for: unsaved)) == audio.path, "次の起動でも残る")

        try FileManager.default.removeItem(at: scripts); try FileManager.default.removeItem(at: audio)
        #expect(m.saveFolder(for: h.document).missing?.path == scripts.path && path(m.saveFolder(for: h.document)) == beside.path)
        #expect(m.exportFolder(for: h.document).missing?.path == audio.path && m.exportFolder(for: h.document).url == nil, "無くなっていたら、勝手に別の場所へ書き出さない")
        try Data().write(to: audio)
        #expect(m.exportFolder(for: h.document).url == nil, "同じ名前のファイルはフォルダとして扱わない")

        m.setFolder(.script, nil); m.setFolder(.audio, nil)
        #expect(AppModel(defaults: UserDefaults(suiteName: h.suite)!, engine: m.engine).folders.isEmpty)
        #expect(m.saveFolder(for: h.document).missing == nil && path(m.exportFolder(for: h.document)) == other.path)
        await h.close()
    }

    /// 一部分だけの試聴と書き出しに渡す文章。前後につながる語は、辞書で勝手に変わらないようにする。
    @Test func selectedPartKeepsItsReading() async throws {
        let h = try Harness([Segment(text: "nasneとnasnebian")])
        await h.model.connect()
        let d = h.model.addDictionary("共通"); h.model.register("nasne", as: "ナスネ", in: d); await h.model.saveDictionaries()
        _ = await h.focus("nasneとnasnebian", 6, 5)
        #expect(try await h.model.selectedParts(of: h.document).map { [$0.text, $0.readings.first?.reading] } == [["nasne", "nasne"]])
        _ = await h.focus("nasneとnasnebian", 0, 6)
        #expect(try await h.model.selectedParts(of: h.document).map { [$0.text, $0.readings.first?.reading] } == [["nasneと", "ナスネ"]])
        await h.close()
    }

    @Test func reorderingAndDeleting() async throws {
        let h = try Harness(["a", "b", "c", "d"].map { Segment(id: $0, text: $0) })
        h.document.move("a", before: "c"); #expect(h.texts == ["b", "c", "a", "d"])
        h.document.move("d", before: "b"); #expect(h.texts == ["d", "b", "c", "a"])
        h.document.selectedIDs = ["b", "c"]
        h.document.moveSelected(by: 1); #expect(h.texts == ["d", "a", "b", "c"])
        h.document.moveSelected(by: 1); #expect(h.texts == ["d", "a", "b", "c"])
        h.document.moveSelected(by: -1); #expect(h.texts == ["d", "b", "c", "a"])
        h.document.deleteSelected(); #expect(h.texts == ["d", "a"] && h.document.selectedIDs == ["a"])
        h.document.selectedIDs = ["d", "a"]; h.document.deleteSelected(); #expect(h.texts == [""])
        await h.close()
    }

    /// ヘルプ画面のボタンを押すと、説明書と GitHub が開くこと。ブラウザは開かず、行き先だけを受け取る。
    @Test func helpLinks() async throws {
        _ = NSApplication.shared
        final class Opened { var urls: [URL] = [] }
        let opened = Opened()
        let view = NSHostingView(rootView: HelpView().environment(\.openURL, OpenURLAction { opened.urls.append($0); return .handled }))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = view; window.layoutIfNeeded()
        window.setFrameOrigin(NSPoint(x: -8000, y: -8000)); window.orderFrontRegardless()  // 表示されていないとクリックが届かない
        func spin(_ seconds: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }
        spin(0.1)
        for y in [74.0, 38.0] {  // 下から 2 番目と 1 番目のボタン
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: t, location: NSPoint(x: view.bounds.midX, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseDown ? 1 : 0)!)
                spin(0.05); try await Task.sleep(for: .milliseconds(10))
            }
        }
        #expect(opened.urls.map(\.absoluteString) == ["https://github.com/mar1mo-41414/SiriVoiceStudio/blob/main/docs/manual.md", "https://github.com/mar1mo-41414/SiriVoiceStudio"])
        window.close()
    }
}
