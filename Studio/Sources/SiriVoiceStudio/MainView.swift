import AppKit
import StudioCore
import SwiftUI
import UniformTypeIdentifiers

struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var inspectorShown = true

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar().navigationSplitViewColumnWidth(min: 160, ideal: 200, max: 320)
        } detail: {
            VStack(spacing: 0) {
                if let problem = model.engineProblem { EngineBanner(problem: problem) }
                if let d = model.current { ScriptEditor(document: d).id(d.id) } else { ContentUnavailableView("台本を選んでください", systemImage: "text.quote") }
            }
            .inspector(isPresented: $inspectorShown) {
                if let d = model.current { InspectorView(document: d).id(d.id).inspectorColumnWidth(min: 270, ideal: 300, max: 420) }
            }
        }
        .navigationTitle(model.current?.script.title ?? "SiriVoice Studio")
        .navigationSubtitle(model.current.map { $0.isDirty && !$0.isEmpty ? "未保存の変更あり" : $0.url?.lastPathComponent ?? "未保存" } ?? "")
        .toolbar { toolbar }
        .task { await model.connect() }
        .sheet(isPresented: $model.exportShown) { if let d = model.current { ExportView(document: d) } }
        .alert("エラー", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) { Button("OK") {} } message: { Text(model.alert ?? "") }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        let active = model.playback?.isActive == true
        ToolbarItem {
            Button("全体を再生", systemImage: "play.square.stack") { model.playAll() }.labelStyle(.titleAndIcon).help("台本全体を最初から再生(⌥⌘↩)")
        }
        ToolbarItemGroup {
            Button("試聴", systemImage: "play.fill") { model.playSelection() }.help("選択した部分を試聴(⌘↩)")
            Button("ここから最後まで", systemImage: "forward.end.fill") { model.playToEnd() }.help("ここから最後まで再生(⇧⌘↩)")
            Button("一時停止", systemImage: model.playback?.status.state == "paused" ? "playpause.fill" : "pause.fill") { model.togglePause() }.disabled(!active).help("一時停止 / 再開(⌥⌘P)")
            Button("停止", systemImage: "stop.fill") { model.stop() }.disabled(!active).help("停止(⌘.)")
        }
        ToolbarItemGroup {
            Button("辞書", systemImage: "character.book.closed") { openWindow(id: "dictionary") }.help("辞書を開く(⌥⌘D)")
            Button("書き出す", systemImage: "square.and.arrow.up") { model.showExport() }.help("音声を書き出す(⌘E)")
            Button("設定", systemImage: "sidebar.trailing") { inspectorShown.toggle() }.help("設定の表示 / 非表示")
        }
    }
}

private struct EngineBanner: View {
    @Environment(AppModel.self) private var model
    let problem: String
    var body: some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            Text(problem).textSelection(.enabled)
            Spacer()
            Button("再試行") { Task { await model.connect() } }
        }
        .padding(10).background(.yellow.opacity(0.12))
    }
}

