# AGENTS.md — このリポジトリで作業する AI への指示書

macOS の Siri の声で任意の文章を合成する、エンジン(CLI + HTTP API)と GUI アプリのリポジトリです。
作業の前にこの文書を最後まで読み、必要に応じて次の文書も読んでください。

| 文書 | 内容 | 読む場面 |
|---|---|---|
| `start-note.md` | ユーザーの開始指示書。Git 管理外なので、無いこともある | 要件を確かめるとき。**読み取り専用。書き換えない** |
| [docs/manual.md](docs/manual.md) | 全体の説明書(人間向け) | アプリやコマンドの動作を変えるとき |
| [docs/api.md](docs/api.md) | エンジン API の説明書(人間向け) | API や設定項目を変えるとき |
| [HISTORY.md](HISTORY.md) | 経緯、失敗、未解決の問題 | 過去の判断や不具合の理由を知りたいとき |
| [docs/phase1-report.md](docs/phase1-report.md) | 技術調査の記録 | 非公開 API の部分を触るとき |

この文書とコードが食い違ったら、コードを確かめてこの文書を直してください。

## 1. 絶対に守ること

- **本物の Siri の声だけを使う。** 標準の TTS や似た声で代用しない。使えないときはエラーにする。`SiriBackend.swift` の、実際に使われた声の確認(`verify`)を外さない。
- **エンジンと GUI を分ける。** GUI はエンジンのコードを読み込まず、HTTP API だけで操作する。GUI でできる合成は、API だけでもできるようにする。
- **元の文章を変えない。** 辞書や読みは、合成の直前に適用する。
- **127.0.0.1 だけで待ち受ける。** `Origin` と `Host` の検査を外さない。
- **SIP の無効化、システムファイルの変更、音声モデルの抽出をしない。**
- **外部の依存を増やさない。** 今は標準のフレームワークだけで動いている。
- **秘密の値(トークン、パスワードなど)を、出力・ログ・コミットに出さない。**
- **環境固有の情報を書かない。** このリポジトリは公開されている。ホスト名、IP アドレス、非公開のサーバーの住所、ユーザー名の入ったパス、試した機器や OS の細かい版は、文書にもコードにも書かず、一般的な言い方にする。
- **Siri の声で合成した音声をコミットしない。** Releases にも載せない。macOS の使用許諾契約が、声の公開や再配布を認めていないため。
- 確かめていないことを「確認済み」と書かない。未確認なら、そう書く。

## 2. 構成

```text
Engine/                      エンジン(Swift パッケージ)
  Sources/PrivateInterfaces/   非公開 API の宣言
  Sources/SiriVoiceCore/
    SiriBackend.swift            非公開 API に触れる唯一の場所
    TextSplitter.swift           長文を 200 文字以内に、文の切れ目で分ける
    PronunciationDictionary.swift 辞書、読み、範囲ごとの分割、辞書ファイル
    Synthesizer.swift            辞書 → 分割 → 合成 → 後処理 → 出力。間と無音もここ
    AudioProcessing.swift        音程・音量、WAV の書き出し
    Player.swift                 再生
    HTTPServer.swift APIServer.swift  HTTP と API
    Models.swift                 要求の形、値の範囲、版の番号、エラー
  Sources/sirivoice/           コマンド
  scripts/live_test.py         実際の Siri の声を使う通しテスト
Studio/                      GUI アプリ(独立した Swift パッケージ)
  Sources/StudioCore/          台本データ、編集に伴う位置の計算、エンジンとの通信(画面なし)
  Sources/SiriVoiceStudio/     画面(SwiftUI + NSTextView)
  scripts/build_app.sh         .app の組み立て(エンジンを Contents/Helpers に同梱)
phase1/                      技術調査の検証プログラム(記録として残す。変更しない)
.github/                     タグから Releases を作る仕組みと、その本文
```

## 3. ビルドとテスト

```bash
swift build -c release --package-path Engine
```

```bash
swift test --package-path Engine
```

```bash
python3 Engine/scripts/live_test.py
```

```bash
swift test --package-path Studio
```

```bash
Studio/scripts/build_app.sh
```

