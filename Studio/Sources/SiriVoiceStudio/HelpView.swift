import AppKit
import SwiftUI

/// 「ヘルプ」メニューから開く画面。版の番号と、説明書・GitHub へのリンクを出す。
struct HelpView: View {
    static let repository = URL(string: "https://github.com/mar1mo-41414/SiriVoiceStudio")!
    static let manual = URL(string: "https://github.com/mar1mo-41414/SiriVoiceStudio/blob/main/docs/manual.md")!
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "不明"

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72).accessibilityHidden(true)
            VStack(spacing: 4) {
                Text("SiriVoice Studio").font(.headline)
                Text("バージョン \(version)").foregroundStyle(.secondary).textSelection(.enabled)
            }
            VStack(spacing: 8) {
                link("説明書を読む", "book", Self.manual)
                link("GitHub を開く", "chevron.left.forwardslash.chevron.right", Self.repository)
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(width: 280)
    }

    private func link(_ title: String, _ image: String, _ url: URL) -> some View {
        Link(destination: url) { Label(title, systemImage: image).frame(maxWidth: .infinity) }
            .buttonStyle(.bordered).help(url.absoluteString)
    }
}
