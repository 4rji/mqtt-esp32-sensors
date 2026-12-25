import SwiftUI
import PresenceCore

struct PhoneSettingsView: View {
    @ObservedObject var session: PresenceSession
    @Environment(\.dismiss) private var dismiss
    @PhoneState private var draft: AppSettings
    @PhoneState private var port: String
    @PhoneState private var alias: String
    @PhoneState private var issue: String?

    init(session: PresenceSession) {
        self.session = session
        _draft = PhoneState(initialValue: session.settings)
        _port = PhoneState(initialValue: String(session.settings.port))
        _alias = PhoneState(initialValue: session.settings.presence.aliases[DisplaySafety.identifier(session.settings.trackedDevice)] ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Server IP or hostname", text: $draft.host).connectionInput()
                    TextField("Port", text: $port).portInput()
                    TextField("Username", text: $draft.username).connectionInput()
                    SecureField("Password", text: $draft.password).connectionInput()
                    Toggle("Use TLS", isOn: $draft.useTLS)
                        .onChange(of: draft.useTLS) { _, enabled in
                            if enabled && port == "1883" { port = "8883" }
                            else if !enabled && port == "8883" { port = "1883" }
                        }
                } header: { Text("Connection") }
                footer: {
                    Text("Use your dashboard MQTT account. On Wi-Fi or a VPN with a route home, enter the Pi's reachable IP and MQTT port. A remote broker needs TLS and must receive your ESP32 telemetry. TCP MQTT only; WebSocket URLs are not supported.")
                }
                Section {
                    TextField("Device ID (optional)", text: $draft.trackedDevice).connectionInput()
                        .onChange(of: draft.trackedDevice) { _, value in
                            alias = draft.presence.aliases[DisplaySafety.identifier(value)] ?? ""
                        }
                    TextField("Friendly name (optional)", text: $alias)
                } header: { Text("Follow a device") }
                footer: { Text("Choose a detected device from the home screen, or enter its stable ID here, such as phone:iphone. This app displays ESP32 detections; it does not enroll or turn the iPhone into a beacon.") }
                Section {
                    Toggle("Connect when opening the app", isOn: $draft.autoConnect)
                    if session.wantsConnection {
                        Button("Disconnect", role: .destructive) { session.disconnect(); dismiss() }
                    }
                } footer: {
                    Text("The connection pauses in the background and resumes when you return. Credentials stay in this app's protected local storage, outside Keychain and device backups.")
                }
                if let issue { Section { Text(issue).foregroundStyle(.red) } }
            }
            .navigationTitle("Connection")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save & connect", action: save).fontWeight(.semibold) }
            }
        }
    }

    private func save() {
        draft.host = draft.host.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.username = draft.username.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.port = Int(port) ?? 0
        draft.trackedDevice = DisplaySafety.identifier(draft.trackedDevice.trimmingCharacters(in: .whitespacesAndNewlines))
        let name = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        if !draft.trackedDevice.isEmpty {
            if name.isEmpty { draft.presence.aliases.removeValue(forKey: draft.trackedDevice) }
            else { draft.presence.aliases[draft.trackedDevice] = DisplaySafety.text(name, limit: 48) }
        }
        issue = session.save(draft)
        if issue == nil { dismiss() }
    }
}

private extension View {
    @ViewBuilder func connectionInput() -> some View {
        #if os(iOS)
        self.textInputAutocapitalization(.never).autocorrectionDisabled()
            .keyboardType(.asciiCapable)
        #else
        self
        #endif
    }
    @ViewBuilder func portInput() -> some View {
        #if os(iOS)
        self.keyboardType(.numberPad)
        #else
        self
        #endif
    }
}
