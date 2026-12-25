`SiriVoice-Studio-x.y.z.zip` をダウンロードし、展開した `SiriVoice Studio.app` を「アプリケーション」フォルダに移してください。Apple シリコンの Mac(macOS 26 または 27)と、システム設定で導入済みの Siri の声が必要です。

> [!WARNING]
> **署名なしのアプリです。** Apple の開発者証明書による署名と公証を受けていないため、最初に開くとき macOS に止められます。次のどちらかで開いてください。
>
> - 一度開こうとして警告を閉じたあと、システム設定 >「プライバシーとセキュリティ」の下のほうにある「このまま開く」を押す
> - ターミナルで `xattr -dr com.apple.quarantine "/Applications/SiriVoice Studio.app"` を実行する
>
> **This app is unsigned and not notarized.** macOS blocks it the first time. Try to open it once, then press "Open Anyway" in System Settings > Privacy & Security.

使い方は [説明書](https://github.com/mar1mo-41414/SiriVoiceStudio/blob/main/docs/manual.md) を見てください。作った音声の使いみちは、macOS の使用許諾契約に従ってください(個人的・非営利の目的に限られ、公開や再配布は認められていません)。
