import SwiftUI
import PresenceCore

// Explicit property wrapper avoids depending on newer SDK macro plugins.
typealias ViewState<Value> = SwiftUI.State<Value>

enum DashboardSection: String, CaseIterable, Identifiable {
    case home, devices, receivers, activity
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .home: return "house"
        case .devices: return "iphone.radiowaves.left.and.right"
        case .receivers: return "antenna.radiowaves.left.and.right"
        case .activity: return "clock.arrow.circlepath"
        }
    }
}

struct SidebarView: View {
    @ObservedObject var model: AppModel
    let settingsAction: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            List(selection: $model.section) {
                Section("Your space") {
                    ForEach(DashboardSection.allCases) { section in
                        Label(section.title, systemImage: section.symbol).tag(section)
                            .padding(.vertical, 3)
                    }
                }
                if !model.settings.trackedDevice.isEmpty {
                    Section("Following") {
                        VStack(alignment: .leading, spacing: 7) {
                            Label(model.selectedLabel, systemImage: "iphone")
                                .font(.callout.weight(.medium)).lineLimit(1)
                            Label(model.menuTitle, systemImage: "location")
                                .font(.caption).foregroundStyle(model.currentRoom == nil ? Color.secondary : RoomPalette.color(model.currentRoom ?? ""))
                        }.padding(.vertical, 6)
                    }
                }
            }.listStyle(.sidebar)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    Circle().fill(model.connected ? Color.green : Color.orange).frame(width: 6, height: 6)
                    Text(model.networkPermissionNeeded ? "Access needed" : model.status)
                        .font(.caption).lineLimit(1)
                }
                HStack {
                    Text("ESPresense").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(action: settingsAction) { Image(systemName: "gearshape") }
                        .buttonStyle(.borderless).help("Settings (⌘,)")
                }
            }.padding(16)
        }.frame(minWidth: 180, idealWidth: 205, maxWidth: 260)
    }
}

struct DashboardView: View {
    @ObservedObject var model: AppModel
    let settingsAction: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if model.networkPermissionNeeded { networkPermissionBanner }
            if model.floorOnly {
                HouseView(room: model.currentRoom).padding(42)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                switch model.section ?? .home {
                case .home: HomeView(model: model, settingsAction: settingsAction)
                case .devices: DevicesView(model: model, settingsAction: settingsAction)
                case .receivers: ReceiversView(model: model)
                case .activity: ActivityView(model: model)
                }
            }
            if let message = model.message {
                Divider()
                HStack {
                    Label(message, systemImage: "exclamationmark.circle").font(.callout)
                    Spacer()
                    Button("Dismiss") { model.message = nil }
                }.padding(12).background(.bar)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var networkPermissionBanner: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "network.badge.shield.half.filled").foregroundStyle(.orange).font(.title2)
            VStack(alignment: .leading, spacing: 3) {
                Text("Allow local network access").font(.callout.weight(.semibold))
                Text("Enable ESPresense Dashboard in System Settings → Privacy & Security → Local Network.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Open Settings") {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
                    NSWorkspace.shared.open(url)
                }
            }
        }.padding(14).background(Color.orange.opacity(0.08))
    }
}

struct HomeView: View {
    @ObservedObject var model: AppModel
    let settingsAction: () -> Void

    var body: some View {
        ScrollView { content }
    }

