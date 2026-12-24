import AppKit
import StudioCore
import SwiftUI

struct ExportView: View {
    enum Scope: Hashable { case all, selection }
    enum Mode: Hashable { case joined, separate, both }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let document: Document
    @State private var scope = Scope.all
    @State private var mode = Mode.joined
    @State private var name = ""
    @State private var folder = AppModel.StartFolder()
    @State private var progress: Double?
    @State private var task: Task<Void, Never>?
    @State private var message: String?
    @State private var failed = false
    @State private var results: [URL] = []

    private var selectionLabel: String {
        switch document.target {
        case .range(let id, let r): "選択した文字「\((document.segment(id)!.text as NSString).substring(with: r).prefix(10))」"
        case .segments(let ids): "選択した文章(\(ids.count) 個)"
        case .none, .waits: "選択した部分"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Picker("書き出す部分", selection: $scope) { Text("台本全体").tag(Scope.all); Text(selectionLabel).tag(Scope.selection) }.pickerStyle(.inline)
                Picker("ファイルの分け方", selection: $mode) { Text("1 つにつなぐ").tag(Mode.joined); Text("文章ごとに分ける").tag(Mode.separate); Text("両方").tag(Mode.both) }.pickerStyle(.inline)
                TextField("ファイル名", text: $name)
                LabeledContent {
                    HStack { Text(folder.url.map(AppModel.displayPath) ?? "未選択").lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).help(folder.url?.path ?? ""); Button("選択…", action: chooseFolder) }
                } label: {
                    Text("保存先")
                    if let missing = folder.missing { Text("設定した「\(AppModel.displayPath(missing))」が見つかりません").foregroundStyle(.orange) }
                }
            }
            .formStyle(.grouped).disabled(progress != nil)
            if let progress { ProgressView(value: progress).padding(.horizontal, 20) }
            if let message { Text(message).foregroundStyle(failed ? .red : .secondary).textSelection(.enabled).padding(.horizontal, 20).frame(maxWidth: .infinity, alignment: .leading) }
            HStack {
                if !results.isEmpty { Button("Finderで表示") { NSWorkspace.shared.activateFileViewerSelecting(results) } }
                Spacer()
                if progress != nil { Button("中止") { task?.cancel() }.keyboardShortcut(.cancelAction) } else {
                    Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("書き出す", action: export).keyboardShortcut(.defaultAction).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(20)
        }
        .frame(width: 480)
        .interactiveDismissDisabled(progress != nil)
        .onAppear {
            name = document.script.title
            folder = model.exportFolder(for: document)
            if case .range = document.target { scope = .selection }
        }
        .onChange(of: model.folders[.audio]) { folder = model.exportFolder(for: document) }
    }

    private func chooseFolder() {
        if let url = AppModel.chooseFolder(from: folder.url) { folder = .init(url: url); model.rememberExportFolder(url) }
    }

    private func export() {
        if folder.url == nil { chooseFolder() }
        guard let folder = folder.url else { return }
        let base = ExportNaming.sanitize(name), script = document.script
        progress = 0; message = nil; failed = false; results = []; model.isExporting = true
        task = Task {
            defer { progress = nil; model.isExporting = false }
            do {
                let parts = (scope == .all ? script.segments : try await model.selectedParts(of: document)).filter(\.isPlayed), spoken = parts.filter(\.isSpoken)
                guard !spoken.isEmpty else { throw StudioError("読み上げる文章がありません。無効にした文章は書き出されません") }
                var jobs: [(url: URL, segments: [Segment])] = []
                if mode != .separate { jobs.append((folder.appendingPathComponent(base + ".wav"), parts)) }
                // 待つ行は、つないだ音声にだけ入れる。
                if mode != .joined { jobs += zip(ExportNaming.files(base: base, segments: spoken), spoken).map { (folder.appendingPathComponent($0), [$1]) } }
                let existing = jobs.map(\.url).filter { FileManager.default.fileExists(atPath: $0.path) }
                guard existing.isEmpty || confirmOverwrite(existing) else { return }

                let total = Double(jobs.reduce(0) { $0 + $1.segments.count })
                var done = 0.0, seconds = 0.0, clipped = false
                for job in jobs {
                    // つないだ音声は時間がかかるので、処理中の文章の番号を問い合わせて進み具合に反映する。
                    let start = done
                    let watcher = Task { while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(250)); if job.segments.count > 1, let s = try? await model.engine.status().syntheses.first, !Task.isCancelled { progress = (start + Double(s.segment)) / total } } }
                    defer { watcher.cancel() }
                    let r = try await model.engine.export(script.request(for: job.segments), to: job.url)
                    results.append(job.url); seconds = max(seconds, r.duration); clipped = clipped || r.clipped > 0
                    done += Double(job.segments.count); progress = done / total
                }
                message = "\(jobs.count) 個のファイルを書き出しました。" + (mode == .separate ? "" : "長さ \(seconds.formatted(.number.precision(.fractionLength(1)))) 秒。") + (clipped ? "音量が大きすぎて音が歪んだ部分があります。" : "")
            } catch is CancellationError { message = results.isEmpty ? "中止しました。" : "中止しました。\(results.count) 個は書き出し済みです。" } catch { failed = true; message = error.localizedDescription }
        }
    }
    private func confirmOverwrite(_ urls: [URL]) -> Bool {
        let a = NSAlert()
        a.messageText = urls.count == 1 ? "「\(urls[0].lastPathComponent)」はすでにあります。置き換えますか?" : "同じ名前のファイルが \(urls.count) 個あります。置き換えますか?"
        a.addButton(withTitle: "キャンセル"); a.addButton(withTitle: "置き換える").hasDestructiveAction = true
        return a.runModal() == .alertSecondButtonReturn
    }
}
