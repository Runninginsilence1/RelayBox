import AppKit
import SwiftUI
import UniformTypeIdentifiers
import RelayBoxKit

struct MacPopoverView: View {
    @Bindable var client: RelayBoxClient
    let onClose: () -> Void

    @State private var inputText = ""
    @State private var showServerSheet = false
    @State private var showDownloadsSheet = false
    @State private var isDropTargeted = false
    @State private var toastText: String?

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if client.profiles.isEmpty {
                emptySetupView
            } else {
                feedView
                Divider()
                composerBar
            }
        }
        .frame(width: 420, height: 580)
        .overlay(alignment: .top) {
            if let toastText {
                Text(toastText)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThickMaterial, in: Capsule())
                    .padding(.top, 52)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                    .background(Color.accentColor.opacity(0.12))
                    .overlay(
                        Label("松开以上传到 RelayBox", systemImage: "arrow.up.doc.fill")
                            .font(.headline)
                    )
                    .padding(6)
            }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
        .sheet(isPresented: $showServerSheet) {
            MacServerManagerView(client: client)
        }
        .sheet(isPresented: $showDownloadsSheet) {
            MacDownloadsSheet(client: client)
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(client.isConnected ? Color.green : Color.orange)
                .frame(width: 8, height: 8)

            Menu {
                ForEach(client.profiles) { profile in
                    Button {
                        client.selectServer(profile)
                    } label: {
                        HStack {
                            Text(profile.name)
                            if profile.id == client.activeServer?.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                if !client.profiles.isEmpty { Divider() }
                Button("管理 / 添加服务端...") {
                    showServerSheet = true
                }
                Button("重新检测局域网") {
                    client.refreshConnection()
                }
            } label: {
                HStack(spacing: 4) {
                    Text(client.activeServer?.name ?? "未连接服务端")
                        .font(.headline)
                    Image(systemName: "chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .menuStyle(.borderlessButton)

            Spacer()

            Button {
                pasteAndSendFromClipboard()
            } label: {
                Label("粘贴发送", systemImage: "doc.on.clipboard")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .help("直接发送剪贴板里的截图、文件或文字")

            Button {
                showDownloadsSheet = true
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "arrow.down.circle")
                    if client.downloads.activeCount > 0 {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                            .offset(x: 2, y: -2)
                    }
                }
            }
            .buttonStyle(.plain)
            .help("下载管理")

            Button {
                showServerSheet = true
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.plain)
            .help("服务器设置")

            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("退出 RelayBox")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var emptySetupView: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "tray.and.arrow.up.fill")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text("还没有配置 RelayBox 服务端")
                .font(.headline)
            Text("添加公司或家里的服务端后，按 Option + Space 随时呼出互传。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button("添加服务端") {
                showServerSheet = true
            }
            .buttonStyle(.borderedProminent)
            Spacer()
        }
    }

    private var feedView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if client.hasMore {
                        HStack {
                            Spacer()
                            Button("加载更早消息") {
                                Task { await client.loadOlderMessages() }
                            }
                            .font(.caption)
                            .buttonStyle(.borderless)
                            Spacer()
                        }
                    }

                    ForEach(client.messages) { msg in
                        MacMessageCard(
                            msg: msg,
                            client: client,
                            onToast: showToast
                        )
                        .id(msg.id)
                    }
                }
                .padding(12)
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
            HStack(alignment: .bottom, spacing: 8) {
                Button {
                    pickAndUploadFile()
                } label: {
                    Image(systemName: "paperclip")
                }
                .buttonStyle(.bordered)
                .help("选择文件上传")

                TextField("输入文字回车发送，或拖入文件 / 点上方「粘贴发送」...", text: $inputText, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                    .onSubmit {
                        sendCurrentText()
                    }

                Button("发送") {
                    sendCurrentText()
                }
                .buttonStyle(.borderedProminent)
                .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !client.isConnected)
            }

            if let status = client.uploadStatus {
                HStack(spacing: 8) {
                    Text(status.label)
                        .font(.caption2)
                        .lineLimit(1)
                    if let frac = status.fraction {
                        ProgressView(value: frac, total: 1.0)
                            .progressViewStyle(.linear)
                            .frame(width: 90)
                        Text("\(Int(frac * 100))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                }
            }
            HStack {
                Text("快捷键 ⌥Space 呼出 · 支持拖放文件")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                if let status = client.statusMessage {
                    Text(status).font(.caption2).foregroundStyle(.orange).lineLimit(1)
                }
            }
        }
        .padding(10)
    }

    private func sendCurrentText() {
        let txt = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !txt.isEmpty else { return }
        inputText = ""
        Task { await client.sendText(txt) }
    }

    private func pasteAndSendFromClipboard() {
        let pb = NSPasteboard.general
        // 1. File URLs in clipboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            for url in urls {
                uploadLocalURL(url)
            }
            return
        }
        // 2. Image in clipboard (screenshots!)
        if let img = NSImage(pasteboard: pb),
           let tiff = img.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            let name = "screenshot-\(Int(Date().timeIntervalSince1970)).png"
            Task {
                await client.uploadFile(data: png, fileName: name, mimeType: "image/png")
                showToast("已发送剪贴板截图")
            }
            return
        }
        // 3. Plain text
        if let str = pb.string(forType: .string), !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Task {
                await client.sendText(str)
                showToast("已发送剪贴板文字")
            }
            return
        }
        showToast("剪贴板为空")
    }

    private func pickAndUploadFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK {
            for url in panel.urls {
                uploadLocalURL(url)
            }
        }
    }

    private func uploadLocalURL(_ url: URL) {
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let name = url.lastPathComponent
        Task {
            await client.uploadFile(url: url, fileName: name, mimeType: mime)
            showToast("已上传 \(name)")
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                        DispatchQueue.main.async { uploadLocalURL(url) }
                    } else if let url = item as? URL {
                        DispatchQueue.main.async { uploadLocalURL(url) }
                    }
                }
            }
        }
        return handled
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

