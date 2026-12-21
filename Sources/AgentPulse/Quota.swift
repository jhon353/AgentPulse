import AppKit
import SwiftUI
import PulseCore

struct Quota: View {
    @ObservedObject var monitor: Monitor
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var selectedPeriod: WindowKind = .fiveHour
    private var period: WindowKind { monitor.quotaWindows.contains(selectedPeriod) ? selectedPeriod : .weekly }
    @Namespace private var ranking
    private var selection: Provider { monitor.provider }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Text("额度预测").font(.system(size: 22, weight: .bold))
                IconControl(symbol: "info.circle", help: "查看用量、采样时间与预测方法") { monitor.sheet = .explanation }
                Spacer()
                Menu {
                    ForEach(Provider.allCases) { p in
                        Button { monitor.provider = p } label: {
                            if p == selection { Label(p.name, systemImage: "checkmark") } else { Text(p.name) }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        ToolGlyph(provider: selection, size: 18)
                        Text(selection.name).font(.round(13, .semibold))
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.quiet)
                    }.padding(.horizontal, 12).frame(height: 30).surface(18)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }.frame(height: 34).padding(.bottom, 19)
            VStack(spacing: 16) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(monitor.quotaWindows, id: \.self) { kind in
                        GaugeBlock(kind: kind, forecast: monitor.forecast(selection, kind), now: monitor.now)
                    }
                }
                .id("\(selection.rawValue)-\(monitor.quotaWindows.count)")
                .transition(.identity)
                .transaction { $0.animation = nil; $0.disablesAnimations = true }
                advice
            }
            .padding(.vertical, 22).padding(.horizontal, 18)
            .surface(24)
            HStack {
                Text("剩余额度").font(.system(size: 17, weight: .semibold))
                Spacer()
                if monitor.quotaWindows.count > 1 {
                    SlidePicker(items: monitor.quotaWindows, selected: $selectedPeriod, compact: true) { $0.title }
                } else {
                    Text("每周").font(.round(13, .medium)).foregroundStyle(Color.quiet)
                }
            }.padding(.top, 24).padding(.bottom, 14)
            VStack(spacing: 10) {
                ForEach(ranked) { provider in
                    quotaLine(provider)
                        .matchedGeometryEffect(id: provider, in: ranking, properties: .position)
                }
            }
            .animation(reduced ? nil : .spring(duration: 0.48, bounce: 0.17), value: ranked)
            HStack(spacing: 5) {
                if monitor.demo {
                    Text("示例数据仅用于体验")
                } else {
                    Button {
                        monitor.sheet = .entry
                    } label: {
                        Label("记录额度", systemImage: "plus.circle")
                    }.buttonStyle(Press()).foregroundStyle(Color.ocean)
                }
                Spacer()
                if !monitor.demo {
                    Button("数据来源与连接") { monitor.sheet = .settings }.buttonStyle(Press())
                }
            }.font(.round(12)).foregroundStyle(Color.quiet).padding(.horizontal, 4).padding(.vertical, 16)
        }
    }

    private var ranked: [Provider] {
        Provider.allCases.filter {
            WindowKind.visible(for: $0, fiveHour: monitor.forecast($0, .fiveHour)).contains(period)
        }.sorted { lhs, rhs in
            (monitor.forecast(lhs, period).remaining ?? -1) > (monitor.forecast(rhs, period).remaining ?? -1)
        }
    }

    private func quotaLine(_ provider: Provider) -> some View {
        let forecast = monitor.forecast(provider, period)
        let selected = provider == selection
        return Button {
            monitor.provider = provider
        } label: {
            HStack(spacing: 10) {
                ToolGlyph(provider: provider, size: 21)
                Text(provider.name).font(.round(13.5, .semibold))
                    .frame(width: 93, alignment: .leading)
                GeometryReader { geo in
                    let clamped = forecast.remaining.map { max(0, min(1, $0 / 100)) } ?? 0
                    Capsule().fill(Color(0xEFF1F6))
                        .overlay(alignment: .leading) {
                            Capsule().fill(LinearGradient(colors: [provider.tint.opacity(0.74), provider.tint], startPoint: .leading, endPoint: .trailing))
                                .frame(width: geo.size.width * clamped)
                                .shadow(color: provider.tint.opacity(0.18), radius: 3, y: 1)
                                .opacity(forecast.remaining == nil ? 0 : 1)
                        }
                }.frame(height: 6)
                if let pct = forecast.remaining {
                    Text(ClockText.percent(pct)).font(.round(14, .semibold)).monospacedDigit()
                        .contentTransition(.numericText()).foregroundStyle(forecast.stale ? Color.quiet : Color.ink)
                        .frame(width: 48, alignment: .trailing)
                } else {
                    Text("暂无").foregroundStyle(Color.tertiaryInk).font(.round(12)).frame(width: 48, alignment: .trailing)
                }
                Image(systemName: forecast.atRisk ? "exclamationmark.circle.fill" : (forecast.stale ? "clock" : "chevron.right"))
                    .font(.system(size: forecast.atRisk ? 13 : 10, weight: .semibold))
                    .foregroundStyle(forecast.atRisk ? .apricot : (selected ? provider.tint : Color.tertiaryInk.opacity(0.65)))
                    .frame(width: 14)
            }.padding(.horizontal, 15).frame(height: 48).surface(15, lift: selected)
                .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(selected ? provider.tint.opacity(0.36) : .clear))
                .contentShape(Rectangle())
        }.buttonStyle(Press()).help("查看 \(provider.name) 的额度预测")
    }

    private var suggestion: (icon: String, tint: Color, text: String) {
        let pairs = monitor.quotaWindows.map { ($0, monitor.forecast(selection, $0)) }
        if let (kind, data) = pairs.filter({ $0.1.atRisk && !$0.1.historical })
            .max(by: { ($0.1.reduction ?? 100) < ($1.1.reduction ?? 100) }) {
            let label = kind == .weekly ? "周额度" : "5 小时额度"
            if let eta = data.untilEmpty, eta > 0 {
                let early = max(0, data.untilReset - eta)
                if early >= 60 {
                    return ("bolt.fill", .apricot, "\(label)当前消耗偏快，预计比重置早 \(ClockText.duration(early)) 用完，可换轻量模型或放慢节奏。")
                }
                return ("bolt.fill", .apricot, "\(label)当前消耗偏快，可能在重置前用完，可换轻量模型或放慢节奏。")
            }
            return ("bolt.fill", .apricot, "\(label)已用完，可切换模型或等待重置。")
        }
        if pairs.allSatisfy({ $0.1.sample == nil }) {
            if selection == .codex && monitor.codexBusy { return ("arrow.triangle.2.circlepath", .ocean, monitor.codexNote) }
            if selection == .antigravity && monitor.agyBusy { return ("arrow.triangle.2.circlepath", .ocean, "正在通过 agy 读取剩余额度…") }
            return ("plus.circle.fill", .ocean, "暂无有效额度记录。可连接数据源，或手动填写剩余比例和重置时间。")
        }
        if pairs.contains(where: { $0.1.stale }) {
            return ("clock.fill", .quiet, "部分记录较早，仅显示上次余额。获取新采样后会继续预测。")
        }
        if let previous = pairs.first(where: { $0.1.historical })?.1 {
            return ("clock.arrow.circlepath", previous.atRisk ? .apricot : .ocean,
                    previous.atRisk ? "参考以往的使用速度，周额度可能提前用完。可减少用量或切换模型。" : "本周样本较少，暂时参考历史或周期均速估算。本周实测满 1 小时后改用近期速度。")
        }
        if pairs.allSatisfy({ $0.1.untilEmpty != nil }) {
            return ("checkmark.circle.fill", .jade, pairs.count == 1 ? "按近期使用速度，周额度预计能用到重置。" : "按近期使用速度，两项额度预计都能用到重置。")
        }
        return ("chart.line.uptrend.xyaxis", .ocean, "还在积累用量记录。点击这里查看采样时间与预测依据。")
    }

    private var advice: some View {
        let item = suggestion
        return Button {
            monitor.sheet = .explanation
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: item.icon).font(.system(size: 15, weight: .medium)).foregroundStyle(item.tint)
                Text(item.text).font(.system(size: 12, weight: .medium)).lineSpacing(3)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(Color.ink.opacity(0.85))
                Spacer(minLength: 0)
            }.padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 55)
                .background(item.tint.opacity(0.083), in: RoundedRectangle(cornerRadius: 13))
        }.buttonStyle(Press())
    }
}

