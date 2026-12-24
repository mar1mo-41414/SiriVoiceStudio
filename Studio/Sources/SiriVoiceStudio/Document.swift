import AppKit
import Observation
import StudioCore

/// 開いている台本 1 つ分。
@MainActor @Observable final class Document: Identifiable {
    struct FocusRequest: Equatable { let id: String, range: NSRange }
    enum Target: Equatable { case none, segments([String]), waits([String]), range(String, NSRange) }

    let id: UUID
    private(set) var script: Script
    var url: URL?
    private var saved: Script
    private var history = History<Script>()

    var selectedIDs: Set<String> = []
    /// 文字を編集している文章と、その中での選択範囲。
    var focusedID: String?
    var textSelection = NSRange(location: 0, length: 0)
    var focusRequest: FocusRequest?
    /// 辞書を適用した結果。文章の ID ごとに持つ。
    var conversions: [String: Conversion] = [:]

    init(id: UUID, script: Script, url: URL?) {
        self.id = id; self.script = script; self.url = url; saved = script
        if let first = script.segments.first { selectedIDs = [first.id] }
    }

    /// まだファイルが無い台本は、テキストから作った直後でも未保存として扱う。
    var isDirty: Bool { url == nil ? !isEmpty : script != saved }
    /// 新規作成したまま何も書いていない台本。黙って閉じてよい。
    var isEmpty: Bool { url == nil && script.segments.allSatisfy { $0.isBlank && !$0.isWait } }
    var canUndo: Bool { history.canUndo }
    var canRedo: Bool { history.canRedo }

    func segment(_ id: String) -> Segment? { script.segments.first { $0.id == id } }
    func index(_ id: String) -> Int? { script.segments.firstIndex { $0.id == id } }
    var selectedSegments: [Segment] { script.segments.filter { selectedIDs.contains($0.id) } }
    func conversion(for segment: Segment) -> Conversion? { conversions[segment.id].flatMap { TextEdit.identical($0.original, segment.text) ? $0 : nil } }

    var target: Target {
        if let focusedID, textSelection.length > 0, let s = segment(focusedID), NSMaxRange(textSelection) <= s.length { return .range(focusedID, textSelection) }
        // 待つ行には設定が無いので、文章と一緒に選んだときは文章だけを対象にする。
        let ids = selectedSegments.filter { !$0.isWait }.map(\.id), waits = selectedSegments.filter(\.isWait).map(\.id)
        return !ids.isEmpty ? .segments(ids) : waits.isEmpty ? .none : .waits(waits)
    }

    // MARK: 編集

    func edit(_ key: String? = nil, _ change: (inout Script) -> Void) {
        var s = script
        change(&s)
        guard s != script else { return }
        history.record(script, key: key)
        script = s
        cleanUp()
    }
    func editSegment(_ id: String, _ key: String? = nil, _ change: (inout Segment) -> Void) {
        edit(key.map { "\($0)-\(id)" }) { s in if let i = s.segments.firstIndex(where: { $0.id == id }) { change(&s.segments[i]) } }
    }
    func undo() { if let s = history.undo(script) { script = s; cleanUp() } }
    func redo() { if let s = history.redo(script) { script = s; cleanUp() } }
    private func cleanUp() {
        let ids = Set(script.segments.map(\.id))
        selectedIDs.formIntersection(ids)
        if let f = focusedID, let s = segment(f) {
            if NSMaxRange(textSelection) > s.length { textSelection = NSRange(location: s.length, length: 0) }
        } else { focusedID = nil; textSelection = NSRange(location: 0, length: 0) }
        for key in conversions.keys where !ids.contains(key) { conversions[key] = nil }
    }

    /// 待つ行では、秒数の欄に移る。
    func focus(_ id: String, _ range: NSRange) {
        selectedIDs = [id]; focusedID = id; textSelection = range
        focusRequest = FocusRequest(id: id, range: range)
    }
    func select(_ id: String, extend: Bool, toggle: Bool) {
        focusedID = nil; textSelection = NSRange(location: 0, length: 0)
        if toggle { selectedIDs.formSymmetricDifference([id]); return }
        if extend, let to = index(id), let from = script.segments.firstIndex(where: { selectedIDs.contains($0.id) }) {
            selectedIDs = Set(script.segments[min(from, to)...max(from, to)].map(\.id)); return
        }
        selectedIDs = [id]
    }

