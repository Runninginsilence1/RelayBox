import SwiftUI
import UIKit
import RelayBoxKit

@main
struct RelayBoxiOSApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var client = RelayBoxClient(deviceName: UIDevice.current.name)

    var body: some Scene {
        WindowGroup {
            iOSContentView(client: client)
                .onAppear {
                    client.start()
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        client.refreshConnection()
                    }
                }
                .onOpenURL { url in
                    if let profile = ServerProfile.parsePairingURI(url.absoluteString) {
                        client.addOrUpdateProfile(profile)
                    }
                }
        }
    }
}
