import SwiftUI

/// 設定(⌘,)。ふだんの保存先を決める。
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                ForEach(AppModel.FolderKind.allCases) { FolderRow(kind: $0, folder: model.folders[$0]) }
            } header: { Text("保存先") } footer: {
                Text("保存や書き出しのときに、最初に開く場所です。そのつど別の場所も選べます。指定しないときは、前回の場所か、台本のある場所が開きます。")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped).frame(width: 520).fixedSize(horizontal: false, vertical: true)
    }
}

private struct FolderRow: View {
    @Environment(AppModel.self) private var model
    let kind: AppModel.FolderKind, folder: URL?

    var body: some View {
        LabeledContent {
            HStack {
                Text(folder.map(AppModel.displayPath) ?? "指定なし").lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).help(folder?.path ?? "")
                Button("選択…") { if let url = AppModel.chooseFolder(from: folder) { model.setFolder(kind, url) } }.accessibilityLabel("\(kind.title)の保存先を選択")
                if folder != nil { Button("解除") { model.setFolder(kind, nil) }.accessibilityLabel("\(kind.title)の保存先を解除") }
            }
        } label: {
            Text(kind.title)
            if let folder, !AppModel.isFolder(folder) { Text("見つかりません").foregroundStyle(.orange) }
        }
    }
}
