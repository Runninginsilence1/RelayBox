import Foundation

public struct ServerProfile: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: String // server_id (UUID from server)
    public var name: String
    public var host: String
    public var port: Int
    public var token: String

    public init(id: String, name: String, host: String, port: Int, token: String) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.token = token
    }

    public var baseURL: URL {
        URL(string: "http://\(host):\(port)")!
    }

    public var pairingURI: String {
        var comps = URLComponents()
        comps.scheme = "relaybox"
        comps.host = "pair"
        comps.queryItems = [
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "name", value: name),
            URLQueryItem(name: "host", value: host),
            URLQueryItem(name: "port", value: String(port)),
            URLQueryItem(name: "token", value: token)
        ]
        return comps.string ?? ""
    }

    /// Parses `relaybox://pair?id=...&name=...&host=...&port=...&token=...`
    public static func parsePairingURI(_ raw: String) -> ServerProfile? {
        guard let comps = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              comps.scheme?.lowercased() == "relaybox",
              let items = comps.queryItems else {
            return nil
        }
        let dict = Dictionary(uniqueKeysWithValues: items.compactMap { item -> (String, String)? in
            guard let v = item.value else { return nil }
            return (item.name, v)
        })
        guard let id = dict["id"], !id.isEmpty,
              let host = dict["host"], !host.isEmpty,
              let portStr = dict["port"], let port = Int(portStr),
              let token = dict["token"], !token.isEmpty else {
            return nil
        }
        let name = dict["name"].flatMap { $0.isEmpty ? nil : $0 } ?? host
        return ServerProfile(id: id, name: name, host: host, port: port, token: token)
    }
}

public enum MessageType: String, Codable, Sendable {
    case text
    case image
    case file
}

public struct RelayMessage: Codable, Identifiable, Equatable, Sendable {
    public let id: Int64
    public let type: MessageType
    public let text: String
    public let fileName: String?
    public let fileSize: Int64?
    public let mimeType: String?
    public let width: Int?
    public let height: Int?
    public let hasThumb: Bool
    public let deviceName: String
    public let pinned: Bool
    public let createdAt: Date

    public init(
        id: Int64,
        type: MessageType,
        text: String,
        fileName: String?,
        fileSize: Int64?,
        mimeType: String?,
        width: Int?,
        height: Int?,
        hasThumb: Bool,
        deviceName: String,
        pinned: Bool,
        createdAt: Date
    ) {
        self.id = id
        self.type = type
        self.text = text
        self.fileName = fileName
        self.fileSize = fileSize
        self.mimeType = mimeType
        self.width = width
        self.height = height
        self.hasThumb = hasThumb
        self.deviceName = deviceName
        self.pinned = pinned
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id, type, text, width, height, pinned
        case fileName = "file_name"
        case fileSize = "file_size"
        case mimeType = "mime_type"
        case hasThumb = "has_thumb"
        case deviceName = "device_name"
        case createdAt = "created_at"
    }

    public var formattedSize: String {
        guard let size = fileSize, size > 0 else { return "" }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    public var isVideo: Bool {
        if let mime = mimeType?.lowercased(), mime.hasPrefix("video/") {
            return true
        }
        if let name = fileName?.lowercased() {
            return [".mp4", ".mov", ".m4v", ".mkv", ".webm", ".avi"].contains { name.hasSuffix($0) }
        }
        return false
    }
}

public struct MessagesPage: Codable, Sendable {
    public let messages: [RelayMessage]
    public let hasMore: Bool

    enum CodingKeys: String, CodingKey {
        case messages
        case hasMore = "has_more"
    }
}

public struct ServerPing: Codable, Sendable {
    public let serverID: String
    public let name: String
    public let version: String

    enum CodingKeys: String, CodingKey {
        case serverID = "server_id"
        case name
        case version
    }
}

public struct WSEnvelope: Decodable {
    public let event: String
    public let message: RelayMessage?
    public let deletedID: Int64?

    enum CodingKeys: String, CodingKey {
        case event, data
    }

    struct DeletedPayload: Decodable {
        let id: Int64
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.event = try container.decode(String.self, forKey: .event)
        switch event {
        case "message.created", "message.updated":
            self.message = try container.decode(RelayMessage.self, forKey: .data)
            self.deletedID = nil
        case "message.deleted":
            let payload = try container.decode(DeletedPayload.self, forKey: .data)
            self.deletedID = payload.id
            self.message = nil
        default:
            self.message = nil
            self.deletedID = nil
        }
    }
}

public enum RelayBoxJSON {
    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dec in
            let container = try dec.singleValueContainer()
            let str = try container.decode(String.self)
            let f1 = ISO8601DateFormatter()
            f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f1.date(from: str) { return d }
            let f2 = ISO8601DateFormatter()
            f2.formatOptions = [.withInternetDateTime]
            if let d = f2.date(from: str) { return d }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date: \(str)")
        }
        return decoder
    }
}