struct MacMessageCard: View {
    let msg: RelayMessage
    let client: RelayBoxClient
    let onToast: (String) -> Void
    @AppStorage("relaybox.mac.askSaveLocation") private var askSaveLocation = false
    @AppStorage("relaybox.collapseLongText") private var collapseLongText = true
    @State private var isTextExpanded = false

    private var isLongText: Bool {
        msg.text.count > 160 || msg.text.split(separator: "\n", omittingEmptySubsequences: false).count > 4
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(msg.deviceName)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                    .foregroundStyle(Color.accentColor)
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
                            .frame(maxHeight: 220)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    case .failure:
                        Label("图片加载失败", systemImage: "photo")
                            .foregroundStyle(.secondary)
                    default:
                        ProgressView().frame(height: 80)
                    }
                }
            } else if msg.type == .file {
                HStack(spacing: 10) {
                    Image(systemName: msg.isVideo ? "video.fill" : "doc.fill")
                        .font(.title2)
                        .foregroundStyle(msg.isVideo ? Color.purple : Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(msg.fileName ?? (msg.isVideo ? "视频" : "文件"))
                            .font(.subheadline.weight(.medium))
                            .lineLimit(2)
                        Text(msg.formattedSize)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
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
                            isTextExpanded.toggle()
                        }
                        .font(.caption.weight(.medium))
                        .buttonStyle(.borderless)
                    }
                }
            }

            if let server = client.activeServer,
               let dl = client.downloads.record(for: msg.id, serverID: server.id) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        switch dl.state {
                        case .downloading:
                            Text("下载中 · \(dl.formattedProgress)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("暂停") { client.downloads.cancel(id: dl.id) }
                                .font(.caption2)
                                .buttonStyle(.borderless)
                        case .completed:
                            Label("已下载", systemImage: "checkmark.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(.green)
                            Spacer()
                            if let path = dl.localPath, FileManager.default.fileExists(atPath: path) {
                                Button("在 Finder 显示") {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                                }
                                .font(.caption2)
                                .buttonStyle(.borderless)
                            }
                        case .failed, .cancelled:
                            Text(dl.errorMessage ?? "下载中断")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                            Spacer()
                            Button("继续下载") { saveFile(server: server, resumeOnly: true) }
                                .font(.caption2.weight(.semibold))
                                .buttonStyle(.borderless)
                        }
                    }
                    if dl.state == .downloading {
                        ProgressView(value: dl.progress, total: 1.0)
                            .progressViewStyle(.linear)
                    }
                }
                .padding(6)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            }

            HStack(spacing: 6) {
                if !msg.text.isEmpty {
                    Button("复制") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(msg.text, forType: .string)
                        onToast("已复制文字")
                    }
                }
                if msg.type == .image, let server = client.activeServer {
                    Button("复制原图") {
                        Task {
                            if let data = try? await client.api.downloadOriginal(profile: server, id: msg.id),
                               let img = NSImage(data: data) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.writeObjects([img])
                                onToast("已复制原图")
                            }
                        }
                    }
                }
                if (msg.type == .image || msg.type == .file), let server = client.activeServer {
                    Button("保存") {
                        saveFile(server: server)
                    }
                }
                Spacer()
                Button {
                    Task { await client.togglePin(msg) }
                } label: {
                    Image(systemName: msg.pinned ? "star.fill" : "star")
                        .foregroundStyle(msg.pinned ? .orange : .secondary)
                }
                Button(role: .destructive) {
                    Task { await client.deleteMessage(msg) }
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(msg.pinned ? Color.orange.opacity(0.6) : Color.primary.opacity(0.08), lineWidth: 1)
                )
        )
    }

    private func saveFile(server: ServerProfile, resumeOnly: Bool = false) {
        if resumeOnly {
            let existingDest = client.downloads.record(for: msg.id, serverID: server.id)?.localPath.map { URL(fileURLWithPath: $0) }
            client.downloads.startDownload(server: server, message: msg, target: .file, customDestination: existingDest) { url in
                onToast("已下载到 \(url.lastPathComponent)")
            }
            return
        }
        if askSaveLocation {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = msg.fileName ?? "relaybox-file"
            if panel.runModal() == .OK, let dest = panel.url {
                client.downloads.startDownload(server: server, message: msg, target: .file, customDestination: dest) { url in
                    onToast("已保存到 \(url.lastPathComponent)")
                }
            }
            return
        }

        let dest = Self.uniqueDownloadsURL(for: msg.fileName ?? "relaybox-\(msg.id)")
        client.downloads.startDownload(server: server, message: msg, target: .file, customDestination: dest) { url in
            onToast("已保存到 下载/\(url.lastPathComponent)")
        }
    }

    private static func uniqueDownloadsURL(for rawName: String) -> URL {
        let downloadsDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        let safeName = rawName.replacingOccurrences(of: "/", with: "_")
        var candidate = downloadsDir.appendingPathComponent(safeName)
        if !FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        let base = candidate.deletingPathExtension().lastPathComponent
        let ext = candidate.pathExtension
        var index = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
            candidate = downloadsDir.appendingPathComponent(name)
            index += 1
        }
        return candidate
    }
}