private struct GaugeBlock: View {
    let kind: WindowKind
    let forecast: Forecast
    let now: Date
    var body: some View {
        VStack(spacing: 0) {
            Text(kind == .fiveHour ? "5 小时额度" : "每周额度").font(.system(size: 13, weight: .semibold))
            BreathGauge(kind: kind, remaining: forecast.remaining, stale: forecast.stale)
                .frame(maxWidth: 154).aspectRatio(1, contentMode: .fit)
                .padding(.vertical, 12)
            Text(prediction).font(.round(15, .semibold)).lineLimit(1).minimumScaleFactor(0.75)
                .contentTransition(.numericText())
            Text(reset).font(.round(11.5)).foregroundStyle(Color.quiet).padding(.top, 6).lineLimit(1)
        }.frame(maxWidth: .infinity)
    }

    private var prediction: String {
        if forecast.sample == nil { return "暂无记录" }
        if forecast.stale { return "等待更新" }
        if forecast.remaining == 0 { return "已用完" }
        if forecast.sample?.reset == .distantFuture { return "尚未使用" }
        if let eta = forecast.untilEmpty {
            let label = forecast.historical ? "历史估算 " : "预计可用 "
            if !forecast.atRisk { return forecast.historical ? "历史估算可用至重置" : "预计可用至重置" }
            return label + ClockText.duration(eta)
        }
        if forecast.ratePerSecond == 0 { return "近期无消耗" }
        return "采样中"
    }
    private var reset: String {
        guard let sample = forecast.sample else { return "重置时间未知" }
        if sample.reset == .distantFuture { return "重置时间待定" }
        return ClockText.duration(forecast.untilReset) + "后重置"
    }
}

