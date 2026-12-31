import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import RelayBoxKit

struct iOSContentView: View {
    @Bindable var client: RelayBoxClient

    @State private var inputText = ""
    @State private var showServerSheet = false
    @State private var showDownloadsSheet = false
    @State private var showScanner = false
    @State private var showFileImporter = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var shareFileURL: URL?
    @State private var toastText: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if client.profiles.isEmpty {
                    emptyView
                } else {
                    feedView
                    Divider()
                    composerBar
                }
            }
            .navigationTitle(client.activeServer?.name ?? "RelayBox")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        ForEach(client.profiles) { profile in
                            Button {
                                client.selectServer(profile)
                            } label: {
                                Label(profile.name, systemImage: profile.id == client.activeServer?.id ? "checkmark.circle.fill" : "circle")
                            }
                        }
                        if !client.profiles.isEmpty { Divider() }
                        Button("自动检测局域网", systemImage: "arrow.clockwise") {
                            client.refreshConnection()
                        }
                        Button("管理服务端", systemImage: "server.rack") {
                            showServerSheet = true
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(client.isConnected ? Color.green : Color.orange)
                                .frame(width: 9, height: 9)
                            Text(client.activeServer?.name ?? "选择")
                                .font(.subheadline.weight(.medium))
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        Button {
                            showDownloadsSheet = true
                        } label: {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: "arrow.down.circle")
                                if client.downloads.activeCount > 0 {
                                    Circle()
                                        .fill(Color.accentColor)
                                        .frame(width: 8, height: 8)
                                        .offset(x: 2, y: -2)
                                }
                            }
                        }
                        Button {
                            pasteAndSendClipboard()
                        } label: {
                            Image(systemName: "doc.on.clipboard")
                        }
                        Button {
                            showScanner = true
                        } label: {
                            Image(systemName: "qrcode.viewfinder")
                        }
                    }
                }
            }
        }
        .overlay(alignment: .top) {
            if let toastText {
                Text(toastText)
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThickMaterial, in: Capsule())
                    .padding(.top, 60)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .sheet(isPresented: $showScanner) {
            NavigationStack {
                QRScannerView { raw in
                    showScanner = false
                    if let profile = ServerProfile.parsePairingURI(raw) {
                        client.addOrUpdateProfile(profile)
                        showToast("已配对：\(profile.name)")
                    } else {
                        showToast("无法识别的配对二维码")
                    }
                }
                .ignoresSafeArea()
                .navigationTitle("扫描配对二维码")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showScanner = false }
                    }
                }
            }
        }
        .sheet(isPresented: $showServerSheet) {
            iOSServerManagerView(client: client, onOpenScanner: {
                showServerSheet = false
                showScanner = true
            })
        }
        .sheet(isPresented: $showDownloadsSheet) {
            iOSDownloadsSheet(client: client, onShareFile: { url in
                showDownloadsSheet = false
                shareFileURL = url
            }, onToast: showToast)
        }
        .sheet(item: $shareFileURL) { url in
            ActivityShareSheet(items: [url])
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result, !urls.isEmpty {
                Task { await uploadPickedFiles(urls) }
            }
        }
        .onChange(of: selectedPhotoItems) { _, items in
            guard !items.isEmpty else { return }
            selectedPhotoItems = []
            Task { await uploadPickedPhotos(items) }
        }
    }

    private var emptyView: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "qrcode.viewfinder")
                .font(.system(size: 52))
                .foregroundStyle(.tint)
            Text("扫码连接你的 RelayBox 服务端")
                .font(.title3.weight(.semibold))
            Text("家里和公司各扫一次，以后打开 App 会自动切到当前局域网的服务端。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            HStack(spacing: 12) {
                Button("扫码配对") { showScanner = true }
                    .buttonStyle(.borderedProminent)
                Button("手动添加") { showServerSheet = true }
                    .buttonStyle(.bordered)
            }
            Spacer()
        }
    }

    private var feedView: some View {
        ScrollViewReader { proxy in
            List {
                if client.hasMore {
                    HStack {
                        Spacer()
                        Button("加载更早消息") {
                            Task { await client.loadOlderMessages() }
                        }
                        .font(.footnote)
                        Spacer()
                    }
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }

                ForEach(client.messages) { msg in
                    iOSMessageCard(
                        msg: msg,
                        client: client,
                        onToast: showToast,
                        onShareFile: { url in shareFileURL = url }
                    )
                    .id(msg.id)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14))
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            Task { await client.deleteMessage(msg) }
                        } label: {
                            Label("删除", systemImage: "trash")
                        }

                        Button {
                            Task { await client.togglePin(msg) }
                        } label: {
                            Label(msg.pinned ? "取消收藏" : "收藏", systemImage: msg.pinned ? "star.slash" : "star.fill")
                        }
                        .tint(.orange)
                    }
                    .contextMenu {
                        if !msg.text.isEmpty {
                            Button {
                                UIPasteboard.general.string = msg.text
                                showToast("已复制文字")
                            } label: {
                                Label("复制文字", systemImage: "doc.on.doc")
                            }
                        }
                        Button {
                            Task { await client.togglePin(msg) }
                        } label: {
                            Label(msg.pinned ? "取消收藏" : "收藏（豁免清理）", systemImage: msg.pinned ? "star.slash" : "star")
                        }
                        Button(role: .destructive) {
                            Task { await client.deleteMessage(msg) }
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .refreshable {
                await client.autoConnect()
            }
            .onChange(of: client.messages.last?.id) { _, lastID in
                if let lastID {
                    withAnimation { proxy.scrollTo(lastID, anchor: .bottom) }
                }
            }
        }
    }

    private var composerBar: some View {
        VStack(spacing: 6) {
            if let status = client.uploadStatus {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(status.totalCount > 1 ? "(\(status.currentIndex)/\(status.totalCount)) \(status.label)" : status.label)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        Spacer()
                        if let frac = status.fraction {
                            Text("\(Int(frac * 100))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let frac = status.fraction {
                        ProgressView(value: frac, total: 1.0)
                            .progressViewStyle(.linear)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
            }
            HStack(alignment: .bottom, spacing: 8) {
                PhotosPicker(
                    selection: $selectedPhotoItems,
                    maxSelectionCount: 20,
                    matching: .any(of: [.images, .videos])
                ) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.title3)
                        .padding(6)
                }

                Button {
                    showFileImporter = true
                } label: {
                    Image(systemName: "paperclip")
                        .font(.title3)
                        .padding(6)
                }

                TextField("发文字，或点右上角发剪贴板...", text: $inputText, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...5)

                Button {
                    let txt = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !txt.isEmpty else { return }
                    inputText = ""
                    Task { await client.sendText(txt) }
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
                .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !client.isConnected)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func pasteAndSendClipboard() {
        let pb = UIPasteboard.general
        if let image = pb.image, let png = image.pngData() {
            Task {
                await client.uploadFile(data: png, fileName: "clipboard-\(Int(Date().timeIntervalSince1970)).png", mimeType: "image/png")
                showToast("已发送剪贴板图片")
            }
            return
        }
        if let text = pb.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Task {
                await client.sendText(text)
                showToast("已发送剪贴板文字")
            }
            return
        }
        showToast("剪贴板为空")
    }

    private func uploadPickedPhotos(_ items: [PhotosPickerItem]) async {
        let total = items.count
        var sentCount = 0
        defer { client.setUploadStatus(nil) }

        for (index, item) in items.enumerated() {
            let step = index + 1
            client.setUploadStatus(UploadStatus(
                label: "正在从相册导出媒体...",
                currentIndex: step,
                totalCount: total,
                fraction: nil
            ))

            if let picked = try? await item.loadTransferable(type: PickedMediaFile.self) {
                defer { try? FileManager.default.removeItem(at: picked.url) }
                let ext = picked.url.pathExtension.isEmpty ? (picked.isVideo ? "mov" : "jpg") : picked.url.pathExtension
                let mime = UTType(filenameExtension: ext)?.preferredMIMEType ?? (picked.isVideo ? "video/mp4" : "image/jpeg")
                let prefix = picked.isVideo ? "video" : "photo"
                let name = "\(prefix)-\(Int(Date().timeIntervalSince1970))-\(step).\(ext)"
                await client.uploadFile(
                    url: picked.url,
                    fileName: name,
                    mimeType: mime,
                    currentIndex: step,
                    totalCount: total,
                    clearWhenDone: false
                )
                sentCount += 1
            } else if let data = try? await item.loadTransferable(type: Data.self) {
                let isPNG = data.starts(with: [0x89, 0x50, 0x4E, 0x47])
                let ext = isPNG ? "png" : "jpg"
                let mime = isPNG ? "image/png" : "image/jpeg"
                let name = "photo-\(Int(Date().timeIntervalSince1970))-\(step).\(ext)"
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("rb-raw-\(UUID().uuidString).\(ext)")
                try? data.write(to: tmp)
                defer { try? FileManager.default.removeItem(at: tmp) }
                await client.uploadFile(
                    url: tmp,
                    fileName: name,
                    mimeType: mime,
                    currentIndex: step,
                    totalCount: total,
                    clearWhenDone: false
                )
                sentCount += 1
            }
        }
        if sentCount > 0 {
            showToast(sentCount == 1 ? "已发送完成" : "已发送 \(sentCount) 项媒体")
        }
    }

    private func uploadPickedFiles(_ urls: [URL]) async {
        let total = urls.count
        var sentCount = 0
        defer { client.setUploadStatus(nil) }

        for (index, url) in urls.enumerated() {
            let step = index + 1
            let name = url.lastPathComponent
            client.setUploadStatus(UploadStatus(
                label: "正在准备 \(name)...",
                currentIndex: step,
                totalCount: total,
                fraction: nil
            ))

            let scoped = url.startAccessingSecurityScopedResource()
            let ext = url.pathExtension
            let mime = UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
            let tmpCopy = FileManager.default.temporaryDirectory.appendingPathComponent("pick-\(UUID().uuidString)-\(name)")
            let copied = (try? FileManager.default.copyItem(at: url, to: tmpCopy)) != nil
            if scoped { url.stopAccessingSecurityScopedResource() }
            guard copied else { continue }

            defer { try? FileManager.default.removeItem(at: tmpCopy) }
            await client.uploadFile(
                url: tmpCopy,
                fileName: name,
                mimeType: mime,
                currentIndex: step,
                totalCount: total,
                clearWhenDone: false
            )
            sentCount += 1
        }
        if sentCount > 0 {
            showToast(sentCount == 1 ? "文件上传完成" : "已上传 \(sentCount) 个文件")
        }
    }

    private func showToast(_ text: String) {
        withAnimation { toastText = text }
        Task {
            try? await Task.sleep(for: .seconds(1.8))
            await MainActor.run {
                if toastText == text {
                    withAnimation { toastText = nil }
                }
            }
        }
    }
}

struct iOSMessageCard: View {
    let msg: RelayMessage
    let client: RelayBoxClient
    let onToast: (String) -> Void
    let onShareFile: (URL) -> Void

    @AppStorage("relaybox.collapseLongText") private var collapseLongText = true
    @State private var isTextExpanded = false

    private var isLongText: Bool {
        msg.text.count > 160 || msg.text.split(separator: "\n", omittingEmptySubsequences: false).count > 4
    }

    private var currentDownload: DownloadRecord? {
        guard let server = client.activeServer else { return nil }
        return client.downloads.record(for: msg.id, serverID: server.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(msg.deviceName)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                    .foregroundStyle(Color.accentColor)
                if msg.pinned {
                    Image(systemName: "star.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
                Spacer()
                Text(msg.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if msg.type == .image, let server = client.activeServer {
                let url = msg.hasThumb ? client.api.thumbURL(profile: server, id: msg.id) : client.api.fileURL(profile: server, id: msg.id)
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 280)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    case .failure:
                        Label("图片加载失败", systemImage: "photo")
                            .foregroundStyle(.secondary)
                    default:
                        ProgressView().frame(height: 100)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    handlePrimaryFileTap(server: server)
                }
            } else if msg.type == .file, let server = client.activeServer {
                Button {
                    handlePrimaryFileTap(server: server)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: msg.isVideo ? "video.fill" : "doc.fill")
                            .font(.title2)
                            .foregroundStyle(msg.isVideo ? Color.purple : Color.accentColor)
                            .frame(width: 32)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(msg.fileName ?? (msg.isVideo ? "视频" : "文件"))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text(msg.formattedSize)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        fileTrailingIcon
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }

            if !msg.text.isEmpty {
                let shouldCollapse = collapseLongText && isLongText && !isTextExpanded
                VStack(alignment: .leading, spacing: 4) {
                    Text(msg.text)
                        .font(.body)
                        .lineLimit(shouldCollapse ? 4 : nil)
                        .textSelection(.enabled)
                    if collapseLongText && isLongText {
                        Button(isTextExpanded ? "收起" : "展开全文") {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                isTextExpanded.toggle()
                            }
                        }
                        .font(.caption.weight(.medium))
                        .buttonStyle(.borderless)
                    }
                }
            }

            if let server = client.activeServer, let dl = currentDownload {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        switch dl.state {
                        case .downloading:
                            ProgressView().controlSize(.mini)
                            Text("下载中 · \(dl.formattedProgress)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("暂停") { client.downloads.cancel(id: dl.id) }
                                .font(.caption2.weight(.medium))
                                .buttonStyle(.borderless)
                        case .completed:
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .font(.caption)
                            Text("已下载 (\(ByteCountFormatter.string(fromByteCount: dl.totalBytes > 0 ? dl.totalBytes : dl.receivedBytes, countStyle: .file)))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if let path = dl.localPath, FileManager.default.fileExists(atPath: path) {
                                Button("打开 / 分享") { onShareFile(URL(fileURLWithPath: path)) }
                                    .font(.caption2.weight(.medium))
                                    .buttonStyle(.borderless)
                            }
                        case .failed, .cancelled:
                            Image(systemName: "exclamationmark.circle.fill")
                                .foregroundStyle(.orange)
                                .font(.caption)
                            Text(dl.errorMessage ?? "下载中断")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                            Spacer()
                            Button("继续下载") {
                                startDownload(server: server, target: dl.target)
                            }
                            .font(.caption2.weight(.semibold))
                            .buttonStyle(.borderless)
                        }
                    }
                    if dl.state == .downloading {
                        ProgressView(value: dl.progress, total: 1.0)
                            .progressViewStyle(.linear)
                    }
                }
                .padding(8)
                .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
            }

            // Primary uncluttered actions only (pin & delete moved to native left-swipe)
            if hasPrimaryActions {
                HStack(spacing: 10) {
                    if !msg.text.isEmpty {
                        Button {
                            UIPasteboard.general.string = msg.text
                            onToast("已复制文字")
                        } label: {
                            Label("复制文字", systemImage: "doc.on.doc")
                        }
                    }
                    if msg.type == .image, let server = client.activeServer {
                        Button {
                            client.downloads.startDownload(server: server, message: msg, target: .file) { url in
                                if let data = try? Data(contentsOf: url), let img = UIImage(data: data) {
                                    UIPasteboard.general.image = img
                                    onToast("已复制原图")
                                }
                            }
                        } label: {
                            Label("复制原图", systemImage: "photo.on.rectangle")
                        }
                        Button {
                            startDownload(server: server, target: .photoLibrary)
                        } label: {
                            Label("存相册", systemImage: "square.and.arrow.down")
                        }
                    }
                    if msg.isVideo, let server = client.activeServer {
                        Button {
                            startDownload(server: server, target: .photoLibrary)
                        } label: {
                            Label("存相册", systemImage: "square.and.arrow.down")
                        }
                    }
                    Spacer(minLength: 0)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(.secondarySystemBackground))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(msg.pinned ? Color.orange.opacity(0.6) : Color.clear, lineWidth: 1.5)
                )
        )
    }

    private var hasPrimaryActions: Bool {
        !msg.text.isEmpty || msg.type == .image || msg.isVideo
    }

    @ViewBuilder
    private var fileTrailingIcon: some View {
        switch currentDownload?.state {
        case .downloading:
            ProgressView().controlSize(.small)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.green)
        case .failed, .cancelled:
            Image(systemName: "arrow.clockwise.circle.fill")
                .font(.title3)
                .foregroundStyle(.orange)
        case nil:
            Image(systemName: "arrow.down.circle.fill")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
        }
    }

    private func handlePrimaryFileTap(server: ServerProfile) {
        if let dl = currentDownload {
            if dl.state == .downloading {
                return
            }
            if dl.state == .completed, let path = dl.localPath, FileManager.default.fileExists(atPath: path) {
                onShareFile(URL(fileURLWithPath: path))
                return
            }
        }
        startDownload(server: server, target: .share)
    }

    private func startDownload(server: ServerProfile, target: DownloadTarget) {
        client.downloads.startDownload(server: server, message: msg, target: target) { url in
            switch target {
            case .photoLibrary:
                if msg.type == .image, let data = try? Data(contentsOf: url), let img = UIImage(data: data) {
                    UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
                    onToast("已保存到相册")
                } else if msg.isVideo && UIVideoAtPathIsCompatibleWithSavedPhotosAlbum(url.path) {
                    UISaveVideoAtPathToSavedPhotosAlbum(url.path, nil, nil, nil)
                    onToast("已保存视频到相册")
                } else {
                    onShareFile(url)
                }
            case .share, .file:
                onShareFile(url)
            }
        }
    }
}

