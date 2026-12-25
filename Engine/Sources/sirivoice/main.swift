import Foundation
import SiriVoiceCore

setvbuf(stdout, nil, _IOLBF, 0)
func note(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
func fail(_ s: String, code: Int32 = 1) -> Never { note("エラー: \(s)"); exit(code) }

let usage = """
SiriVoice Engine \(Engine.version) - Siri の声で読み上げるエンジン

使い方:
  sirivoice voices [--json]                       使える音声の一覧
  sirivoice synth [オプション] [テキスト]         読み上げ・書き出し(テキスト省略時は標準入力)
  sirivoice dict list                             辞書をすべて表示(JSON)
  sirivoice dict set <ファイル|->                 辞書を 1 つ登録・更新(JSON)
  sirivoice dict remove <id>                      辞書を削除
  sirivoice dict preview [--dict id]... [テキスト]  辞書を適用した結果を表示(JSON)
  sirivoice serve [--port \(APIServer.defaultPort)] [--idle-timeout 300]   HTTP API を起動(--port 0 で空きポート)

synth のオプション:
  -v, --voice 名前      音声(既定 \(Engine.defaultVoice))
  -l, --language 言語   例 ja-JP
  --rate 0.25〜4        速度          --pitch 0.5〜2     音程
  --volume 0〜4         音量          --pre / --post 秒  前後の無音
  -o ファイル           WAV に保存(-o - で生 PCM を標準出力へ)
  --play                再生する(-o が無いときは指定しなくても再生)
  --request ファイル|-  区間ごとの設定や、箇所ごとの読みを含む JSON で要求を渡す
  --dict id             使う辞書を限定(複数可)   --no-dict   辞書を使わない
  --json                結果を JSON で標準出力へ

共通: --data-dir フォルダ   辞書の保存先(既定 \(DictionaryStore.defaultDirectory.path))
"""

var args = Array(CommandLine.arguments.dropFirst())
func value(_ option: String) -> String {
    guard !args.isEmpty else { fail("\(option) に値がありません", code: 2) }
    return args.removeFirst()
}
func number(_ option: String) -> Double {
    let s = value(option)
    guard let v = Double(s), v.isFinite else { fail("\(option) の値が不正です: \(s)", code: 2) }
    return v
}
func readInput(_ path: String) -> Data {
    if path == "-" { return FileHandle.standardInput.readDataToEndOfFile() }
    do { return try Data(contentsOf: URL(fileURLWithPath: path)) } catch { fail("ファイルを読めません: \(path)") }
}
func text(_ words: [String]) -> String {
    if !words.isEmpty { return words.joined(separator: " ") }
    guard let s = String(data: readInput("-"), encoding: .utf8) else { fail("標準入力が UTF-8 ではありません") }
    return s
}
func printJSON<T: Encodable>(_ v: T) throws { print(String(decoding: try encodeJSON(v, pretty: true), as: UTF8.self)) }
func unknown(_ a: String) -> Never { if a == "-h" || a == "--help" { print(usage); exit(0) }; fail("不明なオプションです: \(a)(--help で使い方を表示)", code: 2) }

var directory = DictionaryStore.defaultDirectory
if let i = args.firstIndex(of: "--data-dir"), i < (args.firstIndex(of: "--") ?? args.count) {
    guard i + 1 < args.count else { fail("--data-dir に値がありません", code: 2) }
    directory = URL(fileURLWithPath: args[i + 1]); args.removeSubrange(i...(i + 1))
}
guard let command = args.first else { print(usage); exit(2) }
args.removeFirst()
let store = DictionaryStore(directory: directory)
let synthesizer = Synthesizer(dictionaries: store)

/// 中止と終了の要求を、シグナルから安全に受け取る。
var signalSources: [DispatchSourceSignal] = []
func onSignal(_ action: @escaping () -> Void) {
    for s in [SIGINT, SIGTERM] {
        signal(s, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: s, queue: .global())
        source.setEventHandler(handler: action); source.resume(); signalSources.append(source)
    }
}

func synth() throws {
    var request = SpeechRequest(), settings = SpeechSettings(), words: [String] = []
    var output: String?, play = false, json = false, requestFile: String?, dictionaries: [String]?
    while !args.isEmpty {
        let a = args.removeFirst()
        switch a {
        case "-v", "--voice": request.voice = value(a)
        case "-l", "--language": request.language = value(a)
        case "--rate": settings.rate = number(a)
        case "--pitch": settings.pitch = number(a)
        case "--volume": settings.volume = number(a)
        case "--pre": settings.preSilence = number(a)
        case "--post": settings.postSilence = number(a)
        case "-o", "--output": output = value(a)
        case "--play": play = true
        case "--json": json = true
        case "--request": requestFile = value(a)
        case "--dict": dictionaries = (dictionaries ?? []) + [value(a)]
        case "--no-dict": dictionaries = []
        case "--": words += args; args = []
        default: if a.hasPrefix("-") { unknown(a) }; words.append(a)
        }
    }
    if json, output == "-" { fail("-o - と --json は同時に使えません", code: 2) }
    if let requestFile {
        guard words.isEmpty, request == SpeechRequest(), settings == SpeechSettings(), dictionaries == nil else {
            fail("--request を使うときは、テキストや音声の設定も JSON の中に書いてください", code: 2)
        }
        request = try decodeJSON(SpeechRequest.self, from: readInput(requestFile))
    } else {
        request.text = text(words); request.settings = settings; request.dictionaries = dictionaries
    }
    try synthesizer.validate(request)

    let cancel = CancelToken()
    onSignal { cancel.cancel() }
    var sinks: [PCMSink] = [], wav: WAVFileSink?, playback: PlaybackSink?
    if output == "-" { signal(SIGPIPE, SIG_IGN); sinks.append(PCMStreamSink { try FileHandle.standardOutput.write(contentsOf: $0) }) } else if let output {
        wav = try WAVFileSink(url: URL(fileURLWithPath: output)); sinks.append(wav!)
    }
    if play || output == nil { playback = try PlaybackSink(); sinks.append(playback!) }
    let summary = try synthesizer.render(request, to: TeeSink(sinks), cancel: cancel)
    try wav?.finish()
    if summary.clippedSamples > 0 { note("注意: 音量が大きすぎて \(summary.clippedSamples) サンプルが歪みました") }
    if json { try printJSON(summary) } else if let output, output != "-" { note(String(format: "%@ に保存しました(%.2f 秒)", output, summary.duration)) }
    try playback?.finish(cancel)
    playback?.stop()
}

func dict() throws {
    guard !args.isEmpty else { fail("dict のあとに list / set / remove / preview を指定してください", code: 2) }
    let action = args.removeFirst()
    switch action {
    case "list": try printJSON(store.load())
    case "set":
        let d = try decodeJSON(PronunciationDictionary.self, from: readInput(value("dict set")))
        try store.upsert(d); note("辞書「\(d.id)」を保存しました(\(d.rules.count) 件)")
    case "remove": let id = value("dict remove"); try store.remove(id: id); note("辞書「\(id)」を削除しました")
    case "preview":
        var ids: [String]?, words: [String] = []
        while !args.isEmpty {
            let a = args.removeFirst()
            if a == "--dict" { ids = (ids ?? []) + [value(a)] } else if a == "--" { words += args; args = [] } else if a.hasPrefix("-") { unknown(a) } else { words.append(a) }
        }
        try printJSON(store.converter(ids: ids).preview(text(words)))
    default: fail("不明な操作です: dict \(action)", code: 2)
    }
}

func serve() throws {
    var port = APIServer.defaultPort, idle = 300.0
    while !args.isEmpty {
        let a = args.removeFirst()
        switch a {
        case "--port": let s = value(a); guard let p = UInt16(s) else { fail("--port の値が不正です: \(s)", code: 2) }; port = p
        case "--idle-timeout": idle = number(a); guard (1...86400).contains(idle) else { fail("--idle-timeout は 1〜86400 秒で指定してください", code: 2) }
        default: unknown(a)
        }
    }
    let server = try APIServer(synthesizer: synthesizer, port: port, idleTimeout: idle)
    onSignal { server.stop() }
    struct Ready: Encodable { let event = "ready", url: String, port: UInt16, pid = getpid() }
    print(String(decoding: try encodeJSON(Ready(url: "http://127.0.0.1:\(server.port)", port: server.port)), as: UTF8.self))
    server.run()
}

do {
    switch command {
    case "voices":
        let json = args == ["--json"]
        if !json, let a = args.first { unknown(a) }
        let voices = try synthesizer.voices()
        if voices.isEmpty { note("Siri 音声が導入されていません。システム設定の Siri で音声を導入してください") }
        if json { try printJSON(voices) } else { for v in voices { print("\(v.name)\t\(v.language)\tv\(v.version)\t\(v.id)\(v.isDefault ? "\t(既定)" : "")") } }
    case "synth": try synth()
    case "dict": try dict()
    case "serve": try serve()
    case "-h", "--help", "help": print(usage)
    case "--version": print(Engine.version)
    default: fail("不明なコマンドです: \(command)(--help で使い方を表示)", code: 2)
    }
} catch let e as EngineError where e.code == .cancelled { note("中止しました"); exit(130) } catch { fail(error.localizedDescription) }