struct BreathGauge: View {
    let kind: WindowKind
    let remaining: Double?
    let stale: Bool
    var compact = false
    var dark = false
    var fixedDiameter: CGFloat? = nil
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var shouldBreathe: Bool { !reduced && remaining != nil && !stale }
    private var arcNSColors: [NSColor] {
        kind == .fiveHour
            ? [NSColor(srgbRed: 0x58 / 255.0, green: 0xD4 / 255.0, blue: 0xC3 / 255.0, alpha: 1),
               NSColor(srgbRed: 0x5A / 255.0, green: 0x93 / 255.0, blue: 0xEF / 255.0, alpha: 1),
               NSColor(srgbRed: 0x7B / 255.0, green: 0x72 / 255.0, blue: 0xEC / 255.0, alpha: 1)]
            : [NSColor(srgbRed: 0x7E / 255.0, green: 0xA8 / 255.0, blue: 0xFC / 255.0, alpha: 1),
               NSColor(srgbRed: 0x95 / 255.0, green: 0x70 / 255.0, blue: 0xEE / 255.0, alpha: 1),
               NSColor(srgbRed: 0xD3 / 255.0, green: 0x90 / 255.0, blue: 0xEC / 255.0, alpha: 1)]
    }
    private var petalStyle: PetalStyle {
        let opacity = compact ? (dark ? 0.30 : 0.38) : 0.44
        return PetalStyle(
            kind: kind,
            empty: remaining == nil,
            dark: dark,
            opacityKey: Int((opacity * 1000).rounded())
        )
    }
    var body: some View {
        if let d = fixedDiameter {
            gaugeBody(diameter: d)
                .frame(width: d, height: d)
        } else {
            GeometryReader { geometry in
                let d = max(0, min(geometry.size.width, geometry.size.height))
                gaugeBody(diameter: d)
                    .frame(width: d, height: d)
            }.aspectRatio(1, contentMode: .fit)
        }
    }

