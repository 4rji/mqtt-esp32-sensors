import Foundation

public struct AppSettings: Codable, Equatable {
    public var host = ""
    public var port = 1883
    public var username = "dashboard"
    public var password = ""
    public var useTLS = false
    public var autoConnect = true
    public var trackedDevice = ""
    public var presence = PresenceOptions()
    public init() {}

    public var validationError: String? {
        if host.isEmpty || host.utf8.count > 253 || host.range(of: "^[a-zA-Z0-9.:%_-]+$", options: .regularExpression) == nil {
            return "Enter a broker hostname or IP address without a URL prefix."
        }
        if !(1...65535).contains(port) { return "Enter a port from 1 to 65535." }
        if username.isEmpty || username.utf8.count > 256 || username.contains("\0") { return "Enter a valid MQTT username." }
        if password.isEmpty || password.utf8.count > 1024 || password.contains("\0") { return "Enter the MQTT password." }
        if trackedDevice.utf8.count > 192 || trackedDevice.contains(where: { $0.isNewline || $0 == "\0" }) {
            return "The tracked device identifier is invalid."
        }
        let p = presence
        if !p.alpha.isFinite || !(0.01...1).contains(p.alpha) || !p.staleSeconds.isFinite || !(2...600).contains(p.staleSeconds)
            || !p.nodeTimeout.isFinite || !(10...3600).contains(p.nodeTimeout) || !p.hysteresisDB.isFinite
            || !(0...40).contains(p.hysteresisDB) || !p.holdSeconds.isFinite || !(0...120).contains(p.holdSeconds) {
            return "Check the presence timing and signal settings."
        }
        if p.allowlist.count > 256 || p.allowlist.contains(where: { $0.utf8.count > 256 }) || p.aliases.count > 256 {
            return "The device filters or aliases exceed the supported limits."
        }
        return nil
    }
}

/// Credentials are stored in this app's private local data, never in Keychain.
/// The directory is mode 0700 and the JSON file is mode 0600.
public struct SettingsStore {
    public let directory: URL
    public var file: URL { directory.appendingPathComponent("settings.json") }
    public init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ESPresense Dashboard", isDirectory: true)
    }
    public func load() throws -> AppSettings {
        guard FileManager.default.fileExists(atPath: file.path) else { return AppSettings() }
        let data = try Data(contentsOf: file)
        guard data.count <= 131072 else { throw MQTTError.invalidSettings }
        return try JSONDecoder().decode(AppSettings.self, from: data)
    }
    public func save(_ settings: AppSettings) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let data = try JSONEncoder().encode(settings)
        // Atomic writes are inside the owner-only directory, including temporary files.
        try data.write(to: file, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #if os(iOS)
        // This foreground-only client does not need credentials while the phone is locked.
        try manager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
        var privateDirectory = directory
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try privateDirectory.setResourceValues(resourceValues)
        #endif
    }
}
