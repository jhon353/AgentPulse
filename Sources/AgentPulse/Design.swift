import SwiftUI
import PulseCore

extension Color {
    init(_ hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255,
                  blue: Double(hex & 255) / 255, opacity: 1)
    }
    static let ink = Color(0x1F2535)
    static let quiet = Color(0x717B90)
    static let tertiaryInk = Color(0x8892A6)
    static let ocean = Color(0x3978EC)
    static let jade = Color(0x219D75)
    static let apricot = Color(0xC77926)
    static let shadowInk = Color(0x3F4972)
}

extension Provider {
    var tint: Color {
        switch self {
        case .codex: Color(0x528AF4)
        case .antigravity: Color(0x9273E5)
        }
    }
}

extension Font {
    static func round(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

extension View {
    func surface(_ radius: CGFloat = 18, lift: Bool = false) -> some View {
        self.background {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Color.white.opacity(0.96))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(.white, lineWidth: 1))
                .shadow(color: .shadowInk.opacity(lift ? 0.14 : 0.075), radius: lift ? 14 : 9, y: lift ? 7 : 4)
                .shadow(color: .shadowInk.opacity(0.045), radius: 2, y: 1)
        }
    }
}

struct PulseMark: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack {
                ForEach(0..<5) { i in
                    Capsule()
                        .fill(LinearGradient(colors: [.white.opacity(0.88), Color(0x57D7CE).opacity(0.65),
                            Color(0x407DFC).opacity(0.92), Color(0x8662EF)], startPoint: .top, endPoint: .bottom))
                        .overlay(Capsule().stroke(.white.opacity(0.58), lineWidth: w * 0.013))
                        .frame(width: w * 0.47, height: w * 0.72)
                        .offset(y: -w * 0.14)
                        .rotationEffect(.degrees(Double(i) * 72 + 20))
                }
                Circle().fill(.white).frame(width: w * 0.28)
                    .shadow(color: Color(0x415DB7).opacity(0.35), radius: w * 0.11)
            }.frame(width: w, height: w)
        }.aspectRatio(1, contentMode: .fit)
    }
}

struct ToolGlyph: View {
    let provider: Provider
    var size: CGFloat = 24
    var body: some View {
        Canvas { ctx, size in
            let s = size.width / 32
            ctx.scaleBy(x: s, y: s)
            switch provider {
            case .codex:
                let cloud = Path { p in
                    p.move(to: CGPoint(x: 10, y: 28))
                    p.addCurve(to: CGPoint(x: 6, y: 10), control1: CGPoint(x: -2, y: 28), control2: CGPoint(x: -3, y: 13))
                    p.addCurve(to: CGPoint(x: 27, y: 12), control1: CGPoint(x: 10, y: 0), control2: CGPoint(x: 25, y: 1))
                    p.addCurve(to: CGPoint(x: 23, y: 28), control1: CGPoint(x: 35, y: 15), control2: CGPoint(x: 33, y: 28))
                    p.closeSubpath()
                }
                ctx.fill(cloud, with: .linearGradient(Gradient(colors: [Color(0x63C2FF), Color(0x2564E9)]),
                                                       startPoint: CGPoint(x: 10, y: 4), endPoint: CGPoint(x: 15, y: 29)))
                let command = Path { p in
                    p.move(to: CGPoint(x: 9.5, y: 13))
                    p.addLine(to: CGPoint(x: 14, y: 17.5))
                    p.addLine(to: CGPoint(x: 9.5, y: 22))
                    p.move(to: CGPoint(x: 17, y: 22))
                    p.addLine(to: CGPoint(x: 22.5, y: 22))
                }
                ctx.stroke(command, with: .color(.white), style: StrokeStyle(lineWidth: 2.3, lineCap: .round, lineJoin: .round))
            case .antigravity:
                let a = Path { p in
                    p.move(to: CGPoint(x: 3, y: 25.6))
                    p.addCurve(to: CGPoint(x: 15.8, y: 6.1), control1: CGPoint(x: 10.8, y: 20.5), control2: CGPoint(x: 9.8, y: 6.1))
                    p.addCurve(to: CGPoint(x: 29, y: 25.6), control1: CGPoint(x: 22.3, y: 6.1), control2: CGPoint(x: 20.1, y: 20.1))
                }
                ctx.stroke(a, with: .linearGradient(Gradient(colors: [Color(0xF5A520), Color(0xE9456B), Color(0x8A54EA), Color(0x3484F2), Color(0x3DCBA7)]),
                    startPoint: CGPoint(x: 1, y: 22), endPoint: CGPoint(x: 31, y: 12)),
                           style: StrokeStyle(lineWidth: 5.6, lineCap: .round))
            }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct Press: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) var reduced
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduced ? 0.965 : 1)
            .opacity(configuration.isPressed ? 0.76 : 1)
            .animation(reduced ? nil : .spring(duration: 0.24, bounce: 0.23), value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}

struct IconControl: View {
    let symbol: String
    let help: String
    var active = false
    var compact = false
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: compact ? 11.5 : 14, weight: .medium))
                .foregroundStyle(active ? Color.ocean : (hover ? .ink : .quiet))
                .frame(width: compact ? 24 : 30, height: compact ? 24 : 30)
                .background(.white.opacity(active || hover ? 0.90 : 0), in: Circle())
        }.buttonStyle(Press()).onHover { hover = $0 }.help(help).accessibilityLabel(help)
    }
}