    @ViewBuilder
    private func gaugeBody(diameter d: CGFloat) -> some View {
        let clampedProgress: Double = remaining.map { max(0, min(1, $0 / 100)) } ?? 0
        let showArc = remaining != nil && clampedProgress > 0.001
        let ringInset: CGFloat = compact ? 3 : 6
        let trackWidth: CGFloat = compact ? 3 : 4
        let strokeWidth: CGFloat = compact ? 3.4 : 4.5
        let coreBg = dark ? Color(0x161922) : Color.white
        ZStack {
            Circle().fill(coreBg)
                .shadow(color: (dark ? Color.black : Color.shadowInk).opacity(compact ? 0.14 : 0.10), radius: compact ? 4 : 9, y: compact ? 2 : 4)
                .shadow(color: (dark ? Color.black : Color.shadowInk).opacity(0.05), radius: compact ? 1 : 2)
            Circle().stroke(dark ? Color.white.opacity(0.10) : Color(0xEDF0F7), lineWidth: trackWidth).padding(ringInset)
            QuotaArcLayerView(
                kind: kind,
                diameter: d,
                ringInset: ringInset,
                strokeWidth: strokeWidth,
                progress: clampedProgress,
                opacity: showArc ? (stale ? 0.45 : 1) : 0,
                colors: arcNSColors,
                animate: !reduced
            )
            .frame(width: d, height: d)
            .allowsHitTesting(false)
            BreathPetalsLayerView(
                diameter: d,
                style: petalStyle,
                phaseOffset: kind == .fiveHour ? 0 : 0.8,
                animate: shouldBreathe
            )
            .frame(width: d, height: d)
            .allowsHitTesting(false)
            Circle().fill(RadialGradient(colors: [coreBg, coreBg.opacity(0.90), coreBg.opacity(0)], center: .center, startRadius: 0, endRadius: d * 0.36))
            if compact {
                Text(remaining.map(ClockText.percent) ?? "—")
                    .font(.round(12.5, .bold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .foregroundStyle(stale ? Color.quiet : (dark ? Color.white : Color.ink))
                    .frame(width: max(0, d - 10))
            } else {
                VStack(spacing: 1) {
                    Text(remaining.map(ClockText.percent) ?? "—").font(.round(26, .bold)).monospacedDigit()
                    Text(stale ? "上次剩余" : "剩余").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.quiet)
                }
            }
        }
        .transaction { $0.animation = nil; $0.disablesAnimations = true }
    }
}

private struct QuotaArcLayerView: NSViewRepresentable {
    let kind: WindowKind
    let diameter: CGFloat
    let ringInset: CGFloat
    let strokeWidth: CGFloat
    let progress: Double
    let opacity: Double
    let colors: [NSColor]
    let animate: Bool

    func makeNSView(context: Context) -> QuotaArcNSView {
        QuotaArcNSView(
            kind: kind,
            diameter: diameter,
            ringInset: ringInset,
            strokeWidth: strokeWidth,
            progress: progress,
            opacity: opacity,
            colors: colors,
            animate: animate
        )
    }

