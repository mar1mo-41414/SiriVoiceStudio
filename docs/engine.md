# SiriVoice Engine 仕様

## 起動と終了

```bash
sirivoice serve --port 47820 --idle-timeout 300
```

- `127.0.0.1` だけで待ち受けます。
- 準備ができると、標準出力に 1 行の JSON を出します。`--port 0` なら空きポートを選ぶので、ここから番号を読み取ってください。

```json
{"event":"ready","pid":1234,"port":47820,"url":"http://127.0.0.1:47820"}
```

- `--idle-timeout` 秒のあいだ要求も再生も無ければ終了します。一時停止中は「使用中」とみなしません。
- `POST /v1/shutdown`、SIGTERM、SIGINT でも終了します。
- Web ページから操作されないよう、`Origin` ヘッダー付きの要求と、`Host` が `127.0.0.1` / `localhost` 以外の要求は拒否します。

## API

本文は JSON で、`Content-Type: application/json` が必要です。不明な項目はエラーになります。

| メソッドとパス | 内容 |
|---|---|
| `GET /v1/status` | エンジンと再生の状態 |
| `GET /v1/voices` | 使える Siri 音声の一覧 |
| `POST /v1/synthesize` | 合成して音声を返す |
| `POST /v1/play` | 合成しながら再生する。すぐに 202 を返す。前の再生は止まる |
| `POST /v1/pause` `resume` `stop` | 再生の一時停止・再開・停止 |
| `GET /v1/dictionary` | 辞書をすべて取得 |
| `POST /v1/dictionary` | 辞書を 1 つ登録(同じ `id` は置き換え) |
| `DELETE /v1/dictionary/{id}` | 辞書を削除 |
| `POST /v1/dictionary/preview` | 辞書と読みの指定を適用した結果と、単語の一覧 |
| `POST /v1/shutdown` | エンジンを終了 |

### 合成と再生の要求

```json
{
  "voice": "sakura",
  "settings": {"rate": 1.0},
  "segments": [
    {"text": "今日は"},
    {"text": "とても", "settings": {"pitch": 1.1, "volume": 1.2}},
    {"text": "良い天気です。", "settings": {"postSilence": 0.5}}
  ],
  "format": "wav"
}
```

- `text`(1 つの文章)と `segments`(区間ごとに設定)は、どちらか一方を指定します。
- 設定は「範囲(`ranges`)→ 区間 → 要求全体 → 標準値」の順に決まります。

| 設定 | 範囲 | 標準 | 実現方法 |
|---|---|---|---|
| `rate` 速度 | 0.25〜4 | 1 | Siri のエンジン |
| `pitch` 音程 | 0.5〜2 | 1 | 後処理(長さと音量は保つ) |
| `volume` 音量 | 0〜4 | 1 | 後処理 |
| `preSilence` `postSilence` 前後の無音(秒) | 0〜60 | 自然な間 | 無音を挿入 |
| `gapAfter` 次の区間までの間隔(秒) | 0〜60 | 自然な間 | 無音を挿入 |

