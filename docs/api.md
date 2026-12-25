# SiriVoice Engine API 説明書

SiriVoice Engine は、macOS の Siri の声で文章を読み上げるエンジンです。このエンジンを、ほかのプログラムから HTTP で使う方法を説明します。
対象はエンジン 0.5.2 です。アプリの使い方やコマンドだけで使う方法は [全体の説明書](manual.md) にあります。

## 目次

1. [まず試す](#1-まず試す)
2. [API の一覧](#2-api-の一覧)
3. [起動と終了](#3-起動と終了)
4. [共通の決まり](#4-共通の決まり)
5. [音声を作る: `POST /v1/synthesize`](#5-音声を作る-post-v1synthesize)
6. [声の調整: `settings`](#6-声の調整-settings)
7. [文章の一部分だけを変える: `ranges`](#7-文章の一部分だけを変える-ranges)
8. [読みを 1 か所だけ直す: `readings`](#8-読みを-1-か所だけ直す-readings)
9. [その場で再生する: `POST /v1/play`](#9-その場で再生する-post-v1play)
10. [状態と進み具合: `GET /v1/status`](#10-状態と進み具合-get-v1status)
11. [声の一覧: `GET /v1/voices`](#11-声の一覧-get-v1voices)
12. [辞書](#12-辞書)
13. [エラー](#13-エラー)
14. [プログラムの例](#14-プログラムの例)
15. [制限と注意](#15-制限と注意)

## 1. まず試す

エンジンの実行ファイルは `sirivoice` という 1 つのファイルです。次のどちらでも使えます。

- アプリに入っているもの: `SiriVoice Studio.app/Contents/Helpers/sirivoice`
- 自分でビルドしたもの(プロジェクトのフォルダで行う): `swift build -c release --package-path Engine` を実行すると `Engine/.build/release/sirivoice` にできる

以下では、実行ファイルを `sirivoice` と書きます。

**1. エンジンを起動する。** このターミナルは開いたままにします。

```bash
sirivoice serve
```

次の 1 行が出れば準備完了です。

```json
{"event":"ready","pid":1234,"port":47820,"url":"http://127.0.0.1:47820"}
```

**2. 別のターミナルから、音声ファイルを作る。**

```bash
curl -s http://127.0.0.1:47820/v1/synthesize -H 'Content-Type: application/json' -d '{"text":"こんにちは。今日は良い天気です。"}' -o hello.wav
```

```bash
afplay hello.wav
```

**3. ファイルを作らず、その場で再生する。**

```bash
curl -s http://127.0.0.1:47820/v1/play -H 'Content-Type: application/json' -d '{"text":"そのまま再生します。"}'
```

**4. 終了する。**

```bash
curl -s -X POST http://127.0.0.1:47820/v1/shutdown
```

終了を忘れても、300 秒間使われなければエンジンは自分で終了します。

## 2. API の一覧

| メソッドとパス | すること | 成功時の応答 |
|---|---|---|
| `GET /v1/status` | エンジン、再生、合成の状態を調べる | 200 JSON |
| `GET /v1/voices` | 使える声の一覧 | 200 JSON |
| `POST /v1/synthesize` | 音声を作って受け取る | 200 WAV または PCM |
| `POST /v1/play` | Mac のスピーカーで再生する | 202 JSON(再生の状態) |
| `POST /v1/pause` | 一時停止 | 200 JSON(再生の状態) |
| `POST /v1/resume` | 再開 | 200 JSON(再生の状態) |
| `POST /v1/stop` | 停止 | 200 JSON(再生の状態) |
| `GET /v1/dictionary` | 辞書をすべて取得 | 200 JSON |
| `POST /v1/dictionary` | 辞書を 1 つ登録・置き換え | 200 JSON(登録した辞書) |
| `DELETE /v1/dictionary/{id}` | 辞書を 1 つ削除 | 200 JSON |
| `POST /v1/dictionary/preview` | 辞書を適用した結果を確かめる(音は作らない) | 200 JSON |
| `POST /v1/shutdown` | エンジンを終了する | 200 JSON |

## 3. 起動と終了

```bash
sirivoice serve --port 47820 --idle-timeout 300
```

| オプション | 意味 | 省略時 |
|---|---|---|
| `--port` | 待ち受けるポート。`0` にすると空いている番号を選ぶ | 47820 |
| `--idle-timeout` | 使われないときに終了するまでの秒数(1〜86400) | 300 |
| `--data-dir` | 辞書を保存するフォルダ | `~/Library/Application Support/SiriVoiceEngine` |

### 起動を待つ

準備ができると、標準出力に JSON を 1 行だけ出します。プログラムから起動するときは、この行を読んでから要求を送ってください。

起動に失敗すると、この行は出ません。理由を標準エラー出力に出し、終了コード 1 で終わります。

```text
エラー: ポート 47820 は使用中です。エンジンがすでに起動しているか、別のプログラムが使っています
```

### ポートの選び方

- **自分のプログラム専用に起動する**なら `--port 0` を勧めます。ほかと衝突しません。実際の番号は、起動時の 1 行の `port` か `url` で分かります。SiriVoice Studio もこの方法で、専用のエンジンを起動しています。
- **手作業や複数のプログラムで共有する**なら、固定の 47820 が便利です。

エンジンはいくつでも同時に起動できます。同じ `--data-dir` を使うエンジンどうしは、辞書を共有します。

### 終了する

次のどれかで終了します。

- `POST /v1/shutdown`
- プロセスに SIGTERM か SIGINT(Ctrl + C)を送る
- `--idle-timeout` 秒のあいだ、要求も再生も無い

合成や再生の途中でも中止して終わります。一時停止したままの再生は「使用中」とみなしません。

無操作で終了するのは正常な動作です。長く動くプログラムから使うときは、接続できなければ起動し直すように作るか、`--idle-timeout` を長くしてください。

## 4. 共通の決まり

**接続先は同じ Mac の中だけです。** `127.0.0.1` だけで待ち受けるので、ほかの機器からは使えません。認証は無く、同じ Mac で動くプログラムなら使えます。

**要求の本文は JSON(UTF-8)です。** 本文を送るときは `Content-Type: application/json` が必要です。`pause` `resume` `stop` `shutdown` に本文は要りません。

**知らない項目はエラーになります。** `rate` を `rat` と書き間違えても、黙って無視されることはありません。

```json
{"error":{"code":"invalid_request","message":"不明な項目があります: rat"}}
```

**省略できる項目に `null` を書くと、省略と同じ扱いです。**

**応答の JSON では、値の無い項目が省かれます。** たとえば再生していないとき、`playback` に `segment` はありません。

**Web ページからは使えません。** 開いたページに勝手に操作されないよう、`Origin` ヘッダーの付いた要求は 403 で断ります。`Host` が `127.0.0.1:ポート` か `localhost:ポート` でない要求も同じです。

**1 つの接続で 1 つの要求を処理します。** 応答のたびに接続を閉じます。一般的な HTTP ライブラリなら、特別な対応は要りません。

## 5. 音声を作る: `POST /v1/synthesize`

### 要求

いちばん短い要求は、文章だけです。

```json
{"text": "こんにちは。"}
```

文章ごとに設定を変えるときは、`text` の代わりに `segments` を使います。`segments` の 1 つを「区間」と呼びます。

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

| 項目 | 型 | 省略時 | 意味 |
|---|---|---|---|
| `text` | 文字列 | | 読み上げる文章。`segments` とどちらか一方が必須 |
| `segments` | 配列 | | 区間の並び。上から順につないで 1 つの音声にする |
| `voice` | 文字列 | `sakura` | 声の名前(大文字小文字は区別しない)か、[声の一覧](#11-声の一覧-get-v1voices)の `id` |
| `language` | 文字列 | 指定なし | 同じ名前の声が複数の言語にあるとき、言語で絞る(例 `ja-JP`) |
| `settings` | オブジェクト | 標準値 | 全体の[声の調整](#6-声の調整-settings) |
| `dictionaries` | 文字列の配列 | 有効な辞書すべて | 使う[辞書](#12-辞書)の `id`。`[]` なら辞書を使わない。`id` を指定すれば、無効にした辞書も使える |
| `format` | 文字列 | `wav` | `wav` か `pcm` |

区間(`segments` の中身)の項目は次のとおりです。

| 項目 | 型 | 意味 |
|---|---|---|
| `text` | 文字列 | 読み上げる文章(`wait` を書くとき以外は必須) |
| `settings` | オブジェクト | この区間の声の調整。書いた項目だけが全体の設定より優先される |
| `ranges` | 配列 | [一部分だけの設定](#7-文章の一部分だけを変える-ranges) |
| `readings` | 配列 | [その場所だけの読み](#8-読みを-1-か所だけ直す-readings) |
| `wait` | 数値 | 読まずに待つ秒数(0〜600)。[待つだけの区間](#待つだけの区間-wait)になる。ほかの項目と一緒には書けない |

長い文章は、エンジンが文の切れ目で分けて合成し、自然な間でつなぎます。自分で分ける必要はありません。

### 応答: WAV

全体が完成してから、WAV ファイルを返します。形式は 48kHz / 16bit / モノラルです。

| ヘッダー | 意味 |
|---|---|
| `X-SiriVoice-Duration` | 長さ(秒) |
| `X-SiriVoice-Voice` | 使った声の `id` |
| `X-SiriVoice-Clipped-Samples` | 音量の上げすぎで音が割れたサンプルの数。0 なら問題なし |

ヘッダーも一緒に見るには、`curl` に `-D -` を付けます。

```bash
curl -s -D - http://127.0.0.1:47820/v1/synthesize -H 'Content-Type: application/json' -d '{"text":"こんにちは。"}' -o hello.wav
```

```text
HTTP/1.1 200 OK
Connection: close
Cache-Control: no-store
Content-Type: audio/wav
Content-Length: 69672
X-SiriVoice-Voice: ja-JP:neural:female:Sakura:premium:1362
X-SiriVoice-Duration: 0.725
X-SiriVoice-Clipped-Samples: 0
```

完成するまで応答は始まりません。合成にかかる時間は、音声の長さの 10 分の 1 ほどが目安です。長い文章では、HTTP ライブラリの待ち時間の上限(タイムアウト)を長くしてください。

### 応答: PCM(作りながら受け取る)

`"format": "pcm"` にすると、合成できた分から順に届きます。待ち時間を短くしたいときや、自分で再生・加工するときに向いています。

- 中身は、ヘッダーの無い生の音声です。48kHz、16bit 符号付き整数、リトルエンディアン、モノラル。1 秒が 96,000 バイトになります。
- 応答は chunked 形式で、`X-Audio-Format: s16le; rate=48000; channels=1` が付きます。長さなどのヘッダーは付きません。
- 最初の音声は、短い文なら 0.1〜0.3 秒ほどで届きます。`pitch` を変えた部分は、まとまった単位で加工するため、もう少し遅れます。
- 60 秒以上受け取らずにいると、エンジンは接続を切ります。
- 途中で失敗すると、chunked の終わりの印を送らずに接続を閉じます。多くの HTTP ライブラリでは、読み取りの途中でエラーになります。

```bash
curl -s -N http://127.0.0.1:47820/v1/synthesize -H 'Content-Type: application/json' -d '{"text":"こんにちは。","format":"pcm"}' -o hello.pcm
```

### 途中でやめる

応答を待たずに接続を切ると、合成も止まります。中止専用の API はありません。

## 6. 声の調整: `settings`

`settings` は、全体・区間・一部分(`ranges`)のどこにも書けます。項目ごとに、**一部分 → 区間 → 全体 → 標準値** の順で、最初に見つかった値を使います。

| 項目 | 範囲 | 標準 | 意味 |
|---|---|---|---|
| `rate` | 0.25〜4 | 1 | 速度。2 なら 2 倍の速さ。声の高さは変わらない |
| `pitch` | 0.5〜2 | 1 | 音程。2 なら 1 オクターブ上。長さは変わらない |
| `volume` | 0〜4 | 1 | 音量。0 なら無音。大きくしすぎると音が割れる |
| `preSilence` | 0〜60 | 自然な間 | 前に入れる無音(秒) |
| `postSilence` | 0〜60 | 自然な間 | 後に入れる無音(秒) |
| `gapAfter` | 0〜60 | 自然な間 | 次の区間までの間隔(秒)。`ranges` には書けない |

`rate` は Siri の合成そのものに伝わります。`pitch` と `volume` は、合成したあとの音声を加工して実現しています。

### 間と無音

何も指定しないと、句点などで終わる区間のあとに、Siri と同じ長さの**自然な間**(約 0.28 秒 ÷ 速度)が入ります。文の途中で終わる区間のあとには入りません。

区間と区間の間の長さは、次のように決まります。

| 指定 | 間の長さ |
|---|---|
| どれも指定なし | 自然な間 |
| `postSilence` か、次の区間の `preSilence` を指定 | 指定した無音の合計。自然な間は入らない |
| `gapAfter` を指定 | `postSilence` + `gapAfter` + 次の区間の `preSilence`。自然な間は入らない |

前後の無音と `gapAfter` は、使う場面が違います。

- `preSilence` と `postSilence` は、**その区間の一部**です。区間が 1 つだけでも、いつでも入ります。
- `gapAfter` は、**次の区間があるときだけ**入ります。最後の区間に付けても、末尾に無音は付きません。

すき間なくつなぐには、`gapAfter` を 0 にします。全体の `settings` に書けば、すべての区間の間隔になります。

```json
{
  "settings": {"gapAfter": 0.8},
  "segments": [
    {"text": "一つ目です。"},
    {"text": "二つ目です。このあとだけ長く空けます。", "settings": {"gapAfter": 2}},
    {"text": "三つ目です。"}
  ]
}
```

### 待つだけの区間: `wait`

何も読まずに、指定した秒数だけ待つ区間です。

```json
{
  "segments": [
    {"text": "それでは、スタートです。"},
    {"wait": 5},
    {"text": "そこまでです。"}
  ]
}
```

- 書けるのは `wait` だけです。`text` や `settings` を一緒に書くとエラー(`invalid_request`)になります。
- 前後の自然な間は入りません。前の区間の `postSilence` と `gapAfter`(全体の `settings` の値を含む)、次の区間の `preSilence` は、指定があれば `wait` に足されます。`wait` のあとに `gapAfter` は入りません。
- `gapAfter` と違い、最初や最後の区間でも入ります。
- 続けて書くと、足し合わせた長さになります。
- 区間の番号(`playback.segment` など)では、ほかの区間と同じように 1 つに数えます。
- `wait` だけの要求は、読む文章が無いので `nothing_to_speak` になります。

## 7. 文章の一部分だけを変える: `ranges`

区間の中の、決まった文字だけに設定を付けます。次の例では「とても」だけが高く、ゆっくりになります。

```json
{
  "segments": [{
    "text": "今日はとても良い天気です。",
    "ranges": [{"location": 3, "length": 3, "settings": {"pitch": 1.2, "rate": 0.8}}]
  }]
}
```

| 項目 | 意味 |
|---|---|
| `location` | 始まりの位置。区間の `text` の先頭を 0 として数える |
| `length` | 文字の数(1 以上) |
| `settings` | この部分の設定。`gapAfter` 以外を書ける |

- 1 つの区間にいくつでも書けますが、重なるとエラーになります。
- 設定の変わり目では別々に合成してつなぐため、抑揚が途切れることがあります。
- 辞書などで読みが置き換わる語の一部だけを指すと、その語全体に効きます。
- 区間を細かく分ける方法でも似たことはできます。ただし、分けた位置によっては辞書の一致が変わります。`ranges` なら、文章全体に辞書を適用してから分けるので変わりません。

### 位置の数え方

`location` と `length` は **UTF-16 単位**で数えます。ふつうの漢字・かな・英数字は 1 文字が 1 です。絵文字や一部の漢字(「𠮷」など)は 2 以上になります。

| 言語 | 数え方 |
|---|---|
| JavaScript、Java、C# | 文字列の `indexOf` や `length` をそのまま使える |
| Swift | `NSString` か `utf16` を使う |
| Python | 文字単位なので変換が必要。下の関数を使う |

```python
def span(text, word, start=0):
    """text の中の word の位置を、API の location と length で返す。"""
    i = text.index(word, start)
    units = lambda s: len(s.encode("utf-16-le")) // 2
    return {"location": units(text[:i]), "length": units(word)}

assert span("今日はとても良い天気です。", "とても") == {"location": 3, "length": 3}
assert span("😀とても", "とても") == {"location": 2, "length": 3}
```

## 8. 読みを 1 か所だけ直す: `readings`

辞書に登録せず、文章の中のその場所だけの読みを決めます。辞書より優先され、その結果が辞書でさらに置き換わることもありません。

**1. 単語の一覧を取得する。** `POST /v1/dictionary/preview` は、文章を単語に分け、今の読みと一緒に返します。

```bash
curl -s http://127.0.0.1:47820/v1/dictionary/preview -H 'Content-Type: application/json' -d '{"text":"nasneをnasnebianにします。"}'
```

応答の `words` から、直したい単語を探します(抜粋)。

```json
{"location": 6, "length": 9, "original": "nasnebian", "reading": "nasnebian", "source": "none"}
```

**2. `reading` を書き換えて、合成の要求に入れる。** `location` `length` `original` はそのまま使います。

```json
{
  "segments": [{
    "text": "nasneをnasnebianにします。",
    "readings": [{"location": 6, "length": 9, "original": "nasnebian", "reading": "ナスネビアン"}]
  }]
}
```

| 項目 | 意味 |
|---|---|
| `location` `length` | 直す場所。[数え方は `ranges` と同じ](#位置の数え方) |
| `reading` | 読み上げる文字。空の文字列にすると、その場所を読まない |
| `original` | その位置にあるはずの文字。省略できるが、付けることを勧める |

- `original` を付けると、文章を編集して位置がずれたときに、違う単語を読み替えずエラーで知らせます。
- `reading` を元の文字と同じにすると、「その場所だけ辞書を使わない」という意味になります。
- 単語の一覧と違う範囲も指定できます。複数の単語をまとめても、単語の一部だけでもかまいません。重なりはエラーになります。
- `preview` にも `readings` を渡して、結果を確かめられます。

同じ単語が何度も出るなら、[辞書](#12-辞書)に登録するほうが簡単です。

## 9. その場で再生する: `POST /v1/play`

要求の書き方は `/v1/synthesize` と同じです。`format` は無視します。音は、Mac の既定の出力機器から出ます。

再生は裏で進み、応答はすぐに返ります。

```json
{"id":"c69fb7d3-652c-4373-a262-87ebe0533133","position":0,"state":"playing"}
```

- 同時に再生できるのは 1 つです。新しく再生すると、前の再生は止まります。
- `pause` `resume` `stop` に本文は要りません。どれも、その時点の再生の状態を返します。
- 再生していないときの `pause` と `resume` は、409(`not_playing`)になります。`stop` はエラーになりません。

```bash
curl -s -X POST http://127.0.0.1:47820/v1/stop
```

### 再生の状態

| `state` | 意味 |
|---|---|
| `idle` | まだ一度も再生していない |
| `playing` | 再生中 |
| `paused` | 一時停止中 |
| `finished` | 最後まで再生した |
| `stopped` | 途中で止めた |
| `failed` | 失敗した。理由が `error` に入る |

一緒に返る項目は次のとおりです。

| 項目 | 意味 |
|---|---|
| `id` | 再生ごとの識別子。自分が始めた再生かどうかを見分けられる |
| `position` | 再生した秒数 |
| `segment` | 今読んでいる区間の番号(0 から)。再生中と一時停止中だけ入る |
| `error` | 失敗の理由(文章) |

要求の書き間違いは、`play` の応答がすぐにエラーになります。再生を始めたあとの失敗は、`GET /v1/status` の `playback` で分かります。

終わるのを待つには、`status` を 0.2 秒ごとなどに調べ、`state` が `playing` と `paused` のどちらでもなくなるまで待ちます。

## 10. 状態と進み具合: `GET /v1/status`

```bash
curl -s http://127.0.0.1:47820/v1/status
```

```json
{
  "available": true,
  "defaultVoice": "sakura",
  "engine": "SiriVoice Engine",
  "idleTimeout": 300,
  "pid": 1234,
  "playback": {"id": "c69fb7d3-…", "position": 0.8, "segment": 0, "state": "playing"},
  "syntheses": [{"segment": 3, "segments": 10}],
  "uptime": 1.8,
  "version": "0.5.2"
}
```

| 項目 | 意味 |
|---|---|
| `available` | Siri の声が使えるか |
| `problem` | 使えない理由。`available` が `false` のときだけ入る |
| `defaultVoice` | 省略時に使う声 |
| `idleTimeout` | 無操作で終了するまでの秒数 |
| `uptime` | 起動してからの秒数 |
| `playback` | [再生の状態](#再生の状態) |
| `syntheses` | 進行中の `/v1/synthesize` の一覧。`segment` は処理中の区間の番号(0 から)、`segments` は全体の数。例は「10 区間のうち 4 つ目を処理中」 |

`status` を調べることも「使用」に数えます。定期的に調べているあいだ、エンジンは無操作で終了しません。

## 11. 声の一覧: `GET /v1/voices`

```bash
curl -s http://127.0.0.1:47820/v1/voices
```

```json
{
  "voices": [
    {"id": "ja-JP:neural:male:Hiro:premium:1405", "isDefault": false, "language": "ja-JP", "name": "Hiro", "version": 1405},
    {"id": "ja-JP:neural:female:Sakura:premium:1362", "isDefault": true, "language": "ja-JP", "name": "Sakura", "version": 1362}
  ]
}
```

(抜粋)

- 出てくるのは、その Mac に導入済みの Siri の声だけです。増やすには、システム設定の Siri で声を導入します。
- `voice` には `name` を書くのが簡単です。`id` には版の番号が入っているため、macOS が声を更新すると使えなくなることがあります。
- 声が 1 つも無いときに入れた声は、次の要求からすぐに出ます。すでに声がある Mac に追加した声は、一覧に出るまで最大 30 秒かかります。その間も、合成で `voice` に指定すれば使えます。

## 12. 辞書

単語の読みを登録しておくと、合成のたびに自動で置き換えます。元の文章は変わりません。

辞書は複数作れます。アプリ・コマンド・API のどれで登録しても、保存先は同じです。

### 登録する: `POST /v1/dictionary`

```bash
curl -s http://127.0.0.1:47820/v1/dictionary -H 'Content-Type: application/json' -d '{"id":"names","name":"固有名詞","rules":[{"from":"nasne","to":"ナスネ"},{"from":"API","to":"エーピーアイ","caseSensitive":true}]}'
```

**同じ `id` の辞書があると、まるごと置き換わります。** 規則を 1 つ足すには、`GET /v1/dictionary` で取得し、`rules` に加えてから、全体を送り直してください。

| 項目 | 省略時 | 意味 |
|---|---|---|
| `id` | 必須 | 識別子。半角英数字と `-` `_` で 64 文字以内 |
| `name` | `id` と同じ | 画面に出す名前 |
| `enabled` | `true` | `false` にすると、`dictionaries` で指定したときだけ使う |
| `rules` | 必須 | 規則の配列 |

規則(`rules` の中身)の項目は次のとおりです。

| 項目 | 省略時 | 意味 |
|---|---|---|
| `from` | 必須 | 文章の中の文字(正規表現のときは、その式) |
| `to` | 必須 | 読み。空の文字列なら読まない |
| `match` | `exact` | 一致のしかた。下の表を参照 |
| `priority` | 0 | 優先度。整数で、大きいほど優先 |
| `caseSensitive` | `false` | 大文字と小文字を区別するか |
| `enabled` | `true` | この規則を使うか |

### 一致のしかた

| `match` | 意味 | `API` を登録したとき |
|---|---|---|
| `exact` | 独立した語だけ | 「APIを使う」に一致。`RAPID` や `APIs` には一致しない |
| `partial` | 語の途中でも一致 | `APIs` の `API` にも一致 |
| `regex` | 正規表現(ICU 形式) | `to` の中で `$1` などを使える |

日本語には語の区切りが無いため、`exact` では、文字の種類(英数字・漢字・カタカナ・ひらがな)の変わり目を区切りとみなします。`今日` は「今日は」に一致し、「今日中」には一致しません。

### 重なったとき

1. `readings` で指定した場所には、辞書を使いません。
2. すべての規則を、**元の文章**と照合します。置き換えた結果が、別の規則でもう一度置き換わることはありません。
3. 一致した範囲が重なったら、1 つだけ使います。`priority` が大きい → 一致した文字が長い → 辞書の並び順 → 規則の並び順、の順で決めます。

`nasne` だけを登録しても、`nasnebian` の読みは直りません(独立した語ではないため)。両方を登録すれば、それぞれに正しく使われます。

### 確かめる: `POST /v1/dictionary/preview`

音声を作らずに、置き換えた結果だけを返します。

```bash
curl -s http://127.0.0.1:47820/v1/dictionary/preview -H 'Content-Type: application/json' -d '{"text":"nasneを買いました。"}'
```

| 要求の項目 | 意味 |
|---|---|
| `text` | 文章(必須) |
| `dictionaries` | 使う辞書。意味は合成と同じ |
| `readings` | [その場所だけの読み](#8-読みを-1-か所だけ直す-readings) |

| 応答の項目 | 意味 |
|---|---|
| `original` | 元の文章 |
| `converted` | 実際に読み上げる文章 |
| `words` | 単語の一覧(句読点と空白は含まない) |

`words` の各項目には、`location` `length` `original` `reading` のほかに、読みの出どころを示す `source` が入ります。

| `source` | 意味 |
|---|---|
| `manual` | `readings` で指定した読み |
| `dictionary` | 辞書の読み。`dictionary` に辞書の `id`、`rule` に規則の `from` が入る |
| `none` | 指定なし。読み方は Siri に任せる |

`source` が `none` のとき、`reading` は元の文字のままです。Siri が実際にどう読むかは分かりません。聴いて確かめてください。

### 取得と削除

```bash
curl -s http://127.0.0.1:47820/v1/dictionary
```

```bash
curl -s -X DELETE http://127.0.0.1:47820/v1/dictionary/names
```

取得の応答は `{"version": 1, "dictionaries": [...]}` です。削除は元に戻せません。

### 辞書のファイル

`~/Library/Application Support/SiriVoiceEngine/dictionaries.json` に、取得の応答と同じ形で保存されます。合成のたびに読み込むので、手で編集しても、エンジンを起動し直す必要はありません。

書式を間違えると、辞書を使う合成がすべて `dictionary_invalid` のエラーになります。編集の前に、控えを取ってください。

## 13. エラー

失敗すると、200 番台以外の状態コードと、次の形の JSON を返します。

```json
{"error":{"code":"voice_not_found","message":"導入済みの Siri 音声に「kyoko」がありません。システム設定の Siri で音声を導入してください"}}
```

`message` は人が読むための文章で、変わることがあります。プログラムでの判断には `code` を使ってください。

### 要求を直せば解決するもの

| 状態 | `code` | 原因 |
|---|---|---|
| 400 | `invalid_request` | JSON の書式、項目の名前、値の範囲、位置の指定などの誤り |
| 400 | `dictionary_invalid` | 辞書の内容かファイルが正しくない。正規表現の処理に時間がかかりすぎる場合も含む |
| 400 / 411 / 413 / 415 / 431 | `bad_request` | HTTP の誤り。`Content-Type` が違う(415)、`Content-Length` が無い(411)、本文が 16MB を超えた(413)など |
| 403 | `forbidden` | Web ページからの要求か、`Host` が違う |
| 404 | `not_found` | その API は無い |
| 404 | `voice_not_found` | その声が導入されていない |
| 404 | `dictionary_not_found` | その `id` の辞書が無い |
| 405 | `method_not_allowed` | メソッドが違う |
| 409 | `not_playing` | 再生していないのに、一時停止か再開をした |
| 422 | `nothing_to_speak` | 文章が空か、記号や `wait` だけで、読む文字が無い |

### エンジンや Mac の状態によるもの

| 状態 | `code` | 原因と対処 |
|---|---|---|
| 409 | `cancelled` | エンジンの終了などで、合成が中止された |
| 500 | `synthesis_failed` | Siri の合成が失敗した。もう一度試す |
| 500 | `voice_substituted` | 指定と違う声で合成された。別の声を黙って返さないよう、エラーにしている |
| 500 | `output_failed` | 音の出力機器か、ファイルの書き込みの問題 |
| 500 | `internal` | 想定外の失敗 |
| 503 | `engine_unavailable` | Siri の音声機能を使えない。画面にログインしていないか、macOS の更新で仕組みが変わった可能性がある |
| 503 | `busy` | 同時の接続が 32 を超えた。少し待って試す |

## 14. プログラムの例

### Python

標準ライブラリだけで動きます。エンジンを専用に起動し、使い終わったら止めます。

```python
import json, subprocess, time, urllib.error, urllib.request

ENGINE = "/Applications/SiriVoice Studio.app/Contents/Helpers/sirivoice"  # 実際の場所に変える


class SiriVoice:
    def __init__(self):
        self.process = subprocess.Popen([ENGINE, "serve", "--port", "0"], stdout=subprocess.PIPE, text=True)
        ready = self.process.stdout.readline()
        if not ready:
            raise RuntimeError("エンジンを起動できません")
        self.url = json.loads(ready)["url"]
        # 同じ Mac の中の通信なので、プロキシを通さない
        self.opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.process.terminate()
        self.process.wait()

    def call(self, method, path, body=None):
        data = None if body is None else json.dumps(body).encode()
        request = urllib.request.Request(self.url + path, data, {"Content-Type": "application/json"}, method=method)
        try:
            return self.opener.open(request)
        except urllib.error.HTTPError as e:
            error = json.load(e)["error"]
            raise RuntimeError(f"{error['code']}: {error['message']}") from None

    def save(self, path, **request):
        """WAV に保存し、長さ(秒)を返す。"""
        with self.call("POST", "/v1/synthesize", request) as r, open(path, "wb") as f:
            while chunk := r.read(65536):
                f.write(chunk)
            return float(r.headers["X-SiriVoice-Duration"])

    def stream(self, **request):
        """できた分から順に、生の音声(48kHz / 16bit / モノラル)を返す。"""
        with self.call("POST", "/v1/synthesize", {**request, "format": "pcm"}) as r:
            while chunk := r.read1(65536):
                yield chunk

    def speak(self, **request):
        """再生し、終わるまで待つ。"""
        self.call("POST", "/v1/play", request).close()
        while True:
            with self.call("GET", "/v1/status") as r:
                playback = json.load(r)["playback"]
            if playback["state"] == "failed":
                raise RuntimeError(playback["error"])
            if playback["state"] not in ("playing", "paused"):
                return
            time.sleep(0.2)


if __name__ == "__main__":
    with SiriVoice() as siri:
        print(siri.save("hello.wav", text="こんにちは。", settings={"rate": 1.1}), "秒")
        print(sum(len(c) for c in siri.stream(text="届いた分から処理します。")), "バイト")
        siri.speak(segments=[{"text": "一つ目です。", "settings": {"gapAfter": 1}}, {"text": "二つ目です。"}])
```

### JavaScript(Node.js)

`sirivoice serve` で起動してあるエンジンを使います。

```javascript
import { writeFile } from "node:fs/promises";

const url = "http://127.0.0.1:47820";

async function call(path, body) {
  const response = await fetch(url + path, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
  if (!response.ok) {
    const { error } = await response.json();
    throw new Error(`${error.code}: ${error.message}`);
  }
  return response;
}

const response = await call("/v1/synthesize", { text: "こんにちは。", settings: { pitch: 1.05 } });
await writeFile("hello.wav", Buffer.from(await response.arrayBuffer()));
console.log(response.headers.get("X-SiriVoice-Duration"), "秒");
```

`hello.mjs` という名前で保存し、`node hello.mjs` で実行します。ブラウザの中の JavaScript からは使えません([理由](#4-共通の決まり))。

### Swift

これも、起動してあるエンジンを使います。

```swift
import Foundation

struct Speech: Encodable {
    struct Settings: Encodable { var rate: Double?, pitch: Double?, volume: Double? }
    var text: String
    var settings = Settings()
}
struct Failure: Decodable, Error {
    struct Detail: Decodable { let code: String, message: String }
    let error: Detail
}

func synthesize(_ speech: Speech, to file: URL) async throws {
    var request = URLRequest(url: URL(string: "http://127.0.0.1:47820/v1/synthesize")!)
    request.httpMethod = "POST"
    request.timeoutInterval = 3600  // 完成するまで応答が来ないので、長くする
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(speech)
    let (data, response) = try await URLSession.shared.data(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw try JSONDecoder().decode(Failure.self, from: data) }
    try data.write(to: file)
}

try await synthesize(Speech(text: "こんにちは。", settings: .init(rate: 1.1)), to: URL(fileURLWithPath: "hello.wav"))
```

エンジンの起動から終了までを含む実例は、SiriVoice Studio の [`EngineClient.swift`](../Studio/Sources/StudioCore/EngineClient.swift) にあります。Swift 用のライブラリ(SDK)は、まだありません。

### シェルスクリプト

HTTP を使わず、`sirivoice synth` を呼ぶだけでも足ります。エンジンの起動と終了も要りません。

```bash
sirivoice synth -o hello.wav --rate 1.1 "こんにちは。"
```

API と同じ JSON は、`--request` で渡せます。詳しくは [全体の説明書](manual.md#12-コマンドで使う) にあります。

## 15. 制限と注意

- **非公開の仕組みを使っています。** macOS の更新で、予告なく使えなくなる可能性があります。動作を確認したのは macOS 26 と 27 です。
- **Mac の画面にログインしているときだけ使えます。** ログイン前は `engine_unavailable` になります。エンジンの起動と辞書の操作はでき、ログインすれば、起動し直さなくても声を使えるようになります。画面をロックしていても、SSH でつないで使えます。
- **作った音声の使いみちは、macOS の使用許諾契約に従ってください。** 詳しくは [全体の説明書](manual.md#16-制限と注意) にあります。
- **合成は 1 つずつ進みます。** 同時に要求を送っても受け付けますが、交互に処理するので、全体が速くなるわけではありません。
- **同じ要求でも、毎回まったく同じ音声にはなりません。** 長さや抑揚がわずかに変わります。
- **英単語や固有名詞は、読み間違えることがあります。** 辞書か `readings` で直してください。
- WAV は約 4GB(12 時間ほど)が上限です。
- 正規表現は、1 つの規則が 2 秒以内に終わらないと、エラーになります。
- 要求を送ったあと、送信側だけを閉じる(half-close)と、中止とみなします。
- 次のことは確認していません。再生中に出力機器を切り替えたときの動作、サンドボックス化したアプリからの利用。

| 項目 | 上限 |
|---|---|
| 要求の本文 | 16MB |
| 要求のヘッダー | 32KB |
| 同時の接続 | 32 |
| 要求が届くのを待つ時間 | 10 秒(途切れてから) |
| 応答を受け取ってもらうのを待つ時間 | 60 秒(途切れてから) |