    func updateNSView(_ nsView: QuotaArcNSView, context: Context) {
        nsView.configure(
            kind: kind,
            diameter: diameter,
            ringInset: ringInset,
            strokeWidth: strokeWidth,
            progress: progress,
            opacity: opacity,
            colors: colors,
            animate: animate
        )
    }
}

/// Renders the conic-gradient progress arc on CoreAnimation layers and animates
/// ONLY `strokeEnd` so layout/position transitions can never detach the arc.
private final class QuotaArcNSView: NSView {
    private static let suppressActions: [String: CAAction] = [
        "bounds": NSNull(),
        "position": NSNull(),
        "frame": NSNull(),
        "path": NSNull(),
        "strokeEnd": NSNull(),
        "opacity": NSNull(),
        "hidden": NSNull(),
        "colors": NSNull(),
        "lineWidth": NSNull(),
        "contents": NSNull()
    ]

    private let gradientLayer = CAGradientLayer()
    private let arcLayer = CAShapeLayer()
    private var kind: WindowKind
    private var diameter: CGFloat
    private var ringInset: CGFloat
    private var strokeWidth: CGFloat
    private var targetProgress: CGFloat
    private var currentProgress: CGFloat
    private var arcOpacity: Float
    private var colors: [NSColor]
    private var shouldAnimate: Bool
    private var hasAnimatedAppearance = false

