import SwiftUI
import UIKit
import UniformTypeIdentifiers
import RelayBoxKit

/// System Share Extension: lets the user send text, URLs, photos, or files directly
/// from Photos, Safari, WeChat, etc. to whichever RelayBox server (Home/Office) is reachable on the LAN.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()

        let rootView = ShareExtensionView(
            extensionContext: extensionContext,
            onDismiss: { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil)
            }
        )
        let host = UIHostingController(rootView: rootView)
        addChild(host)
        view.addSubview(host.view)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        host.didMove(toParent: self)
    }
}

struct ShareExtensionView: View {
    let extensionContext: NSExtensionContext?
    let onDismiss: () -> Void

    @State private var statusText = "正在检测当前局域网 RelayBox 服务端..."
    @State private var isDone = false
    @State private var isError = false

    private let api = RelayBoxAPI()
    private let store = ServerStore()

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            if isDone {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 48))
                    .foregroundStyle(.green)
            } else if isError {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 48))
                    .foregroundStyle(.orange)
            } else {
                ProgressView()
                    .scaleEffect(1.4)
            }

            Text(statusText)
                .font(.headline)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            if isError || isDone {
                Button("关闭") { onDismiss() }
                    .buttonStyle(.borderedProminent)
            }
            Spacer()
        }
        .task {
            await performShare()
        }
    }

    private func performShare() async {
        let profiles = store.loadProfiles()
        guard !profiles.isEmpty else {
            isError = true
            statusText = "请先打开 RelayBox 主应用扫码配置服务端"
            return
        }
        guard let server = await api.findReachableServer(from: profiles) else {
            isError = true
            statusText = "当前局域网未检测到可用的 RelayBox 服务端"
            return
        }

        statusText = "正在发送到「\(server.name)」..."
        let deviceName = UIDevice.current.name
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        var sentCount = 0

        for item in items {
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
                    if await uploadProvider(provider, server: server, typeID: UTType.movie.identifier, fallbackExt: "mov", fallbackMime: "video/quicktime", deviceName: deviceName) {
                        sentCount += 1
                        continue
                    }
                }
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    if await uploadProvider(provider, server: server, typeID: UTType.image.identifier, fallbackExt: "png", fallbackMime: "image/png", deviceName: deviceName) {
                        sentCount += 1
                        continue
                    }
                }
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    if await uploadProvider(provider, server: server, typeID: UTType.fileURL.identifier, fallbackExt: "bin", fallbackMime: "application/octet-stream", deviceName: deviceName) {
                        sentCount += 1
                        continue
                    }
                }
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL {
                        _ = try? await api.sendText(profile: server, text: url.absoluteString, deviceName: deviceName)
                        sentCount += 1
                        continue
                    }
                }
                if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                        _ = try? await api.sendText(profile: server, text: text, deviceName: deviceName)
                        sentCount += 1
                    }
                }
            }
        }

        if sentCount > 0 {
            isDone = true
            statusText = "已发送 \(sentCount) 项到「\(server.name)」"
            try? await Task.sleep(for: .milliseconds(900))
            onDismiss()
        } else {
            isError = true
            statusText = "未能读取分享的内容"
        }
    }

    private func uploadProvider(_ provider: NSItemProvider, server: ServerProfile, typeID: String, fallbackExt: String, fallbackMime: String, deviceName: String) async -> Bool {
        guard let item = try? await provider.loadItem(forTypeIdentifier: typeID) else { return false }
        if let url = item as? URL {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? fallbackMime
            let name = url.lastPathComponent.isEmpty ? "shared-\(Int(Date().timeIntervalSince1970)).\(fallbackExt)" : url.lastPathComponent
            return (try? await api.uploadFileURL(profile: server, fileURL: url, fileName: name, mimeType: mime, deviceName: deviceName)) != nil
        }
        if let image = item as? UIImage, let png = image.pngData() {
            let name = "shared-\(Int(Date().timeIntervalSince1970)).png"
            return (try? await api.uploadFile(profile: server, fileData: png, fileName: name, mimeType: "image/png", deviceName: deviceName)) != nil
        }
        if let data = item as? Data {
            let name = "shared-\(Int(Date().timeIntervalSince1970)).\(fallbackExt)"
            return (try? await api.uploadFile(profile: server, fileData: data, fileName: name, mimeType: fallbackMime, deviceName: deviceName)) != nil
        }
        return false
    }
}
