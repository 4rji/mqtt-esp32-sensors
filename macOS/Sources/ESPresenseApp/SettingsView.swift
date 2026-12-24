import SwiftUI
import PresenceCore

struct SettingsView: View {
    @ObservedObject var model: AppModel
    let dismiss: () -> Void
    @ViewState<AppSettings> private var draft: AppSettings
    @ViewState<String> private var port: String
    @ViewState<String> private var allowlist: String
    @ViewState<String?> private var error: String?

    init(model: AppModel, dismiss: @escaping () -> Void) {
        self.model = model
        self.dismiss = dismiss
        _draft = ViewState(initialValue: model.settings)
        _port = ViewState(initialValue: String(model.settings.port))
        _allowlist = ViewState(initialValue: model.settings.presence.allowlist.joined(separator: "\n"))
    }

    var body: some View {
        VStack(spacing: 0) {
            TabView {
                connection.tabItem { Label("Connection", systemImage: "network") }
                tracking.tabItem { Label("Tracking", systemImage: "location") }
                advanced.tabItem { Label("Presence", systemImage: "slider.horizontal.3") }
            }.padding(16)
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                if let error { Label(error, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.orange) }
                HStack {
                    HStack(spacing: 6) {
                        Circle().fill(model.connected ? Color.green : .secondary).frame(width: 6, height: 6)
                        Text(model.status).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Cancel", action: dismiss).keyboardShortcut(.cancelAction)
                    Button("Save & Connect", action: save).buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction).accessibilityIdentifier("save-connect")
                }
            }.padding(20)
        }.frame(width: 590, height: 520)
    }

    private var connection: some View {
        Form {
            Section {
                TextField("Server", text: $draft.host, prompt: Text("raspberrypi.local")).accessibilityIdentifier("mqtt-host")
                TextField("Port", text: $port).accessibilityIdentifier("mqtt-port")
                TextField("Username", text: $draft.username).accessibilityIdentifier("mqtt-username")
                SecureField("Password", text: $draft.password).accessibilityIdentifier("mqtt-password")
            } header: {
                Text("MQTT broker")
            } footer: {
                Text("Use the dashboard account for your broker. Your password is saved locally by this app, without Keychain.")
            }
            Section {
                Toggle("Use TLS", isOn: $draft.useTLS)
                Toggle("Connect automatically when the app opens", isOn: $draft.autoConnect)
            }
        }.formStyle(.grouped)
    }

    private var tracking: some View {
        Form {
            Section {
                TextField("Device identifier", text: $draft.trackedDevice, prompt: Text("phone:iphone")).accessibilityIdentifier("tracked-device")
                if !model.engine.devices.isEmpty {
                    Picker("Detected devices", selection: $draft.trackedDevice) {
                        Text("Choose a device").tag("")
                        if !draft.trackedDevice.isEmpty && model.engine.devices[draft.trackedDevice] == nil {
                            Text(DisplaySafety.identifier(draft.trackedDevice)).tag(draft.trackedDevice)
                        }
                        ForEach(model.engine.devices.values.sorted { $0.label < $1.label }) { device in
                            Text(device.label).tag(device.id)
                        }
                    }
                }
                TextField("Friendly name", text: Binding(
                    get: { draft.presence.aliases[draft.trackedDevice] ?? "" },
                    set: {
                        if !$0.isEmpty { draft.presence.aliases[draft.trackedDevice] = $0 }
                        else { draft.presence.aliases.removeValue(forKey: draft.trackedDevice) }
                    }
                )).disabled(draft.trackedDevice.isEmpty)
            } header: { Text("Selected device") }
            footer: { Text("Its estimated room appears on the map and in the menu bar, even after you close the window.") }
            Section {
                TextEditor(text: $allowlist).font(.callout).frame(height: 80)
            } header: { Text("Allowed device identifiers") }
            footer: { Text("One per line. * and ? match multiple identifiers. Leave empty to show every device.") }
        }.formStyle(.grouped)
    }

    private var advanced: some View {
        Form {
            Section {
                TextField("Signal smoothing", value: $draft.presence.alpha, format: .number)
                TextField("Measurement lifetime (seconds)", value: $draft.presence.staleSeconds, format: .number)
                TextField("Receiver timeout (seconds)", value: $draft.presence.nodeTimeout, format: .number)
            } header: { Text("Signal measurements") }
            footer: { Text("Smoothing ranges from 0.01 to 1. A lower value reduces short signal fluctuations.") }
            Section {
                TextField("Signal advantage (dB)", value: $draft.presence.hysteresisDB, format: .number)
                TextField("Hold before switching (seconds)", value: $draft.presence.holdSeconds, format: .number)
            } header: { Text("Room changes") }
            footer: { Text("A new receiver must remain stronger for the hold period before the estimated room changes.") }
        }.formStyle(.grouped)
    }

    private func save() {
        draft.host = draft.host.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.port = Int(port) ?? 0
        draft.trackedDevice = draft.trackedDevice.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.presence.allowlist = allowlist.split(whereSeparator: \.isNewline).map {
            String($0).trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        error = model.save(draft)
        if error == nil { dismiss() }
    }
}
