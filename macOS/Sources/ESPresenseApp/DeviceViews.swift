import SwiftUI
import PresenceCore

struct DevicesView: View {
    @ObservedObject var model: AppModel
    let settingsAction: () -> Void
    @ViewState<[KeyPathComparator<Device>]> private var sortOrder = [KeyPathComparator(\Device.seen, order: .reverse)]
    @ViewState<Bool> private var recentOnly = false

    private var rows: [Device] {
        model.devices.filter { !recentOnly || !model.engine.recent($0, now: model.now).isEmpty }.sorted(using: sortOrder)
    }
    private var selection: Binding<String?> {
        Binding(get: { model.settings.trackedDevice.isEmpty ? nil : model.settings.trackedDevice },
                set: { if let id = $0 { model.select(id) } })
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                PageHeading(title: "Devices", subtitle: "Select a device to follow it on the map and in the menu bar.")
                Spacer()
            }.padding(30)
            HStack(spacing: 16) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search devices", text: $model.search).textFieldStyle(.plain)
                    if !model.search.isEmpty {
                        Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(.plain).help("Clear search")
                    }
                }.padding(8).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.1)))
                    .frame(maxWidth: 320)
                Toggle("Recent only", isOn: $recentOnly).toggleStyle(.checkbox)
                Spacer()
                Text("\(rows.count) device\(rows.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
            }.padding(.horizontal, 30).padding(.bottom, 20)
            Table(rows, selection: selection, sortOrder: $sortOrder) {
                TableColumn("Device", value: \.label) { device in
                    HStack(spacing: 10) {
                        Image(systemName: device.id == model.settings.trackedDevice ? "location.circle.fill" : "iphone")
                            .foregroundStyle(device.id == model.settings.trackedDevice ? Color.accentColor : .secondary)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(device.label).fontWeight(.medium).lineLimit(1)
                            if !device.name.isEmpty { Text(device.id).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        }.padding(.vertical, 5)
                    }
                }.width(min: 160, ideal: 250)
                TableColumn("Room") { device in
                    if let room = device.room {
                        HStack(spacing: 6) {
                            Circle().fill(RoomPalette.color(room)).frame(width: 5, height: 5)
                            Text(room.capitalized)
                        }
                    } else { Text("Away").foregroundStyle(.secondary) }
                }.width(min: 75, ideal: 95)
                TableColumn("Signal") { device in
                    if let reading = strongest(device) {
                        Label("\(Int(reading.rssi)) dBm", systemImage: "wifi")
                            .font(.callout.monospacedDigit()).foregroundStyle(reading.rssi >= -65 ? Color.green : .orange)
                    } else { Text("—").foregroundStyle(.secondary) }
                }.width(min: 80, ideal: 100)
                TableColumn("Distance") { device in
                    Text(strongest(device)?.distance.map { String(format: "%.1f m", $0) } ?? "—")
                        .monospacedDigit().foregroundStyle(.secondary)
                }.width(min: 60, ideal: 75)
                TableColumn("Last seen", value: \.seen) { device in
                    Text(relativeAge(model.now - device.seen)).monospacedDigit().foregroundStyle(.secondary)
                }.width(min: 75, ideal: 90)
            }
            .tableStyle(.inset(alternatesRowBackgrounds: false))
            .overlay {
                if rows.isEmpty {
                    VStack(spacing: 0) {
                        EmptyState(symbol: "iphone.radiowaves.left.and.right", title: model.search.isEmpty ? "No devices yet" : "No matching devices",
                                   detail: model.connected ? "New Bluetooth detections will appear automatically." : "Connect to your MQTT broker to see nearby devices.")
                        if !model.connected { Button("Connection Settings…", action: settingsAction).padding(.bottom, 40) }
                    }.allowsHitTesting(!model.connected)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal, 30).padding(.bottom, 24)
        }
    }
    private func strongest(_ device: Device) -> Reading? {
        model.engine.recent(device, now: model.now).values.max { $0.rssi < $1.rssi }
    }
}

struct ReceiversView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageHeading(title: "Receivers", subtitle: "Your ESP32 nodes and their latest activity.")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), alignment: .top)], spacing: 16) {
                    ForEach(model.receivers) { receiver in ReceiverTile(receiver: receiver, model: model, compact: false) }
                }
                Label("Additional receivers appear here when they publish to your broker.", systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }.padding(30)
        }
    }
}

struct ReceiverTile: View {
    let receiver: Receiver
    @ObservedObject var model: AppModel
    let compact: Bool
    private var status: String { model.engine.receiverLabel(receiver, now: model.now) }
    private var color: Color { status == "ONLINE" ? .green : status == "OFFLINE" ? .orange : .secondary }
    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 12 : 20) {
            HStack(alignment: .top) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(compact ? .body : .title2).foregroundStyle(RoomPalette.color(receiver.id))
                Spacer()
                HStack(spacing: 4) {
                    Circle().fill(color).frame(width: 5, height: 5)
                    Text(status == "NO DATA" ? "No data" : status.capitalized).font(.caption)
                }.foregroundStyle(color)
            }
            Text(receiver.id.capitalized).font(compact ? .callout.weight(.semibold) : .headline)
            if !compact {
                Divider()
                LabeledContent("Detections", value: "\(receiver.detections)").font(.callout).monospacedDigit()
                LabeledContent("Last activity", value: receiver.lastActivity.map { relativeAge(model.now - $0) } ?? "Not yet seen")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(compact ? 15 : 20).frame(maxWidth: .infinity, alignment: .leading).nativeCard()
    }
}

struct ActivityView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeading(title: "Activity", subtitle: "Recent detections, room changes and connection events.").padding(30)
            if model.engine.events.isEmpty {
                EmptyState(symbol: "clock.arrow.circlepath", title: "Nothing here yet", detail: "Events will appear as your receivers detect devices.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.engine.events) { event in
                            HStack(alignment: .center, spacing: 16) {
                                Image(systemName: event.text.contains("→") ? "arrow.left.arrow.right" : event.text.contains("MQTT") ? "network" : "dot.radiowaves.left.and.right")
                                    .font(.callout).foregroundStyle(.secondary)
                                    .frame(width: 36, height: 36).background(Color.primary.opacity(0.04), in: Circle())
                                Text(event.text).font(.callout).textSelection(.enabled)
                                Spacer()
                                Text(event.time, style: .time).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }.padding(.vertical, 14)
                            Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 1).padding(.leading, 52)
                        }
                    }.padding(.horizontal, 30).padding(.bottom, 24)
                }
            }
        }
    }
}
