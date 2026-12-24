import StudioCore
import SwiftUI

struct DictionaryView: View {
    @Environment(AppModel.self) private var model
    @State private var selected: String?
    @State private var removing: PronunciationDictionary?

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: $selected) {
                ForEach($model.dictionaries) { $d in
                    HStack {
                        Toggle("有効", isOn: $d.enabled).labelsHidden().toggleStyle(.checkbox).help("この辞書を使う")
                        Text(d.name).lineLimit(1)
                    }
                    .tag(d.id).onChange(of: d.enabled) { model.dictionaryChanged(d.id) }
                    .contextMenu { Button("削除…", role: .destructive) { removing = d } }
                }
            }
            .navigationSplitViewColumnWidth(min: 150, ideal: 180)
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Button("追加", systemImage: "plus") { selected = model.addDictionary(model.dictionaries.isEmpty ? "共通" : "新しい辞書") }
                    Button("削除", systemImage: "minus") { removing = model.dictionaries.first { $0.id == selected } }.disabled(selected == nil)
                    Spacer()
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).padding(10)
            }
        } detail: {
            if let i = model.dictionaries.firstIndex(where: { $0.id == selected }) { RuleEditor(dictionary: $model.dictionaries[i]).id(selected) } else {
                ContentUnavailableView("辞書がありません", systemImage: "character.book.closed", description: Text("左下の + で辞書を追加してください"))
            }
        }
        .task { try? await model.loadDictionaries(); if selected == nil { selected = model.dictionaries.first?.id } }
        .onChange(of: model.dictionaries.map(\.id)) { _, ids in if selected.map({ !ids.contains($0) }) ?? true { selected = ids.first } }
        .confirmationDialog("「\(removing?.name ?? "")」を削除しますか?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { d in
            Button("削除", role: .destructive) { model.removeDictionary(d.id) }
        } message: { d in Text("登録した \(d.rules.count) 件の読みも消えます。元に戻せません。") }
    }
}

private struct RuleEditor: View {
    @Environment(AppModel.self) private var model
    @Binding var dictionary: PronunciationDictionary
    @State private var sample = ""
    @State private var result = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack { Text("辞書の名前"); TextField("辞書の名前", text: $dictionary.name).labelsHidden().frame(maxWidth: 260); Spacer() }.padding(12)
            Table($dictionary.rules) {
                TableColumn("使う") { $r in Toggle("使う", isOn: $r.enabled).labelsHidden() }.width(34)
                TableColumn("文章の文字") { $r in TextField("nasne", text: $r.from) }.width(min: 90, ideal: 150)
                TableColumn("読み") { $r in TextField("ナスネ", text: $r.to) }.width(min: 90, ideal: 150)
                TableColumn("一致のしかた") { $r in
                    Picker("一致のしかた", selection: $r.match) { Text("独立した語").tag(DictionaryRule.Match.exact); Text("一部分でも").tag(DictionaryRule.Match.partial); Text("正規表現").tag(DictionaryRule.Match.regex) }.labelsHidden()
                }.width(120)
                TableColumn("大小区別") { $r in Toggle("大文字と小文字を区別", isOn: $r.caseSensitive).labelsHidden() }.width(56)
                TableColumn("優先度") { $r in TextField("0", value: $r.priority, format: .number).multilineTextAlignment(.trailing) }.width(50)
                TableColumn("") { $r in
                    Button("この行を削除", systemImage: "trash") { let id = r.id; dictionary.rules.removeAll { $0.id == id } }.labelStyle(.iconOnly).buttonStyle(.borderless)
                }.width(24)
            }
            HStack {
                Button("読みを追加", systemImage: "plus") { dictionary.rules.append(DictionaryRule()) }
                Spacer()
                if let e = model.dictionaryError { Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).lineLimit(2).textSelection(.enabled) }
            }
            .padding(12)
            Divider()
            VStack(alignment: .leading) {
                TextField("文章を入れて、読みを確認", text: $sample)
                Text(result.isEmpty ? " " : result).textSelection(.enabled).foregroundStyle(.secondary)
            }
            .padding(12)
        }
        .onChange(of: dictionary) { old, new in if old.id == new.id { model.dictionaryChanged(new.id) } }
        .task(id: "\(model.dictionaryRevision) \(sample)") {
            guard !sample.isEmpty else { result = ""; return }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            result = (try? await model.engine.preview(sample, readings: [], dictionaries: nil).converted) ?? ""
        }
    }
}
