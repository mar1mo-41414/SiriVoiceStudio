import AppKit
import StudioCore
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func application(_ application: NSApplication, open urls: [URL]) { model.open(urls.filter(\.isFileURL)) }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationDidBecomeActive(_ notification: Notification) {
        // CLI などで辞書が変わっていれば取り込む。エンジンが止まっているときは起こさない。
        Task { if await model.engine.isRunning { try? await model.loadDictionaries() } }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !model.isExporting || confirmStopExport() else { return .terminateCancel }
        guard model.confirmQuit() else { return .terminateCancel }
        Task { await model.shutdown(); sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
    private func confirmStopExport() -> Bool {
        let a = NSAlert()
        a.messageText = "書き出しの途中です。中止して終了しますか?"
        a.addButton(withTitle: "続ける"); a.addButton(withTitle: "中止して終了").hasDestructiveAction = true
        return a.runModal() == .alertSecondButtonReturn
    }
}

@main struct StudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("SiriVoice Studio", id: "main") {
            MainView().environment(delegate.model).frame(minWidth: 820, minHeight: 480)
        }
        .defaultSize(width: 1160, height: 740)
        .commands { StudioCommands(model: delegate.model) }

        Window("辞書", id: "dictionary") {
            DictionaryView().environment(delegate.model).frame(minWidth: 720, minHeight: 380)
        }
        .defaultSize(width: 860, height: 520)
        .keyboardShortcut("d", modifiers: [.command, .option])

        Window("SiriVoice Studio ヘルプ", id: "help") { HelpView() }
            .windowResizability(.contentSize)
            .defaultPosition(.center)
            .restorationBehavior(.disabled)
            .commandsRemoved()  // 「ヘルプ」メニューから開くので、「ウインドウ」メニューには出さない。

        Settings { SettingsView().environment(delegate.model) }
    }
}

struct StudioCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    private var document: Document? { model.current }
    private var hasSelection: Bool { document?.selectedIDs.isEmpty == false }

    /// 辞書や数値欄を編集しているときは、その欄の取り消しを優先する。
    private func undo(_ redo: Bool) {
        if let field = NSApp.keyWindow?.firstResponder as? NSTextView, field.isFieldEditor, let m = field.undoManager, redo ? m.canRedo : m.canUndo { redo ? m.redo() : m.undo(); return }
        // 辞書・設定・ヘルプの画面が手前にあるときに、見えていない台本を変えない。
        let window = NSApp.keyWindow?.identifier?.rawValue ?? ""
        guard !window.contains("dictionary"), !window.contains("Settings"), !window.contains("help") else { return }
        redo ? document?.redo() : document?.undo()
    }

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("SiriVoice Studio ヘルプ") { openWindow(id: "help") }.keyboardShortcut("?")
        }
        CommandGroup(replacing: .newItem) {
            Button("新規台本") { model.newScript() }.keyboardShortcut("n")
            Button("開く…") { model.showOpenPanel() }.keyboardShortcut("o")
            Button("テキストから台本を作成…") { model.importText() }.keyboardShortcut("o", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .saveItem) {
            Button("保存") { model.save() }.keyboardShortcut("s")
            Button("別名で保存…") { model.save(asNew: true) }.keyboardShortcut("s", modifiers: [.command, .shift])
            Divider()
            Button("音声を書き出す…") { model.showExport() }.keyboardShortcut("e")
        }
        CommandGroup(replacing: .undoRedo) {
            Button("取り消す") { undo(false) }.keyboardShortcut("z")
            Button("やり直す") { undo(true) }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandMenu("文章") {
            Button("文章を追加") { document?.addSegment() }.keyboardShortcut("n", modifiers: [.command, .option])
            Button("待つ行を追加") { document?.addWait() }.keyboardShortcut("n", modifiers: [.command, .option, .shift])
            Button("文ごとに分ける") { document?.splitIntoSentences() }.disabled(!hasSelection)
            Divider()
            Button("上へ移動") { document?.moveSelected(by: -1) }.keyboardShortcut(.upArrow, modifiers: [.command, .option]).disabled(!hasSelection)
            Button("下へ移動") { document?.moveSelected(by: 1) }.keyboardShortcut(.downArrow, modifiers: [.command, .option]).disabled(!hasSelection)
            Button("すべての文章を選択") { if let d = document { d.focusedID = nil; d.selectedIDs = Set(d.script.segments.map(\.id)) } }.keyboardShortcut("a", modifiers: [.command, .shift])
            Divider()
            Button("文章を削除") { document?.deleteSelected() }.keyboardShortcut(.delete, modifiers: [.command, .shift]).disabled(!hasSelection)
        }
        CommandMenu("再生") {
            Button("選択した部分を試聴") { model.playSelection() }.keyboardShortcut(.return).disabled(!hasSelection)
            Button("ここから最後まで再生") { model.playToEnd() }.keyboardShortcut(.return, modifiers: [.command, .shift])
            Button("台本全体を再生") { model.playAll() }.keyboardShortcut(.return, modifiers: [.command, .option])
            Divider()
            Button(model.playback?.status.state == "paused" ? "再開" : "一時停止") { model.togglePause() }.keyboardShortcut("p", modifiers: [.command, .option]).disabled(model.playback?.isActive != true)
            Button("停止") { model.stop() }.keyboardShortcut(".").disabled(model.playback?.isActive != true)
        }
    }
}