    init(
        kind: WindowKind,
        diameter: CGFloat,
        ringInset: CGFloat,
        strokeWidth: CGFloat,
        progress: Double,
        opacity: Double,
        colors: [NSColor],
        animate: Bool
    ) {
        self.kind = kind
        self.diameter = diameter
        self.ringInset = ringInset
        self.strokeWidth = strokeWidth
        let clamped = CGFloat(max(0, min(1, progress)))
        self.targetProgress = clamped
        self.currentProgress = animate ? 0 : clamped
        self.arcOpacity = Float(opacity)
        self.colors = colors
        self.shouldAnimate = animate

        let side = max(diameter, 0)
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.actions = Self.suppressActions

        gradientLayer.type = .conic
        gradientLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        gradientLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        gradientLayer.actions = Self.suppressActions
        gradientLayer.opacity = arcOpacity

        arcLayer.fillColor = nil
        arcLayer.strokeColor = NSColor.white.cgColor
        arcLayer.lineCap = .round
        arcLayer.strokeStart = 0
        arcLayer.strokeEnd = currentProgress
        arcLayer.actions = Self.suppressActions

        gradientLayer.mask = arcLayer
        layer?.addSublayer(gradientLayer)

        applyColors()
        layoutLayers()

        if animate && clamped > 0.001 {
            // Safety fallback for offscreen/detached snapshots where viewDidMoveToWindow
            // never sees a non-nil window: never leave the ring stuck invisible at 0.
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.hasAnimatedAppearance, self.window == nil else { return }
                self.currentProgress = self.targetProgress
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.arcLayer.strokeEnd = self.targetProgress
                CATransaction.commit()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        layoutLayers()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        layoutLayers()
        if window != nil && !hasAnimatedAppearance {
            hasAnimatedAppearance = true
            animateStroke(from: shouldAnimate ? 0 : targetProgress, to: targetProgress, duration: 0.78)
        }
    }

    func configure(
        kind: WindowKind,
        diameter: CGFloat,
        ringInset: CGFloat,
        strokeWidth: CGFloat,
        progress: Double,
        opacity: Double,
        colors: [NSColor],
        animate: Bool
    ) {
        let geometryChanged = abs(self.diameter - diameter) > 0.5
            || abs(self.ringInset - ringInset) > 0.25
            || abs(self.strokeWidth - strokeWidth) > 0.1
        let kindChanged = self.kind != kind
        let nextOpacity = Float(opacity)
        let opacityChanged = abs(self.arcOpacity - nextOpacity) > 0.005
        let clamped = CGFloat(max(0, min(1, progress)))
        let progressChanged = abs(self.targetProgress - clamped) > 0.0005

        self.kind = kind
        self.diameter = diameter
        self.ringInset = ringInset
        self.strokeWidth = strokeWidth
        self.colors = colors
        self.arcOpacity = nextOpacity
        self.shouldAnimate = animate

        if kindChanged {
            applyColors()
        }
        if geometryChanged {
            layoutLayers()
        }
        if opacityChanged {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            gradientLayer.opacity = nextOpacity
            CATransaction.commit()
        }
        if progressChanged {
            let liveFrom = arcLayer.presentation()?.strokeEnd ?? currentProgress
            targetProgress = clamped
            if hasAnimatedAppearance {
                animateStroke(from: liveFrom, to: clamped, duration: 0.55)
            } else if !shouldAnimate {
                currentProgress = clamped
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                arcLayer.strokeEnd = clamped
                CATransaction.commit()
            }
        }
    }

    private func applyColors() {
        let cgColors = (colors + [colors.first].compactMap { $0 }).map(\.cgColor)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradientLayer.colors = cgColors
        CATransaction.commit()
    }

    private func layoutLayers() {
        let side: CGFloat = (bounds.width >= 4 && bounds.height >= 4)
            ? min(bounds.width, bounds.height)
            : max(diameter, 0)
        let frame = CGRect(
            x: (bounds.width - side) / 2,
            y: (bounds.height - side) / 2,
            width: side,
            height: side
        )
        let localBounds = CGRect(x: 0, y: 0, width: side, height: side)
        let center = CGPoint(x: side / 2, y: side / 2)
        let radius = max(0, (side - ringInset * 2) / 2)

        let path = CGMutablePath()
        if radius > 0.5 {
            // Start at 12 o'clock (π/2 in non-flipped macOS coords) and sweep clockwise.
            path.addArc(
                center: center,
                radius: radius,
                startAngle: .pi / 2,
                endAngle: -.pi * 1.5,
                clockwise: true
            )
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradientLayer.isHidden = side < 4
        gradientLayer.frame = bounds.width >= 4 && bounds.height >= 4 ? frame : localBounds
        arcLayer.frame = localBounds
        arcLayer.lineWidth = strokeWidth
        arcLayer.path = path
        CATransaction.commit()
    }

    private func animateStroke(from: CGFloat, to: CGFloat, duration: CFTimeInterval) {
        currentProgress = to
        arcLayer.removeAnimation(forKey: "strokeGrow")

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arcLayer.strokeEnd = to
        CATransaction.commit()

        guard shouldAnimate, window != nil, abs(to - from) > 0.001 else { return }
        let anim = CABasicAnimation(keyPath: "strokeEnd")
        anim.fromValue = from
        anim.toValue = to
        anim.duration = duration
        anim.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.90, 0.35, 1.0)
        arcLayer.add(anim, forKey: "strokeGrow")
    }
}

private struct PetalStyle: Hashable {
    let kind: WindowKind
    let empty: Bool
    let dark: Bool
    let opacityKey: Int

    var opacity: Double { Double(opacityKey) / 1000.0 }

