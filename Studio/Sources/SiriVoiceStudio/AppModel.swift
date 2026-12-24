import AppKit
import Observation
import StudioCore
import UniformTypeIdentifiers

@MainActor @Observable final class AppModel {
    struct Item: Identifiable, Equatable { let id: UUID; var url: URL?; var title: String }
    struct Playback { var documentID: UUID, ids: [String], status: PlaybackStatus
        var isActive: Bool { status.state == "playing" || status.state == "paused" }
        var segmentID: String? { status.segment.flatMap { ids.indices.contains($0) ? ids[$0] : nil } }
    }

    private(set) var items: [Item] = []
    private var documents: [UUID: Document] = [:]
    private(set) var selection: UUID?
    var current: Document? { selection.flatMap { documents[$0] } }

    private(set) var voices: [VoiceInfo] = []
    /// エンジンが使えないときの理由。
    private(set) var engineProblem: String?
    var alert: String?
    var isExporting = false
    var exportShown = false
    var autoPreview: Bool { didSet { defaults.set(autoPreview, forKey: "autoPreview") } }

    /// 設定で決めた、ふだんの保存先。
    private(set) var folders: [FolderKind: URL] = [:]

    private(set) var playback: Playback?
    private var playTask: Task<Void, Never>?

    var dictionaries: [PronunciationDictionary] = []
    /// 辞書が変わるたびに増える。画面の読みを作り直す合図に使う。
    private(set) var dictionaryRevision = 0
    var dictionaryError: String?
    private var unsavedDictionaries: Set<String> = []
    private var dictionaryTask: Task<Void, Never>?

