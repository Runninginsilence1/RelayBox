import Foundation
import Observation

public struct UploadStatus: Equatable, Sendable {
    public var label: String
    public var currentIndex: Int
    public var totalCount: Int
    /// `nil` means indeterminate (e.g. exporting video from Photos); 0.0...1.0 means real upload progress.
    public var fraction: Double?

    public init(label: String, currentIndex: Int = 1, totalCount: Int = 1, fraction: Double? = nil) {
        self.label = label
        self.currentIndex = currentIndex
        self.totalCount = totalCount
        self.fraction = fraction
    }
}

@MainActor
@Observable
public final class RelayBoxClient {
    public private(set) var profiles: [ServerProfile] = []
    public private(set) var activeServer: ServerProfile?
    public private(set) var isConnected: Bool = false
    public private(set) var isRouting: Bool = false
    public private(set) var messages: [RelayMessage] = []
    public private(set) var hasMore: Bool = false
    public private(set) var statusMessage: String?
    public private(set) var uploadStatus: UploadStatus?
    public var isUploading: Bool { uploadStatus != nil }

    public let api = RelayBoxAPI()
    public let downloads = DownloadManager()
    public let store: ServerStore
    public let deviceName: String

    private let discovery = BonjourDiscovery()
    private var wsTask: URLSessionWebSocketTask?
    private var wsSession: URLSession = .shared
    private var reconnectTask: Task<Void, Never>?

    public init(deviceName: String, store: ServerStore = ServerStore()) {
        self.deviceName = deviceName
        self.store = store
        self.profiles = store.loadProfiles()
    }

    public func start() {
        startBonjour()
        Task { await autoConnect() }
    }

    public func stop() {
        discovery.stop()
        disconnectWS()
    }

    /// Re-probes saved servers (call when app returns to foreground).
    public func refreshConnection() {
        Task { await autoConnect() }
    }

    public func addOrUpdateProfile(_ profile: ServerProfile, switchImmediately: Bool = true) {
        profiles = store.upsert(profile)
        if switchImmediately {
            selectServer(profile)
        }
    }

    public func removeProfile(id: String) {
        profiles = store.remove(id: id)
        if activeServer?.id == id {
            disconnectWS()
            activeServer = nil
            messages = []
            Task { await autoConnect() }
        }
    }

    public func selectServer(_ profile: ServerProfile) {
        store.preferredServerID = profile.id
        if activeServer?.id != profile.id || activeServer?.host != profile.host || activeServer?.port != profile.port {
            disconnectWS()
            activeServer = profile
            messages = []
            hasMore = false
        }
        Task {
            await loadInitialMessages()
            connectWS()
        }
    }

    public func autoConnect() async {
        guard !profiles.isEmpty else {
            activeServer = nil
            isConnected = false
            return
        }
        isRouting = true
        defer { isRouting = false }

        // Prefer previously active server first if still reachable.
        var ordered = profiles
        if let prefID = store.preferredServerID,
           let idx = ordered.firstIndex(where: { $0.id == prefID }) {
            let pref = ordered.remove(at: idx)
            ordered.insert(pref, at: 0)
        }

        if let reachable = await api.findReachableServer(from: ordered) {
            if activeServer?.id != reachable.id || activeServer?.host != reachable.host || !isConnected {
                selectServer(reachable)
            } else {
                await syncIncremental()
            }
        } else {
            isConnected = false
            statusMessage = "未检测到局域网内可用的服务端"
        }
    }

