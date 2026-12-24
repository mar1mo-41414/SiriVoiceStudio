import Foundation

public struct VoiceInfo: Decodable, Equatable, Identifiable, Sendable { public let id: String, name: String, language: String, version: Int, isDefault: Bool }

public struct PlaybackStatus: Decodable, Equatable, Sendable {
    public let id: String?, state: String, position: Double, segment: Int?, error: String?
}
public struct EngineStatus: Decodable, Sendable {
    public struct Synthesis: Decodable, Sendable { public let segment: Int, segments: Int }
    public let available: Bool, problem: String?, syntheses: [Synthesis], playback: PlaybackStatus
}

public struct Conversion: Decodable, Equatable, Sendable {
    public struct Word: Decodable, Equatable, Identifiable, Sendable {
        public enum Source: String, Decodable, Sendable { case manual, dictionary, none }
        public let location: Int, length: Int, original: String, reading: String, source: Source, dictionary: String?, rule: String?
        public var id: Int { location }
        public var range: NSRange { NSRange(location: location, length: length) }
    }
    public let original: String, converted: String, words: [Word]
}

public struct DictionaryRule: Codable, Equatable, Identifiable, Sendable {
    public enum Match: String, Codable, CaseIterable, Sendable { case exact, partial, regex }
    public var id = UUID()
    public var from = "", to = "", match = Match.exact, priority = 0, caseSensitive = false, enabled = true
    enum CodingKeys: String, CodingKey { case from, to, match, priority, caseSensitive, enabled }
    public init(from: String = "", to: String = "", match: Match = .exact, caseSensitive: Bool = false) {
        self.from = from; self.to = to; self.match = match; self.caseSensitive = caseSensitive
    }
}
public struct PronunciationDictionary: Codable, Equatable, Identifiable, Sendable {
    public var id: String, name: String, enabled: Bool, rules: [DictionaryRule]
    public init(id: String, name: String, enabled: Bool = true, rules: [DictionaryRule] = []) { self.id = id; self.name = name; self.enabled = enabled; self.rules = rules }
}

