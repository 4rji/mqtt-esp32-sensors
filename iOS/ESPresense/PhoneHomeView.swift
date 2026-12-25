import SwiftUI
import PresenceCore

// Explicit qualification avoids a State macro collision in some Command Line Tools SDKs.
typealias PhoneState<Value> = SwiftUI.State<Value>

enum PhoneStyle {
    static let ink = Color(red: 0.06, green: 0.15, blue: 0.17)
    static let mint = Color(red: 0.36, green: 0.76, blue: 0.65)
}

struct PhoneHomeView: View {
    @ObservedObject var session: PresenceSession
    @Environment(\.colorScheme) private var scheme
    @PhoneState private var settingsShown = false
    @PhoneState private var devicesShown = false
    @PhoneState private var mapShown = false
    private var background: Color {
        scheme == .dark ? Color(red: 0.06, green: 0.10, blue: 0.12) : Color(red: 0.96, green: 0.95, blue: 0.92)
    }
    private var roomTitle: String {
        if !session.connected { return "Your home." }
        if session.settings.trackedDevice.isEmpty { return "Who's home?" }
        return session.currentRoom?.capitalized ?? "Not detected"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                VStack(alignment: .leading, spacing: 6) {
                    Text(session.currentRoom == nil ? "ROOM PRESENCE" : "ESTIMATED ROOM")
                        .font(.caption.weight(.semibold)).tracking(2).foregroundStyle(.secondary)
                    Text(roomTitle).font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                }
                floorPlan
                if session.settings.validationError != nil {
                    Button { settingsShown = true } label: {
                        Label("Connect to your home", systemImage: "network")
                            .font(.headline).frame(maxWidth: .infinity).padding(10)
                    }.buttonStyle(.borderedProminent).tint(Color(red: 0.16, green: 0.43, blue: 0.37))
                } else {
                    deviceButton
                    if !session.connected { connectionNotice }
                }
                if !session.readings.isEmpty { signals }
                receivers
                Text("Live while this app is open. Room estimates update from your ESP32 receivers.")
                    .font(.footnote).foregroundStyle(.secondary).padding(.bottom, 12)
            }.padding(22).frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
        }
        .background(background.ignoresSafeArea())
        .tint(Color(red: 0.16, green: 0.50, blue: 0.42))
        .sheet(isPresented: $settingsShown) { PhoneSettingsView(session: session) }
        .sheet(isPresented: $devicesShown) { PhoneDevicesView(session: session) }
        #if os(iOS)
        .fullScreenCover(isPresented: $mapShown) { focusedMap }
        #else
        .sheet(isPresented: $mapShown) { focusedMap }
        #endif
        .alert("ESPresense", isPresented: Binding(get: { session.error != nil }, set: { if !$0 { session.error = nil } })) {
            Button("OK") { session.error = nil }
        } message: { Text(session.error ?? "") }
    }

    private var subtitle: String {
        if !session.connected { return "A little closer to what's happening at home." }
        if session.settings.trackedDevice.isEmpty { return "Choose a phone or beacon to follow." }
        return session.selectedLabel + " · " + session.lastSeen
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "house.fill").font(.title3).foregroundStyle(PhoneStyle.mint)
                .frame(width: 40, height: 40).background(PhoneStyle.ink, in: RoundedRectangle(cornerRadius: 14))
            Text("ESPresense").font(.headline)
            Spacer(minLength: 4)
            HStack(spacing: 5) {
                Circle().fill(session.connected ? PhoneStyle.mint : Color.orange).frame(width: 6, height: 6)
                Text(session.connected ? "Live" : "Offline").font(.caption.weight(.medium))
            }.accessibilityLabel(session.connected ? "MQTT connected" : session.status)
            Button { settingsShown = true } label: {
                Image(systemName: "slider.horizontal.3").font(.title3).frame(width: 44, height: 44)
            }.buttonStyle(.plain).accessibilityLabel("Connection settings")
        }
    }

    private var floorPlan: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("At a glance").font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.8))
                Spacer()
                Button { mapShown = true } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 44, height: 44)
                }.buttonStyle(.plain).foregroundStyle(.white).accessibilityLabel("Expand floor plan")
            }.padding(.leading, 18).padding(.trailing, 6)
            HouseView(room: session.currentRoom).aspectRatio(1.08, contentMode: .fit).padding(.horizontal, 6)
            if let room = session.currentRoom, !FloorRoom.all.contains(where: { $0.id == room }) {
                Text("\(room.capitalized) is not on this floor plan.")
                    .font(.caption).foregroundStyle(.white.opacity(0.8)).padding(16)
            }
        }.padding(.bottom, 10).background(PhoneStyle.ink.gradient, in: RoundedRectangle(cornerRadius: 28))
    }

    private var deviceButton: some View {
        Button { devicesShown = true } label: {
            HStack(spacing: 14) {
                Image(systemName: "iphone.radiowaves.left.and.right").font(.title2)
                    .frame(width: 44, height: 48)
                VStack(alignment: .leading, spacing: 4) {
                    Text("FOLLOWING").font(.caption2.weight(.semibold)).tracking(1.5).foregroundStyle(.secondary)
                    Text(session.selectedLabel).font(.headline).lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold))
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 22))
        }.buttonStyle(.plain).accessibilityHint("Choose a detected device to show on the map")
    }

    private var connectionNotice: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(session.status).font(.subheadline.weight(.semibold))
            if session.status == "Local network access blocked" {
                Text("Allow Local Network access for ESPresense in iPhone Settings, then reconnect.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("Away from home? Connect your VPN, then reconnect here.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button("Reconnect") { session.connect() }.buttonStyle(.bordered)
        }
    }

    private var signals: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Nearby rooms").font(.headline)
            ForEach(session.readings, id: \.room) { entry in
                HStack(spacing: 12) {
                    Circle().fill(RoomPalette.color(entry.room)).frame(width: 8, height: 8)
                    Text(entry.room.capitalized).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
                    Sparkline(values: entry.reading.history).stroke(RoomPalette.color(entry.room), lineWidth: 2)
                        .frame(width: 58, height: 20).accessibilityHidden(true)
                    Text("\(Int(entry.reading.rssi)) dBm").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }.accessibilityElement(children: .combine)
            }
        }
    }

    private var receivers: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Receivers").font(.headline)
                Spacer()
                Text("\(session.receivers.filter { session.engine.active($0, now: session.now) }.count) online")
                    .font(.caption).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 10) {
                ForEach(session.receivers) { receiver in
                    let label = session.engine.receiverLabel(receiver, now: session.now)
                    HStack(spacing: 8) {
                        Circle().fill(label == "ONLINE" ? PhoneStyle.mint : Color.orange).frame(width: 6, height: 6)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(receiver.id.capitalized).font(.subheadline)
                            Text(label.capitalized).font(.caption2).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 5).accessibilityElement(children: .combine)
                }
            }
        }
    }

    private var focusedMap: some View {
        VStack {
            HStack {
                Text(session.connected ? "Live floor plan" : "Offline").font(.subheadline).foregroundStyle(.white.opacity(0.8))
                Spacer()
                Button { mapShown = false } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }.buttonStyle(.plain).foregroundStyle(.white).accessibilityLabel("Close floor plan")
            }.padding(.horizontal, 20)
            Spacer(minLength: 0)
            HouseView(room: session.currentRoom).aspectRatio(1, contentMode: .fit)
            Spacer(minLength: 0)
        }.background(PhoneStyle.ink.ignoresSafeArea())
    }
}

struct PhoneDevicesView: View {
    @ObservedObject var session: PresenceSession
    @Environment(\.dismiss) private var dismiss
    @PhoneState private var search = ""
    private var devices: [Device] {
        session.devices.filter { search.isEmpty || $0.label.localizedCaseInsensitiveContains(search) || $0.id.localizedCaseInsensitiveContains(search) }
    }
    var body: some View {
        NavigationStack {
            List {
                if devices.isEmpty {
                    Text(session.connected ? "Waiting for matching detections. You can also enter a stable device ID in Settings."
                         : "Connect to your broker to discover devices.").foregroundStyle(.secondary)
                }
                ForEach(devices) { device in
                    Button {
                        session.select(device.id)
                        if session.error == nil { dismiss() }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(device.label).font(.headline).foregroundStyle(.primary)
                                Text(device.id).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer()
                            if device.id == session.settings.trackedDevice { Image(systemName: "checkmark") }
                        }.padding(.vertical, 6).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.navigationTitle("Follow a device")
                .searchable(text: $search, prompt: "Name or device ID")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
