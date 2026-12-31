import Foundation
import Network

public struct DiscoveredServer: Equatable, Sendable {
    public let serverID: String
    public let name: String
    public let host: String
    public let port: Int
}

/// Browses `_relaybox._tcp` on the local network using Network.framework (Bonjour)
/// so clients automatically recover if DHCP changes the server's LAN IP.
public final class BonjourDiscovery {
    private var browser: NWBrowser?
    private let queue = DispatchQueue(label: "com.relaybox.bonjour")
    private var activeConnections: [NWConnection] = []

    public init() {}

    public func start(onDiscover: @escaping @Sendable (DiscoveredServer) -> Void) {
        stop()
        let params = NWParameters()
        params.includePeerToPeer = true
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(type: "_relaybox._tcp", domain: "local.")
        let browser = NWBrowser(for: descriptor, using: params)

        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            for result in results {
                self.resolve(result: result, onDiscover: onDiscover)
            }
        }
        browser.start(queue: queue)
        self.browser = browser
    }

    public func stop() {
        browser?.cancel()
        browser = nil
        for conn in activeConnections {
            conn.cancel()
        }
        activeConnections.removeAll()
    }

    private func resolve(result: NWBrowser.Result, onDiscover: @escaping @Sendable (DiscoveredServer) -> Void) {
        var serverID = ""
        var name = ""
        if case let .bonjour(record) = result.metadata {
            serverID = record["id"] ?? ""
            name = record["name"] ?? ""
        }
        guard !serverID.isEmpty else { return }

        let conn = NWConnection(to: result.endpoint, using: .tcp)
        activeConnections.append(conn)
        conn.stateUpdateHandler = { [weak self, weak conn] state in
            guard let conn else { return }
            switch state {
            case .ready:
                if let remote = conn.currentPath?.remoteEndpoint,
                   case let .hostPort(host, port) = remote {
                    let hostStr = Self.cleanHost("\(host)")
                    let portInt = Int(port.rawValue)
                    if !hostStr.isEmpty && portInt > 0 {
                        onDiscover(DiscoveredServer(
                            serverID: serverID,
                            name: name.isEmpty ? hostStr : name,
                            host: hostStr,
                            port: portInt
                        ))
                    }
                }
                conn.cancel()
                self?.removeConnection(conn)
            case .failed, .cancelled:
                self?.removeConnection(conn)
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    private func removeConnection(_ target: NWConnection) {
        activeConnections.removeAll { $0 === target }
    }

    private static func cleanHost(_ raw: String) -> String {
        // Strip interface zone suffix like "%en0"
        if let pct = raw.firstIndex(of: "%") {
            return String(raw[..<pct])
        }
        return raw
    }
}
