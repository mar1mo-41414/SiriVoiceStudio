# SiriVoice Studio

[English README →](README-EN.md)

macOS の Siri が返事に使う声で、好きな文章を読み上げ、音声ファイル(WAV)にする Mac アプリです。
標準の声は、日本語の Siri の「声2」にあたる `sakura` です。

![編集画面。文章が 1 行ずつ並び、右側に速度や音程のバーと、単語ごとの読みがある](docs/images/main.jpg)

- 速度・音程・音量・無音を、文章ごとにも、選んだ文字だけにも設定できる
- 読み間違いを、辞書でも、その場所だけでも直せる
- 行と行の間隔を決めたり、指定した秒数だけ待つ行を入れたりできる
- 1 行に 1 文ずつ書いたテキストファイルから、台本を作れる
- コマンドや、ほかのプログラムからも使える

## 必要なもの

- Apple シリコンの Mac(macOS 26 または 27)
- システム設定で導入済みの Siri の声

## ダウンロード

[Releases](https://github.com/mar1mo-41414/SiriVoiceStudio/releases/latest) から `SiriVoice-Studio-x.y.z.zip` をダウンロードし、展開した `SiriVoice Studio.app` を「アプリケーション」フォルダに移します。

> [!WARNING]
> **署名なしのアプリです。** Apple の開発者証明書による署名と公証を受けていないため、最初に開くとき macOS に止められます。次のどちらかで開いてください。
>
> - 一度開こうとして警告を閉じたあと、システム設定 >「プライバシーとセキュリティ」の下のほうにある「このまま開く」を押す
> - ターミナルで `xattr -dr com.apple.quarantine "/Applications/SiriVoice Studio.app"` を実行する
>
> 配布元を Apple が確認したものではありません。心配な場合は、[ソースから組み立てて](#ソースから組み立てる)ください。

## 使い方

1. アプリを開き、文章を入力します。Return で次の行に移ります。
2. 右側のバーで声を調整し、行の再生ボタンで試聴します。
3. 共有ボタン(⌘E)から、WAV に書き出します。

詳しい操作は [説明書](docs/manual.md) にあります。

### コマンドで使う

実行ファイル `sirivoice` は、アプリの中の `SiriVoice Studio.app/Contents/Helpers/sirivoice` にあります。

```bash
sirivoice synth "こんにちは。"
```

```bash
sirivoice synth -o hello.wav --rate 1.1 --pitch 1.05 "こんにちは。"
```

### ほかのプログラムから使う

`sirivoice serve` で起動すると、同じ Mac の中から HTTP で使えます。

```bash
curl -s http://127.0.0.1:47820/v1/synthesize -H 'Content-Type: application/json' -d '{"text":"こんにちは。"}' -o hello.wav
```

Python・JavaScript・Swift の例は [エンジン API 説明書](docs/api.md) にあります。

## ソースから組み立てる

Xcode(macOS 27 SDK を含むもの)が必要です。

```bash
Studio/scripts/build_app.sh
```

`Studio/build/SiriVoice Studio.app` ができます。

## 注意

- 個人が作った非公式のアプリで、Apple とは関係ありません。Siri と macOS は Apple Inc. の商標です。
- macOS の非公開の仕組みを使うため、macOS の更新で動かなくなる可能性があります。
- **作った音声の使いみちは、macOS の使用許諾契約に従ってください。** macOS に入っている声の利用は、個人的・非営利の目的に限られ、音声の公開や再配布は認められていません。
- 使えるのは、Mac の画面にログインしているときだけです。
- 声のデータは、このアプリに入っていません。Mac に導入済みの Siri の声を使います。

## 文書

- [説明書](docs/manual.md): 入れ方、アプリとコマンドの使い方、困ったときの対処
- [エンジン API 説明書](docs/api.md): ほかのプログラムから使う方法
- [技術調査レポート](docs/phase1-report.md): Siri の声で合成する仕組み
- [作業履歴](HISTORY.md)、[AGENTS.md](AGENTS.md)(AI が作業するときの指示書)
- [参考にしたソフトウェアのライセンス](docs/THIRD-PARTY-NOTICES.md)
