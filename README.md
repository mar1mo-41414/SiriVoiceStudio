# SiriVoice Studio

[English README →](README-EN.md)

macOS の Siri が応答に使う音声で、任意のテキストを読み上げ・音声ファイル化するプロジェクトです。
標準の声は、Siri の「声2」にあたる `sakura` です。

| 部分 | 状態 |
|---|---|
| SiriVoice Engine(コマンドと HTTP API) | 利用可能 |
| SiriVoice Studio(GUI アプリ) | 利用可能 |

## 必要なもの

- Apple シリコンの Mac(動作確認: macOS 27)
- Xcode(macOS 27 SDK)
- システム設定で導入済みの Siri 音声

## アプリで使う

```bash
Studio/scripts/build_app.sh
```

`Studio/build/SiriVoice Studio.app` ができます。エンジンも中に入るので、このアプリだけで動きます。

台本を文章ごとに編集し、速度・音程・音量・無音・読みを、文章単位でも選んだ文字だけでも変えられます。行と行の間隔も行ごとに決められ、指定した秒数だけ待つ行も入れられます。試聴と WAV の書き出しもできます。
1 行に 1 文ずつ書いたテキストファイルから、台本を作ることもできます(「ファイル」→「テキストから台本を作成…」)。
入れ方から操作までの詳しい説明は、[説明書](docs/manual.md) を見てください。

## コマンドで使う

```bash
swift build -c release --package-path Engine
```

実行ファイルは `Engine/.build/release/sirivoice` にできます。以下では実行ファイルを `sirivoice` と書きます。

```bash
sirivoice synth "こんにちは。"
```

```bash
sirivoice synth -o hello.wav --rate 1.1 --pitch 1.05 "こんにちは。"
```

```bash
sirivoice voices
```

`-o` が無ければ再生、あれば WAV に保存します(両方なら `--play` も付けます)。全オプションは `sirivoice --help` で確認できます。

## ほかのプログラムから使う

```bash
sirivoice serve
```

```bash
curl -s http://127.0.0.1:47820/v1/synthesize -H 'Content-Type: application/json' -d '{"text":"こんにちは。"}' -o hello.wav
```

エンジンは常駐しません。300 秒間使われないか、`POST /v1/shutdown` を受け取ると終了します。
API の詳細と、Python・JavaScript・Swift の例は [エンジン API 説明書](docs/api.md) を見てください。

## 読み間違いを直す(辞書)

アプリでは画面から登録できます。コマンドでは次のようにします。

```bash
echo '{"id":"names","rules":[{"from":"nasne","to":"ナスネ"}]}' | sirivoice dict set -
```

```bash
sirivoice dict preview "nasneを買いました。"
```

辞書は登録した語だけに効きます。`nasne` を登録しても `nasnebian` の読みは直らないので、別の語として登録してください。
文章の中の 1 か所だけを直す方法は、[アプリの場合](docs/manual.md#その場所だけ直す) と [API の場合](docs/api.md#8-読みを-1-か所だけ直す-readings) を見てください。

保存先は `~/Library/Application Support/SiriVoiceEngine/dictionaries.json` で、手で編集しても次回の合成から反映されます。
規則の種類と適用順は [エンジン API 説明書](docs/api.md#12-辞書) にあります。

## 注意

- macOS の非公開 API を使うため、macOS の更新で動かなくなる可能性があります。
- Siri 音声が使えないときは、標準音声で代用せずエラーになります。

## 文書

- [説明書](docs/manual.md): 入れ方、アプリとコマンドの使い方、困ったときの対処
- [エンジン API 説明書](docs/api.md): ほかのプログラムから使う方法
- [Phase 1 技術調査レポート](docs/phase1-report.md)
- [作業履歴](HISTORY.md)
- [AGENTS.md](AGENTS.md): AI が作業するときの指示書