    var content: some View {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .top) {
                    PageHeading(title: "Home", subtitle: model.currentRoom.map { "\(model.selectedLabel) is in the \($0)." }
                                ?? "Room presence, at a glance.")
                    Spacer()
                    FollowPicker(model: model).frame(maxWidth: 230)
                }
                HStack(alignment: .top, spacing: 18) {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Label("Floor plan", systemImage: "square.split.2x2").font(.headline)
                            Spacer()
                            Button { model.floorOnly = true } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                                .buttonStyle(.borderless).foregroundStyle(.secondary).help("Focus on rooms (F)")
                        }
                        HouseView(room: model.currentRoom).frame(minHeight: 330, idealHeight: 370, maxHeight: 420)
                        HStack(spacing: 6) {
                            Circle().fill(model.currentRoom.map(RoomPalette.color) ?? Color.secondary.opacity(0.35)).frame(width: 7, height: 7)
                            Text(model.currentRoom.map { "\($0.capitalized) · estimated room" } ?? "Waiting for a fresh room detection")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                        }
                    }.padding(20).nativeCard().frame(minWidth: 320, maxWidth: .infinity)
                    TrackingView(model: model, settingsAction: settingsAction).frame(width: 232)
                }
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Receivers").font(.headline)
                        Spacer()
                        Button("Show All") { model.section = .receivers }.buttonStyle(.link)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 12)], spacing: 12) {
                        ForEach(model.receivers) { receiver in
                            ReceiverTile(receiver: receiver, model: model, compact: true)
                        }
                    }
                }
                HStack(spacing: 18) {
                    Label("\(model.engine.devices.count) devices", systemImage: "sensor")
                    Label("\(model.engine.messages) detections received", systemImage: "wave.3.right")
                    Spacer()
                    Text("Updates automatically")
                }.font(.caption).foregroundStyle(.secondary)
            }.padding(26)
    }
}

struct TrackingView: View {
    @ObservedObject var model: AppModel
    let settingsAction: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Image(systemName: "iphone").font(.title2).foregroundStyle(.tint)
                    .frame(width: 42, height: 48).background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.selectedLabel).font(.headline).lineLimit(2)
                    Text("Following device").font(.caption).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(model.currentRoom?.capitalized ?? (model.connected ? "Not located" : "Offline"))
                    .font(.system(size: 27, weight: .semibold, design: .rounded))
                    .foregroundStyle(model.currentRoom.map(RoomPalette.color) ?? Color.primary)
                if let device = model.selected {
                    Text("Last seen \(relativeAge(model.now - device.seen))").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(model.settings.trackedDevice.isEmpty ? "Select a device to get started." : "Waiting for fresh detections.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            if model.readings.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "wave.3.right").font(.title2).foregroundStyle(.tertiary)
                    Text("Signals will appear here when a receiver detects this device.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if !model.connected { Button("Connection Settings…", action: settingsAction).controlSize(.small) }
                }.padding(.vertical, 6)
            } else {
                Text("Signal by room").font(.subheadline.weight(.medium))
                ForEach(Array(model.readings.prefix(5).enumerated()), id: \.element.0) { index, entry in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(entry.0.capitalized).font(.callout)
                            Spacer()
                            Text("\(Int(entry.1.rssi)) dBm").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Sparkline(values: entry.1.history)
                            .stroke(index == 0 ? RoomPalette.color(entry.0) : Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                            .frame(height: 25)
                    }
                }
                if let distance = model.readings.first?.1.distance {
                    Divider()
                    LabeledContent("Estimated distance", value: String(format: "%.1f m", distance)).font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            Label("Your room stays in the menu bar when you close this window.", systemImage: "menubar.rectangle")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(18).nativeCard()
    }
}

struct FollowPicker: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Menu {
            if model.engine.devices.isEmpty { Text("No devices detected yet") }
            ForEach(model.engine.devices.values.sorted { $0.label < $1.label }) { device in
                Button { model.select(device.id) } label: {
                    if device.id == model.settings.trackedDevice { Label(device.label, systemImage: "checkmark") }
                    else { Text(device.label) }
                }
            }
            Divider()
            Button("Browse Devices…") { model.section = .devices; model.floorOnly = false }
        } label: {
            Label(model.selectedLabel, systemImage: "iphone").lineLimit(1)
        }.menuStyle(.borderedButton).help("Choose the device shown on the map and in the menu bar")
    }
}

struct PageHeading: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 28, weight: .bold))
            Text(subtitle).font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct EmptyState: View {
    let symbol: String
    let title: String
    let detail: String
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 36, weight: .light)).foregroundStyle(.tertiary)
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 300)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(30)
    }
}

extension View {
    func nativeCard() -> some View {
        self.background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.055), lineWidth: 1))
            .shadow(color: .black.opacity(0.025), radius: 8, y: 2)
    }
}

func relativeAge(_ elapsed: TimeInterval) -> String {
    let seconds = max(0, Int(elapsed))
    return seconds < 2 ? "just now" : seconds < 60 ? "\(seconds)s ago" : "\(seconds / 60)m ago"
}
