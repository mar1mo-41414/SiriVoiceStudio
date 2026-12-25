import Foundation

public final class APIServer: @unchecked Sendable {
    public static let defaultPort: UInt16 = 47820
    private let synthesizer: Synthesizer, player: Player, http: HTTPServer, idleTimeout: TimeInterval
    private let lock = NSLock()
    private var lastActivity = Date(), syntheses: [ObjectIdentifier: Synthesis] = [:], stopping = false
    private let started = Date()

    /// 進行中の合成。`segment` は処理中の区間の番号(0 から)。
    private struct Synthesis { let cancel: CancelToken, segments: Int; var segment = 0 }
    private struct Progress: Encodable { let segment: Int, segments: Int }

    public init(synthesizer: Synthesizer, port: UInt16, idleTimeout: TimeInterval) throws {
        self.synthesizer = synthesizer; self.idleTimeout = idleTimeout
        player = Player(synthesizer)
        http = try HTTPServer(port: port)
    }
    public var port: UInt16 { http.port }

    /// 終了要求か、無操作の時間切れまで戻らない。
    public func run() {
        Thread.detachNewThread { [self] in
            while !lock.withLock({ stopping }) {
                Thread.sleep(forTimeInterval: min(1, idleTimeout / 4))
                // 一時停止中は「使用中」とみなさない。放置されたエンジンが残り続けないようにするため。
                if http.activeConnections > 0 || player.status.state == .playing { touch() } else if lock.withLock({ Date().timeIntervalSince(lastActivity) }) > idleTimeout { stop() }
            }
        }
        http.run { [self] request, connection in
            touch()
            defer { touch() }
            do { try route(request, connection) } catch let e as EngineError {
                // 音声を送り始めたあとの失敗は、接続を途中で閉じることで伝わる。
                if !connection.responded, e.code != .cancelled { try connection.error(Self.status(e.code), e.code.rawValue, e.message) }
                if !connection.responded, e.code == .cancelled { try connection.error(409, e.code.rawValue, e.message) }
            } catch let e as HTTPConnection.Failure { throw e } catch { if !connection.responded { try connection.error(500, "internal", error.localizedDescription) } }
        }
        let limit = Date() + 5
        while http.activeConnections > 0, Date() < limit { Thread.sleep(forTimeInterval: 0.02) }
    }
    public func stop() {
        guard lock.withLock({ let first = !stopping; stopping = true; return first }) else { return }
        for s in lock.withLock({ Array(syntheses.values) }) { s.cancel.cancel() }
        player.stop()
        http.shutdown()
    }
    private func touch() { lock.withLock { lastActivity = Date() } }

    private static func status(_ code: EngineError.Code) -> Int {
        switch code {
        case .invalidRequest, .dictionaryInvalid: 400
        case .voiceNotFound, .dictionaryNotFound: 404
        case .notPlaying, .cancelled: 409
        case .nothingToSpeak: 422
        case .engineUnavailable: 503
        case .synthesisFailed, .voiceSubstituted, .outputFailed: 500
        }
    }

