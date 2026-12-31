import Foundation
import Observation

public enum DownloadState: String, Codable, Sendable {
    case downloading
    case completed
    case failed
    case cancelled
}

public enum DownloadTarget: String, Codable, Sendable {
    case file
    case photoLibrary
    case share
}

public struct DownloadRecord: Codable, Identifiable, Equatable, Sendable {
    public let id: String // "\(serverID)-\(messageID)"
    public let messageID: Int64
    public let serverID: String
    public let fileName: String
    public let mimeType: String
    public let isImage: Bool
    public let isVideo: Bool
    public let target: DownloadTarget
    public var state: DownloadState
    public var receivedBytes: Int64
    public var totalBytes: Int64
    public var localPath: String?
    public var errorMessage: String?
    public var updatedAt: Date

    public var progress: Double {
        guard totalBytes > 0 else { return state == .completed ? 1.0 : 0.0 }
        return min(1.0, max(0.0, Double(receivedBytes) / Double(totalBytes)))
    }

    public var formattedProgress: String {
        let got = ByteCountFormatter.string(fromByteCount: receivedBytes, countStyle: .file)
        if totalBytes > 0 {
            let total = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
            return "\(got) / \(total) · \(Int(progress * 100))%"
        }
        return got
    }
}

/// Manages resumable (HTTP Range) streaming downloads with persistent history across app restarts.
@MainActor
@Observable
public final class DownloadManager {
    public private(set) var records: [DownloadRecord] = []

    private var activeTasks: [String: Task<Void, Never>] = [:]
    private let historyURL: URL
    private let downloadsDir: URL
    private let api: RelayBoxAPI

    public init(api: RelayBoxAPI = RelayBoxAPI()) {
        self.api = api
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let root = base.appendingPathComponent("RelayBoxDownloads", isDirectory: true)
        self.downloadsDir = root.appendingPathComponent("files", isDirectory: true)
        self.historyURL = root.appendingPathComponent("history.json")
        try? FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        loadHistory()
    }

    public var activeCount: Int {
        records.filter { $0.state == .downloading }.count
    }

    public func record(for messageID: Int64, serverID: String) -> DownloadRecord? {
        records.first { $0.id == "\(serverID)-\(messageID)" }
    }

    public func startDownload(
        server: ServerProfile,
        message: RelayMessage,
        target: DownloadTarget = .file,
        customDestination: URL? = nil,
        onCompleted: (@MainActor (URL) -> Void)? = nil
    ) {
        let key = "\(server.id)-\(message.id)"
        activeTasks[key]?.cancel()

        let safeName = (message.fileName?.isEmpty == false ? message.fileName! : "file-\(message.id)")
            .replacingOccurrences(of: "/", with: "_")
        let finalURL = customDestination ?? downloadsDir.appendingPathComponent("\(message.id)-\(safeName)")
        let partURL = finalURL.appendingPathExtension("part")

        var existingOffset: Int64 = 0
        if let attrs = try? FileManager.default.attributesOfItem(atPath: partURL.path),
           let size = attrs[.size] as? Int64, size > 0 {
            existingOffset = size
        }

        let initialRecord = DownloadRecord(
            id: key,
            messageID: message.id,
            serverID: server.id,
            fileName: safeName,
            mimeType: message.mimeType ?? "application/octet-stream",
            isImage: message.type == .image,
            isVideo: message.isVideo,
            target: target,
            state: .downloading,
            receivedBytes: existingOffset,
            totalBytes: message.fileSize ?? 0,
            localPath: nil,
            errorMessage: nil,
            updatedAt: Date()
        )
        upsert(initialRecord)

        let url = api.fileURL(profile: server, id: message.id)
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let completedURL = try await Self.streamDownload(
                    url: url,
                    partURL: partURL,
                    finalURL: finalURL,
                    existingOffset: existingOffset,
                    expectedTotal: message.fileSize ?? 0
                ) { received, total in
                    Task { @MainActor [weak self] in
                        self?.updateProgress(id: key, received: received, total: total)
                    }
                }
                self.markCompleted(id: key, localPath: completedURL.path)
                onCompleted?(completedURL)
            } catch is CancellationError {
                self.markCancelled(id: key)
            } catch {
                self.markFailed(id: key, error: error.localizedDescription)
            }
            self.activeTasks.removeValue(forKey: key)
        }
        activeTasks[key] = task
    }

    public func cancel(id: String) {
        activeTasks[id]?.cancel()
        activeTasks.removeValue(forKey: id)
        markCancelled(id: id)
    }

    public func removeRecord(id: String) {
        activeTasks[id]?.cancel()
        activeTasks.removeValue(forKey: id)
        records.removeAll { $0.id == id }
        saveHistory()
    }

    public func clearCompleted() {
        records.removeAll { $0.state == .completed }
        saveHistory()
    }

    private func updateProgress(id: String, received: Int64, total: Int64) {
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        records[idx].receivedBytes = received
        if total > 0 { records[idx].totalBytes = total }
        records[idx].updatedAt = Date()
    }

    private func markCompleted(id: String, localPath: String) {
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        records[idx].state = .completed
        if records[idx].totalBytes > 0 {
            records[idx].receivedBytes = records[idx].totalBytes
        }
        records[idx].localPath = localPath
        records[idx].errorMessage = nil
        records[idx].updatedAt = Date()
        saveHistory()
    }

    private func markFailed(id: String, error: String) {
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        records[idx].state = .failed
        records[idx].errorMessage = error
        records[idx].updatedAt = Date()
        saveHistory()
    }

    private func markCancelled(id: String) {
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        if records[idx].state == .downloading {
            records[idx].state = .cancelled
            records[idx].errorMessage = "已暂停（支持断点续传）"
            records[idx].updatedAt = Date()
            saveHistory()
        }
    }

    private func upsert(_ record: DownloadRecord) {
        if let idx = records.firstIndex(where: { $0.id == record.id }) {
            records[idx] = record
        } else {
            records.insert(record, at: 0)
        }
        saveHistory()
    }

    private func loadHistory() {
        guard let data = try? Data(contentsOf: historyURL),
              var loaded = try? JSONDecoder().decode([DownloadRecord].self, from: data) else {
            return
        }
        // Any download that was in-flight when the app was killed becomes resumable.
        for i in loaded.indices where loaded[i].state == .downloading {
            loaded[i].state = .cancelled
            loaded[i].errorMessage = "上次下载未完成（可断点续传）"
        }
        records = loaded.sorted { $0.updatedAt > $1.updatedAt }
    }

    private func saveHistory() {
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: historyURL, options: .atomic)
        }
    }

    private static func streamDownload(
        url: URL,
        partURL: URL,
        finalURL: URL,
        existingOffset: Int64,
        expectedTotal: Int64,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> URL {
        let runner = ChunkedDownloadRunner(
            url: url,
            partURL: partURL,
            finalURL: finalURL,
            existingOffset: existingOffset,
            expectedTotal: expectedTotal,
            onProgress: onProgress
        )
        return try await withTaskCancellationHandler {
            try await runner.run()
        } onCancel: {
            runner.cancel()
        }
    }
}