- `live_test.py` と Studio のテストは、**先にエンジンのリリースビルドが必要**。古いエンジンのまま試さないよう、エンジンを変えたら毎回ビルドする。
- `live_test.py` は約 1 分、Studio のテストは 15〜30 秒。どれも音は出ない。`live_test.py readings` のように名前の一部を渡すと、その試験だけを動かせる。
- エンジンを変えたら 3 つのテストをすべて、画面だけを変えたら Studio のテストを通す。
- `swift ファイル名` での実行は、ビルドした実行ファイルと Siri の声の見え方が違う。声に関わる確認は、必ずビルドして行う。

## 4. 動作を確かめるときの注意

- **音を出さない。** 再生の確認は、`volume` を 0 にして行う。
- **ユーザーの辞書に触らない。** エンジンは `--data-dir`、アプリは環境変数 `SIRIVOICE_DATA_DIR` で、使い捨ての場所に分ける。エンジンの差し替えは `SIRIVOICE_ENGINE`。
- **ユーザーが使っているアプリを終了させない。** 画面の確認は、`CFBundleIdentifier` を変えた別の `.app` を一時フォルダに作って行う。設定も分かれる。終わったら、そのアプリ、設定、Launch Services への登録を片付ける。
- `si.f5.markun.sirivoice-studio` の設定には、ユーザーの台本の一覧と保存先が入っている。消さない。
- 自動テストの `UserDefaults` は、一時フォルダに置く(以前、`~/Library/Preferences` に大量に残した)。
- ユーザーが使っているアプリを入れ替えるときは、今ある場所を探して、そこに置く。ほかの場所に同じアプリを残さない(2 つあると、台本をどちらが開くか分からなくなる)。使用中でも終了させず、新しい版を別名でコピーしてから `mv` で入れ替え、開き直しが必要なことをユーザーに伝える。

## 5. 設計の決まり

- 設定は「範囲(`ranges`)→ 区間 → 要求全体 → 標準値」の順に、項目ごとに決まる。
- 区間の間の長さは `postSilence` + `gapAfter` + 次の `preSilence`。どれも無いときだけ、自然な間(約 0.28 秒 ÷ 速度)を入れる。`gapAfter` は次の区間があるときだけ使い、`ranges` には書けない。
- 待つ行は `wait`(秒)だけを持つ区間で、文章も設定も付けない。自然な間の代わりに入り、明示された無音や `gapAfter` とは足し合わせる。台本では `Segment.isWait` で見分け、再生と書き出しに含めるかは `isPlayed`、読むかは `isSpoken` で判断する。
- 辞書の置き換えは 1 回だけ。すべての規則を元の文章と照合し、置き換えた結果をもう一度置き換えない。
- 文章の中の位置は、すべて UTF-16 単位。
- API の要求に知らない項目があればエラーにする。台本ファイルでは無視する。
- API の `error.code` は利用側が判別に使うので、既存の値を変えない。
- 台本ファイルの `version` は、古いアプリで開くと壊れる変更をするときだけ上げる。省略できる項目を足すだけなら 1 のままにする。
- GUI で文章の一部だけを合成するときは、文章全体での読みを固定してから切り出す(`Segment.slice(_:words:)`)。単純に切り出すと、辞書の一致が変わる。

### 設定項目を増やすとき

次をすべて直す。

1. `Engine/Sources/SiriVoiceCore/Models.swift` の `SpeechSettings`(項目、`CodingKeys`、読み込み、`limits`)
2. `Synthesizer.swift`(実際の処理)
3. `Studio/Sources/StudioCore/Script.swift` の `SpeechSettings` と、分割・結合での扱い(`Editing.swift` も)
4. `Studio/Sources/SiriVoiceStudio/Settings.swift` の `SettingItem`
5. エンジンと Studio のテスト
6. `docs/api.md` の「声の調整」と、`docs/manual.md` の「声を調整する」

## 6. はまりどころ

