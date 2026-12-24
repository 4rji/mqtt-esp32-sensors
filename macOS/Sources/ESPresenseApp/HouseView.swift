import SwiftUI

struct FloorRoom: Identifiable {
    let id: String
    let x: CGFloat
    let y: CGFloat
    let width: CGFloat
    let height: CGFloat
    let symbol: String
    static let all: [FloorRoom] = [
        .init(id: "office", x: 0, y: 0, width: 43, height: 26, symbol: "desktopcomputer"),
        .init(id: "bedroom", x: 0, y: 26, width: 43, height: 32, symbol: "bed.double"),
        .init(id: "kitchen", x: 43, y: 0, width: 25, height: 58, symbol: "fork.knife"),
        .init(id: "cozy", x: 18, y: 58, width: 25, height: 34, symbol: "sofa"),
        .init(id: "garage", x: 75, y: 55, width: 25, height: 45, symbol: "car.side")
    ]
}

enum RoomPalette {
    static func color(_ room: String) -> Color {
        switch room {
        case "office": return .indigo
        case "bedroom": return .purple
        case "kitchen": return .orange
        case "cozy": return .pink
        case "garage": return .teal
        default: return .accentColor
        }
    }
    static func fill(_ room: String) -> Color {
        switch room {
        case "office": return Color(red: 0.32, green: 0.36, blue: 0.68)
        case "bedroom": return Color(red: 0.50, green: 0.35, blue: 0.62)
        case "kitchen": return Color(red: 0.67, green: 0.36, blue: 0.13)
        case "cozy": return Color(red: 0.64, green: 0.31, blue: 0.43)
        case "garage": return Color(red: 0.16, green: 0.47, blue: 0.43)
        default: return .accentColor
        }
    }
}

struct HouseView: View {
    let room: String?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { geometry in
            let side = max(1, min(geometry.size.width, geometry.size.height))
            let xOffset = (geometry.size.width - side) / 2
            let yOffset = (geometry.size.height - side) / 2
            ZStack(alignment: .topLeading) {
                ForEach(FloorRoom.all) { item in
                    let active = item.id == room
                    let tint = RoomPalette.color(item.id)
                    let width = max(1, item.width * side / 100 - 5)
                    let height = max(1, item.height * side / 100 - 5)
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(active ? RoomPalette.fill(item.id) : inactiveFill)
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(active ? tint.opacity(0.5) : Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08), lineWidth: 1)
                        }
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: item.symbol)
                                .font(.system(size: min(27, side * 0.05), weight: .light))
                                .foregroundStyle(active ? Color.white.opacity(0.28) : tint.opacity(0.25))
                                .padding(max(8, side * 0.025))
                        }
                        .overlay {
                            Text(item.id.capitalized)
                                .font(.system(size: max(11, min(22, side * 0.035)), weight: .semibold, design: .rounded))
                                .foregroundStyle(active ? Color.white : Color.primary.opacity(0.8))
                                .minimumScaleFactor(0.65).lineLimit(1).padding(6)
                        }
                        .shadow(color: active ? tint.opacity(0.24) : Color.black.opacity(0.025), radius: active ? 12 : 3, y: active ? 5 : 2)
                        .frame(width: width, height: height)
                        .offset(x: xOffset + item.x * side / 100 + 2.5, y: yOffset + item.y * side / 100 + 2.5)
                        .accessibilityLabel("\(item.id.capitalized)\(active ? ", selected device is here" : "")")
                }
            }.animation(.easeInOut(duration: 0.25), value: room)
        }.accessibilityElement(children: .contain)
    }

    private var inactiveFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.055) : Color(red: 0.95, green: 0.95, blue: 0.96)
    }
}

struct Sparkline: Shape {
    let values: [Double]
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for (index, value) in values.enumerated() {
            let point = CGPoint(x: rect.minX + CGFloat(index) / CGFloat(max(1, values.count - 1)) * rect.width,
                                y: rect.maxY - CGFloat(min(1, max(0, (value + 100) / 65))) * rect.height)
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}
