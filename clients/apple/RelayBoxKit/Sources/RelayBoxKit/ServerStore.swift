import Foundation

/// Persists saved servers (e.g. Home & Office) in an App Group UserDefaults so both
/// the main iOS app and Share Extension (as well as macOS app) share the same profiles.
public final class ServerStore {
    public static let appGroupID = "group.com.relaybox.app"
    private static let profilesKey = "relaybox.server_profiles"
    private static let preferredIDKey = "relaybox.preferred_server_id"

    private let defaults: UserDefaults

    public init(suiteName: String? = ServerStore.appGroupID) {
        if let suiteName, let shared = UserDefaults(suiteName: suiteName) {
            self.defaults = shared
        } else {
            self.defaults = .standard
        }
    }

    public func loadProfiles() -> [ServerProfile] {
        guard let data = defaults.data(forKey: Self.profilesKey),
              let profiles = try? JSONDecoder().decode([ServerProfile].self, from: data) else {
            return []
        }
        return profiles
    }

    public func saveProfiles(_ profiles: [ServerProfile]) {
        if let data = try? JSONEncoder().encode(profiles) {
            defaults.set(data, forKey: Self.profilesKey)
        }
    }

    public func upsert(_ profile: ServerProfile) -> [ServerProfile] {
        var list = loadProfiles()
        if let idx = list.firstIndex(where: { $0.id == profile.id }) {
            list[idx] = profile
        } else {
            list.append(profile)
        }
        saveProfiles(list)
        return list
    }

    public func remove(id: String) -> [ServerProfile] {
        var list = loadProfiles()
        list.removeAll { $0.id == id }
        saveProfiles(list)
        return list
    }

    public var preferredServerID: String? {
        get { defaults.string(forKey: Self.preferredIDKey) }
        set { defaults.set(newValue, forKey: Self.preferredIDKey) }
    }
}
