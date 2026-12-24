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

enum DashboardStyle {
    static let ink = Color(red: 0.06, green: 0.14, blue: 0.18)
    static let mint = Color(red: 0.49, green: 0.89, blue: 0.76)
    static func background(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.075, green: 0.105, blue: 0.12) : Color(red: 0.96, green: 0.96, blue: 0.94)
    }
}

struct DashboardView: View {
    @ObservedObject var model: AppModel
    let settingsAction: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            if !model.floorOnly { navigation }
            if model.networkPermissionNeeded && !model.floorOnly { networkPermissionBanner }
            if model.floorOnly {
                PlanStage(room: model.currentRoom, focused: true) { model.floorOnly = false }
            } else {
                switch model.section ?? .home {
                case .home: HomeView(model: model, settingsAction: settingsAction)
                case .devices: DevicesView(model: model, settingsAction: settingsAction)
                case .receivers: ReceiversView(model: model)
                case .activity: ActivityView(model: model)
                }
            }
            if let message = model.message, !model.floorOnly {
                HStack {
                    Label(message, systemImage: "exclamationmark.circle").font(.callout)
                    Spacer()
                    Button("Dismiss") { model.message = nil }.buttonStyle(.plain)
                }.padding(14).background(Color.orange.opacity(0.1))
            }
        }
        .background(DashboardStyle.background(scheme))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var navigation: some View {
        HStack(spacing: 28) {
            HStack(spacing: 9) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 21, weight: .semibold)).foregroundStyle(scheme == .dark ? DashboardStyle.mint : DashboardStyle.ink)
                Text("ESPresense").font(.system(size: 18, weight: .bold, design: .rounded))
            }
            HStack(spacing: 4) {
                ForEach(DashboardSection.allCases) { section in
                    Button {
                        model.section = section
                    } label: {
                        Text(section.title).font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 16).padding(.vertical, 9)
                            .foregroundStyle(model.section == section ? (scheme == .dark ? DashboardStyle.ink : Color.white) : Color.secondary)
                            .background {
                                if model.section == section {
                                    Capsule().fill(scheme == .dark ? DashboardStyle.mint : DashboardStyle.ink)
                                }
                            }
                            .contentShape(Capsule())
                    }.buttonStyle(.plain).accessibilityAddTraits(model.section == section ? .isSelected : [])
                }
            }
            Spacer(minLength: 4)
            HStack(spacing: 7) {
                Circle().fill(model.connected ? Color.green : Color.orange).frame(width: 6, height: 6)
                Text(model.connected ? "Live" : "Offline").font(.caption.weight(.medium))
            }.help(model.status)
            Button(action: settingsAction) {
                Image(systemName: "slider.horizontal.3").font(.system(size: 15))
                    .frame(width: 34, height: 34).contentShape(Circle())
            }.buttonStyle(.plain).help("Connection settings (⌘,)").accessibilityLabel("Settings")
        }.padding(.horizontal, 30).padding(.vertical, 17)
    }

    private var networkPermissionBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "network.badge.shield.half.filled").foregroundStyle(.orange)
            Text("Allow local network access in System Settings → Privacy & Security → Local Network.")
                .font(.caption).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Open Settings") {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
                    NSWorkspace.shared.open(url)
                }
            }.controlSize(.small)
        }.padding(.horizontal, 30).padding(.vertical, 10).background(Color.orange.opacity(0.1))
    }
}

struct HomeView: View {
    @ObservedObject var model: AppModel
    let settingsAction: () -> Void

    var body: some View { content }

    var content: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("At home.").font(.system(size: 33, weight: .semibold, design: .rounded)).tracking(-1)
                    Text("A live view of your space.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                FollowPicker(model: model)
            }
            GeometryReader { geometry in
                HStack(alignment: .top, spacing: 28) {
                    PlanStage(room: model.currentRoom, focused: false) { model.floorOnly = true }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    ScrollView {
                        TrackingView(model: model, settingsAction: settingsAction, compact: geometry.size.height < 450)
                            .frame(height: max(geometry.size.height, geometry.size.height < 450 ? 360 : 450))
                    }.frame(width: 272)
                }
            }
            ReceiverRail(model: model)
            HStack(spacing: 6) {
                Image(systemName: "wave.3.right")
                Text("\(model.engine.devices.count) device\(model.engine.devices.count == 1 ? "" : "s")")
                Text("·").padding(.horizontal, 4)
                Text("\(model.engine.messages) detections")
                Spacer()
                Text(model.connected ? "Connected for \(model.uptime)" : model.status).lineLimit(1)
            }.font(.system(size: 11)).foregroundStyle(.secondary)
        }.padding(.horizontal, 30).padding(.top, 6).padding(.bottom, 20)
    }
}

