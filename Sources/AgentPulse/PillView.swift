import AppKit
import SwiftUI
import PulseCore

final class PillPanel: NSPanel {
    var onTap: (() -> Void)?
    var onMoveEnd: (() -> Void)?
    private var dragStart: NSPoint?
    private var originStart: NSPoint?
    private var moved = false

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            dragStart = NSEvent.mouseLocation
            originStart = frame.origin
            moved = false
            super.sendEvent(event)
        case .leftMouseDragged:
            if let start = dragStart, let origin = originStart {
                let current = NSEvent.mouseLocation
                let dx = current.x - start.x
                let dy = current.y - start.y
                if abs(dx) > 3 || abs(dy) > 3 { moved = true }
                if moved {
                    setFrameOrigin(NSPoint(x: origin.x + dx, y: origin.y + dy))
                    return
                }
            }
            super.sendEvent(event)
        case .leftMouseUp:
            let wasMoved = moved
            let hadStart = dragStart != nil
            dragStart = nil
            originStart = nil
            moved = false
            if wasMoved {
                onMoveEnd?()
                return
            }
            super.sendEvent(event)
            if hadStart {
                onTap?()
            }
        default:
            super.sendEvent(event)
        }
    }
}

struct PillView: View {
    @ObservedObject var monitor: Monitor
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    static let shadowInset: CGFloat = 14
    static let capsuleHeight: CGFloat = 40
    static let capsuleWidth: CGFloat = 320
    static let panelSize = NSSize(width: capsuleWidth + shadowInset * 2, height: capsuleHeight + shadowInset * 2)

    private var hasAttention: Bool {
        monitor.pending > 0 || !monitor.risks.isEmpty
    }

    private var attentionColor: Color {
        if monitor.waiting > 0 || !monitor.risks.isEmpty { return .apricot }
        if monitor.pending > 0 { return .jade }
        return .ocean
    }

    var body: some View {
        HStack(spacing: 7) {
            ZStack(alignment: .bottomTrailing) {
                PulseMark().frame(width: 20, height: 20)
                if monitor.demo {
                    Circle()
                        .fill(Color.apricot)
                        .frame(width: 6.5, height: 6.5)
                        .overlay(Circle().stroke(.white, lineWidth: 1))
                        .offset(x: 1, y: 1)
                }
            }

            runningBadge
            pendingBadge

            Rectangle()
                .fill(Color.shadowInk.opacity(0.11))
                .frame(width: 1, height: 15)
                .padding(.horizontal, 1)

            HStack(spacing: 7) {
                ForEach(Provider.allCases) { provider in
                    quotaChip(for: provider)
                }
            }

            Spacer(minLength: 0)

            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(hovered ? Color.ink : Color.tertiaryInk)
                .offset(y: hovered && !reduced ? 0.5 : 0)
        }
        .padding(.leading, 10)
        .padding(.trailing, 11)
        .frame(width: Self.capsuleWidth, height: Self.capsuleHeight)
        .background {
            ZStack {
                Capsule(style: .circular)
                    .fill(hasAttention ? attentionColor.opacity(hovered ? 0.48 : 0.34) : Color.shadowInk.opacity(hovered ? 0.18 : 0.10))
                    .shadow(color: .shadowInk.opacity(hovered ? 0.22 : 0.16), radius: hovered ? 11 : 8, y: hovered ? 5 : 3.5)
                    .shadow(color: .shadowInk.opacity(0.06), radius: 2, y: 1)
                Capsule(style: .circular)
                    .fill(Color.white.opacity(0.98))
                    .padding(1)
            }
        }
        .scaleEffect(hovered && !reduced ? 1.015 : 1)
        .animation(reduced ? nil : .spring(duration: 0.24, bounce: 0.22), value: hovered)
        .padding(Self.shadowInset)
        .contentShape(Capsule(style: .circular))
        .onHover { hovered = $0 }
        .help("点击展开桌面小组件 · 拖拽可自由移动")
    }

    private var runningBadge: some View {
        let count = monitor.running
        let active = count > 0
        return HStack(spacing: 4.5) {
            if active {
                Wave(compact: true)
            } else {
                Circle()
                    .fill(Color.tertiaryInk.opacity(0.65))
                    .frame(width: 5, height: 5)
            }
            Text("执行")
                .font(.system(size: 11, weight: .medium))
            Text("\(count)")
                .font(.round(11.5, .bold))
                .monospacedDigit()
                .contentTransition(.numericText())
        }
        .foregroundStyle(active ? Color.ocean : Color.quiet)
        .padding(.horizontal, 7.5)
        .frame(height: 24)
        .background((active ? Color.ocean.opacity(0.10) : Color(0xEFF2F8)), in: Capsule())
        .fixedSize()
    }

    private var pendingBadge: some View {
        let count = monitor.pending
        let active = count > 0
        let tint: Color = monitor.waiting > 0 ? .apricot : .jade
        let icon = monitor.waiting > 0 ? "hand.raised.fill" : "checkmark"
        return HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 8.5, weight: .bold))
            Text("待处理")
                .font(.system(size: 11, weight: .medium))
            Text("\(count)")
                .font(.round(11.5, .bold))
                .monospacedDigit()
                .contentTransition(.numericText())
        }
        .foregroundStyle(active ? tint : Color.tertiaryInk)
        .padding(.horizontal, 7.5)
        .frame(height: 24)
        .background((active ? tint.opacity(0.13) : Color(0xEFF2F8).opacity(0.8)), in: Capsule())
        .fixedSize()
    }

    private func quotaChip(for provider: Provider) -> some View {
        let info = monitor.primaryQuota(provider)
        return HStack(spacing: 3.5) {
            ToolGlyph(provider: provider, size: 12.5)
            Text(info.remaining.map(ClockText.percent) ?? "—")
                .font(.round(11.5, info.atRisk ? .bold : .semibold))
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundStyle(info.atRisk ? Color.apricot : (info.stale || info.remaining == nil ? Color.tertiaryInk : Color.ink))
        }
        .fixedSize().help(monitor.quotaDescription(provider))
    }
}