private final class ChunkedDownloadRunner: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let url: URL
    private let partURL: URL
    private let finalURL: URL
    private var offset: Int64
    private var totalBytes: Int64
    private let onProgress: @Sendable (Int64, Int64) -> Void

    private var session: URLSession?
    private var dataTask: URLSessionDataTask?
    private var fileHandle: FileHandle?
    private var received: Int64 = 0
    private var lastEmit = Date.distantPast
    private var continuation: CheckedContinuation<URL, Error>?
    private var finished = false
    private let lock = NSLock()

    init(
        url: URL,
        partURL: URL,
        finalURL: URL,
        existingOffset: Int64,
        expectedTotal: Int64,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) {
        self.url = url
        self.partURL = partURL
        self.finalURL = finalURL
        self.offset = existingOffset
        self.totalBytes = expectedTotal
        self.received = existingOffset
        self.onProgress = onProgress
    }

    func run() async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            lock.lock()
            self.continuation = cont
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 60
            cfg.timeoutIntervalForResource = 3600
            let sess = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
            self.session = sess

            var req = URLRequest(url: url)
            if offset > 0 {
                req.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
            }
            let task = sess.dataTask(with: req)
            self.dataTask = task
            lock.unlock()
            task.resume()
        }
    }

    func cancel() {
        lock.lock()
        let task = dataTask
        lock.unlock()
        task?.cancel()
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            finish(with: .failure(RelayBoxError.invalidResponse))
            completionHandler(.cancel)
            return
        }

        if http.statusCode == 206 {
            if let cr = http.value(forHTTPHeaderField: "Content-Range"),
               let slash = cr.lastIndex(of: "/"),
               let parsed = Int64(cr[cr.index(after: slash)...]) {
                totalBytes = parsed
            }
        } else if http.statusCode == 200 {
            offset = 0
            received = 0
            try? FileManager.default.removeItem(at: partURL)
            if http.expectedContentLength > 0 {
                totalBytes = http.expectedContentLength
            }
        } else if http.statusCode == 416 && offset > 0 {
            // File already complete or offset invalid; wipe part file so next retry starts clean.
            try? FileManager.default.removeItem(at: partURL)
            finish(with: .failure(RelayBoxError.httpError(416, "断点已失效，请点重试")))
            completionHandler(.cancel)
            return
        } else {
            finish(with: .failure(RelayBoxError.httpError(http.statusCode, "HTTP \(http.statusCode)")))
            completionHandler(.cancel)
            return
        }

        do {
            if !FileManager.default.fileExists(atPath: partURL.path) {
                FileManager.default.createFile(atPath: partURL.path, contents: nil)
            }
            let fh = try FileHandle(forWritingTo: partURL)
            if offset > 0 {
                try fh.seekToEnd()
            }
            self.fileHandle = fh
            completionHandler(.allow)
        } catch {
            finish(with: .failure(error))
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let fh = fileHandle else { return }
        do {
            try fh.write(contentsOf: data)
            received += Int64(data.count)
            let now = Date()
            if now.timeIntervalSince(lastEmit) >= 0.1 {
                lastEmit = now
                onProgress(received, totalBytes)
            }
        } catch {
            dataTask.cancel()
            finish(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? fileHandle?.close()
        fileHandle = nil

        if let error = error as NSError? {
            if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled {
                finish(with: .failure(CancellationError()))
            } else {
                finish(with: .failure(error))
            }
            return
        }

        onProgress(received, totalBytes)
        do {
            try? FileManager.default.removeItem(at: finalURL)
            try FileManager.default.moveItem(at: partURL, to: finalURL)
            finish(with: .success(finalURL))
        } catch {
            finish(with: .failure(error))
        }
    }

    private func finish(with result: Result<URL, Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let cont = continuation
        continuation = nil
        let sess = session
        session = nil
        lock.unlock()

        sess?.invalidateAndCancel()
        cont?.resume(with: result)
    }
}