struct PlanStage: View {
    let room: String?
    let focused: Bool
    let focusAction: () -> Void
    private var caption: String {
        guard let room else { return "Waiting for a room detection" }
        return FloorRoom.all.contains(where: { $0.id == room })
            ? "\(room.capitalized) highlighted" : "\(room.capitalized) · outside this floor plan"
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.09, green: 0.18, blue: 0.21), Color(red: 0.035, green: 0.105, blue: 0.135)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            PlanGrid().stroke(Color.white.opacity(0.025), lineWidth: 0.7)
            HouseView(room: room).padding(.horizontal, focused ? 70 : 28).padding(.vertical, focused ? 60 : 64)
            if !focused {
                VStack {
                    HStack {
                        HStack(spacing: 7) {
                            Image(systemName: "square.3.layers.3d")
                            Text("YOUR SPACE").tracking(2)
                        }.font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.white.opacity(0.5))
                        Spacer()
                        focusButton
                    }
                    Spacer()
                    HStack(spacing: 7) {
                        Circle().fill(room.map(RoomPalette.color) ?? Color.white.opacity(0.3)).frame(width: 6, height: 6)
                        Text(caption)
                            .font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.65))
                        Spacer()
                        Text("ROOM VIEW").tracking(1.5).font(.system(size: 9, weight: .medium)).foregroundStyle(Color.white.opacity(0.3))
                    }
                }.padding(22)
            } else {
                VStack { HStack { Spacer(); focusButton }; Spacer() }.padding(24)
            }
        }.clipShape(RoundedRectangle(cornerRadius: focused ? 0 : 22, style: .continuous))
    }

    private var focusButton: some View {
        Button(action: focusAction) {
            Image(systemName: focused ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.white.opacity(0.8))
                .frame(width: 30, height: 30).background(Color.white.opacity(0.07), in: Circle())
        }.buttonStyle(.plain).help(focused ? "Back to dashboard (F)" : "Focus on rooms (F)")
            .accessibilityLabel(focused ? "Exit room focus" : "Focus on rooms")
    }
}

private struct PlanGrid: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for x in stride(from: CGFloat(0), through: rect.width, by: 26) {
            path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: rect.height))
        }
        for y in stride(from: CGFloat(0), through: rect.height, by: 26) {
            path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: rect.width, y: y))
        }
        return path
    }
}

struct TrackingView: View {
    @ObservedObject var model: AppModel
    let settingsAction: () -> Void
    var compact = false
    @Environment(\.colorScheme) private var scheme
    private var tint: Color { model.currentRoom.map(RoomPalette.color) ?? (scheme == .dark ? DashboardStyle.mint : DashboardStyle.ink) }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            HStack(spacing: 8) {
                Text("PRESENCE").tracking(2).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Text(model.currentRoom == nil ? "No location" : "Estimated room")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            HStack(alignment: .center, spacing: 15) {
                ZStack {
                    Circle().stroke(tint.opacity(0.08), lineWidth: 1).frame(width: 64, height: 64)
                    Circle().stroke(tint.opacity(0.16), lineWidth: 1).frame(width: 52, height: 52)
                    Circle().fill(tint.opacity(0.1)).frame(width: 42, height: 42)
                    Image(systemName: model.currentRoom == nil ? "location.slash" : "location.fill")
                        .font(.system(size: 18, weight: .medium)).foregroundStyle(tint)
                }.accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(model.currentRoom?.capitalized ?? (model.connected ? "Away" : "Offline"))
                        .font(.system(size: 30, weight: .semibold, design: .rounded)).tracking(-1)
                        .minimumScaleFactor(0.65).lineLimit(1)
                    Text(model.selectedLabel).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if let device = model.selected {
                Label("Seen \(relativeAge(model.now - device.seen))", systemImage: "clock")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
            if model.readings.isEmpty {
                VStack(alignment: .leading, spacing: compact ? 10 : 14) {
                    Text(model.connected ? "Listening for your device" : "Your space is ready")
                        .font(.system(size: 16, weight: .medium))
                    Text(model.settings.trackedDevice.isEmpty ? "Choose a device to see its room and live signal." : "The map lights up when a receiver detects your device.")
                        .font(.callout).foregroundStyle(.secondary).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                    if !model.connected {
                        Button(action: settingsAction) {
                            HStack { Text("Connect to your home"); Image(systemName: "arrow.up.right") }
                                .font(.system(size: 12, weight: .semibold)).padding(.vertical, 11).padding(.horizontal, 14)
                                .foregroundStyle(scheme == .dark ? DashboardStyle.ink : Color.white)
                                .background(scheme == .dark ? DashboardStyle.mint : DashboardStyle.ink, in: Capsule())
                        }.buttonStyle(.plain)
                    }
                }.padding(.top, 2)
            } else {
                VStack(alignment: .leading, spacing: compact ? 10 : 14) {
                    HStack {
                        Text("Signal nearby").font(.system(size: 14, weight: .semibold))
                        Spacer()
                        Text("dBm").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    ForEach(Array(model.readings.prefix(4).enumerated()), id: \.element.0) { index, entry in
                        SignalRow(room: entry.0, reading: entry.1, strongest: index == 0)
                    }
                }
            }
            Spacer(minLength: 0)
            if let distance = model.readings.first?.1.distance {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(String(format: "%.1f", distance)).font(.system(size: compact ? 24 : 30, weight: .light, design: .rounded)).monospacedDigit()
                    Text("m").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Text("From strongest\nreceiver").font(.system(size: 10)).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                }
            }
            if !compact {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "menubar.rectangle").padding(.top, 1)
                    Text("Close the window. Your room stays in the menu bar.").fixedSize(horizontal: false, vertical: true)
                }.font(.system(size: 10)).foregroundStyle(.secondary).lineSpacing(3)
            }
        }.padding(.vertical, 8).frame(maxHeight: .infinity, alignment: .top)
    }
}