/// エンジンを必要なときに起動し、HTTP API で操作する。
/// エンジンは使われないと自分で終了するので、「止まっている」ことは異常ではない。次の要求で起動し直す。
public actor EngineClient {
    private let executable: URL, dataDirectory: String?, idleTimeout: Int
    private var process: Process?, base: URL?, starting: Task<URL, Error>?, isClosed = false
    private let session: URLSession

    public init(executable: URL, dataDirectory: String? = nil, idleTimeout: Int = 300) {
        self.executable = executable; self.dataDirectory = dataDirectory; self.idleTimeout = idleTimeout
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30; c.timeoutIntervalForResource = 24 * 3600
        c.connectionProxyDictionary = [:]  // このマシンの中だけの通信なので、プロキシを通さない
        c.httpMaximumConnectionsPerHost = 8
        session = URLSession(configuration: c)
    }

    // MARK: 起動と終了

    private func endpoint() async throws -> URL {
        if let base, process?.isRunning == true { return base }
        if let starting { return try await starting.value }
        let task = Task { try await launch() }
        starting = task
        defer { starting = nil }
        let url = try await task.value
        base = url
        return url
    }

    private func launch() async throws -> URL {
        guard !isClosed else { throw CancellationError() }  // 終了処理のあとに届いた要求で、起動し直さない
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw StudioError("音声エンジンが見つかりません: \(executable.path)") }
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = executable
        p.arguments = ["serve", "--port", "0", "--idle-timeout", "\(idleTimeout)"] + (dataDirectory.map { ["--data-dir", $0] } ?? [])
        p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { throw StudioError("音声エンジンを起動できません: \(error.localizedDescription)") }
        process = p; base = nil
        struct Ready: Decodable { let url: URL }
        let line: Data = await withCheckedContinuation { continuation in
            let once = OnceResume(continuation)
            out.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil; once.finish() } else if once.append(d) { once.finish() }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 10) { once.finish() }
        }
        guard let ready = try? JSONDecoder().decode(Ready.self, from: line) else {
            p.terminate()
            let message = String(decoding: err.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw StudioError(message.isEmpty ? "音声エンジンが応答しません" : message)
        }
        err.fileHandleForReading.readabilityHandler = { h in if h.availableData.isEmpty { h.readabilityHandler = nil } }
        return ready.url
    }

    /// アプリの終了時に呼ぶ。動いていなければ何もしない。
    public func shutdown() { isClosed = true; process?.terminate(); process = nil; base = nil }
    public var isRunning: Bool { process?.isRunning == true }

    // MARK: 通信

    private func request(_ method: String, _ path: String, _ body: Data?, timeout: TimeInterval?) async throws -> URLRequest {
        var r = URLRequest(url: try await endpoint().appendingPathComponent(path))
        r.httpMethod = method; r.httpBody = body
        if body != nil { r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let timeout { r.timeoutInterval = timeout }
        return r
    }
    /// 無操作で終了した直後と重なった場合に備え、接続できなければ 1 回だけ起動し直す。
    private func perform<T>(_ method: String, _ path: String, _ body: Data?, timeout: TimeInterval?, _ send: (URLRequest) async throws -> (T, URLResponse)) async throws -> (T, HTTPURLResponse) {
        for attempt in 0... {
            do {
                let (value, response) = try await send(try await request(method, path, body, timeout: timeout))
                return (value, response as! HTTPURLResponse)
            } catch let e as URLError {
                if e.code == .cancelled { throw CancellationError() }
                let lost = [.cannotConnectToHost, .networkConnectionLost].contains(e.code)
                if e.code == .cannotConnectToHost, attempt == 0 { base = nil; continue }
                throw StudioError(lost ? "音声エンジンとの接続が切れました" : "音声エンジンと通信できません: \(e.localizedDescription)")
            }
        }
        fatalError("到達しない")
    }
    private static func check(_ response: HTTPURLResponse, _ data: Data) throws {
        guard !(200..<300).contains(response.statusCode) else { return }
        struct Body: Decodable { struct E: Decodable { let message: String }; let error: E }
        throw StudioError((try? JSONDecoder().decode(Body.self, from: data))?.error.message ?? "音声エンジンのエラー(\(response.statusCode))")
    }
    private func call<T: Decodable>(_ type: T.Type, _ method: String, _ path: String, body: Data? = nil) async throws -> T {
        let session = session
        let (data, response) = try await perform(method, path, body, timeout: nil) { try await session.data(for: $0) }
        try Self.check(response, data)
        do { return try JSONDecoder().decode(type, from: data) } catch { throw StudioError("音声エンジンの応答を読めません。アプリとエンジンの版が合っていない可能性があります") }
    }

    // MARK: API

    public func status() async throws -> EngineStatus { try await call(EngineStatus.self, "GET", "v1/status") }
    public func voices() async throws -> [VoiceInfo] {
        struct B: Decodable { let voices: [VoiceInfo] }
        return try await call(B.self, "GET", "v1/voices").voices
    }
    public func play(_ r: SpeechRequest) async throws -> PlaybackStatus { try await call(PlaybackStatus.self, "POST", "v1/play", body: try JSONEncoder().encode(r)) }
    public func pause() async throws -> PlaybackStatus { try await call(PlaybackStatus.self, "POST", "v1/pause") }
    public func resume() async throws -> PlaybackStatus { try await call(PlaybackStatus.self, "POST", "v1/resume") }
    public func stop() async throws -> PlaybackStatus { try await call(PlaybackStatus.self, "POST", "v1/stop") }

    public func preview(_ text: String, readings: [Reading], dictionaries: [String]?) async throws -> Conversion {
        struct B: Encodable { let text: String, readings: [Reading], dictionaries: [String]? }
        return try await call(Conversion.self, "POST", "v1/dictionary/preview", body: try JSONEncoder().encode(B(text: text, readings: readings, dictionaries: dictionaries)))
    }
    public func dictionaries() async throws -> [PronunciationDictionary] {
        struct B: Decodable { let dictionaries: [PronunciationDictionary] }
        return try await call(B.self, "GET", "v1/dictionary").dictionaries
    }
    public func save(_ d: PronunciationDictionary) async throws { _ = try await call(PronunciationDictionary.self, "POST", "v1/dictionary", body: try JSONEncoder().encode(d)) }
    public func removeDictionary(_ id: String) async throws { struct B: Decodable { let removed: String }; _ = try await call(B.self, "DELETE", "v1/dictionary/\(id)") }

    /// 合成して WAV に保存する。音声はメモリに溜めず、完成してから保存先に置く。タスクの取り消しで合成も止まる。
    /// 戻り値は長さ(秒)と、音量の上げすぎで歪んだサンプル数。
    public func export(_ r: SpeechRequest, to destination: URL) async throws -> (duration: Double, clipped: Int) {
        let body = try JSONEncoder().encode(r), session = session
        // 完成するまで応答が来ないので、待ち時間の上限を長くする。
        let (file, response) = try await perform("POST", "v1/synthesize", body, timeout: 12 * 3600) { try await session.download(for: $0) }
        defer { try? FileManager.default.removeItem(at: file) }
        guard response.statusCode == 200 else { try Self.check(response, (try? Data(contentsOf: file)) ?? Data()); throw StudioError("音声エンジンのエラー") }
        try Task.checkCancellation()
        do {
            if FileManager.default.fileExists(atPath: destination.path) { _ = try FileManager.default.replaceItemAt(destination, withItemAt: file) } else { try FileManager.default.moveItem(at: file, to: destination) }
            // 一時ファイルは本人しか読めない権限で作られるので、通常のファイルと同じにする。
            let mask = umask(0); umask(mask)
            try FileManager.default.setAttributes([.posixPermissions: Int(0o666 & ~mask)], ofItemAtPath: destination.path)
        } catch { throw StudioError("「\(destination.lastPathComponent)」を保存できません: \(error.localizedDescription)") }
        return (Double(response.value(forHTTPHeaderField: "X-SiriVoice-Duration") ?? "") ?? 0, Int(response.value(forHTTPHeaderField: "X-SiriVoice-Clipped-Samples") ?? "") ?? 0)
    }
}

/// 最初の 1 行が届くか時間切れになったら、1 回だけ再開する。
private final class OnceResume: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Never>?, data = Data()
    init(_ c: CheckedContinuation<Data, Never>) { continuation = c }
    func append(_ d: Data) -> Bool { lock.withLock { data += d; return data.contains(0x0A) } }
    func finish() { lock.withLock { let c = continuation; continuation = nil; return c.map { ($0, data) } }.map { $0.0.resume(returning: $0.1) } }
}