    public func loadInitialMessages() async {
        guard let server = activeServer else { return }
        do {
            let page = try await api.listMessages(profile: server, limit: 50)
            messages = page.messages
            hasMore = page.hasMore
            statusMessage = nil
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    public func loadOlderMessages() async {
        guard let server = activeServer, let first = messages.first, hasMore else { return }
        do {
            let page = try await api.listMessages(profile: server, beforeID: first.id, limit: 50)
            messages = page.messages + messages
            hasMore = page.hasMore
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    public func syncIncremental() async {
        guard let server = activeServer else { return }
        guard let lastID = messages.last?.id else {
            await loadInitialMessages()
            return
        }
        do {
            let page = try await api.listMessages(profile: server, afterID: lastID, limit: 200)
            for msg in page.messages {
                upsertMessage(msg)
            }
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    public func sendText(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let server = activeServer else { return }
        do {
            let msg = try await api.sendText(profile: server, text: trimmed, deviceName: deviceName)
            upsertMessage(msg)
        } catch {
            statusMessage = "发送失败: \(error.localizedDescription)"
        }
    }

    public func setUploadStatus(_ status: UploadStatus?) {
        uploadStatus = status
    }

    public func uploadFile(data: Data, fileName: String, mimeType: String, caption: String = "") async {
        guard let server = activeServer else { return }
        uploadStatus = UploadStatus(label: "正在上传 \(fileName)", fraction: nil)
        defer { uploadStatus = nil }
        do {
            let msg = try await api.uploadFile(
                profile: server,
                fileData: data,
                fileName: fileName,
                mimeType: mimeType,
                caption: caption,
                deviceName: deviceName
            )
            upsertMessage(msg)
        } catch {
            statusMessage = "上传失败: \(error.localizedDescription)"
        }
    }

    public func uploadFile(
        url: URL,
        fileName: String,
        mimeType: String,
        caption: String = "",
        currentIndex: Int = 1,
        totalCount: Int = 1,
        clearWhenDone: Bool = true
    ) async {
        guard let server = activeServer else { return }
        uploadStatus = UploadStatus(label: "正在上传 \(fileName)", currentIndex: currentIndex, totalCount: totalCount, fraction: 0.0)
        defer {
            if clearWhenDone { uploadStatus = nil }
        }
        do {
            let msg = try await api.uploadFileURL(
                profile: server,
                fileURL: url,
                fileName: fileName,
                mimeType: mimeType,
                caption: caption,
                deviceName: deviceName,
                onProgress: { [weak self] ratio in
                    Task { @MainActor [weak self] in
                        guard let self, self.uploadStatus != nil else { return }
                        self.uploadStatus = UploadStatus(
                            label: "正在上传 \(fileName)",
                            currentIndex: currentIndex,
                            totalCount: totalCount,
                            fraction: ratio
                        )
                    }
                }
            )
            upsertMessage(msg)
        } catch {
            statusMessage = "上传失败: \(error.localizedDescription)"
        }
    }

    public func togglePin(_ msg: RelayMessage) async {
        guard let server = activeServer else { return }
        do {
            let updated = try await api.setPinned(profile: server, id: msg.id, pinned: !msg.pinned)
            upsertMessage(updated)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    public func deleteMessage(_ msg: RelayMessage) async {
        guard let server = activeServer else { return }
        do {
            try await api.deleteMessage(profile: server, id: msg.id)
            messages.removeAll { $0.id == msg.id }
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    // MARK: - Bonjour auto IP recovery

    private func startBonjour() {
        discovery.start { [weak self] found in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let idx = self.profiles.firstIndex(where: { $0.id == found.serverID }) {
                    var updated = self.profiles[idx]
                    if updated.host != found.host || updated.port != found.port || updated.name != found.name {
                        updated.host = found.host
                        updated.port = found.port
                        updated.name = found.name
                        self.profiles = self.store.upsert(updated)
                        if self.activeServer?.id == updated.id || !self.isConnected {
                            self.selectServer(updated)
                        }
                    } else if !self.isConnected {
                        self.selectServer(updated)
                    }
                }
            }
        }
    }

    // MARK: - WebSocket

    private func connectWS() {
        disconnectWS()
        guard let server = activeServer else { return }
        let url = api.webSocketURL(profile: server, deviceName: deviceName)
        let task = wsSession.webSocketTask(with: url)
        self.wsTask = task
        task.resume()
        isConnected = true
        statusMessage = nil
        receiveLoop(for: task)
    }

    private func disconnectWS() {
        reconnectTask?.cancel()
        reconnectTask = nil
        wsTask?.cancel(with: .goingAway, reason: nil)
        wsTask = nil
        isConnected = false
    }

    private func receiveLoop(for task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self, self.wsTask === task else { return }
                switch result {
                case .success(let wsMsg):
                    if case .string(let str) = wsMsg, let data = str.data(using: .utf8) {
                        self.handleWSPayload(data)
                    }
                    self.receiveLoop(for: task)
                case .failure:
                    self.isConnected = false
                    self.scheduleReconnect()
                }
            }
        }
    }

    private func handleWSPayload(_ data: Data) {
        guard let env = try? RelayBoxJSON.makeDecoder().decode(WSEnvelope.self, from: data) else {
            return
        }
        switch env.event {
        case "message.created", "message.updated":
            if let m = env.message { upsertMessage(m) }
        case "message.deleted":
            if let id = env.deletedID { messages.removeAll { $0.id == id } }
        default:
            break
        }
    }

    private func scheduleReconnect() {
        reconnectTask?.cancel()
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            await self.autoConnect()
        }
    }

    private func upsertMessage(_ msg: RelayMessage) {
        if let idx = messages.firstIndex(where: { $0.id == msg.id }) {
            messages[idx] = msg
        } else {
            messages.append(msg)
            messages.sort { $0.id < $1.id }
        }
    }
}