struct iOSDownloadsSheet: View {
    @Bindable var client: RelayBoxClient
    let onShareFile: (URL) -> Void
    let onToast: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if client.downloads.records.isEmpty {
                    ContentUnavailableView("暂无下载记录", systemImage: "arrow.down.circle", description: Text("下载的文件和视频进度与历史会保存在这里，中断后支持断点续传。"))
                } else {
                    List {
                        ForEach(client.downloads.records) { rec in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(rec.fileName)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    Spacer()
                                    Text(rec.updatedAt.formatted(date: .omitted, time: .shortened))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }

                                switch rec.state {
                                case .downloading:
                                    ProgressView(value: rec.progress, total: 1.0)
                                    HStack {
                                        Text(rec.formattedProgress)
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Button("暂停") { client.downloads.cancel(id: rec.id) }
                                            .font(.caption)
                                    }
                                case .completed:
                                    HStack {
                                        Label("已完成 · \(ByteCountFormatter.string(fromByteCount: rec.totalBytes > 0 ? rec.totalBytes : rec.receivedBytes, countStyle: .file))", systemImage: "checkmark.circle.fill")
                                            .font(.caption)
                                            .foregroundStyle(.green)
                                        Spacer()
                                        if let path = rec.localPath, FileManager.default.fileExists(atPath: path) {
                                            Button("打开/分享") { onShareFile(URL(fileURLWithPath: path)) }
                                                .font(.caption)
                                        }
                                    }
                                case .failed, .cancelled:
                                    HStack {
                                        Label(rec.errorMessage ?? "已中断", systemImage: "exclamationmark.triangle.fill")
                                            .font(.caption)
                                            .foregroundStyle(.orange)
                                            .lineLimit(1)
                                        Spacer()
                                        if let srv = client.profiles.first(where: { $0.id == rec.serverID }) {
                                            Button("继续下载") {
                                                let stub = RelayMessage(
                                                    id: rec.messageID,
                                                    type: rec.isImage ? .image : .file,
                                                    text: "",
                                                    fileName: rec.fileName,
                                                    fileSize: rec.totalBytes,
                                                    mimeType: rec.mimeType,
                                                    width: nil,
                                                    height: nil,
                                                    hasThumb: false,
                                                    deviceName: "",
                                                    pinned: false,
                                                    createdAt: rec.updatedAt
                                                )
                                                client.downloads.startDownload(server: srv, message: stub, target: rec.target) { url in
                                                    onToast("下载完成：\(rec.fileName)")
                                                    if rec.target == .share { onShareFile(url) }
                                                }
                                            }
                                            .font(.caption.weight(.semibold))
                                        }
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .onDelete { idxSet in
                            for idx in idxSet {
                                client.downloads.removeRecord(id: client.downloads.records[idx].id)
                            }
                        }
                    }
                }
            }
            .navigationTitle("下载管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if client.downloads.records.contains(where: { $0.state == .completed }) {
                        Button("清空已完成") { client.downloads.clearCompleted() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

struct iOSServerManagerView: View {
    @Bindable var client: RelayBoxClient
    let onOpenScanner: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var name = "Office"
    @State private var host = ""
    @State private var port = "9527"
    @State private var token = ""
    @State private var errorMsg: String?
    @State private var sharingProfile: ServerProfile?
    @AppStorage("relaybox.collapseLongText") private var collapseLongText = true

    var body: some View {
        NavigationStack {
            Form {
                Section("已保存的服务端") {
                    if client.profiles.isEmpty {
                        Text("暂无服务端").foregroundStyle(.secondary)
                    } else {
                        ForEach(client.profiles) { p in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(p.name).font(.headline)
                                    Text("\(p.host):\(p.port)").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if client.activeServer?.id == p.id {
                                    Text("当前").font(.caption).foregroundStyle(.green)
                                }
                                Button {
                                    sharingProfile = p
                                } label: {
                                    Image(systemName: "qrcode")
                                        .font(.title3)
                                }
                                .buttonStyle(.borderless)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                client.selectServer(p)
                                dismiss()
                            }
                        }
                        .onDelete { idxSet in
                            for idx in idxSet {
                                client.removeProfile(id: client.profiles[idx].id)
                            }
                        }
                    }
                }

                Section {
                    Button {
                        onOpenScanner()
                    } label: {
                        Label("扫描配对二维码添加", systemImage: "qrcode.viewfinder")
                    }
                }

                Section("显示设置") {
                    Toggle("折叠长文字（超过 4 行默认收起）", isOn: $collapseLongText)
                }

                Section("手动添加") {
                    TextField("名称（如 Office / Home）", text: $name)
                    TextField("局域网 IP（如 192.168.1.50）", text: $host)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                    TextField("端口", text: $port)
                        .keyboardType(.numberPad)
                    SecureField("Access Token", text: $token)
                    Button("测试并添加") {
                        Task { await addManual() }
                    }
                    if let errorMsg {
                        Text(errorMsg).font(.caption).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("服务端管理")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(item: $sharingProfile) { p in
                NavigationStack {
                    VStack(spacing: 16) {
                        Spacer()
                        Text(p.name).font(.title3.weight(.semibold))
                        Text("\(p.host):\(p.port)").font(.footnote).foregroundStyle(.secondary)
                        QRCodeView(content: p.pairingURI, size: 230)
                            .shadow(radius: 4)
                        Text("用另一台手机的 RelayBox 扫码即可直接配对")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button {
                            UIPasteboard.general.string = p.pairingURI
                        } label: {
                            Label("复制配对链接（给电脑 / CLI）", systemImage: "doc.on.doc")
                        }
                        .buttonStyle(.borderedProminent)
                        Spacer()
                    }
                    .padding()
                    .navigationTitle("分享服务端配置")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { sharingProfile = nil }
                        }
                    }
                }
            }
        }
    }

    private func addManual() async {
        guard let portInt = Int(port), !host.isEmpty, !token.isEmpty else {
            errorMsg = "请填写完整信息"
            return
        }
        do {
            let ping = try await client.api.ping(host: host, port: portInt)
            let profile = ServerProfile(
                id: ping.serverID,
                name: name.isEmpty ? ping.name : name,
                host: host,
                port: portInt,
                token: token.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            client.addOrUpdateProfile(profile)
            dismiss()
        } catch {
            errorMsg = "连接失败：\(error.localizedDescription)"
        }
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

struct PickedMediaFile: Transferable {
    let url: URL
    let isVideo: Bool

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("rb-vid-\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: dest)
            return Self(url: dest, isVideo: true)
        }
        FileRepresentation(importedContentType: .image) { received in
            let ext = received.file.pathExtension.isEmpty ? "jpg" : received.file.pathExtension
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("rb-img-\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: dest)
            return Self(url: dest, isVideo: false)
        }
    }
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
