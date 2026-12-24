import Foundation

struct HTTPRequest {
    var method: String, path: String, headers: [String: String], body: Data
}

/// 応答は `HTTPConnection` に直接書く。長い音声を、メモリに溜めずに送るため。
final class HTTPConnection {
    let fd: Int32
    private(set) var responded = false
    init(fd: Int32) { self.fd = fd }

    static let maximumBody = 16 * 1024 * 1024
    struct Failure: Error { let status: Int, message: String }

    func readRequest() throws -> HTTPRequest? {
        var data = Data()
        let end = Data("\r\n\r\n".utf8)
        var headerEnd: Range<Data.Index>?
        while headerEnd == nil {
            guard data.count <= 32 * 1024 else { throw Failure(status: 431, message: "ヘッダーが大きすぎます") }
            guard let more = receive(8192) else { if data.isEmpty { return nil }; throw Failure(status: 400, message: "要求が途中で切れました") }
            data += more
            headerEnd = data.range(of: end)
        }
        let (method, path, headers) = try Self.parseHead(data[..<headerEnd!.lowerBound])
        var body = Data(data[headerEnd!.upperBound...])
        guard headers["transfer-encoding"] == nil else { throw Failure(status: 411, message: "Content-Length を指定してください") }
        guard let length = Int(headers["content-length"] ?? "0"), length >= 0 else { throw Failure(status: 400, message: "Content-Length が不正です") }
        guard length <= Self.maximumBody else { throw Failure(status: 413, message: "本文が大きすぎます(上限 16MB)") }
        if headers["expect"]?.lowercased() == "100-continue", body.count < length { try send(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)) }
        while body.count < length {
            guard let more = receive(min(65536, length - body.count)) else { throw Failure(status: 400, message: "本文が途中で切れました") }
            body += more
        }
        return HTTPRequest(method: method, path: path, headers: headers, body: body.prefix(length))
    }

    static func parseHead(_ head: Data) throws -> (String, String, [String: String]) {
        guard let text = String(data: head, encoding: .utf8) else { throw Failure(status: 400, message: "ヘッダーを読めません") }
        var lines = text.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false)
        guard first.count == 3, first[2].hasPrefix("HTTP/1."), first[1].hasPrefix("/") else { throw Failure(status: 400, message: "HTTP の要求ではありません") }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { throw Failure(status: 400, message: "ヘッダーが不正です") }
            let key = line[..<colon].lowercased()
            guard headers[key] == nil || !["host", "content-length", "origin"].contains(key) else { throw Failure(status: 400, message: "ヘッダーが重複しています") }
            headers[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let path = String(first[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0])
        return (String(first[0]), path, headers)
    }

    private func receive(_ size: Int) -> Data? {
        var buffer = [UInt8](repeating: 0, count: size)
        while true {
            let n = recv(fd, &buffer, size, 0)
            if n > 0 { return Data(buffer[..<n]) }
            if n < 0, errno == EINTR { continue }
            return nil
        }
    }
    func send(_ data: Data) throws {
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.send(fd, raw.baseAddress! + offset, raw.count - offset, 0)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { throw EngineError(.cancelled, "接続が切れました") }
                offset += n
            }
        }
    }
    /// 相手が接続を閉じたか。合成を中止する判断に使う。
    var isClosedByPeer: Bool {
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&p, 1, 0) > 0 else { return false }
        if p.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 { return true }
        var byte: UInt8 = 0
        return recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT) == 0
    }

    private static let reasons = [200: "OK", 202: "Accepted", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed",
                                  409: "Conflict", 411: "Length Required", 413: "Content Too Large", 415: "Unsupported Media Type",
                                  422: "Unprocessable Content", 431: "Request Header Fields Too Large", 500: "Internal Server Error", 503: "Service Unavailable"]
    func start(_ status: Int, _ headers: [(String, String)]) throws {
        responded = true
        var head = "HTTP/1.1 \(status) \(Self.reasons[status] ?? "Status")\r\nConnection: close\r\nCache-Control: no-store\r\n"
        for (k, v) in headers { head += "\(k): \(v)\r\n" }
        try send(Data((head + "\r\n").utf8))
    }
    func json<T: Encodable>(_ value: T, status: Int = 200) throws {
        let body = try encodeJSON(value)
        try start(status, [("Content-Type", "application/json; charset=utf-8"), ("Content-Length", "\(body.count)")])
        try send(body)
    }
    func error(_ status: Int, _ code: String, _ message: String) throws {
        struct Body: Encodable { struct E: Encodable { let code: String, message: String }; let error: E }
        try json(Body(error: .init(code: code, message: message)), status: status)
    }
}

/// 127.0.0.1 だけで待ち受ける、最小限の HTTP/1.1 サーバー。1 接続につき 1 要求を処理する。
final class HTTPServer: @unchecked Sendable {
    private static let maximumConnections = 32
    let port: UInt16
    private let fd: Int32
    private let lock = NSLock()
    private var active = 0, closing = false

    init(port: UInt16) throws {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { throw EngineError(.engineUnavailable, "ソケットを作れません") }
        _ = fcntl(s, F_SETFD, FD_CLOEXEC)
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET); address.sin_port = port.bigEndian; address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, size) } }
        guard bound == 0, listen(s, 64) == 0 else {
            let reason = errno == EADDRINUSE ? "ポート \(port) は使用中です。エンジンがすでに起動しているか、別のプログラムが使っています" : "ポート \(port) で待ち受けできません"
            close(s)
            throw EngineError(.engineUnavailable, reason)
        }
        _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &size) } }
        self.port = UInt16(bigEndian: address.sin_port)
        fd = s
    }

    var activeConnections: Int { lock.withLock { active } }

    /// `shutdown()` が呼ばれるまで戻らない。
    func run(_ handler: @escaping (HTTPRequest, HTTPConnection) throws -> Void) {
        while true {
            let client = accept(fd, nil, nil)
            if lock.withLock({ closing }) { if client >= 0 { close(client) }; return }
            guard client >= 0 else { if errno != EINTR { usleep(50_000) }; continue }
            _ = fcntl(client, F_SETFD, FD_CLOEXEC)
            var one: Int32 = 1, timeout = timeval(tv_sec: 10, tv_usec: 0), sendTimeout = timeval(tv_sec: 60, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &sendTimeout, socklen_t(MemoryLayout<timeval>.size))
            let accepted = lock.withLock { () -> Bool in guard active < Self.maximumConnections else { return false }; active += 1; return true }
            let connection = HTTPConnection(fd: client)
            guard accepted else { try? connection.error(503, "busy", "接続が多すぎます"); close(client); continue }
            Thread.detachNewThread { [self] in
                defer { close(client); lock.withLock { active -= 1 } }
                do {
                    guard let request = try connection.readRequest() else { return }
                    if let reason = Self.rejection(request, port: port) { try connection.error(403, "forbidden", reason); return }
                    try handler(request, connection)
                } catch let e as HTTPConnection.Failure { try? connection.error(e.status, "bad_request", e.message) } catch {}
            }
        }
    }
    func shutdown() { lock.withLock { closing = true }; Darwin.shutdown(fd, SHUT_RDWR); close(fd) }

    /// ブラウザで開いた Web ページから、勝手に操作されるのを防ぐ。
    static func rejection(_ r: HTTPRequest, port: UInt16) -> String? {
        guard let host = r.headers["host"], ["127.0.0.1:\(port)", "localhost:\(port)"].contains(host.lowercased()) else { return "Host は 127.0.0.1:\(port) を指定してください" }
        return r.headers["origin"] == nil ? nil : "Web ページからの利用はできません"
    }
}