    func split(_ id: String, at range: NSRange) {
        guard let i = index(id) else { return }
        var second: Segment?
        edit { s in
            if range.length > 0 { s.segments[i].replaceText(in: range, with: "") }
            let (a, b) = s.segments[i].split(at: range.location)
            s.segments[i] = a; s.segments.insert(b, at: i + 1); second = b
        }
        if let second { focus(second.id, NSRange(location: 0, length: 0)) }
    }
    /// 前の文章につなげる。先頭の文章なら何もしない。
    func mergeWithPrevious(_ id: String) {
        guard let i = index(id), i > 0 else { return }
        let previous = script.segments[i - 1]
        guard !previous.isWait else {
            // 待つ行にはつなげられない。空の行なら、その行だけを消す。
            if script.segments[i].length == 0 { edit { $0.segments.remove(at: i) }; focus(previous.id, NSRange(location: 0, length: 0)) }
            return
        }
        edit { s in s.segments[i - 1].append(s.segments[i]); s.segments.remove(at: i) }
        focus(previous.id, NSRange(location: previous.length, length: 0))
    }
    func addSegment() { insert(Segment()) }
    func addWait() { insert(Segment(wait: 1)) }
    private func insert(_ new: Segment) {
        let last = script.segments.lastIndex { selectedIDs.contains($0.id) } ?? script.segments.count - 1
        edit { $0.segments.insert(new, at: last + 1) }
        focus(new.id, NSRange(location: 0, length: 0))
    }
    func splitIntoSentences() {
        let ids = selectedIDs
        var result = Set<String>()
        edit { s in s.segments = s.segments.flatMap { seg -> [Segment] in
            guard ids.contains(seg.id) else { return [seg] }
            let parts = seg.sentences(); result.formUnion(parts.map(\.id)); return parts
        } }
        if !result.isEmpty { selectedIDs = result; focusedID = nil; textSelection = NSRange(location: 0, length: 0) }
    }
    func deleteSelected() {
        let ids = selectedIDs
        guard let first = script.segments.firstIndex(where: { ids.contains($0.id) }) else { return }
        edit { s in s.segments.removeAll { ids.contains($0.id) }; if s.segments.isEmpty { s.segments = [Segment()] } }
        selectedIDs = [script.segments[min(first, script.segments.count - 1)].id]
    }
    func moveSelected(by offset: Int) {
        let picked = script.segments.indices.filter { selectedIDs.contains(script.segments[$0].id) }
        guard let first = picked.first, let last = picked.last, first + offset >= 0, last + offset < script.segments.count else { return }
        edit { s in for i in offset < 0 ? picked : picked.reversed() { s.segments.swapAt(i, i + offset) } }
    }
    func move(_ id: String, before other: String) {
        guard id != other, let from = index(id) else { return }
        edit { s in
            let moved = s.segments.remove(at: from)
            s.segments.insert(moved, at: s.segments.firstIndex { $0.id == other }.map { index(other)! > from ? $0 + 1 : $0 } ?? s.segments.count)
        }
    }

    // MARK: 設定

    func setValue(_ path: WritableKeyPath<SpeechSettings, Double?>, _ value: Double?) {
        switch target {
        case .none, .waits: break
        case .range(let id, let r): editSegment(id, "range-\(path)-\(r)") { $0.set(path, to: value, in: r) }
        case .segments(let ids): edit("segments-\(path)-\(ids)") { s in for i in s.segments.indices where ids.contains(s.segments[i].id) { s.segments[i].settings[keyPath: path] = value } }
        }
    }
    func value(_ path: WritableKeyPath<SpeechSettings, Double?>) -> (value: Double?, mixed: Bool) {
        switch target {
        case .none, .waits: return (nil, false)
        case .range(let id, let r): return segment(id)?.value(path, in: r) ?? (nil, false)
        case .segments:
            let values = selectedSegments.filter { !$0.isWait }.map { $0.settings[keyPath: path] }, first = values.first ?? nil
            return values.allSatisfy { $0 == first } ? (first, false) : (nil, true)
        }
    }
    /// 設定していないときに使われる値。
    func inherited(_ path: WritableKeyPath<SpeechSettings, Double?>) -> Double? {
        if case .range(let id, _) = target, path != \.preSilence, path != \.postSilence, let v = segment(id)?.settings[keyPath: path] { return v }
        if case .range = target, path == \.preSilence || path == \.postSilence { return nil }
        return script.settings[keyPath: path]
    }

    func setWait(_ value: Double, _ ids: [String]) {
        let value = min(max(value, Segment.waitLimits.lowerBound), Segment.waitLimits.upperBound)
        edit("wait-\(ids)") { s in for i in s.segments.indices where ids.contains(s.segments[i].id) && s.segments[i].isWait { s.segments[i].wait = value } }
    }

    // MARK: 保存

    func save(to url: URL) throws {
        var s = script
        // 題名を付けていなければ、ファイル名を題名にする。
        if self.url == nil, s.title == Script().title { s.title = url.deletingPathExtension().lastPathComponent }
        do { try s.data().write(to: url, options: .atomic) } catch { throw StudioError("「\(url.lastPathComponent)」に保存できません: \(error.localizedDescription)") }
        script = s; saved = s; self.url = url
        history.seal()
    }
}