private struct SignalRow: View {
    let room: String
    let reading: Reading
    let strongest: Bool
    private var tint: Color { RoomPalette.color(room) }
    var body: some View {
        VStack(spacing: 7) {
            HStack(spacing: 6) {
                Circle().fill(tint).frame(width: 5, height: 5)
                Text(room.capitalized).font(.system(size: 12, weight: strongest ? .semibold : .regular))
                if strongest { Image(systemName: "crown.fill").font(.system(size: 8)).foregroundStyle(.secondary).help("Strongest recent signal") }
                Spacer()
                Sparkline(values: reading.history).stroke(tint.opacity(0.65), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .frame(width: 46, height: 15).accessibilityHidden(true)
                Text("\(Int(reading.rssi))").font(.system(size: 12, weight: .medium)).monospacedDigit().frame(width: 26, alignment: .trailing)
            }
            GeometryReader { geometry in
                Capsule().fill(Color.primary.opacity(0.06))
                    .overlay(alignment: .leading) {
                        Capsule().fill(tint.opacity(strongest ? 0.85 : 0.4))
                            .frame(width: geometry.size.width * min(1, max(0.03, (reading.rssi + 100) / 65)))
                    }
            }.frame(height: 3)
        }.accessibilityElement(children: .combine)
    }
}

private struct ReceiverRail: View {
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(spacing: 20) {
            Button { model.section = .receivers } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Receivers").font(.system(size: 13, weight: .semibold))
                    Text("\(model.receivers.filter { model.engine.active($0, now: model.now) }.count) of \(model.receivers.count) online")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }.buttonStyle(.plain).help("Show all receivers")
            Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 1, height: 30)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 24) {
                    ForEach(model.receivers) { receiver in
                        let status = model.engine.receiverLabel(receiver, now: model.now)
                        HStack(spacing: 9) {
                            Image(systemName: "sensor.tag.radiowaves.forward")
                                .font(.system(size: 17, weight: .light)).foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(receiver.id.capitalized).font(.system(size: 12, weight: .medium))
                                HStack(spacing: 4) {
                                    Circle().fill(status == "ONLINE" ? Color.green : status == "OFFLINE" ? Color.orange : Color.secondary).frame(width: 4, height: 4)
                                    Text(status == "NO DATA" ? "No data" : status.capitalized).font(.system(size: 10)).foregroundStyle(.secondary)
                                }
                            }
                        }.accessibilityElement(children: .combine)
                    }
                }.padding(.vertical, 4)
            }.frame(height: 46)
        }.padding(.horizontal, 20).padding(.vertical, 12)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 16))
    }
}

struct FollowPicker: View {
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "iphone").font(.system(size: 20, weight: .light))
            VStack(alignment: .leading, spacing: 2) {
                Text("FOLLOWING").font(.system(size: 8, weight: .semibold)).tracking(1.2).foregroundStyle(.secondary)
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
                    Text(model.selectedLabel).font(.system(size: 12, weight: .medium)).lineLimit(1)
                }
                .menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.horizontal, 16).padding(.vertical, 10).frame(width: 185)
            .background(Color.primary.opacity(0.045), in: Capsule())
            .help("Choose the device shown on the map and in the menu bar")
    }
}

struct PageHeading: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 30, weight: .semibold, design: .rounded)).tracking(-0.7)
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
        self.background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 18))
    }
}

func relativeAge(_ elapsed: TimeInterval) -> String {
    let seconds = max(0, Int(elapsed))
    return seconds < 2 ? "just now" : seconds < 60 ? "\(seconds)s ago" : "\(seconds / 60)m ago"
}