struct SlidePicker<T: Hashable>: View {
    let items: [T]
    @Binding var selected: T
    var compact = false
    let title: (T) -> String
    @Namespace private var slide
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        HStack(spacing: 1) {
            ForEach(items, id: \.self) { item in
                Button {
                    withAnimation(reduced ? nil : .spring(duration: 0.38, bounce: 0.20)) { selected = item }
                } label: {
                    Text(title(item)).font(.round(compact ? 11 : 12.5, item == selected ? .semibold : .medium))
                        .foregroundColor(item == selected ? .ink : .quiet)
                        .padding(.horizontal, compact ? 12 : 16)
                        .frame(height: compact ? 24 : 30)
                        .background {
                            if selected == item {
                                Capsule().fill(.white)
                                    .shadow(color: .shadowInk.opacity(0.15), radius: 5, y: 2)
                                    .shadow(color: .shadowInk.opacity(0.08), radius: 1, y: 1)
                                    .matchedGeometryEffect(id: "knob", in: slide)
                            }
                        }
                }.buttonStyle(Press()).accessibilityAddTraits(item == selected ? .isSelected : [])
            }
        }
        .padding(3).background(Color(0xE6E9F1).opacity(0.77), in: Capsule())
        .fixedSize()
    }
}

enum ClockText {
    static func ago(_ date: Date, now: Date) -> String {
        let t = Int(now.timeIntervalSince(date))
        if t < 60 { return "刚刚" }
        if t < 3600 { return "\(t / 60) 分钟前" }
        if t < 86400 { return "\(t / 3600) 小时前" }
        return "\(t / 86400) 天前"
    }
    static func elapsed(_ from: Date, _ to: Date) -> String {
        let s = max(Int(to.timeIntervalSince(from)), 0)
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) }
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
    static func duration(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return "不足 1 分钟" }
        if seconds >= 86400 { return String(format: "%.1f 天", seconds / 86400) }
        let mins = Int(seconds / 60)
        if mins < 60 { return "\(mins) 分钟" }
        return "\(mins / 60) 小时" + (mins % 60 == 0 ? "" : " \(mins % 60) 分")
    }
    static func stamp(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: date)
        return String(format: "%02d/%02d %02d:%02d", parts.month!, parts.day!, parts.hour!, parts.minute!)
    }
    static func percent(_ n: Double) -> String {
        if n > 0 && n < 1 { return "<1%" }
        return "\(Int(n.rounded()))%"
    }
}