- 無音を省略すると、句点などで終わる区間のあとに Siri と同じ長さの間(約 0.28 秒、速度に比例)が入ります。どちらかの無音を指定した箇所では、その値だけを使います。文の途中で終わる区間のあとには間を入れません。
- `gapAfter` は、次の区間があるときだけ入ります。自然な間の代わりになり、前後の無音とは足し合わせます(区間の間 = `postSilence` + `gapAfter` + 次の `preSilence`)。区間か要求全体に指定し、`ranges` には指定できません。
- 区間の `ranges`: 文章の一部分だけの設定。`[{"location": 3, "length": 3, "settings": {"pitch": 1.2}}]` のように、`readings` と同じ数え方で指定します。重なりは不可です。文章全体に辞書を適用してから分けるので、`segments` に切って送る場合と違い、辞書の一致が変わりません。置き換わる語の一部だけを指すと、その語全体に効きます。設定の変わり目では別々に合成するため、抑揚が途切れることがあります。
- 区間の `readings`: その箇所だけの読み。[単語を 1 つだけ直す](#単語を-1-つだけ直す)を参照。
- `dictionaries`: 省略 = 有効な辞書すべて、`[]` = 使わない、`["id"]` = 指定した辞書だけ(無効にした辞書も使える)。
- `format`: `wav` は完成後にまとめて返します。`pcm`(48kHz / 16bit / モノラル、リトルエンディアン)は合成できた分から順に届きます。
- WAV の応答ヘッダー: `X-SiriVoice-Duration`(秒)、`X-SiriVoice-Voice`、`X-SiriVoice-Clipped-Samples`(音量の上げすぎで歪んだサンプル数)。
- 合成を中止するには接続を切ります。

### 進み具合

`GET /v1/status` で確認できます。番号はどちらも、要求の `segments` の 0 から数えた位置です。

- `playback.segment`: 再生中に、今読んでいる区間。`playback.position` は再生した秒数。
- `syntheses`: 進行中の合成の一覧。`{"segment": 3, "segments": 10}` は、全 10 区間のうち 3 番(4 つ目)を処理中という意味。

### エラー

```json
{"error": {"code": "voice_not_found", "message": "…"}}
```

| 状態 | `code` |
|---|---|
| 400 / 411 / 413 / 415 / 431 | `invalid_request` `dictionary_invalid` `bad_request` |
| 403 | `forbidden` |
| 404 | `not_found` `voice_not_found` `dictionary_not_found` |
| 405 | `method_not_allowed` |
| 409 | `not_playing` `cancelled` |
| 422 | `nothing_to_speak`(読み上げられる文字が無い) |
| 500 | `synthesis_failed` `voice_substituted`(別の声で合成された) `output_failed` `internal` |
| 503 | `engine_unavailable`(Siri の音声機能が使えない) `busy` |

`pcm` で送信を始めたあとに失敗した場合は、終端を送らずに接続を閉じます。

## 辞書

```json
{
  "id": "names",
  "name": "固有名詞",
  "enabled": true,
  "rules": [
    {"from": "XG", "to": "エックスジー", "match": "exact", "priority": 0, "caseSensitive": true, "enabled": true}
  ]
}
```

`from` と `to` 以外は省略できます。省略時は `match` が `exact`、`caseSensitive` が `false` です。

| `match` | 一致の仕方 |
|---|---|
| `exact` 完全一致 | 独立した語だけ。`API` は `RAPID` や `APIs` に一致しない |
| `partial` 部分一致 | 語の途中でも一致 |
| `regex` 正規表現 | ICU 形式。`to` で `$1` などを使える |

日本語には語の区切りが無いため、`exact` は文字の種類(英数字・漢字・カタカナ・ひらがな)の変わり目を区切りとみなします。`今日` は「今日は」に一致し、「今日中」には一致しません。

適用の順序:

0. 箇所ごとの読み(`readings`)を最優先で確定する。その範囲に重なる辞書の一致は使わない。
1. すべての規則を**元の文章**と照合する。置き換えた結果が、別の規則で再び置き換わることはない。
2. 一致した範囲が重なったら、`priority` が大きい → 一致が長い → 辞書の並び順 → 規則の並び順、で 1 つだけ採用する。

元の文章は変更しません。

### 単語を 1 つだけ直す

辞書とは別に、文章の中の 1 か所だけに読みを付けられます。辞書より優先され、その結果が辞書で置き換わることもありません。

1. `POST /v1/dictionary/preview` に `{"text":"nasneをnasnebianにします。"}` を送ると、`words` に単語の一覧が返ります(抜粋)。

```json
{"location": 6, "length": 9, "original": "nasnebian", "reading": "nasnebian", "source": "none"}
```

2. 直したい単語の `location` `length` `original` をそのまま使い、`reading` を書き換えて合成します。

```json
{"segments": [{
  "text": "nasneをnasnebianにします。",
  "readings": [{"location": 6, "length": 9, "original": "nasnebian", "reading": "ナスネビアン"}]
}]}
```

- `source` は、`manual`(箇所ごとの読み)、`dictionary`(辞書。`dictionary` と `rule` に適用元が入る)、`none`(Siri 任せ)のどれかです。`none` の `reading` は元の文字列で、Siri の実際の読み方ではありません。
- `reading` を元と同じ文字列にすると、その箇所だけ辞書を適用しません。空にすると、その箇所を読みません。
- 範囲は単語の一覧と違っていてもかまいません。複数の単語をまとめても、単語の一部だけでも指定できます。
- 位置は UTF-16 単位で、区間の `text` の先頭から数えます。`original` は省略できますが、付けておくと、文章の編集で位置がずれたときに違う単語を読み替えず、エラーになります。
- 確認用の API にも `readings` を渡せます。

同じ単語を何度も使うなら、辞書に `nasnebian` → `ナスネビアン` を登録してください。`nasne` の規則があっても、長く一致するほうが優先されます(`priority` が同じ場合)。

## 内部構成

| ファイル(`Engine/Sources/SiriVoiceCore/`) | 役割 |
|---|---|
| `SiriBackend.swift` | 非公開 API に触れる唯一の場所 |
| `TextSplitter.swift` | 長文を 200 文字以内に文の切れ目で分割 |
| `Synthesizer.swift` | 辞書 → 分割 → 合成 → 後処理 → 出力 |
| `PronunciationDictionary.swift` | 辞書 |
| `AudioProcessing.swift` | 音程・音量、WAV 書き出し |
| `Player.swift` | 再生 |
| `HTTPServer.swift` `APIServer.swift` | HTTP と API |

- 起動時に必要な非公開シンボルを調べ、足りなければ異常終了せず `engine_unavailable` を返します。
- 合成のたびに、実際に使われた声をデーモンの報告で確認します。
- 同じ文を続けて合成すると、デーモンは非可逆圧縮の音声を返します。これを避けるため、速度を ±0.05% の範囲でずらしています。

## テスト

```bash
swift test --package-path Engine
```

```bash
python3 Engine/scripts/live_test.py
```

2 つ目は実際の Siri 音声を使います(約 1 分、音は出ません)。先にリリースビルドが必要です。