    private func route(_ r: HTTPRequest, _ c: HTTPConnection) throws {
        let prefix = "/v1/dictionary/"
        let routes: [String: [String: () throws -> Void]] = [
            "/v1/status": ["GET": { try c.json(self.status()) }],
            "/v1/voices": ["GET": { struct B: Encodable { let voices: [VoiceInfo] }; try c.json(B(voices: self.synthesizer.voices())) }],
            "/v1/synthesize": ["POST": { try self.synthesize(try self.body(SpeechRequest.self, r), c) }],
            "/v1/play": ["POST": { try c.json(self.player.play(try self.body(SpeechRequest.self, r)), status: 202) }],
            "/v1/stop": ["POST": { try c.json(self.player.stop()) }],
            "/v1/pause": ["POST": { try c.json(self.player.pause()) }],
            "/v1/resume": ["POST": { try c.json(self.player.resume()) }],
            "/v1/dictionary": ["GET": { try c.json(self.synthesizer.dictionaries.load()) },
                               "POST": {
                                   let d = try self.body(PronunciationDictionary.self, r)
                                   try self.synthesizer.dictionaries.upsert(d); try c.json(d)
                               }],
            "/v1/dictionary/preview": ["POST": {
                let p = try self.body(PreviewRequest.self, r)
                try c.json(try self.synthesizer.dictionaries.converter(ids: p.dictionaries).preview(p.text, readings: p.readings))
            }],
            "/v1/shutdown": ["POST": {
                struct B: Encodable { let state = "stopping" }
                try c.json(B())
                Thread.detachNewThread { self.stop() }
            }],
        ]
        var methods = routes[r.path]
        if methods == nil, r.path.hasPrefix(prefix) {
            let id = String(r.path.dropFirst(prefix.count))
            methods = ["DELETE": { struct B: Encodable { let removed: String }; try self.synthesizer.dictionaries.remove(id: id); try c.json(B(removed: id)) }]
        }
        guard let methods else { try c.error(404, "not_found", "この API はありません: \(r.path)"); return }
        guard let action = methods[r.method] else { try c.error(405, "method_not_allowed", "使えるメソッド: \(methods.keys.sorted().joined(separator: ", "))"); return }
        try action()
    }
    private func body<T: Decodable>(_ type: T.Type, _ r: HTTPRequest) throws -> T {
        guard r.headers["content-type"]?.lowercased().hasPrefix("application/json") == true else {
            throw HTTPConnection.Failure(status: 415, message: "Content-Type: application/json を指定してください")
        }
        return try decodeJSON(type, from: r.body)
    }
    private struct PreviewRequest: Decodable {
        let text: String, dictionaries: [String]?, readings: [Reading]
        enum CodingKeys: String, CodingKey, CaseIterable { case text, dictionaries, readings }
        init(from decoder: Decoder) throws {
            try rejectUnknownKeys(decoder, CodingKeys.self)
            let c = try decoder.container(keyedBy: CodingKeys.self)
            text = try c.decode(String.self, forKey: .text)
            dictionaries = try c.decodeIfPresent([String].self, forKey: .dictionaries)
            readings = try c.decodeIfPresent([Reading].self, forKey: .readings) ?? []
        }
    }

    private struct Status: Encodable {
        let engine = "SiriVoice Engine", version = Engine.version, pid = getpid()
        let available: Bool, problem: String?, defaultVoice = Engine.defaultVoice
        let uptime: Double, idleTimeout: Double, syntheses: [Progress], playback: Player.Status
    }
    private func status() -> Status {
        var problem: String?
        do { if try synthesizer.voices().isEmpty { problem = Engine.noVoicesMessage } } catch { problem = error.localizedDescription }
        return Status(available: problem == nil, problem: problem, uptime: Date().timeIntervalSince(started), idleTimeout: idleTimeout,
                      syntheses: lock.withLock { syntheses.values.map { Progress(segment: $0.segment, segments: $0.segments) } }, playback: player.status)
    }

    private func synthesize(_ request: SpeechRequest, _ c: HTTPConnection) throws {
        try synthesizer.validate(request)
        let cancel = CancelToken { c.isClosedByPeer }
        let key = ObjectIdentifier(cancel)
        lock.withLock { syntheses[key] = Synthesis(cancel: cancel, segments: request.segments?.count ?? 1) }
        defer { lock.withLock { syntheses[key] = nil } }
        func progress(_ segment: Int, _: Double) { lock.withLock { syntheses[key]?.segment = segment } }
        switch request.format {
        case .pcm:
            // 合成できた分から順に送る。
            func chunk(_ d: Data) throws { try c.send(Data("\(String(d.count, radix: 16))\r\n".utf8) + d + Data("\r\n".utf8)) }
            let sink = PCMStreamSink { data in
                if !c.responded {
                    try c.start(200, [("Content-Type", "application/octet-stream"), ("Transfer-Encoding", "chunked"),
                                      ("X-Audio-Format", "s16le; rate=\(Engine.sampleRate); channels=1")])
                }
                try chunk(data)
            }
            try synthesizer.render(request, to: sink, cancel: cancel, onSegment: progress)
            try c.send(Data("0\r\n\r\n".utf8))
        case .wav:
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("sirivoice-\(UUID().uuidString).wav")
            defer { try? FileManager.default.removeItem(at: url) }
            let sink = try WAVFileSink(url: url)
            let summary = try synthesizer.render(request, to: sink, cancel: cancel, onSegment: progress)
            try sink.finish()
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let size = try file.seekToEnd()
            try file.seek(toOffset: 0)
            try c.start(200, [("Content-Type", "audio/wav"), ("Content-Length", "\(size)"), ("X-SiriVoice-Voice", summary.voice),
                              ("X-SiriVoice-Duration", String(format: "%.3f", summary.duration)), ("X-SiriVoice-Clipped-Samples", "\(summary.clippedSamples)")])
            while let data = try file.read(upToCount: 256 * 1024), !data.isEmpty { try c.send(data) }
        }
    }
}
