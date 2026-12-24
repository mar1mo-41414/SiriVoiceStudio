import StudioCore
import SwiftUI

struct InspectorView: View {
    @Environment(AppModel.self) private var model
    let document: Document
    @State private var tab = 0

    var body: some View {
        VStack(spacing: 0) {
            Picker("設定の対象", selection: $tab) { Text("選択中").tag(0); Text("台本全体").tag(1) }
                .pickerStyle(.segmented).labelsHidden().padding(12)
            if tab == 0 { SelectionSettings(document: document) } else { ScriptSettings(document: document) }
        }
    }
}

private struct SelectionSettings: View {
    @Environment(AppModel.self) private var model
    let document: Document

    private var heading: String {
        switch document.target {
        case .none: "文章を選んでください"
        case .waits(let ids): ids.count == 1 ? "待つ行 \((document.index(ids[0]) ?? 0) + 1)" : "\(ids.count) 個の待つ行"
        case .range(let id, let r): "選択した文字「\(short((document.segment(id)!.text as NSString).substring(with: r)))」"
        case .segments(let ids): ids.count == 1 ? "文章 \((document.index(ids[0]) ?? 0) + 1)" : "\(ids.count) 個の文章"
        }
    }
    private func short(_ s: String) -> String { s.count > 12 ? s.prefix(12) + "…" : s }

    var body: some View {
        @Bindable var model = model
        let target = document.target
        Form {
            Section(heading) {
                if case .waits(let ids) = target { WaitSetting(document: document, ids: ids) } else if target != .none {
                    ForEach(SettingItem.all) { item in
                        let v = document.value(item.path)
                        SettingRow(item: item, value: v.value, mixed: v.mixed, inherited: document.inherited(item.path)) { document.setValue(item.path, $0) } finished: {
                            if model.autoPreview { model.playSelection() }
                        }
                    }
                    Toggle("変更したらすぐ試聴", isOn: $model.autoPreview)
                }
            }
            if case .segments = target {
                let v = document.value(SettingItem.gap.path)
                Section {
                    SettingRow(item: .gap, value: v.value, mixed: v.mixed, inherited: document.inherited(SettingItem.gap.path)) { document.setValue(SettingItem.gap.path, $0) } finished: {
                        if model.autoPreview { model.playWithNext() }
                    }
                } header: { Text("行間") } footer: { Text(gapNote).font(.caption).foregroundStyle(.secondary) }
            }
            if let id = wordsID, let s = document.segment(id), !s.isBlank { ReadingSection(document: document, segment: s, selection: rangeIn(id)) }
        }
        .formStyle(.grouped)
    }
    /// 読みを表示する文章。1 つだけ選んでいるときに限る。
    private var wordsID: String? {
        switch document.target { case .range(let id, _): id; case .segments(let ids): ids.count == 1 ? ids[0] : nil; case .none, .waits: nil }
    }
    private func rangeIn(_ id: String) -> NSRange? { if case .range(_, let r) = document.target { r } else { nil } }
}

/// 待つ行に出す、ただ 1 つの値。
private struct WaitSetting: View {
    let document: Document, ids: [String]
    var body: some View {
        let values = ids.compactMap { document.segment($0)?.wait }, same = values.allSatisfy { $0 == values.first } ? values.first : nil
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text("待つ時間")
                Spacer()
                if same == nil { Text("複数の値").foregroundStyle(.secondary) }
                WaitField(value: same) { document.setWait($0, ids) }
                Text("秒").foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { min(same ?? values.first ?? 0, 10) }, set: { v in
                let clean = (v * 10).rounded() / 10
                if clean != same { document.setWait(clean, ids) }
            }), in: 0...10).controlSize(.small).labelsHidden().accessibilityLabel("待つ時間")
        }
    }
}

private struct SettingRow: View {
    let item: SettingItem, value: Double?, mixed: Bool, inherited: Double?
    let change: (Double?) -> Void
    var finished: () -> Void = {}