| 場所 | 内容 |
|---|---|
| 合成の結果 | 同じ文を続けて合成すると、デーモンは非可逆圧縮(Opus)の音声を返す。避けるため、速度を ±0.05% の範囲でずらしている。計測では、キャッシュのせいで差が消えていないかを疑う |
| 音程と音量 | Siri 側の指定は効かないので、合成後に加工している。音程を変えると音量も下がるため、補正している |
| 文章の欄の高さ | `sizeThatFits` は、実際と違う幅でも呼ばれる。表示中のレイアウトで測ると表示が崩れるので、測定専用の `NSLayoutManager` を使う |
| ドラッグ | ボタンに `.draggable` を付けると、少しの手ぶれでクリックが効かなくなる。文字列を運ぶと、文章の欄が受け取って書き込む。専用の型(`SegmentDrag`)を使う |
| 日本語入力 | 変換中は変更の通知が来ない。変換中の文字を、外から書き換えない |
| macOS 26 と 27 の違い | `DaemonSession.invokeDaemon` は 27 で増えた。26 では記号が無いので、あるときだけ呼ぶ。SDK の宣言にあっても、古い macOS にあるとは限らない |
| 画面へのログイン | `sirittsd` は、ユーザーが画面にログインすると登録される。登録前に声の一覧を頼むと、エラーではなく空の一覧が返るので、先に登録を調べている |
| エンジンの終了 | 無操作での終了は正常。`EngineClient` は次の要求で起動し直す。アプリの終了処理のあとは起動しない(`isClosed`) |

## 7. 版の番号

機能を足したら上げる。次の場所をそろえる。

- エンジン: `Models.swift` の `Engine.version` と `Engine/Sources/sirivoice/Info.plist`
- アプリ: `Studio/Resources/Info.plist`
- 説明書: `docs/api.md` と `docs/manual.md` の冒頭

### Releases に出す

1. 上の版をそろえ、[テスト](#3-ビルドとテスト)をすべて通してから `main` に push する。Siri の声を使うテストは GitHub では動かないので、手元で必ず通す。
2. アプリの版と同じ番号のタグを付けて push する(例: アプリが 1.5.0 なら `v1.5.0`)。
3. [release.yml](.github/workflows/release.yml) が、声を使わないテスト、組み立て、Releases への掲載まで行う。タグとアプリの版が違うと失敗する。
4. 載った zip をダウンロードし、版と、合成できることを確かめる。

- 配布するアプリは署名なし(ad-hoc 署名だけで、開発者証明書も公証も無い)。Releases の本文、README、説明書の注意書きを消さない。
- 非公開 API の部分を変えたら、macOS 26 でも `live_test.py` を通す。開発機が 27 だけなら仮想マシンで試し、試していなければそう書く。
- 組み立てには macOS 27 SDK が必要なので、実行環境は `xcode-27` を指定している。
- GitHub の実行環境が混んでいると、15 分待って打ち切られ、手順が 1 つも動かないまま失敗になる。タグは変えずに `gh run rerun` でやり直す(1.4.1 では 3 回目の再実行で通った)。

## 8. 文書

- 日本語で書く。`README.md` は「何ができるか」と「どう使うか」だけを簡潔に書き、冒頭に `README-EN.md` へのリンクを置く。片方を変えたら、もう片方も直す。仕組みや不具合の話は `docs/` と `HISTORY.md` に書く。
- 使い方の詳細は `docs/manual.md`、API は `docs/api.md`。同じ説明を両方に書かず、リンクでつなぐ。
- 経緯、失敗、未解決の問題は `HISTORY.md` の末尾に、日付の見出しで足す。
- 説明書に載せるコマンド、JSON、プログラムは、実際に動かしてから載せる。画面を変えたら `docs/images/` も撮り直す。
- 見出しを変えたら、そこへのリンク(`#…`)も含めて、リンク切れが無いかを確かめる。

## 9. Git

- 作業の前に `git pull`、変更のあとは commit と push まで行う。
- リモートは、`origin` が非公開の保管先、`github` が公開先。`main` とタグは両方に push する。公開先には、ほかのブランチを push しない(`--all` と `--mirror` を使わない)。
- コミットには SSH 署名を付ける。失敗しても `--no-gpg-sign` で外さず、原因を直す。
- `start-note.md`、`.build/`、`build/` をコミットしない(`.gitignore` 済み)。