    let engine: EngineClient
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, engine custom: EngineClient? = nil) {
        self.defaults = defaults
        let env = ProcessInfo.processInfo.environment
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/sirivoice")
        engine = custom ?? EngineClient(executable: env["SIRIVOICE_ENGINE"].map { URL(fileURLWithPath: $0) } ?? bundled, dataDirectory: env["SIRIVOICE_DATA_DIR"])
        autoPreview = defaults.bool(forKey: "autoPreview")
        for kind in FolderKind.allCases { folders[kind] = defaults.string(forKey: kind.key).map { URL(fileURLWithPath: $0, isDirectory: true) } }
        items = (defaults.array(forKey: "scripts") as? [[String: String]] ?? []).compactMap { d in
            guard let path = d["path"] else { return nil }
            return Item(id: UUID(), url: URL(fileURLWithPath: path), title: d["title"] ?? "")
        }
        let last = defaults.string(forKey: "lastScript")
        if let item = items.first(where: { $0.url?.path == last && FileManager.default.fileExists(atPath: $0.url!.path) }) { open(item.id) }
        if current == nil { newScript() }
    }

    // MARK: 台本の一覧

    private func rememberItems() {
        defaults.set(items.compactMap { i in i.url.map { ["path": $0.path, "title": i.title] } }, forKey: "scripts")
        defaults.set(current?.url?.path, forKey: "lastScript")
    }
    func title(_ item: Item) -> String { documents[item.id]?.script.title ?? item.title }
    func isDirty(_ item: Item) -> Bool { documents[item.id].map { $0.isDirty && !$0.isEmpty } ?? false }
    func isMissing(_ item: Item) -> Bool { documents[item.id] == nil && item.url.map { !FileManager.default.fileExists(atPath: $0.path) } ?? false }

    private func add(_ script: Script, url: URL?) {
        // 何も書いていない新規の台本が残っていれば置き換える。
        if let c = current, c.isEmpty { items.removeAll { $0.id == c.id }; documents[c.id] = nil }
        let id = UUID()
        items.insert(Item(id: id, url: url, title: script.title), at: 0)
        documents[id] = Document(id: id, script: script, url: url)
        selection = id
        rememberItems()
    }
    func newScript() { add(Script(), url: nil) }
    func open(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        if documents[id] == nil, let url = items[i].url {
            do {
                let script = try Script(data: Data(contentsOf: url))
                documents[id] = Document(id: id, script: script, url: url); items[i].title = script.title
            } catch { alert = "「\(url.lastPathComponent)」を開けません: \(error.localizedDescription)"; return }
        }
        selection = id
        rememberItems()
    }
    func open(_ urls: [URL]) {
        for url in urls {
            let url = url.standardizedFileURL
            if let item = items.first(where: { $0.url?.standardizedFileURL == url }) { open(item.id); continue }
            do { add(try Script(data: Data(contentsOf: url)), url: url) } catch { alert = "「\(url.lastPathComponent)」を開けません: \(error.localizedDescription)" }
        }
    }
    static var scriptTypes: [UTType] { [UTType(filenameExtension: Script.fileExtension), .json].compactMap { $0 } }
    func showOpenPanel() {
        let p = NSOpenPanel()
        p.allowedContentTypes = Self.scriptTypes; p.allowsMultipleSelection = true
        if p.runModal() == .OK { open(p.urls) }
    }
    func importText() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.plainText]; p.message = "テキストファイルを文ごとに分けて、新しい台本を作ります"
        guard p.runModal() == .OK, let url = p.url else { return }
        var encoding = String.Encoding.utf8
        guard let text = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, usedEncoding: &encoding)) ?? (try? String(contentsOf: url, encoding: .shiftJIS)) else {
            alert = "「\(url.lastPathComponent)」の文字コードを判別できません"; return
        }
        let sentences = SentenceSplitter.split(text)
        add(Script(title: url.deletingPathExtension().lastPathComponent, segments: sentences.isEmpty ? [Segment()] : sentences.map { Segment(text: $0) }), url: nil)
    }

    @discardableResult func save(_ document: Document? = nil, asNew: Bool = false) -> Bool {
        guard let d = document ?? current else { return false }
        endTextEditing()
        var url = d.url
        if url == nil || asNew {
            let p = NSSavePanel()
            p.allowedContentTypes = Array(Self.scriptTypes.prefix(1))
            p.nameFieldStringValue = ExportNaming.sanitize(d.script.title) + "." + Script.fileExtension
            let start = saveFolder(for: d)
            p.directoryURL = start.url
            if let missing = start.missing { p.message = "設定した保存先「\(Self.displayPath(missing))」が見つかりません。保存する場所を選んでください。" }
            guard p.runModal() == .OK, let chosen = p.url else { return false }
            url = chosen
        }
        do { try d.save(to: url!) } catch { alert = error.localizedDescription; return false }
        items.removeAll { $0.id != d.id && $0.url?.standardizedFileURL == url!.standardizedFileURL && documents[$0.id] == nil }
        if let i = items.firstIndex(where: { $0.id == d.id }) { items[i].url = url; items[i].title = d.script.title }
        rememberItems()
        return true
    }
    /// 保存するか尋ねる。続けてよければ true。
    private func confirmSave(_ d: Document) -> Bool {
        guard d.isDirty, !d.isEmpty else { return true }
        let a = NSAlert()
        a.messageText = "「\(d.script.title)」の変更を保存しますか?"; a.informativeText = "保存しないと、変更は失われます。"
        a.addButton(withTitle: "保存"); a.addButton(withTitle: "キャンセル"); a.addButton(withTitle: "保存しない").hasDestructiveAction = true
        switch a.runModal() {
        case .alertFirstButtonReturn: return save(d)
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }
    /// 一覧から外す。ファイルは消さない。
    func close(_ id: UUID) {
        endTextEditing()
        if let d = documents[id] { guard confirmSave(d) else { return } }
        if playback?.documentID == id { stop() }
        items.removeAll { $0.id == id }; documents[id] = nil
        if selection == id { selection = nil; if let next = items.first(where: { !isMissing($0) }) { open(next.id) }; if current == nil { newScript() } }
        rememberItems()
    }
    func confirmQuit() -> Bool {
        endTextEditing()
        return items.compactMap { documents[$0.id] }.allSatisfy(confirmSave)
    }
    /// 数値欄などで入力中の値を確定させる。
    private func endTextEditing() { for w in NSApp.windows where (w.firstResponder as? NSTextView)?.isFieldEditor == true { w.makeFirstResponder(nil) } }

    // MARK: 保存先

    enum FolderKind: String, CaseIterable, Identifiable {
        case script, audio
        var id: Self { self }
        var title: String { self == .script ? "台本" : "音声" }
        fileprivate var key: String { rawValue + "Folder" }
    }
    /// 保存や書き出しの画面で、最初に開く場所。
    struct StartFolder: Equatable {
        var url: URL?
        /// 設定した保存先が無くなっているとき、その場所。
        var missing: URL?
    }
    func setFolder(_ kind: FolderKind, _ url: URL?) {
        folders[kind] = url
        defaults.set(url?.path, forKey: kind.key)
    }
    func saveFolder(for d: Document) -> StartFolder {
        let beside = d.url?.deletingLastPathComponent()
        guard let fixed = folders[.script] else { return StartFolder(url: beside) }
        return Self.isFolder(fixed) ? StartFolder(url: fixed) : StartFolder(url: beside, missing: fixed)
    }
    /// 書き出しは場所を確かめる画面を挟まないので、設定した保存先が無いときは、別の場所に決めずに選んでもらう。
    func exportFolder(for d: Document) -> StartFolder {
        if let fixed = folders[.audio] { return Self.isFolder(fixed) ? StartFolder(url: fixed) : StartFolder(missing: fixed) }
        return StartFolder(url: defaults.url(forKey: "exportFolder").flatMap { Self.isFolder($0) ? $0 : nil } ?? d.url?.deletingLastPathComponent())
    }
    /// 書き出しの画面で選んだ場所を覚える。設定した保存先は変えない。
    func rememberExportFolder(_ url: URL) { defaults.set(url, forKey: "exportFolder") }

    static func isFolder(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }
    static func displayPath(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }
    static func chooseFolder(from start: URL?) -> URL? {
        let p = NSOpenPanel()
        p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true; p.prompt = "選択"; p.directoryURL = start
        return p.runModal() == .OK ? p.url : nil
    }

    // MARK: エンジン

    func connect() async {
        do {
            let status = try await engine.status()
            engineProblem = status.available ? nil : status.problem ?? "Siri の音声を利用できません"
            voices = try await engine.voices()
            try await loadDictionaries()
        } catch is CancellationError {} catch { engineProblem = error.localizedDescription }
    }
    func updateConversion(of segment: Segment, in document: Document) async {
        guard !segment.isBlank else { document.conversions[segment.id] = nil; return }
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }
        do {
            let c = try await engine.preview(segment.text, readings: segment.readings, dictionaries: document.script.dictionaries)
            if !Task.isCancelled { document.conversions[segment.id] = c; dictionaryError = nil }
        } catch is CancellationError {} catch { dictionaryError = error.localizedDescription }
    }

    // MARK: 再生

    /// 選択中の部分(文字の選択があればその範囲、なければ文章)を取り出す。
    func selectedParts(of d: Document) async throws -> [Segment] {
        guard case .range(let id, let r) = d.target, let s = d.segment(id) else { return d.selectedSegments }
        let words = try await engine.preview(s.text, readings: s.readings, dictionaries: d.script.dictionaries).words
        var part = s.slice(r, words: words)
        part.id = id
        return [part]
    }
    func playSelection() {
        guard let d = current else { return }
        start(d) { try await self.selectedParts(of: d).map { var s = $0; s.enabled = true; return s } }
    }
    func playWholeSegment(_ id: String) {
        guard let d = current, var s = d.segment(id) else { return }
        s.enabled = true
        start(d) { [s] in [s] }
    }
    func playToEnd() {
        guard let d = current else { return }
        let first = d.script.segments.firstIndex { d.selectedIDs.contains($0.id) } ?? 0
        start(d) { Array(d.script.segments[first...]) }
    }
    /// 選択中の文章と、その次に読む文章を続けて再生する。行間を確かめるために使う。
    func playWithNext() {
        guard let d = current, let last = d.script.segments.lastIndex(where: { d.selectedIDs.contains($0.id) }) else { return }
        let next = d.script.segments[(last + 1)...].first(where: \.isSpoken)
        start(d) { d.selectedSegments.map { var s = $0; s.enabled = true; return s } + (next.map { [$0] } ?? []) }
    }
    func playAll() { guard let d = current else { return }; start(d) { d.script.segments } }

    private func start(_ d: Document, _ parts: @escaping () async throws -> [Segment]) {
        let old = playTask
        old?.cancel()
        playTask = Task {
            await old?.value  // 前の要求が後から届いて、新しい再生を止めないようにする
            do {
                let spoken = try await parts().filter(\.isSpoken)
                guard !spoken.isEmpty else { throw StudioError("読み上げる文章がありません") }
                playback = Playback(documentID: d.id, ids: spoken.map(\.id), status: try await engine.play(d.script.request(for: spoken)))
                while playback?.isActive == true {
                    try await Task.sleep(for: .milliseconds(150))
                    let s = try await engine.status().playback
                    try Task.checkCancellation()
                    playback?.status = s
                }
                if playback?.status.state == "failed" { alert = playback?.status.error ?? "再生できませんでした" }
            } catch is CancellationError {} catch { playback = nil; alert = error.localizedDescription }
        }
    }
    func stop() {
        let old = playTask
        old?.cancel()
        playTask = Task { await old?.value; playback = nil; _ = try? await engine.stop() }
    }
    func togglePause() {
        guard let p = playback, p.isActive else { return }
        Task { do { playback?.status = p.status.state == "paused" ? try await engine.resume() : try await engine.pause() } catch {} }  // 直前に終わっていただけなら何もしない
    }

    // MARK: 辞書

    func loadDictionaries() async throws {
        guard unsavedDictionaries.isEmpty else { return }
        let loaded = try await engine.dictionaries()
        // 行の識別子は読み込むたびに変わるので、中身が同じなら置き換えない。
        func plain(_ d: [PronunciationDictionary]) -> Data? { try? JSONEncoder().encode(d) }
        if unsavedDictionaries.isEmpty, plain(loaded) != plain(dictionaries) { dictionaries = loaded; dictionaryRevision += 1 }
    }
    /// 変更を少し待ってから保存する。
    func dictionaryChanged(_ id: String) {
        unsavedDictionaries.insert(id)
        dictionaryTask?.cancel()
        dictionaryTask = Task { try? await Task.sleep(for: .milliseconds(400)); if !Task.isCancelled { await saveDictionaries() } }
    }
    func saveDictionaries() async {
        for id in unsavedDictionaries {
            guard var d = dictionaries.first(where: { $0.id == id }) else { unsavedDictionaries.remove(id); continue }
            d.rules.removeAll { $0.from.isEmpty }  // 入力途中の行
            do { try await engine.save(d); unsavedDictionaries.remove(id); dictionaryError = nil } catch { dictionaryError = "「\(d.name)」を保存できません: \(error.localizedDescription)" }
        }
        dictionaryRevision += 1
    }
    @discardableResult func addDictionary(_ name: String) -> String {
        let id = dictionaries.contains { $0.id == "main" } ? "dict-" + UUID().uuidString.prefix(8).lowercased() : "main"
        dictionaries.append(PronunciationDictionary(id: id, name: name))
        dictionaryChanged(id)
        return id
    }
    func removeDictionary(_ id: String) {
        Task {
            do { try await engine.removeDictionary(id) } catch { if !unsavedDictionaries.contains(id) { alert = error.localizedDescription; return } }
            unsavedDictionaries.remove(id); dictionaries.removeAll { $0.id == id }; dictionaryRevision += 1
        }
    }
    /// 単語を辞書に登録する。同じ単語の規則があれば読みだけを更新する。
    func register(_ word: String, as reading: String, in id: String) {
        guard let i = dictionaries.firstIndex(where: { $0.id == id }) else { return }
        if let r = dictionaries[i].rules.firstIndex(where: { $0.match == .exact && $0.from == word }) {
            dictionaries[i].rules[r].to = reading; dictionaries[i].rules[r].enabled = true
        } else { dictionaries[i].rules.append(DictionaryRule(from: word, to: reading)) }
        dictionaryChanged(id)
    }

    /// 終了の直前に呼ぶ。
    func shutdown() async {
        dictionaryTask?.cancel()
        if !unsavedDictionaries.isEmpty { await saveDictionaries() }
        await engine.shutdown()
    }
}