    private var effective: Double { value ?? inherited ?? item.standard ?? 0 }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(item.name)
                Spacer()
                if mixed { Text("複数の値").foregroundStyle(.secondary) }
                if value == nil, inherited == nil, item.standard == nil, !mixed { Text("自動").foregroundStyle(.secondary) } else {
                    TextField(item.name, value: Binding(get: { effective }, set: { v in
                        let clamped = min(max(v, item.limits.lowerBound), item.limits.upperBound)
                        if clamped != effective || mixed { change(clamped); finished() }
                    }), format: .number.precision(.fractionLength(0...2)))
                    .labelsHidden().multilineTextAlignment(.trailing).frame(width: 52).foregroundStyle(value == nil ? .secondary : .primary)
                    Text(item.unit).foregroundStyle(.secondary)
                }
                Button("標準に戻す", systemImage: "arrow.uturn.backward") { change(nil); finished() }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(value == nil && !mixed).help("指定を外す")
            }
            Slider(value: Binding(get: { min(max(effective, item.slider.lowerBound), item.slider.upperBound) }, set: { v in
                let rounded = (v / item.step).rounded() * item.step
                let clean = (rounded * 100).rounded() / 100
                if clean != effective || value == nil && clean != (item.standard ?? 0) { change(clean) }
            }), in: item.slider) { editing in if !editing { finished() } }
            .controlSize(.small).labelsHidden().accessibilityLabel(item.name)
        }
    }
}

private let gapNote = "続けて再生するときと、1 つにつないで書き出すときに、前後の無音に加えて入ります。"

// MARK: 読み

private struct ReadingSection: View {
    @Environment(AppModel.self) private var model
    let document: Document, segment: Segment, selection: NSRange?
    @State private var registering: Registration?

    var body: some View {
        let conversion = document.conversion(for: segment)
        if let r = selection {
            let original = (segment.text as NSString).substring(with: r)
            Section("選択した文字の読み") {
                ReadingField(original: original, reading: segment.reading(at: r)?.reading ?? conversion?.words.first { $0.range == r }?.reading ?? original, isManual: segment.reading(at: r) != nil) { set($0, r) }
                    .id("\(segment.id)-\(r.location)-\(r.length)")
                HStack {
                    Button("読まない") { set("", r) }
                    Button("辞書に登録…") { registering = Registration(word: original, reading: segment.reading(at: r)?.reading ?? original) }
                }
                .controlSize(.small)
            }
        }
        Section {
            if let conversion {
                ForEach(conversion.words.filter { $0.source != .none || $0.original.contains { $0.isLetter || $0.isNumber } }) { w in
                    WordRow(word: w, show: { document.focus(segment.id, w.range) }, set: { set($0, w.range) }, register: { registering = Registration(word: w.original, reading: w.reading) })
                }
            } else if let e = model.dictionaryError { Text(e).foregroundStyle(.red) } else { ProgressView().controlSize(.small) }
        } header: { Text("単語ごとの読み") } footer: { Text("読みを書き換えると、この場所だけが変わります。空にすると元に戻ります。").font(.caption).foregroundStyle(.secondary) }
        .sheet(item: $registering) { RegisterView(registration: $0) }
        if let conversion {
            Section("実際に読み上げる文章") { Text(conversion.converted).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
        }
    }
    private func set(_ reading: String?, _ range: NSRange) {
        document.editSegment(segment.id) { $0.setReading(reading, for: range) }
        if model.autoPreview { model.playWholeSegment(segment.id) }
    }
}

/// 読みの入力欄。確定するか、ほかの場所に移ったときに反映する。
private struct ReadingField: View {
    let original: String, reading: String, isManual: Bool
    let commit: (String?) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("読み", text: $draft, prompt: Text(reading.isEmpty ? "(読まない)" : original))
            .labelsHidden().focused($focused)
            .onAppear { draft = reading }
            .onChange(of: reading) { _, new in draft = new }
            .onSubmit(apply)
            .onChange(of: focused) { _, on in if !on { apply() } }
    }
    private func apply() {
        guard draft != reading else { return }
        if draft.isEmpty { if isManual { commit(nil) }; draft = reading } else { commit(draft) }
    }
}

