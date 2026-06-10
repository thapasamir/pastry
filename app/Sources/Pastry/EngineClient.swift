import Foundation

enum EngineError: Error, CustomStringConvertible {
    case connect(Int32)
    case io(Int32)
    case pathTooLong
    case malformedResponse
    case server(String)

    var description: String {
        switch self {
        case .connect(let e): return "could not connect to engine (errno \(e))"
        case .io(let e): return "socket I/O failed (errno \(e))"
        case .pathTooLong: return "socket path is too long"
        case .malformedResponse: return "engine sent a malformed response"
        case .server(let message): return message
        }
    }
}

/// Async client for the engine's newline-delimited JSON protocol.
///
/// Each call opens a short-lived connection, writes one request line, reads one
/// response line, and closes — matching the engine's per-line server. The actor
/// serialises calls; the blocking socket work is pushed to a background queue so
/// it never stalls the cooperative thread pool.
actor EngineClient {
    private let socketPath: String
    private let ioQueue = DispatchQueue(label: "com.pastry.engine-client")

    init(socketPath: String) {
        self.socketPath = socketPath
    }

    func ping() async -> Bool {
        let result: PongResult? = try? await send("ping")
        return result?.pong == true
    }

    func search(query: String, limit: Int = 20, kind: ClipKind? = nil) async throws -> [Clip] {
        var params: [String: Any] = ["query": query, "limit": limit]
        if let kind { params["kind"] = kind.rawValue }
        let result: ClipsResult = try await send("search", params: params)
        return result.clips
    }

    func recent(limit: Int = 50, kind: ClipKind? = nil) async throws -> [Clip] {
        var params: [String: Any] = ["limit": limit]
        if let kind { params["kind"] = kind.rawValue }
        let result: ClipsResult = try await send("recent", params: params)
        return result.clips
    }

    @discardableResult
    func copy(id: Int) async throws -> Clip {
        let result: ClipResult = try await send("copy", params: ["id": id])
        return result.clip
    }

    @discardableResult
    func delete(id: Int) async throws -> Bool {
        let result: DeletedResult = try await send("delete", params: ["id": id])
        return result.deleted
    }

    @discardableResult
    func clearAll() async throws -> Int {
        let result: ClearedResult = try await send("clear")
        return result.cleared
    }

    @discardableResult
    func setPin(id: Int, pinned: Bool) async throws -> Bool {
        let result: PinnedResult = try await send("pin", params: ["id": id, "pinned": pinned])
        return result.pinned
    }

    private func send<R: Decodable>(
        _ command: String, params: [String: Any] = [:]
    ) async throws -> R {
        let request: [String: Any] = ["command": command, "params": params]
        let payload = try JSONSerialization.data(withJSONObject: request)
        let data = try await transact(payload)

        let envelope = try JSONDecoder().decode(EngineResponse<R>.self, from: data)
        guard envelope.ok, let result = envelope.result else {
            throw EngineError.server(envelope.error ?? "request failed")
        }
        return result
    }

    private func transact(_ payload: Data) async throws -> Data {
        let path = socketPath
        return try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                continuation.resume(with: Result { try UnixSocket.request(path: path, payload: payload) })
            }
        }
    }
}

/// Minimal blocking client for a Unix domain socket. Lives apart from the actor
/// so the syscalls run on a plain background queue with no isolation concerns.
private enum UnixSocket {
    static func request(path: String, payload: Data) throws -> Data {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw EngineError.connect(errno) }
        defer { close(fd) }

        try connect(fd, to: path)
        try writeAll(fd, payload + Data([0x0A]))
        return try readLine(fd)
    }

    private static func connect(_ fd: Int32, to path: String) throws {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)

        let pathBytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < capacity else { throw EngineError.pathTooLong }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: pathBytes)
        }

        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, size)
            }
        }
        guard rc == 0 else { throw EngineError.connect(errno) }
    }

    private static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let n = write(fd, base + sent, raw.count - sent)
                guard n > 0 else { throw EngineError.io(errno) }
                sent += n
            }
        }
    }

    private static func readLine(_ fd: Int32) throws -> Data {
        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n < 0 { throw EngineError.io(errno) }
            if n == 0 { break } // EOF before newline
            if let newline = buffer[0..<n].firstIndex(of: 0x0A) {
                response.append(contentsOf: buffer[0..<newline])
                break
            }
            response.append(contentsOf: buffer[0..<n])
        }
        guard !response.isEmpty else { throw EngineError.malformedResponse }
        return response
    }
}
