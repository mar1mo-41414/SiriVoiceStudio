# SiriVoice Studio

[English README →](README-EN.md)

macOS の Siri が応答に使う音声で、任意のテキストを読み上げ・WAV 保存するプロジェクトです。
現在は Phase 1(技術実証)が完了した段階で、コマンドラインの検証プログラムだけがあります。

## 必要なもの

- Apple シリコンの Mac(動作確認: macOS 27)
- Xcode(macOS 27 SDK)
- システム設定で導入済みの Siri 音声

## 使い方

```bash
./scripts/build.sh
```

```bash
./build/sirivoice-probe voices
```

```bash
./build/sirivoice-probe say -v sakura -o hello.wav -- "こんにちは。"
```

- `-o` を付けないとその場で再生します。両方行うときは `-o 出力.wav --play` です。
- テキストを省略すると標準入力から読みます。
- `--rate` で速度を変えられます(0.5〜2.0 で確認済み)。

日本語の声は `hiro`(Siri の設定での「声1」)、`sakura`(「声2」)、`o-ren`、`hattori` です。

## 現在わかっていること

- Siri と同じ音声モデルで合成でき、48kHz・モノラルの WAV に保存できます。
- エンジンが受け付ける調整は速度だけです。音程と音量は後処理が必要です。
- macOS の非公開 API を使うため、macOS の更新で動かなくなる可能性があります。

詳細は [Phase 1 技術調査レポート](docs/phase1-report.md)、経緯は [HISTORY.md](HISTORY.md) にあります。生成例は `samples/` です。