    var nsColors: [NSColor] {
        if empty {
            return dark
                ? [NSColor(srgbRed: 0x3B / 255.0, green: 0x42 / 255.0, blue: 0x54 / 255.0, alpha: 1),
                   NSColor(srgbRed: 0x2D / 255.0, green: 0x33 / 255.0, blue: 0x42 / 255.0, alpha: 1),
                   NSColor(srgbRed: 0x46 / 255.0, green: 0x4F / 255.0, blue: 0x66 / 255.0, alpha: 1)]
                : [NSColor(srgbRed: 0xD8 / 255.0, green: 0xDF / 255.0, blue: 0xEB / 255.0, alpha: 1),
                   NSColor(srgbRed: 0xB8 / 255.0, green: 0xC5 / 255.0, blue: 0xD8 / 255.0, alpha: 1),
                   NSColor(srgbRed: 0xE8 / 255.0, green: 0xEB / 255.0, blue: 0xF2 / 255.0, alpha: 1)]
        }
        return kind == .fiveHour
            ? [NSColor(srgbRed: 0x58 / 255.0, green: 0xD4 / 255.0, blue: 0xC3 / 255.0, alpha: 1),
               NSColor(srgbRed: 0x5A / 255.0, green: 0x93 / 255.0, blue: 0xEF / 255.0, alpha: 1),
               NSColor(srgbRed: 0x7B / 255.0, green: 0x72 / 255.0, blue: 0xEC / 255.0, alpha: 1)]
            : [NSColor(srgbRed: 0x7E / 255.0, green: 0xA8 / 255.0, blue: 0xFC / 255.0, alpha: 1),
               NSColor(srgbRed: 0x95 / 255.0, green: 0x70 / 255.0, blue: 0xEE / 255.0, alpha: 1),
               NSColor(srgbRed: 0xD3 / 255.0, green: 0x90 / 255.0, blue: 0xEC / 255.0, alpha: 1)]
    }
}

private struct BreathPetalsLayerView: NSViewRepresentable {
    let diameter: CGFloat
    let style: PetalStyle
    let phaseOffset: Double
    let animate: Bool

    func makeNSView(context: Context) -> BreathPetalsNSView {
        BreathPetalsNSView(diameter: diameter, style: style, phaseOffset: phaseOffset, animate: animate)
    }

    func updateNSView(_ nsView: BreathPetalsNSView, context: Context) {
        nsView.configure(diameter: diameter, style: style, phaseOffset: phaseOffset, animate: animate)
    }
}

/// Renders the 6 overlapping gradient petals once into a cached canonical bitmap layer and
/// drives breathing purely on the WindowServer GPU render server without resize re-rasterization.
private final class BreathPetalsNSView: NSView {
    private static var textureCache: [PetalStyle: CGImage] = [:]
    private static let canonicalSide: CGFloat = 180
    private static let canonicalScale: CGFloat = 2.0

    private let petalLayer = CALayer()
    private var diameter: CGFloat
    private var style: PetalStyle
    private var phaseOffset: Double
    private var shouldAnimate: Bool
    private var animationsInstalled = false
    private var appliedStyle: PetalStyle?