struct MacDownloadsSheet: View {
    @Bindable var client: RelayBoxClient
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("下载管理").font(.headline)
                Spacer()
                if client.downloads.records.contains(where: { $0.state == .completed }) {
                    Button("清空已完成") { client.downloads.clearCompleted() }
                }
                Button("完成") { dismiss() }
            }

            if client.downloads.records.isEmpty {
                Spacer()
                Text("暂无下载记录").foregroundStyle(.secondary).frame(maxWidth: .infinity)
                Spacer()
            } else {
                List {
                    ForEach(client.downloads.records) { rec in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(rec.fileName).font(.subheadline.weight(.medium)).lineLimit(1)
                                Spacer()
                                if rec.state == .downloading {
                                    Button("暂停") { client.downloads.cancel(id: rec.id) }.controlSize(.small)
                                } else if rec.state == .completed, let path = rec.localPath {
                                    Button("Finder 显示") {
                                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                                    }.controlSize(.small)
                                } else if let srv = client.profiles.first(where: { $0.id == rec.serverID }) {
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
                                        client.downloads.startDownload(server: srv, message: stub, target: .file)
                                    }.controlSize(.small)
                                }
                                Button(role: .destructive) {
                                    client.downloads.removeRecord(id: rec.id)
                                } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless)
                            }
                            if rec.state == .downloading {
                                ProgressView(value: rec.progress, total: 1.0)
                                Text(rec.formattedProgress).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            } else if rec.state == .completed {
                                Text("已完成").font(.caption2).foregroundStyle(.green)
                            } else {
                                Text(rec.errorMessage ?? "已中断").font(.caption2).foregroundStyle(.orange)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 460, height: 380)
    }
}