private struct WordRow: View {
    let word: Conversion.Word, show: () -> Void, set: (String?) -> Void, register: () -> Void
    var body: some View {
        HStack(spacing: 6) {
            Button(action: show) { Text(word.original).lineLimit(1).frame(width: 84, alignment: .leading).contentShape(.rect) }.buttonStyle(.plain).help("文章の中で選択する")
            ReadingField(original: word.original, reading: word.reading, isManual: word.source == .manual, commit: set)
                .foregroundStyle(word.source == .none ? .secondary : .primary)
            Image(systemName: word.source == .manual ? "pencil.circle.fill" : "character.book.closed.fill")
                .foregroundStyle(word.source == .manual ? .orange : .green).opacity(word.source == .none ? 0 : 1)
                .help(word.source == .manual ? "この場所だけの読み" : "辞書の読み")
            Menu("操作", systemImage: "ellipsis.circle") {
                Button("辞書に登録…", action: register)
                if word.source == .dictionary { Button("ここだけ辞書を使わない") { set(word.original) } }
                Button("ここは読まない") { set("") }
                if word.source == .manual { Button("元に戻す") { set(nil) } }
            }
            .labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
    }
}

private struct Registration: Identifiable { let id = UUID(), word: String, reading: String }

private struct RegisterView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let registration: Registration
    @State private var word = ""
    @State private var reading = ""
    @State private var dictionary = ""
    @FocusState private var readingFocused: Bool

    var body: some View {
        Form {
            TextField("単語", text: $word)
            TextField("読み", text: $reading).focused($readingFocused)
            if !model.dictionaries.isEmpty { Picker("辞書", selection: $dictionary) { ForEach(model.dictionaries) { Text($0.name).tag($0.id) } } }
            Text("この単語が独立して現れる、すべての場所に使われます。").font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped).frame(width: 380)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("登録") {
                    model.register(word, as: reading, in: dictionary.isEmpty ? model.addDictionary("共通") : dictionary); dismiss()
                }
                .keyboardShortcut(.defaultAction).disabled(word.isEmpty)
            }
            .padding(14)
        }
        .onAppear { word = registration.word; reading = registration.reading; dictionary = model.dictionaries.first?.id ?? ""; readingFocused = true }
    }
}

// MARK: 台本全体

private struct ScriptSettings: View {
    @Environment(AppModel.self) private var model
    let document: Document

    var body: some View {
        let script = document.script
        let voice = model.voices.first { $0.id == script.voice } ?? model.voices.first { $0.name.lowercased() == script.voice.lowercased() && $0.language == script.language }
        Form {
            Section("台本") {
                TextField("題名", text: Binding(get: { script.title }, set: { v in document.edit("title") { $0.title = v } }))
                Picker("声", selection: Binding(get: { voice?.id ?? script.voice }, set: { id in
                    guard let v = model.voices.first(where: { $0.id == id }) else { return }
                    document.edit { $0.voice = v.id; $0.language = v.language }
                })) {
                    if voice == nil { Text("\(script.voice)(見つかりません)").tag(script.voice) }
                    ForEach(model.voices) { Text("\($0.name)(\($0.language))\($0.isDefault ? " 標準" : "")").tag($0.id) }
                }
            }
            Section {
                ForEach(SettingItem.all) { item in
                    SettingRow(item: item, value: script.settings[keyPath: item.path], mixed: false, inherited: nil) { v in document.edit("script-\(item.name)") { $0.settings[keyPath: item.path] = v } }
                }
            } header: { Text("標準の設定") } footer: { Text("文章や文字に指定が無いときに使われます。").font(.caption).foregroundStyle(.secondary) }
            Section {
                SettingRow(item: .gap, value: script.settings.gapAfter, mixed: false, inherited: nil) { v in document.edit("script-gap") { $0.settings.gapAfter = v } }
            } header: { Text("標準の行間") } footer: { Text(gapNote).font(.caption).foregroundStyle(.secondary) }
            Section("使う辞書") {
                Toggle("有効な辞書をすべて使う", isOn: Binding(get: { script.dictionaries == nil }, set: { all in document.edit { $0.dictionaries = all ? nil : model.dictionaries.filter(\.enabled).map(\.id) } }))
                if let used = script.dictionaries {
                    ForEach(model.dictionaries) { d in
                        Toggle(d.name, isOn: Binding(get: { used.contains(d.id) }, set: { on in document.edit { $0.dictionaries = on ? used + [d.id] : used.filter { $0 != d.id } } }))
                    }
                    ForEach(used.filter { id in !model.dictionaries.contains { $0.id == id } }, id: \.self) { id in
                        HStack { Text("\(id)(見つかりません)").foregroundStyle(.secondary); Spacer(); Button("外す") { document.edit { $0.dictionaries = used.filter { $0 != id } } } }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