    init(diameter: CGFloat, style: PetalStyle, phaseOffset: Double, animate: Bool) {
        self.diameter = diameter
        self.style = style
        self.phaseOffset = phaseOffset
        self.shouldAnimate = animate
        let side = max(diameter, 0)
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        layer?.masksToBounds = false
        petalLayer.actions = [
            "contents": NSNull(),
            "bounds": NSNull(),
            "position": NSNull(),
            "opacity": NSNull(),
            "hidden": NSNull(),
            "transform": NSNull()
        ]
        petalLayer.contentsScale = Self.canonicalScale
        petalLayer.contentsGravity = .resizeAspect
        layer?.addSublayer(petalLayer)
        applyTextureIfNeeded()
        layoutLayer()
        syncAnimation(forceRestart: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        layoutLayer()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyTextureIfNeeded()
        layoutLayer()
        syncAnimation(forceRestart: false)
    }

    func configure(diameter: CGFloat, style: PetalStyle, phaseOffset: Double, animate: Bool) {
        let sizeChanged = abs(self.diameter - diameter) > 0.5
        let styleChanged = self.style != style
        let phaseChanged = abs(self.phaseOffset - phaseOffset) > 0.01
        let animateChanged = self.shouldAnimate != animate

        self.diameter = diameter
        self.style = style
        self.phaseOffset = phaseOffset
        self.shouldAnimate = animate

        if styleChanged {
            applyTextureIfNeeded()
        }
        if sizeChanged {
            layoutLayer()
        }
        if animateChanged || phaseChanged {
            syncAnimation(forceRestart: phaseChanged)
        }
    }

    private func layoutLayer() {
        let side: CGFloat
        let center: CGPoint
        if bounds.width >= 4 && bounds.height >= 4 {
            side = min(bounds.width, bounds.height)
            center = CGPoint(x: bounds.midX, y: bounds.midY)
        } else {
            side = max(diameter, 0)
            center = CGPoint(x: side / 2, y: side / 2)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        petalLayer.isHidden = side < 4
        petalLayer.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        petalLayer.position = center
        CATransaction.commit()
    }

    private func applyTextureIfNeeded() {
        guard appliedStyle != style else { return }
        appliedStyle = style
        guard let image = Self.cachedTexture(for: style) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        petalLayer.contents = image
        CATransaction.commit()
    }

    private static func cachedTexture(for style: PetalStyle) -> CGImage? {
        if let existing = textureCache[style] { return existing }
        let palette = style.nsColors
        guard palette.count >= 3 else { return nil }
        let side = canonicalSide
        let scale = canonicalScale
        let px = Int((side * scale).rounded())
        guard let ctx = CGContext(
            data: nil,
            width: px,
            height: px,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.scaleBy(x: scale, y: scale)
        let center = CGPoint(x: side / 2, y: side / 2)
        let petalD = side * 0.55
        let offset = side * 0.105
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        for i in 0..<6 {
            ctx.saveGState()
            ctx.translateBy(x: center.x, y: center.y)
            ctx.rotate(by: CGFloat(i) * .pi / 3)
            let rect = CGRect(x: -petalD / 2, y: offset - petalD / 2, width: petalD, height: petalD)
            ctx.addEllipse(in: rect)
            ctx.clip()
            let c1 = palette[i % 3].withAlphaComponent(style.opacity).cgColor
            let c2 = palette[(i + 1) % 3].withAlphaComponent(0.05).cgColor
            if let grad = CGGradient(colorsSpace: colorSpace, colors: [c1, c2] as CFArray, locations: [0, 1]) {
                ctx.drawLinearGradient(
                    grad,
                    start: CGPoint(x: rect.minX, y: rect.maxY),
                    end: CGPoint(x: rect.maxX, y: rect.minY),
                    options: []
                )
            }
            ctx.restoreGState()
        }

        guard let cgImage = ctx.makeImage() else { return nil }
        textureCache[style] = cgImage
        return cgImage
    }

    private func syncAnimation(forceRestart: Bool) {
        let active = shouldAnimate && window != nil
        if !active {
            if animationsInstalled || petalLayer.animation(forKey: "breatheScale") != nil {
                petalLayer.removeAnimation(forKey: "breatheScale")
                petalLayer.removeAnimation(forKey: "breatheRotate")
                animationsInstalled = false
            }
            return
        }
        if animationsInstalled && !forceRestart { return }
        if forceRestart {
            petalLayer.removeAnimation(forKey: "breatheScale")
            petalLayer.removeAnimation(forKey: "breatheRotate")
        }
        let now = CACurrentMediaTime() - phaseOffset

        let scaleAnim = CABasicAnimation(keyPath: "transform.scale")
        scaleAnim.fromValue = 0.94
        scaleAnim.toValue = 1.06
        scaleAnim.duration = 3.0
        scaleAnim.autoreverses = true
        scaleAnim.repeatCount = .infinity
        scaleAnim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        scaleAnim.beginTime = now
        scaleAnim.isRemovedOnCompletion = false

        let rotAnim = CABasicAnimation(keyPath: "transform.rotation.z")
        rotAnim.fromValue = -0.24
        rotAnim.toValue = 0.24
        rotAnim.duration = 3.6
        rotAnim.autoreverses = true
        rotAnim.repeatCount = .infinity
        rotAnim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        rotAnim.beginTime = now
        rotAnim.isRemovedOnCompletion = false

        petalLayer.add(scaleAnim, forKey: "breatheScale")
        petalLayer.add(rotAnim, forKey: "breatheRotate")
        animationsInstalled = true
    }
}