private struct Sidebar: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        List(selection: Binding(get: { model.selection }, set: { if let id = $0 { model.open(id) } })) {
            Section("台本") {
                ForEach(model.items) { item in
                    HStack {
                        Label(model.title(item), systemImage: "doc.text").lineLimit(1)
                        Spacer(minLength: 4)
                        if model.isDirty(item) { Circle().fill(.secondary).frame(width: 7).help("未保存の変更あり") }
                        if model.isMissing(item) { Image(systemName: "questionmark.circle").foregroundStyle(.secondary).help("ファイルが見つかりません") }
                    }
                    .tag(item.id)
                    .contextMenu {
                        if let url = item.url { Button("Finderで表示") { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
                        Button("一覧から外す") { model.close(item.id) }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button("新規", systemImage: "plus") { model.newScript() }
                Button("開く", systemImage: "folder") { model.showOpenPanel() }
                Spacer()
            }
            .buttonStyle(.borderless).padding(10)
        }
    }
}

struct ScriptEditor: View {
    @Environment(AppModel.self) private var model
    let document: Document

    var body: some View {
        let reading = model.playback.flatMap { $0.documentID == document.id && $0.isActive ? $0.segmentID : nil }
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(document.script.segments.enumerated()), id: \.element.id) { i, s in
                        SegmentRow(document: document, segment: s, number: i + 1, isReading: s.id == reading)
                    }
                    HStack(spacing: 20) {
                        Button("文章を追加", systemImage: "plus") { document.selectedIDs = []; document.addSegment() }
                        Button("待つ行を追加", systemImage: "hourglass") { document.selectedIDs = []; document.addWait() }.help("指定した秒数だけ待つ行を、最後に追加します")
                        if document.isEmpty {
                            Button("テキストから台本を作成…", systemImage: "doc.plaintext") { model.importText() }.help("テキストファイルの 1 行を 1 つの文章にします(⇧⌘O)")
                        }
                    }
                    .buttonStyle(.borderless).padding(.vertical, 10).padding(.leading, 58).frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(12)
            }
            .onChange(of: document.focusRequest) { _, r in if let r { proxy.scrollTo(r.id) } }
            .onChange(of: reading) { _, id in if let id { withAnimation { proxy.scrollTo(id) } } }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { StatusBar(document: document) }
    }
}

private struct StatusBar: View {
    @Environment(AppModel.self) private var model
    let document: Document
    var body: some View {
        HStack {
            let spoken = document.script.segments.filter(\.isSpoken)
            Text("\(document.script.segments.filter { !$0.isWait }.count) 文章(読み上げ \(spoken.count))・\(spoken.reduce(0) { $0 + $1.text.count }) 文字")
            Spacer()
            if let p = model.playback, p.isActive {
                let n = p.status.segment.map { "\($0 + 1)/\(p.ids.count) " } ?? ""
                Text("\(p.status.state == "paused" ? "一時停止中" : "再生中") \(n)\(p.status.position.formatted(.number.precision(.fractionLength(1)))) 秒").monospacedDigit()
            }
        }
        .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 6).background(.bar)
    }
}

/// 並べ替えで運ぶデータ。文字列として運ぶと、文章の入力欄が受け取って書き込んでしまう。
private struct SegmentDrag: Codable, Transferable {
    let id: String
    static var transferRepresentation: some TransferRepresentation { CodableRepresentation(contentType: UTType(exportedAs: "si.f5.markun.sirivoice-segment")) }
}

private struct SegmentRow: View {
    private struct PreviewKey: Equatable { let text: String, readings: [Reading], dictionaries: [String]?, revision: Int, connected: Bool }

    @Environment(AppModel.self) private var model
    let document: Document, segment: Segment, number: Int, isReading: Bool
    @State private var isHovering = false

