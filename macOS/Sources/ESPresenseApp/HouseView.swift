import SwiftUI

struct FloorRoom: Identifiable {
    let id: String
    let x: CGFloat
    let y: CGFloat
    let width: CGFloat
    let height: CGFloat
    let label: CGPoint
    // The original house layout, projected as an architectural drawing.
    static let all: [FloorRoom] = [
        .init(id: "office", x: 0, y: 0, width: 43, height: 26, label: CGPoint(x: 28, y: 17)),
        .init(id: "bedroom", x: 0, y: 26, width: 43, height: 32, label: CGPoint(x: 29, y: 46)),
        .init(id: "kitchen", x: 43, y: 0, width: 25, height: 58, label: CGPoint(x: 55, y: 33)),
        .init(id: "cozy", x: 18, y: 58, width: 25, height: 34, label: CGPoint(x: 31, y: 84)),
        .init(id: "garage", x: 75, y: 55, width: 25, height: 45, label: CGPoint(x: 88, y: 90))
    ]
}

enum RoomPalette {
    static func color(_ room: String) -> Color {
        switch room {
        case "office": return Color(red: 0.49, green: 0.66, blue: 0.98)
        case "bedroom": return Color(red: 0.70, green: 0.55, blue: 0.87)
        case "kitchen": return Color(red: 0.89, green: 0.63, blue: 0.32)
        case "cozy": return Color(red: 0.88, green: 0.51, blue: 0.60)
        case "garage": return Color(red: 0.36, green: 0.76, blue: 0.65)
        default: return Color(red: 0.49, green: 0.89, blue: 0.76)
        }
    }
    static func fill(_ room: String) -> Color {
        switch room {
        case "office": return Color(red: 0.24, green: 0.40, blue: 0.62)
        case "bedroom": return Color(red: 0.43, green: 0.30, blue: 0.55)
        case "kitchen": return Color(red: 0.53, green: 0.37, blue: 0.20)
        case "cozy": return Color(red: 0.53, green: 0.28, blue: 0.35)
        case "garage": return Color(red: 0.18, green: 0.43, blue: 0.37)
        default: return Color(red: 0.18, green: 0.43, blue: 0.37)
        }
    }
}

/// A room-level diagram, never an inferred position inside a room.
struct HouseView: View {
    let room: String?

