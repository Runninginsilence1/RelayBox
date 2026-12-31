import Foundation

public enum RelayBoxError: LocalizedError {
    case invalidResponse
    case httpError(Int, String)
    case noActiveServer

    public var errorDescription: String? {
        switch self {
        case .invalidResponse: return "Invalid server response"
        case .httpError(let code, let body): return "HTTP \(code): \(body)"
        case .noActiveServer: return "No reachable RelayBox server"
        }
    }
}

public struct RelayBoxAPI: Sendable {
    private let session: URLSession
    private let pingSession: URLSession

    public init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 600
        self.session = URLSession(configuration: cfg)

        let pingCfg = URLSessionConfiguration.ephemeral
        pingCfg.timeoutIntervalForRequest = 0.6
        pingCfg.timeoutIntervalForResource = 0.8
        self.pingSession = URLSession(configuration: pingCfg)
    }

    public func ping(host: String, port: Int) async throws -> ServerPing {
        guard let url = URL(string: "http://\(host):\(port)/api/ping") else {
            throw RelayBoxError.invalidResponse
        }
        let (data, resp) = try await pingSession.data(from: url)
        try validate(resp, data: data)
        return try RelayBoxJSON.makeDecoder().decode(ServerPing.self, from: data)
    }

    public func listMessages(profile: ServerProfile, beforeID: Int64 = 0, afterID: Int64 = 0, limit: Int = 50) async throws -> MessagesPage {
        var comps = URLComponents(url: profile.baseURL.appendingPathComponent("api/messages"), resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "limit", value: String(limit))]
        if beforeID > 0 { items.append(URLQueryItem(name: "before_id", value: String(beforeID))) }
        if afterID > 0 { items.append(URLQueryItem(name: "after_id", value: String(afterID))) }
        comps.queryItems = items

        var req = URLRequest(url: comps.url!)
        req.setValue("Bearer \(profile.token)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await session.data(for: req)
        try validate(resp, data: data)
        return try RelayBoxJSON.makeDecoder().decode(MessagesPage.self, from: data)
    }

    public func sendText(profile: ServerProfile, text: String, deviceName: String) async throws -> RelayMessage {
        var req = URLRequest(url: profile.baseURL.appendingPathComponent("api/messages/text"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(profile.token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "text": text,
            "device_name": deviceName
        ])
        let (data, resp) = try await session.data(for: req)
        try validate(resp, data: data)
        return try RelayBoxJSON.makeDecoder().decode(RelayMessage.self, from: data)
    }

    public func uploadFile(
        profile: ServerProfile,
        fileData: Data,
        fileName: String,
        mimeType: String,
        caption: String = "",
        deviceName: String
    ) async throws -> RelayMessage {
        let boundary = "RelayBox-\(UUID().uuidString)"
        var req = URLRequest(url: profile.baseURL.appendingPathComponent("api/messages/file"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(profile.token)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        appendField("device_name", deviceName)
        if !caption.isEmpty {
            appendField("text", caption)
        }

        let safeName = fileName.replacingOccurrences(of: "\"", with: "_")
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: \(mimeType)\r\n\r\n".data(using: .utf8)!)
        body.append(fileData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        let (data, resp) = try await session.upload(for: req, from: body)
        try validate(resp, data: data)
        return try RelayBoxJSON.makeDecoder().decode(RelayMessage.self, from: data)
    }

    /// Streams a local file to the server via a temporary multipart file so large videos
    /// do not load entirely into RAM (critical for iOS Share Extension's 120MB limit).
    public func uploadFileURL(
        profile: ServerProfile,
        fileURL: URL,
        fileName: String,
        mimeType: String,
        caption: String = "",
        deviceName: String,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> RelayMessage {
        let boundary = "RelayBox-\(UUID().uuidString)"
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("rb-upload-\(UUID().uuidString).tmp")
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let outHandle = try FileHandle(forWritingTo: tempURL)
        defer { try? outHandle.close() }

        func writeString(_ str: String) throws {
            if let d = str.data(using: .utf8) {
                try outHandle.write(contentsOf: d)
            }
        }
        func writeField(_ name: String, _ value: String) throws {
            try writeString("--\(boundary)\r\n")
            try writeString("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            try writeString("\(value)\r\n")
        }

        try writeField("device_name", deviceName)
        if !caption.isEmpty {
            try writeField("text", caption)
        }
        let safeName = fileName.replacingOccurrences(of: "\"", with: "_")
        try writeString("--\(boundary)\r\n")
        try writeString("Content-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\n")
        try writeString("Content-Type: \(mimeType)\r\n\r\n")

        let inHandle = try FileHandle(forReadingFrom: fileURL)
        defer { try? inHandle.close() }
        while true {
            let chunk = try inHandle.read(upToCount: 1024 * 1024) // 1 MB chunks
            guard let chunk, !chunk.isEmpty else { break }
            try outHandle.write(contentsOf: chunk)
        }
        try writeString("\r\n--\(boundary)--\r\n")
        try outHandle.close()

        var req = URLRequest(url: profile.baseURL.appendingPathComponent("api/messages/file"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(profile.token)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let delegate = onProgress.map { UploadProgressDelegate(onProgress: $0) }
        let (data, resp) = try await session.upload(for: req, fromFile: tempURL, delegate: delegate)
        try validate(resp, data: data)
        return try RelayBoxJSON.makeDecoder().decode(RelayMessage.self, from: data)
    }

    public func downloadOriginalToTempFile(profile: ServerProfile, id: Int64, fileName: String) async throws -> URL {
        let url = fileURL(profile: profile, id: id)
        let (tmpURL, resp) = try await session.download(from: url)
        try validate(resp, data: Data())
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("\(id)-\(fileName)")
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmpURL, to: dest)
        return dest
    }

    public func setPinned(profile: ServerProfile, id: Int64, pinned: Bool) async throws -> RelayMessage {
        var req = URLRequest(url: profile.baseURL.appendingPathComponent("api/messages/\(id)/pin"))
        req.httpMethod = "PATCH"
        req.setValue("Bearer \(profile.token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["pinned": pinned])
        let (data, resp) = try await session.data(for: req)
        try validate(resp, data: data)
        return try RelayBoxJSON.makeDecoder().decode(RelayMessage.self, from: data)
    }

    public func deleteMessage(profile: ServerProfile, id: Int64) async throws {
        var req = URLRequest(url: profile.baseURL.appendingPathComponent("api/messages/\(id)"))
        req.httpMethod = "DELETE"
        req.setValue("Bearer \(profile.token)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await session.data(for: req)
        try validate(resp, data: data)
    }

    public func fileURL(profile: ServerProfile, id: Int64, download: Bool = false) -> URL {
        var comps = URLComponents(url: profile.baseURL.appendingPathComponent("api/files/\(id)"), resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "token", value: profile.token)]
        if download { items.append(URLQueryItem(name: "download", value: "1")) }
        comps.queryItems = items
        return comps.url!
    }

    public func thumbURL(profile: ServerProfile, id: Int64) -> URL {
        var comps = URLComponents(url: profile.baseURL.appendingPathComponent("api/files/\(id)/thumb"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "token", value: profile.token)]
        return comps.url!
    }

    public func downloadOriginal(profile: ServerProfile, id: Int64) async throws -> Data {
        let url = fileURL(profile: profile, id: id)
        let (data, resp) = try await session.data(from: url)
        try validate(resp, data: data)
        return data
    }

    public func webSocketURL(profile: ServerProfile, deviceName: String) -> URL {
        var comps = URLComponents()
        comps.scheme = "ws"
        comps.host = profile.host
        comps.port = profile.port
        comps.path = "/api/ws"
        comps.queryItems = [
            URLQueryItem(name: "token", value: profile.token),
            URLQueryItem(name: "device", value: deviceName)
        ]
        return comps.url!
    }

    /// Concurrently pings all saved servers and returns the first reachable one.
    public func findReachableServer(from profiles: [ServerProfile]) async -> ServerProfile? {
        guard !profiles.isEmpty else { return nil }
        return await withTaskGroup(of: ServerProfile?.self) { group in
            for p in profiles {
                group.addTask {
                    if let ping = try? await self.ping(host: p.host, port: p.port),
                       ping.serverID == p.id {
                        return p
                    }
                    return nil
                }
            }
            for await result in group {
                if let found = result {
                    group.cancelAll()
                    return found
                }
            }
            return nil
        }
    }

    private func validate(_ resp: URLResponse, data: Data) throws {
        guard let http = resp as? HTTPURLResponse else {
            throw RelayBoxError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? ""
            throw RelayBoxError.httpError(http.statusCode, msg)
        }
    }
}

private final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    let onProgress: @Sendable (Double) -> Void

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        guard totalBytesExpectedToSend > 0 else { return }
        let ratio = min(1.0, max(0.0, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
        onProgress(ratio)
    }
}