    var body: some View {
        let selected = document.selectedIDs.contains(segment.id)
        HStack(alignment: .top, spacing: 8) {
            // 番号と兼用にすると、押すときに少し動いただけでドラッグになり、選択できない。
            Image(systemName: "line.3.horizontal").font(.caption).foregroundStyle(.tertiary)
                .frame(width: 14, height: 26).contentShape(.rect).draggable(SegmentDrag(id: segment.id))
                .opacity(isHovering ? 1 : 0.35).help("ドラッグで並べ替え").accessibilityHidden(true)
            Button {
                // 秒数などの欄で入力中の値は、選択が変わる前に確定させる。
                for w in NSApp.windows where w.firstResponder is SegmentNSTextView || (w.firstResponder as? NSTextView)?.isFieldEditor == true { w.makeFirstResponder(nil) }
                let m = NSEvent.modifierFlags
                document.select(segment.id, extend: m.contains(.shift), toggle: m.contains(.command))
            } label: {
                Group { if isReading { Image(systemName: segment.isWait ? "play.fill" : "speaker.wave.2.fill").foregroundStyle(.tint) } else { Text("\(number)").monospacedDigit().foregroundStyle(.secondary) } }
                    .frame(width: 34, height: 26).contentShape(.rect)
            }
            .buttonStyle(.plain).padding(.leading, -8)
            .help("クリックで行を選択(⌘/⇧で複数)").accessibilityLabel(segment.isWait ? "待つ行 \(number) を選択" : "文章 \(number) を選択")

            if let wait = segment.wait { WaitCell(document: document, id: segment.id, wait: wait) } else { textCell(selected) }
        }
        .padding(.leading, 2).padding(.trailing, 6).padding(.vertical, 3)
        .background(isReading ? AnyShapeStyle(.tint.opacity(0.16)) : selected ? AnyShapeStyle(.quaternary.opacity(0.7)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8))
        .onHover { isHovering = $0 }
        .dropDestination(for: SegmentDrag.self) { items, _ in
            guard let id = items.first?.id, document.index(id) != nil else { return false }
            document.move(id, before: segment.id); return true
        }
        .contextMenu {
            if !segment.isWait {
                Button("この文章を試聴") { model.playWholeSegment(segment.id) }
                Button("文ごとに分ける") { pick(); document.splitIntoSentences() }
            }
            Button("下に待つ行を追加") { document.select(segment.id, extend: false, toggle: false); document.addWait() }
            Button("上へ移動") { pick(); document.moveSelected(by: -1) }
            Button("下へ移動") { pick(); document.moveSelected(by: 1) }
            Divider()
            Button("削除", role: .destructive) { pick(); document.deleteSelected() }
        }
        .task(id: PreviewKey(text: segment.text, readings: segment.readings, dictionaries: document.script.dictionaries, revision: model.dictionaryRevision, connected: model.engineProblem == nil)) {
            await model.updateConversion(of: segment, in: document)
        }
    }
    private func pick() { if !document.selectedIDs.contains(segment.id) { document.select(segment.id, extend: false, toggle: false) } }

    @ViewBuilder private func textCell(_ selected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            SegmentTextView(document: document, segment: segment, conversion: document.conversion(for: segment),
                            isFocused: document.focusedID == segment.id, focusRequest: document.focusRequest)
                .id(segment.id)
            if !segment.settings.isEmpty { Text(segment.settings.summary).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(.vertical, 1)

        Button("この文章を試聴", systemImage: "play.circle") { model.playWholeSegment(segment.id) }
            .labelStyle(.iconOnly).buttonStyle(.borderless).padding(.top, 5).opacity(isHovering || selected ? 1 : 0).help("この文章を試聴")
        Toggle("読み上げる", isOn: Binding(get: { segment.enabled }, set: { on in
            // 複数選択中なら、まとめて切り替える。
            let ids = selected ? document.selectedIDs : [segment.id]
            document.edit { s in for i in s.segments.indices where ids.contains(s.segments[i].id) && !s.segments[i].isWait { s.segments[i].enabled = on } }
        }))
        .labelsHidden().toggleStyle(.checkbox).padding(.top, 5).help("この文章を読み上げる")
    }
}

/// 待つ行の中身。秒数だけを持つ。
private struct WaitCell: View {
    let document: Document, id: String, wait: Double
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "hourglass").foregroundStyle(.secondary).accessibilityHidden(true)
            WaitField(value: wait) { document.setWait($0, [id]) }.focused($focused).textFieldStyle(.roundedBorder)
            Text("秒待つ").foregroundStyle(.secondary)
            Spacer()
        }
        .frame(minHeight: 28)
        .onChange(of: focused) { _, on in if on { document.select(id, extend: false, toggle: false) } }
        .onChange(of: document.focusRequest, initial: true) { _, r in
            guard r?.id == id else { return }
            // 追加した直後は欄がまだ画面に無いので、次の周期に回す。
            DispatchQueue.main.async { document.focusRequest = nil; focused = true }
        }
    }
}

struct WaitField: View {
    let value: Double?, change: (Double) -> Void
    var body: some View {
        TextField("待つ秒数", value: Binding(get: { value }, set: { if let v = $0, v != value { change(v) } }), format: .number.precision(.fractionLength(0...2)), prompt: Text("—"))
            .labelsHidden().multilineTextAlignment(.trailing).frame(width: 60)
    }
}