struct MacServerManagerView: View {
    @Bindable var client: RelayBoxClient
    @Environment(\.dismiss) private var dismiss

    @State private var pairURI = ""
    @State private var name = "Office"
    @State private var host = "127.0.0.1"
    @State private var port = "9527"
    @State private var token = ""
    @State private var errorMsg: String?
    @State private var sharingProfile: ServerProfile?
    @AppStorage("relaybox.mac.askSaveLocation") private var askSaveLocation = false
    @AppStorage("relaybox.collapseLongText") private var collapseLongText = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("服务端管理（公司 / 家里）").font(.headline)
                Spacer()
                Button("完成") { dismiss() }
            }

            if !client.profiles.isEmpty {
                List {
                    ForEach(client.profiles) { p in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(p.name).font(.subheadline.weight(.medium))
                                Text("\(p.host):\(p.port)").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if client.activeServer?.id == p.id {
                                Text("当前").font(.caption2).foregroundStyle(.green)
                            } else {
                                Button("切换") { client.selectServer(p) }
                                    .controlSize(.small)
                            }
                            Button {
                                sharingProfile = p
                            } label: {
                                Image(systemName: "qrcode")
                            }
                            .buttonStyle(.borderless)
                            .help("显示配对二维码")
                            Button(role: .destructive) {
                                client.removeProfile(id: p.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                .frame(height: 120)
            }

            GroupBox("快速粘贴配对链接 (relaybox://pair?...)") {
                HStack {
                    TextField("relaybox://pair?...", text: $pairURI)
                    Button("解析并添加") {
                        if let parsed = ServerProfile.parsePairingURI(pairURI) {
                            client.addOrUpdateProfile(parsed)
                            pairURI = ""
                            errorMsg = nil
                        } else {
                            errorMsg = "无效的配对链接"
                        }
                    }
                }
                .padding(4)
            }

            GroupBox("或手动添加") {
                VStack(spacing: 8) {
                    HStack {
                        TextField("名称（如 Office / Home）", text: $name)
                        TextField("IP / 主机", text: $host)
                        TextField("端口", text: $port).frame(width: 70)
                    }
                    HStack {
                        SecureField("Access Token", text: $token)
                        Button("测试并添加") {
                            Task { await manualAdd() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(4)
            }

            GroupBox("下载与显示设置") {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("每次保存时询问保存位置（关闭则直接保存到「下载」目录）", isOn: $askSaveLocation)
                    Toggle("折叠长文字（超过 4 行默认收起）", isOn: $collapseLongText)
                }
                .padding(4)
            }

            if let errorMsg {
                Text(errorMsg).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(16)
        .frame(width: 460)
        .sheet(item: $sharingProfile) { p in
            VStack(spacing: 14) {
                Text("分享配置：\(p.name)").font(.headline)
                Text("\(p.host):\(p.port)").font(.caption).foregroundStyle(.secondary)
                QRCodeView(content: p.pairingURI, size: 210)
                HStack(spacing: 10) {
                    Button("复制配对链接") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(p.pairingURI, forType: .string)
                    }
                    .buttonStyle(.borderedProminent)
                    Button("关闭") { sharingProfile = nil }
                }
            }
            .padding(20)
            .frame(width: 320)
        }
    }

    private func manualAdd() async {
        guard let portInt = Int(port), !host.isEmpty, !token.isEmpty else {
            errorMsg = "请填写完整的主机、端口和 Token"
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
            token = ""
            errorMsg = nil
        } catch {
            errorMsg = "连接失败：\(error.localizedDescription)"
        }
    }
}