    var body: some View {
        Canvas { context, size in
            let plan = PlanProjection(size: size)
            for item in FloorRoom.all {
                drawRoom(item, context: context, plan: plan)
            }
            drawWalls(context: context, plan: plan)
            drawFurniture(context: context, plan: plan)
            for item in FloorRoom.all {
                let text = Text(item.id.capitalized)
                    .font(.system(size: max(10, min(19, plan.scale * 5.1)), weight: item.id == room ? .semibold : .medium))
                    .foregroundColor(item.id == room ? .white : Color(red: 0.73, green: 0.81, blue: 0.82))
                context.draw(text, at: plan.point(item.label.x, item.label.y))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("House floor plan. Office, bedroom, kitchen, cozy and garage.")
        .accessibilityValue(room.map { "Selected device is in \($0)." } ?? "No current room detection.")
    }

    private func drawRoom(_ item: FloorRoom, context: GraphicsContext, plan: PlanProjection) {
        let active = item.id == room
        let rect = CGRect(x: item.x, y: item.y, width: item.width, height: item.height)
        let floor = plan.rectangle(rect)
        let depth = floor.offsetBy(dx: 0, dy: 4 * plan.scale)
        var shadow = context
        shadow.addFilter(.shadow(color: .black.opacity(0.25), radius: 10, y: 12))
        shadow.fill(depth, with: .color(Color(red: 0.045, green: 0.10, blue: 0.12)))
        if active {
            var glow = context
            glow.addFilter(.shadow(color: RoomPalette.color(item.id).opacity(0.28), radius: 24))
            glow.fill(floor, with: .color(RoomPalette.fill(item.id)))
        }
        let base = active ? RoomPalette.fill(item.id) : Color(red: 0.15, green: 0.23, blue: 0.26)
        context.fill(floor, with: .linearGradient(Gradient(colors: [base, base.opacity(0.72)]),
                     startPoint: plan.point(item.x, item.y), endPoint: plan.point(item.x + item.width, item.y + item.height)))
        var grain = context
        grain.clip(to: floor)
        for y in stride(from: item.y + 4, to: item.y + item.height, by: 4) {
            grain.stroke(plan.line([(item.x, y), (item.x + item.width, y)]),
                         with: .color(.white.opacity(active ? 0.07 : 0.025)), lineWidth: 0.6)
        }
        if active {
            context.stroke(floor, with: .color(RoomPalette.color(item.id).opacity(0.6)), lineWidth: 1.2)
        }
    }

    private func drawWalls(context: GraphicsContext, plan: PlanProjection) {
        let outer: [(CGFloat, CGFloat)] = [(0, 0), (68, 0), (68, 58), (43, 58), (43, 92), (18, 92), (18, 58), (0, 58), (0, 0)]
        let segments: [[(CGFloat, CGFloat)]] = [
            outer,
            [(0, 26), (29, 26)], [(38, 26), (43, 26)],
            [(43, 0), (43, 12)], [(43, 21), (43, 40)], [(43, 49), (43, 58)],
            [(18, 58), (25, 58)], [(35, 58), (43, 58)],
            [(75, 100), (75, 55), (100, 55), (100, 100)],
            [(75, 100), (79, 100)], [(96, 100), (100, 100)]
        ]
        for segment in segments {
            let path = plan.line(segment)
            context.stroke(path.offsetBy(dx: 0, dy: 1.5 * plan.scale), with: .color(.black.opacity(0.3)), lineWidth: 2.0 * plan.scale)
            context.stroke(path, with: .color(Color(red: 0.57, green: 0.68, blue: 0.70)),
                           style: StrokeStyle(lineWidth: max(1.5, 1.1 * plan.scale), lineCap: .square, lineJoin: .miter))
        }
        // Door openings, swings and windows keep the drawing legible as a house.
        for (x, y, width) in [(CGFloat(29), CGFloat(26), CGFloat(9)), (25, 58, 10)] {
            context.stroke(plan.line([(x, y), (x, y - width)]), with: .color(.white.opacity(0.27)), lineWidth: 0.8)
            var arc: [(CGFloat, CGFloat)] = []
            for step in 0...16 {
                let angle = CGFloat(step) / 16 * .pi / 2
                arc.append((x + width * cos(angle), y - width * sin(angle)))
            }
            context.stroke(plan.line(arc), with: .color(.white.opacity(0.18)), style: StrokeStyle(lineWidth: 0.6, dash: [2, 2]))
        }
        for window in [[(CGFloat(8), CGFloat(0)), (32, 0)], [(0, 34), (0, 50)], [(68, 12), (68, 28)], [(18, 67), (18, 81)]] {
            context.stroke(plan.line(window), with: .color(Color(red: 0.43, green: 0.68, blue: 0.72)), lineWidth: 2.0 * plan.scale)
        }
        context.stroke(plan.line([(79, 100), (96, 100)]), with: .color(.white.opacity(0.2)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
    }

    private func drawFurniture(context: GraphicsContext, plan: PlanProjection) {
        let furniture: [CGRect] = [
            // Office desk, monitor, chair.
            CGRect(x: 4, y: 4, width: 27, height: 6), CGRect(x: 13, y: 5, width: 10, height: 3), CGRect(x: 14, y: 13, width: 6, height: 6),
            // Bedroom bed and pillows.
            CGRect(x: 4, y: 31, width: 15, height: 20), CGRect(x: 5.5, y: 32.5, width: 5, height: 4), CGRect(x: 12, y: 32.5, width: 5, height: 4),
            // Kitchen worktops and island.
            CGRect(x: 47, y: 4, width: 17, height: 5), CGRect(x: 61, y: 9, width: 3, height: 15), CGRect(x: 49, y: 43, width: 12, height: 8),
            // Cozy room sofa and coffee table.
            CGRect(x: 22, y: 63, width: 17, height: 8), CGRect(x: 23, y: 64, width: 7, height: 5), CGRect(x: 31, y: 64, width: 7, height: 5),
            CGRect(x: 26, y: 74, width: 9, height: 5),
            // Garage car and windshields.
            CGRect(x: 81, y: 61, width: 13, height: 22), CGRect(x: 82, y: 66, width: 11, height: 4), CGRect(x: 82, y: 76, width: 11, height: 3)
        ]
        for rect in furniture {
            let path = plan.rectangle(rect)
            context.fill(path, with: .color(.white.opacity(0.025)))
            context.stroke(path, with: .color(.white.opacity(0.17)), lineWidth: 0.8)
        }
        context.stroke(plan.line([(4, 39), (19, 39)]), with: .color(.white.opacity(0.16)), lineWidth: 0.8)
    }
}

private struct PlanProjection {
    let scale: CGFloat
    let origin: CGPoint
    init(size: CGSize) {
        scale = max(0.1, min(size.width / 162, size.height / 146))
        origin = CGPoint(x: (size.width - 142 * scale) / 2, y: (size.height - 132 * scale) / 2)
    }
    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: origin.x + (x - y + 74) * scale, y: origin.y + (x + y) * 0.64 * scale)
    }
    func line(_ points: [(CGFloat, CGFloat)]) -> Path {
        var path = Path()
        for (index, value) in points.enumerated() {
            if index == 0 { path.move(to: point(value.0, value.1)) }
            else { path.addLine(to: point(value.0, value.1)) }
        }
        return path
    }
    func rectangle(_ rect: CGRect) -> Path {
        var path = line([(rect.minX, rect.minY), (rect.maxX, rect.minY), (rect.maxX, rect.maxY), (rect.minX, rect.maxY)])
        path.closeSubpath()
        return path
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
