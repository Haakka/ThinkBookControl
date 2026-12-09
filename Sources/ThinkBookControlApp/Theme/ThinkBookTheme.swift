import AppKit
import Charts
import SwiftUI
import ThinkBookShared

// MARK: - Design System Tokens (ThinkBook Design System v2.0)

enum TBSpacing {
    static let page: CGFloat = 20
    static let section: CGFloat = 14
    static let cardPadding: CGFloat = 14
    static let compactCardPadding: CGFloat = 12
    static let gridGap: CGFloat = 12
    static let controlGap: CGFloat = 8
    static let tightGap: CGFloat = 6
}

enum TBRadius {
    static let card: CGFloat = 12
    static let nested: CGFloat = 8
    static let chip: CGFloat = 8
}

enum TBFont {
    static let pageTitle = Font.system(size: 20, weight: .bold)
    static let pageSubtitle = Font.system(size: 12)
    static let sectionTitle = Font.system(size: 13, weight: .semibold)
    static let heroMetric = Font.system(size: 26, weight: .bold, design: .rounded)
    static let compactMetric = Font.system(size: 17, weight: .semibold, design: .rounded)
    static let kpiHero = heroMetric
    static let kpiHeroCompact = Font.system(size: 21, weight: .bold, design: .rounded)
    static let body = Font.system(size: 12.5)
    static let caption = Font.system(size: 11, weight: .medium)
    static let micro = Font.system(size: 10, weight: .medium)
    static let mono = Font.system(size: 11, weight: .semibold, design: .monospaced)
}

// MARK: - Hardware Subsystems (6 Vibrant Semantic Palettes)

enum TBSubsystem: String, CaseIterable, Identifiable, Sendable {
    case cpu
    case gpu
    case memory
    case disk
    case network
    case power

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cpu: "CPU 处理器"
        case .gpu: "GPU 显卡"
        case .memory: "内存"
        case .disk: "磁盘存储"
        case .network: "网络"
        case .power: "电池与电源"
        }
    }

    var shortTitle: String {
        switch self {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .memory: "内存"
        case .disk: "磁盘"
        case .network: "网络"
        case .power: "电池"
        }
    }

    var icon: String {
        switch self {
        case .cpu: "cpu.fill"
        case .gpu: "display.2"
        case .memory: "memorychip.fill"
        case .disk: "internaldrive.fill"
        case .network: "network"
        case .power: "bolt.batteryblock.fill"
        }
    }

    func color(_ scheme: ColorScheme) -> Color {
        TBColor.subsystemPrimary(self, scheme: scheme)
    }

    func companion(_ scheme: ColorScheme) -> Color {
        TBColor.subsystemCompanion(self, scheme: scheme)
    }

    func gradient(_ scheme: ColorScheme) -> LinearGradient {
        LinearGradient(
            colors: [color(scheme), companion(scheme)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

// MARK: - AppAppearanceMode UI Bridging

extension AppAppearanceMode {
    var colorScheme: ColorScheme? {
        switch self {
        case .light: .light
        case .dark: .dark
        case .system: nil
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case .system: nil
        }
    }
}

// MARK: - ThinkBook Color System v2.0

enum TBColor {
    static func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1.0) -> Color {
        Color(.sRGB, red: r / 255.0, green: g / 255.0, blue: b / 255.0, opacity: a)
    }

    static func nsRGB(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> NSColor {
        NSColor(srgbRed: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: a)
    }

    /// Main detail canvas (`#F5F6F9` Light / `#111318` Dark). Pure opaque surface for 240Hz scrolling.
    static func canvas(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(17, 19, 24) : rgb(245, 246, 249)
    }

    /// Sidebar surface (`#F5F6F8` Light / `#16181E` Dark).
    static func sidebar(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(22, 24, 30) : rgb(245, 246, 248)
    }

    /// Primary elevated card surface (`#FFFFFF` Light / `#1B1E26` Dark).
    static func card(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(27, 30, 38) : rgb(255, 255, 255)
    }

    /// Nested inset slot / segmented track (`#EFF1F5` Light / `#242833` Dark).
    static func inset(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(36, 40, 51) : rgb(239, 241, 245)
    }

    /// Alias kept for existing views.
    static func nested(_ scheme: ColorScheme) -> Color {
        inset(scheme)
    }

    /// Row / icon hover tint (`black 4%` Light / `white 6%` Dark).
    static func hover(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.04)
    }

    /// Popover opaque high-contrast canvas (`#F5F6F9` Light / `#16181E` Dark).
    static func popoverCanvas(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(22, 24, 30) : rgb(245, 246, 249)
    }

    /// Popover header/bar (`#FFFFFF` Light / `#1B1E26` Dark).
    static func popoverBar(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(27, 30, 38) : rgb(255, 255, 255)
    }

    /// Standalone pill/chip surface (`#FFFFFF` Light / `#242833` Dark).
    static func pill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(36, 40, 51) : rgb(255, 255, 255)
    }

    /// Subtle 0.75px neutral card border (`black 6%` Light / `white 8%` Dark).
    static func border(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
    }

    /// Focused/hovered border.
    static func borderStrong(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.14)
    }

    /// Hairline divider between sidebar, groups, and header bars.
    static func divider(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.08) : rgb(226, 232, 240)
    }

    /// High-contrast primary ink.
    static func textPrimary(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(243, 246, 250) : rgb(17, 24, 39)
    }

    /// Crisp secondary ink.
    static func textSecondary(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(152, 164, 184) : rgb(82, 96, 113)
    }

    /// Subtle tertiary ink.
    static func textTertiary(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(107, 119, 140) : rgb(138, 150, 168)
    }

    /// Light reference grid lines (`black 6%` / `white 7%`).
    static func gridLine(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.06)
    }

    /// Progress track background.
    static func track(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.10) : rgb(226, 232, 240)
    }

    /// Subsystem primary vibrant accent color.
    static func subsystemPrimary(_ subsystem: TBSubsystem, scheme: ColorScheme) -> Color {
        switch subsystem {
        case .cpu:
            scheme == .dark ? rgb(59, 158, 255) : rgb(0, 122, 255)
        case .gpu:
            scheme == .dark ? rgb(30, 227, 181) : rgb(0, 179, 134)
        case .memory:
            scheme == .dark ? rgb(162, 123, 255) : rgb(124, 77, 255)
        case .disk:
            scheme == .dark ? rgb(255, 184, 48) : rgb(245, 158, 11)
        case .network:
            scheme == .dark ? rgb(52, 211, 153) : rgb(16, 185, 129)
        case .power:
            scheme == .dark ? rgb(48, 209, 88) : rgb(52, 199, 89)
        }
    }

    /// Subsystem gradient companion color.
    static func subsystemCompanion(_ subsystem: TBSubsystem, scheme: ColorScheme) -> Color {
        switch subsystem {
        case .cpu: rgb(90, 200, 250)
        case .gpu: rgb(50, 215, 210)
        case .memory: rgb(191, 90, 242)
        case .disk: rgb(255, 159, 10)
        case .network: rgb(14, 165, 233)
        case .power: rgb(34, 197, 94)
        }
    }

    /// Adaptive AppKit NSColor for opaque window backgrounds so there is zero flash on open or resize.
    static func canvasNSColor(for mode: AppAppearanceMode) -> NSColor {
        let light = nsRGB(245, 246, 249)
        let dark = nsRGB(17, 19, 24)
        switch mode {
        case .light:
            return light
        case .dark:
            return dark
        case .system:
            return NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return isDark ? dark : light
            }
        }
    }

    static func popoverCanvasNSColor(for mode: AppAppearanceMode) -> NSColor {
        let light = nsRGB(245, 246, 249)
        let dark = nsRGB(22, 24, 30)
        switch mode {
        case .light:
            return light
        case .dark:
            return dark
        case .system:
            return NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return isDark ? dark : light
            }
        }
    }

    static func popoverBarNSColor(for mode: AppAppearanceMode) -> NSColor {
        let light = nsRGB(255, 255, 255)
        let dark = nsRGB(27, 30, 38)
        switch mode {
        case .light:
            return light
        case .dark:
            return dark
        case .system:
            return NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return isDark ? dark : light
            }
        }
    }
}

// MARK: - ThinkBookTheme

enum ThinkBookTheme {
    // MARK: - Thermal Color Scale (<58 / 58..<77 / 77..<89 / >=89)

    static func thermalColor(for celsius: Double?) -> Color {
        guard let celsius else { return .secondary }
        switch celsius {
        case ..<58:
            return TBColor.rgb(14, 165, 233)   // Cool Sky #0EA5E9
        case 58..<77:
            return TBColor.rgb(34, 197, 94)    // Comfortable Green #22C55E
        case 77..<89:
            return TBColor.rgb(245, 158, 11)   // Warm Amber #F59E0B
        default:
            return TBColor.rgb(239, 68, 68)    // Hot Red #EF4444
        }
    }

    static func thermalNSColor(for celsius: Double?) -> NSColor {
        guard let celsius else { return .secondaryLabelColor }
        switch celsius {
        case ..<58:
            return TBColor.nsRGB(14, 165, 233)
        case 58..<77:
            return TBColor.nsRGB(34, 197, 94)
        case 77..<89:
            return TBColor.nsRGB(245, 158, 11)
        default:
            return TBColor.nsRGB(239, 68, 68)
        }
    }

    // MARK: - Mode Appearance

    struct ModeAppearance {
        let id: String
        let title: String
        let shortTag: String
        let subtitle: String
        let icon: String
        let accent: Color
        let secondaryAccent: Color

        var gradient: LinearGradient {
            LinearGradient(
                colors: [accent, secondaryAccent],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    static func appearance(for profile: ScenarioProfile) -> ModeAppearance {
        appearance(forProfileID: profile.id, customName: profile.name, tuning: profile.cpuTuning)
    }

    static func appearance(
        forProfileID id: String,
        customName: String? = nil,
        tuning: CpuTuningConfig? = nil
    ) -> ModeAppearance {
        switch id {
        case ScenarioProfile.eco.id:
            return ModeAppearance(
                id: id,
                title: "省电",
                shortTag: "ECO",
                subtitle: "静音低耗 · 续航优先",
                icon: "leaf.fill",
                accent: TBColor.rgb(34, 197, 94),
                secondaryAccent: TBColor.rgb(20, 184, 166)
            )
        case ScenarioProfile.office.id:
            return ModeAppearance(
                id: id,
                title: "办公",
                shortTag: "OFFICE",
                subtitle: "轻量静音 · 日常办公",
                icon: "laptopcomputer",
                accent: TBColor.rgb(0, 122, 255),
                secondaryAccent: TBColor.rgb(56, 189, 248)
            )
        case ScenarioProfile.smart.id:
            return ModeAppearance(
                id: id,
                title: "智能",
                shortTag: "SMART",
                subtitle: "均衡响应 · 全能主力",
                icon: "gauge.with.dots.needle.50percent",
                accent: TBColor.rgb(88, 86, 214),
                secondaryAccent: TBColor.rgb(59, 130, 246)
            )
        case ScenarioProfile.beast.id:
            return ModeAppearance(
                id: id,
                title: "野兽",
                shortTag: "BEAST",
                subtitle: "满血释放 · 强劲散热",
                icon: "flame.fill",
                accent: TBColor.rgb(255, 107, 0),
                secondaryAccent: TBColor.rgb(255, 59, 48)
            )
        case ScenarioProfile.auto.id:
            return ModeAppearance(
                id: id,
                title: "原厂托管",
                shortTag: "AUTO",
                subtitle: "释放租约 · EC 接管",
                icon: "shield.lefthalf.filled",
                accent: TBColor.rgb(100, 116, 139),
                secondaryAccent: TBColor.rgb(71, 85, 105)
            )
        default:
            let powerSummary: String
            if let tuning {
                powerSummary = "\(plainInt(tuning.stapmW))/\(plainInt(tuning.slowW))/\(plainInt(tuning.fastW))W · \(plainInt(tuning.tctlC))°C"
            } else {
                powerSummary = "自定义温控曲线"
            }
            return ModeAppearance(
                id: id,
                title: customName ?? id,
                shortTag: "CUSTOM",
                subtitle: powerSummary,
                icon: "slider.horizontal.3",
                accent: TBColor.rgb(124, 77, 255),
                secondaryAccent: TBColor.rgb(88, 86, 214)
            )
        }
    }

    static func powerSpecSummary(for profile: ScenarioProfile) -> String {
        if profile.isFactoryAuto {
            return "EC 原厂策略"
        }
        guard let tuning = profile.cpuTuning else {
            return "仅风扇曲线"
        }
        return "\(plainInt(tuning.stapmW))/\(plainInt(tuning.slowW))/\(plainInt(tuning.fastW))W · \(plainInt(tuning.tctlC))°C"
    }

    // MARK: - Cooperative Mode & Health Visual Helpers

    static func cooperativeRegimeColor(_ regime: CooperativeRegime) -> Color {
        switch regime {
        case .disabled: .secondary
        case .suspended: .orange
        case .idle: TBColor.rgb(14, 165, 233)
        case .cpuHeavy: TBColor.rgb(0, 122, 255)
        case .gpuHeavy: TBColor.rgb(0, 179, 134)
        case .combinedLoad: TBColor.rgb(88, 86, 214)
        case .thermalSaturated: TBColor.rgb(239, 68, 68)
        case .battery: TBColor.rgb(34, 197, 94)
        }
    }

    static func cooperativeRegimeIcon(_ regime: CooperativeRegime) -> String {
        switch regime {
        case .disabled: "circle.slash"
        case .suspended: "pause.circle.fill"
        case .idle: "sparkles"
        case .cpuHeavy: "cpu.fill"
        case .gpuHeavy: "display.2"
        case .combinedLoad: "arrow.triangle.2.circlepath"
        case .thermalSaturated: "flame.fill"
        case .battery: "leaf.fill"
        }
    }

    static func cooperativeRegimeShortTag(_ regime: CooperativeRegime) -> String {
        switch regime {
        case .disabled: "关"
        case .suspended: "让权"
        case .idle: "空闲"
        case .cpuHeavy: "CPU"
        case .gpuHeavy: "GPU"
        case .combinedLoad: "双烤"
        case .thermalSaturated: "热限"
        case .battery: "电池"
        }
    }

    static func cooperativePolicyColor(_ policy: CooperativePolicy) -> Color {
        switch policy {
        case .balanced: TBColor.rgb(88, 86, 214)
        case .gpuPriority: TBColor.rgb(0, 179, 134)
        case .cpuPriority: TBColor.rgb(0, 122, 255)
        case .quietSkin: TBColor.rgb(20, 184, 166)
        }
    }

    static func cooperativePolicyIcon(_ policy: CooperativePolicy) -> String {
        switch policy {
        case .balanced: "scale.3d"
        case .gpuPriority: "display.2"
        case .cpuPriority: "cpu"
        case .quietSkin: "thermometer.snowflake"
        }
    }

    static func healthGradeColor(_ grade: HealthGrade) -> Color {
        switch grade {
        case .healthy: TBColor.rgb(34, 197, 94)
        case .degraded: TBColor.rgb(245, 158, 11)
        case .faulted: TBColor.rgb(239, 68, 68)
        }
    }

    static func healthGradeTitle(_ grade: HealthGrade) -> String {
        switch grade {
        case .healthy: "健康"
        case .degraded: "降级"
        case .faulted: "故障"
        }
    }

    static func healthGradeIcon(_ grade: HealthGrade) -> String {
        switch grade {
        case .healthy: "checkmark.shield.fill"
        case .degraded: "exclamationmark.shield.fill"
        case .faulted: "xmark.shield.fill"
        }
    }

    static func throttleReasonsDescription(_ mask: UInt32?) -> String {
        guard let mask, mask != 0 else { return "无限频 · 全速释放" }
        var reasons: [String] = []
        if mask & 0x0001 != 0 { reasons.append("GPU 空闲降频") }
        if mask & 0x0002 != 0 { reasons.append("应用时钟上限") }
        if mask & 0x0004 != 0 { reasons.append("TGP 功耗墙") }
        if mask & 0x0008 != 0 { reasons.append("硬件慢降频") }
        if mask & 0x0010 != 0 { reasons.append("软件温控墙") }
        if mask & 0x0020 != 0 { reasons.append("显存/供电保护") }
        if mask & 0x0040 != 0 { reasons.append("硬件温控保护") }
        if mask & 0x0080 != 0 { reasons.append("SLI/同步限制") }
        if mask & 0x8000_0000 != 0 { reasons.append("P-State 空闲节能") }
        if reasons.isEmpty {
            return String(format: "限频掩码 0x%08X", mask)
        }
        return reasons.joined(separator: " · ")
    }

    // MARK: - Plain Numeric & Telemetry Formatting (No Thousands Commas)

    static func plainInt(_ value: Int?) -> String {
        guard let value else { return "—" }
        return String(value)
    }

    static func plainInt(_ value: Int) -> String {
        String(value)
    }

    static func plainInt(_ value: UInt32) -> String {
        String(value)
    }

    static func plainInt(_ value: UInt64) -> String {
        String(value)
    }

    static func signedInt(_ value: Int) -> String {
        value > 0 ? "+\(String(value))" : String(value)
    }

    static func rpmPair(_ fan1: Int?, _ fan2: Int?) -> String {
        "\(plainInt(fan1)) / \(plainInt(fan2))"
    }

    static func tempString(_ temp: Double?) -> String {
        guard let temp, temp.isFinite else { return "—" }
        return "\(String(Int(temp.rounded())))°C"
    }

    static func compactTemp(_ temp: Double?) -> String {
        guard let temp, temp.isFinite else { return "--°" }
        return "\(String(Int(temp.rounded())))°"
    }

    static func compactRPM(_ rpm: Int?) -> String {
        guard let rpm else { return "--" }
        if rpm == 0 { return "0" }
        if rpm < 1000 { return String(rpm) }
        return String(format: "%.1fk", Double(rpm) / 1000.0)
    }

    static func rpmString(_ rpm: Int?) -> String {
        guard let rpm else { return "—" }
        return "\(String(rpm)) RPM"
    }

    static func wattsString(_ watts: Double?) -> String {
        guard let watts, watts.isFinite else { return "—" }
        return String(format: "%.1f W", watts)
    }

    static func compactWatts(_ watts: Double?) -> String {
        guard let watts, watts.isFinite else { return "--W" }
        return "\(String(Int(watts.rounded())))W"
    }

    static func durationSummary(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        if minutes > 0 {
            return "\(minutes)m \(secs)s"
        }
        return "\(secs)s"
    }

    static func coHexString(_ co: Int) -> String {
        let clamped = max(-25, min(0, co))
        return clamped == 0 ? "0" : String(format: "0x%X", 0x100000 + clamped)
    }

    static func remainingSeconds(until date: Date, now: Date = Date()) -> Int {
        max(0, Int(ceil(date.timeIntervalSince(now))))
    }

    static func pStateColor(_ pState: String?) -> Color {
        guard let pState else { return .secondary }
        if pState == "P0" || pState == "P1" || pState == "P2" { return .orange }
        if pState == "P3" || pState == "P4" || pState == "P5" { return .blue }
        if pState == "P8" || pState == "P10" || pState == "P12" { return .teal }
        return .secondary
    }
}

// MARK: - 240Hz-Safe Pure Neutral Card & Pill Surfaces (Zero Offscreen Shadow Passes)

struct TahoeCardSurface: ViewModifier {
    var cornerRadius: CGFloat = TBRadius.card
    var tint: Color?
    var highlighted: Bool = false
    var interactive: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let isDark = colorScheme == .dark

        content
            .background {
                ZStack {
                    shape.fill(TBColor.card(colorScheme))
                    if highlighted, let tint {
                        shape.fill(tint.opacity(isDark ? 0.14 : 0.07))
                    }
                }
            }
            .overlay {
                shape.strokeBorder(
                    borderColor(isDark: isDark),
                    lineWidth: highlighted ? 1.25 : 0.75
                )
            }
    }

    private func borderColor(isDark: Bool) -> Color {
        if highlighted, let tint {
            return tint.opacity(isDark ? 0.65 : 0.48)
        }
        return TBColor.border(colorScheme)
    }
}

struct TBNestedSurface: ViewModifier {
    var cornerRadius: CGFloat = TBRadius.nested
    var tint: Color? = nil

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let isDark = colorScheme == .dark
        content
            .background {
                if let tint {
                    ZStack {
                        shape.fill(TBColor.inset(colorScheme))
                        shape.fill(tint.opacity(isDark ? 0.14 : 0.08))
                    }
                } else {
                    shape.fill(TBColor.inset(colorScheme))
                }
            }
            .overlay {
                shape.strokeBorder(
                    tint.map { $0.opacity(isDark ? 0.36 : 0.25) } ?? TBColor.border(colorScheme),
                    lineWidth: 0.75
                )
            }
    }
}

struct TahoeGlassPillSurface: ViewModifier {
    var tint: Color?
    var interactive: Bool = true
    var cornerRadius: CGFloat? = nil

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark

        Group {
            if let cornerRadius {
                let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                content
                    .background { pillFill(shape: shape, isDark: isDark) }
                    .overlay {
                        shape.strokeBorder(
                            pillBorder(isDark: isDark),
                            lineWidth: tint != nil ? 1.0 : 0.75
                        )
                    }
            } else {
                let shape = Capsule()
                content
                    .background { pillFill(shape: shape, isDark: isDark) }
                    .overlay {
                        shape.strokeBorder(
                            pillBorder(isDark: isDark),
                            lineWidth: tint != nil ? 1.0 : 0.75
                        )
                    }
            }
        }
    }

    @ViewBuilder
    private func pillFill<S: Shape>(shape: S, isDark: Bool) -> some View {
        ZStack {
            shape.fill(TBColor.pill(colorScheme))
            if let tint {
                shape.fill(tint.opacity(isDark ? 0.16 : 0.10))
            }
        }
    }

    private func pillBorder(isDark: Bool) -> Color {
        if let tint {
            return tint.opacity(isDark ? 0.42 : 0.30)
        }
        return TBColor.border(colorScheme)
    }
}

extension View {
    func tahoeCard(
        cornerRadius: CGFloat = TBRadius.card,
        tint: Color? = nil,
        highlighted: Bool = false,
        interactive: Bool = false
    ) -> some View {
        modifier(
            TahoeCardSurface(
                cornerRadius: cornerRadius,
                tint: tint,
                highlighted: highlighted,
                interactive: interactive
            )
        )
    }

    func tbNestedSurface(
        cornerRadius: CGFloat = TBRadius.nested,
        tint: Color? = nil
    ) -> some View {
        modifier(TBNestedSurface(cornerRadius: cornerRadius, tint: tint))
    }

    func tahoeGlassPill(
        tint: Color? = nil,
        interactive: Bool = true,
        cornerRadius: CGFloat? = nil
    ) -> some View {
        modifier(TahoeGlassPillSurface(tint: tint, interactive: interactive, cornerRadius: cornerRadius))
    }

    /// Enforces hard clipping of Swift Charts marks inside the plot area so spikes never bleed into axes or card chrome.
    func tbClippedPlot() -> some View {
        self.chartPlotStyle { plot in
            plot.clipped()
        }
    }
}

// MARK: - v2.0 Unified Component Kit

/// Vibrant Apple System Settings-style rounded icon badge (vertical top 100% -> bottom 85% gradient).
struct TBIconBadge: View {
    let symbol: String
    let color: Color
    var companionColor: Color? = nil
    var size: CGFloat = 30
    var cornerRadius: CGFloat = 8

    var body: some View {
        let bottom = companionColor ?? color.opacity(0.85)
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [color, bottom],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            Image(systemName: symbol)
                .font(.system(size: size * 0.48, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .fixedSize()
    }
}

/// Smooth spring-animated segmented pill using `matchedGeometryEffect`.
struct TBSegmentedPill<Option: Hashable, Content: View>: View {
    struct Item: Identifiable {
        let value: Option
        var id: Option { value }
    }

    let options: [Option]
    @Binding var selection: Option
    var activeGradient: ((Option) -> LinearGradient?)? = nil
    var horizontalPadding: CGFloat = 10
    var verticalPadding: CGFloat = 5
    var cornerRadius: CGFloat = TBRadius.nested
    @ViewBuilder let label: (Option, Bool) -> Content

    @Namespace private var namespace
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isSelected = selection == option
                let gradient = activeGradient?(option)
                Button {
                    guard selection != option else { return }
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                        selection = option
                    }
                } label: {
                    label(option, isSelected)
                        .foregroundStyle(
                            isSelected
                                ? (gradient != nil ? Color.white : TBColor.textPrimary(colorScheme))
                                : TBColor.textSecondary(colorScheme)
                        )
                        .padding(.horizontal, horizontalPadding)
                        .padding(.vertical, verticalPadding)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                        .background {
                            if isSelected {
                                let shape = RoundedRectangle(cornerRadius: max(6, cornerRadius - 2), style: .continuous)
                                if let gradient {
                                    shape
                                        .fill(gradient)
                                        .matchedGeometryEffect(id: "tbSegmentedPillThumb", in: namespace)
                                } else {
                                    shape
                                        .fill(TBColor.card(colorScheme))
                                        .overlay {
                                            shape.strokeBorder(TBColor.border(colorScheme), lineWidth: 0.6)
                                        }
                                        .matchedGeometryEffect(id: "tbSegmentedPillThumb", in: namespace)
                                }
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(TBColor.inset(colorScheme), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(TBColor.border(colorScheme), lineWidth: 0.75)
        }
    }
}

/// High-refresh-rate Metal-backed Canvas sparkline (`1.75pt` smooth curve + `24% -> 0%` vertical gradient fill).
struct TBSparkline: View, Equatable {
    let values: [Double]
    var secondaryValues: [Double]? = nil
    let color: Color
    var secondaryColor: Color? = nil
    var minBound: Double? = nil
    var maxBound: Double? = nil
    var lineWidth: CGFloat = 1.75

    static func == (lhs: TBSparkline, rhs: TBSparkline) -> Bool {
        lhs.values == rhs.values
            && lhs.secondaryValues == rhs.secondaryValues
            && lhs.minBound == rhs.minBound
            && lhs.maxBound == rhs.maxBound
            && lhs.lineWidth == rhs.lineWidth
            && lhs.color == rhs.color
            && lhs.secondaryColor == rhs.secondaryColor
    }

    var body: some View {
        Canvas(opaque: false, rendersAsynchronously: false) { context, size in
            guard size.width > 2, size.height > 2 else { return }
            let primary = values.filter(\.isFinite)
            guard primary.count >= 2 else { return }

            let secondary = secondaryValues?.filter(\.isFinite) ?? []
            let combined = primary + secondary
            let rawMin = minBound ?? (combined.min() ?? 0)
            let rawMax = maxBound ?? (combined.max() ?? 100)
            let span = max(1e-3, rawMax - rawMin)

            func points(for series: [Double]) -> [CGPoint] {
                let count = series.count
                guard count >= 2 else { return [] }
                let stepX = size.width / CGFloat(count - 1)
                let padY: CGFloat = 2
                let usableH = max(1, size.height - padY * 2)
                return series.enumerated().map { idx, val in
                    let norm = min(1, max(0, (val - rawMin) / span))
                    let x = CGFloat(idx) * stepX
                    let y = padY + usableH * (1 - CGFloat(norm))
                    return CGPoint(x: x, y: y)
                }
            }

            func smoothPath(from pts: [CGPoint]) -> Path {
                var path = Path()
                guard let first = pts.first else { return path }
                path.move(to: first)
                if pts.count == 2 {
                    path.addLine(to: pts[1])
                    return path
                }
                for i in 0..<(pts.count - 1) {
                    let p0 = i > 0 ? pts[i - 1] : pts[i]
                    let p1 = pts[i]
                    let p2 = pts[i + 1]
                    let p3 = (i + 2 < pts.count) ? pts[i + 2] : pts[i + 1]
                    let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6.0, y: p1.y + (p2.y - p0.y) / 6.0)
                    let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6.0, y: p2.y - (p3.y - p1.y) / 6.0)
                    path.addCurve(to: p2, control1: c1, control2: c2)
                }
                return path
            }

            let pts = points(for: primary)
            let strokePath = smoothPath(from: pts)

            var areaPath = strokePath
            if let last = pts.last, let first = pts.first {
                areaPath.addLine(to: CGPoint(x: last.x, y: size.height))
                areaPath.addLine(to: CGPoint(x: first.x, y: size.height))
                areaPath.closeSubpath()
                context.fill(
                    areaPath,
                    with: .linearGradient(
                        Gradient(colors: [color.opacity(0.24), color.opacity(0.0)]),
                        startPoint: CGPoint(x: 0, y: 0),
                        endPoint: CGPoint(x: 0, y: size.height)
                    )
                )
            }

            context.stroke(
                strokePath,
                with: .color(color),
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
            )

            if secondary.count >= 2, let secondaryColor {
                let sPts = points(for: secondary)
                let sPath = smoothPath(from: sPts)
                context.stroke(
                    sPath,
                    with: .color(secondaryColor),
                    style: StrokeStyle(lineWidth: max(1.25, lineWidth - 0.25), lineCap: .round, lineJoin: .round)
                )
            }
        }
    }
}

/// macOS System Settings-style grouped form container with inset dividers.
struct TBSettingsGroup<Content: View>: View {
    var title: String? = nil
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                Text(title)
                    .font(TBFont.caption)
                    .foregroundStyle(TBColor.textSecondary(colorScheme))
                    .padding(.horizontal, 4)
            }
            VStack(spacing: 0) {
                content()
            }
            .tahoeCard(cornerRadius: TBRadius.card)
        }
    }
}

struct TBSettingsRow<Trailing: View>: View {
    let icon: String
    let badgeColor: Color
    var companionColor: Color? = nil
    let title: String
    var subtitle: String? = nil
    var showDivider: Bool = true
    @ViewBuilder let trailing: () -> Trailing

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                TBIconBadge(
                    symbol: icon,
                    color: badgeColor,
                    companionColor: companionColor,
                    size: 26,
                    cornerRadius: 7
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(TBFont.body)
                        .foregroundStyle(TBColor.textPrimary(colorScheme))
                    if let subtitle {
                        Text(subtitle)
                            .font(TBFont.caption)
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 12)

                trailing()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            if showDivider {
                Rectangle()
                    .fill(TBColor.divider(colorScheme))
                    .frame(height: 1)
                    .padding(.leading, 52)
            }
        }
    }
}

struct TahoeGlassGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = 8, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        content()
    }
}

struct CircularCountdownRing: View {
    let progress: Double
    let lineWidth: CGFloat
    let color: Color

    var body: some View {
        ZStack {
            Circle()
                .stroke(color.opacity(0.22), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0, min(1, progress)))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

// MARK: - Unified Reusable Components

struct TBStatusPill: View {
    let text: String
    var icon: String? = nil
    var color: Color = .secondary
    var compact: Bool = false

    init(_ text: String, icon: String? = nil, color: Color = .secondary, compact: Bool = false) {
        self.text = text
        self.icon = icon
        self.color = color
        self.compact = compact
    }

    var body: some View {
        HStack(spacing: compact ? 3 : 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: compact ? 9 : 10, weight: .semibold))
            }
            Text(text)
                .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, compact ? 6 : 7.5)
        .padding(.vertical, compact ? 2 : 3)
        .background(color.opacity(0.14), in: Capsule())
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct TBPageHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.colorScheme) private var colorScheme

    init(
        title: String,
        subtitle: String,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(TBFont.pageTitle)
                    .foregroundStyle(TBColor.textPrimary(colorScheme))
                    .lineLimit(1)
                Text(subtitle)
                    .font(TBFont.pageSubtitle)
                    .foregroundStyle(TBColor.textSecondary(colorScheme))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 12)
            trailing()
        }
    }
}

extension TBPageHeader where Trailing == EmptyView {
    init(title: String, subtitle: String) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

struct TBSectionCard<HeaderTrailing: View, Content: View>: View {
    let title: String
    var icon: String? = nil
    var subtitle: String? = nil
    var tint: Color? = nil
    var badgeColor: Color? = nil
    var badgeCompanionColor: Color? = nil
    var highlighted: Bool = false
    var padding: CGFloat = TBSpacing.cardPadding
    @ViewBuilder let headerTrailing: () -> HeaderTrailing
    @ViewBuilder let content: () -> Content

    init(
        title: String,
        icon: String? = nil,
        subtitle: String? = nil,
        tint: Color? = nil,
        badgeColor: Color? = nil,
        badgeCompanionColor: Color? = nil,
        highlighted: Bool = false,
        padding: CGFloat = TBSpacing.cardPadding,
        @ViewBuilder headerTrailing: @escaping () -> HeaderTrailing,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.icon = icon
        self.subtitle = subtitle
        self.tint = tint
        self.badgeColor = badgeColor
        self.badgeCompanionColor = badgeCompanionColor
        self.highlighted = highlighted
        self.padding = padding
        self.headerTrailing = headerTrailing
        self.content = content
    }

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                if let badgeColor, let icon {
                    TBIconBadge(
                        symbol: icon,
                        color: badgeColor,
                        companionColor: badgeCompanionColor,
                        size: 30,
                        cornerRadius: 8
                    )
                }

                VStack(alignment: .leading, spacing: 2) {
                    if let icon, badgeColor == nil {
                        Label(title, systemImage: icon)
                            .font(TBFont.sectionTitle)
                            .foregroundStyle(highlighted && tint != nil ? tint! : TBColor.textPrimary(colorScheme))
                    } else {
                        Text(title)
                            .font(TBFont.sectionTitle)
                            .foregroundStyle(highlighted && tint != nil ? tint! : TBColor.textPrimary(colorScheme))
                    }
                    if let subtitle {
                        Text(subtitle)
                            .font(TBFont.caption)
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                headerTrailing()
            }

            content()
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tahoeCard(cornerRadius: TBRadius.card, tint: tint, highlighted: highlighted)
    }
}

extension TBSectionCard where HeaderTrailing == EmptyView {
    init(
        title: String,
        icon: String? = nil,
        subtitle: String? = nil,
        tint: Color? = nil,
        badgeColor: Color? = nil,
        badgeCompanionColor: Color? = nil,
        highlighted: Bool = false,
        padding: CGFloat = TBSpacing.cardPadding,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            title: title,
            icon: icon,
            subtitle: subtitle,
            tint: tint,
            badgeColor: badgeColor,
            badgeCompanionColor: badgeCompanionColor,
            highlighted: highlighted,
            padding: padding,
            headerTrailing: { EmptyView() },
            content: content
        )
    }
}

/// Equal-height 3-zone KPI metric card (Header -> Hero + optional micro-bar -> Divider + single-line Footer).
struct TBKpiTile<Badge: View, Secondary: View, FooterLeading: View, FooterTrailing: View>: View {
    let icon: String
    let title: String
    let heroValue: String
    var heroUnit: String? = nil
    var heroColor: Color = .primary
    var compactHero: Bool = false
    var tint: Color? = nil
    var badgeColor: Color? = nil
    var highlighted: Bool = false
    var progress: Double? = nil
    var progressColor: Color = .cyan
    var progressLeadingText: String? = nil
    var progressTrailingText: String? = nil

    @ViewBuilder let badge: () -> Badge
    @ViewBuilder let secondary: () -> Secondary
    @ViewBuilder let footerLeading: () -> FooterLeading
    @ViewBuilder let footerTrailing: () -> FooterTrailing

    init(
        icon: String,
        title: String,
        heroValue: String,
        heroUnit: String? = nil,
        heroColor: Color = .primary,
        compactHero: Bool = false,
        tint: Color? = nil,
        badgeColor: Color? = nil,
        highlighted: Bool = false,
        progress: Double? = nil,
        progressColor: Color = .cyan,
        progressLeadingText: String? = nil,
        progressTrailingText: String? = nil,
        @ViewBuilder badge: @escaping () -> Badge,
        @ViewBuilder secondary: @escaping () -> Secondary,
        @ViewBuilder footerLeading: @escaping () -> FooterLeading,
        @ViewBuilder footerTrailing: @escaping () -> FooterTrailing
    ) {
        self.icon = icon
        self.title = title
        self.heroValue = heroValue
        self.heroUnit = heroUnit
        self.heroColor = heroColor
        self.compactHero = compactHero
        self.tint = tint
        self.badgeColor = badgeColor
        self.highlighted = highlighted
        self.progress = progress
        self.progressColor = progressColor
        self.progressLeadingText = progressLeadingText
        self.progressTrailingText = progressTrailingText
        self.badge = badge
        self.secondary = secondary
        self.footerLeading = footerLeading
        self.footerTrailing = footerTrailing
    }

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                if let badgeColor {
                    TBIconBadge(symbol: icon, color: badgeColor, size: 22, cornerRadius: 6)
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(TBColor.textSecondary(colorScheme))
                        .lineLimit(1)
                } else {
                    Label(title, systemImage: icon)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(TBColor.textSecondary(colorScheme))
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                badge()
            }
            .frame(minHeight: 22)

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(heroValue)
                        .font(compactHero ? TBFont.kpiHeroCompact : TBFont.kpiHero)
                        .monospacedDigit()
                        .foregroundStyle(heroColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)

                    if let heroUnit {
                        Text(heroUnit)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    secondary()
                }

                if let progress {
                    let clamped = min(1.0, max(0.0, progress))
                    VStack(alignment: .leading, spacing: 3) {
                        if progressLeadingText != nil || progressTrailingText != nil {
                            HStack(spacing: 4) {
                                if let progressLeadingText {
                                    Text(progressLeadingText)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                if let progressTrailingText {
                                    Text(progressTrailingText)
                                        .monospacedDigit()
                                        .lineLimit(1)
                                }
                            }
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                        }

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(TBColor.track(colorScheme))
                                Capsule()
                                    .fill(progressColor)
                                    .frame(width: max(0, geo.size.width * clamped))
                            }
                        }
                        .frame(height: 4)
                    }
                }
            }
            .frame(minHeight: 48, alignment: .top)

            Spacer(minLength: 0)

            Rectangle()
                .fill(TBColor.divider(colorScheme))
                .frame(height: 1)

            HStack(alignment: .center, spacing: 6) {
                footerLeading()
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 4)
                footerTrailing()
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .font(TBFont.micro)
            .monospacedDigit()
            .foregroundStyle(TBColor.textSecondary(colorScheme))
            .frame(minHeight: 20)
        }
        .padding(TBSpacing.cardPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tahoeCard(cornerRadius: TBRadius.card, tint: tint, highlighted: highlighted)
    }
}

/// Always-hidden-label segmented control with optional non-wrapping external label.
struct TBSegmentedControl<SelectionValue: Hashable, Content: View>: View {
    var label: String? = nil
    @Binding var selection: SelectionValue
    var controlWidth: CGFloat? = nil
    @ViewBuilder let content: () -> Content

    init(
        label: String? = nil,
        selection: Binding<SelectionValue>,
        controlWidth: CGFloat? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.label = label
        self._selection = selection
        self.controlWidth = controlWidth
        self.content = content
    }

    var body: some View {
        HStack(spacing: 8) {
            if let label {
                Text(label)
                    .font(TBFont.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            Picker("", selection: $selection, content: content)
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: controlWidth)
        }
    }
}

/// Wrapping flow layout for tags, driver flag pills, and filter chips.
struct TBFlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 6

    init(spacing: CGFloat = 8, lineSpacing: CGFloat = 6) {
        self.spacing = spacing
        self.lineSpacing = lineSpacing
    }

    func makeCache(subviews: Subviews) -> [CGSize] {
        subviews.map { $0.sizeThatFits(.unspecified) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for size in cache {
            if currentX > 0 && currentX + size.width > maxWidth {
                maxRowWidth = max(maxRowWidth, currentX - spacing)
                currentX = 0
                currentY += lineHeight + lineSpacing
                lineHeight = 0
            }
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        maxRowWidth = max(maxRowWidth, max(0, currentX - spacing))
        return CGSize(
            width: maxWidth.isFinite ? min(maxWidth, maxRowWidth) : maxRowWidth,
            height: currentY + lineHeight
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var lineHeight: CGFloat = 0

        for (subview, size) in zip(subviews, cache) {
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += lineHeight + lineSpacing
                lineHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                proposal: ProposedViewSize(size)
            )
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

// MARK: - Chart Dynamic Y-Domain & Chart Card

struct TimeSeriesPoint<Value> {
    let time: Date
    let value: Value

    static func series<Sample>(
        _ samples: [Sample], time: KeyPath<Sample, Date>, value: (Sample) -> Value?
    ) -> [Self] {
        samples.compactMap { sample in
            value(sample).map { Self(time: sample[keyPath: time], value: $0) }
        }
    }
}

struct ChartYDomain: Equatable, Sendable {
    let range: ClosedRange<Double>
    let ticks: [Double]
    let peakValue: Double?
    let didExpand: Bool
    let clampedOutlierCount: Int

    static func compute(
        values: [Double],
        referenceValues: [Double] = [],
        baseline: ClosedRange<Double>,
        hardBounds: ClosedRange<Double>,
        stepCandidates: [Double] = [5, 10, 15, 20, 25, 50, 100, 250, 500, 1000],
        headroomFraction: Double = 0.10,
        desiredTickCount: Int = 5
    ) -> ChartYDomain {
        var peak: Double?
        var outlierCount = 0
        var observedMin = Double.infinity
        var observedMax = -Double.infinity
        for value in values where value.isFinite {
            if !hardBounds.contains(value) { outlierCount += 1 }
            peak = max(peak ?? value, value)
            observedMin = min(observedMin, value)
            observedMax = max(observedMax, value)
        }
        for value in referenceValues where value.isFinite {
            observedMin = min(observedMin, value)
            observedMax = max(observedMax, value)
        }
        if observedMin <= observedMax {
            observedMin = min(max(observedMin, hardBounds.lowerBound), hardBounds.upperBound)
            observedMax = min(max(observedMax, hardBounds.lowerBound), hardBounds.upperBound)
        }

        var lower = baseline.lowerBound
        var upper = baseline.upperBound
        var expanded = false

        if observedMin < lower {
            let span = max(1.0, upper - observedMin)
            lower = max(hardBounds.lowerBound, observedMin - span * headroomFraction)
            expanded = true
        }
        if observedMax > upper {
            let span = max(1.0, observedMax - lower)
            upper = min(hardBounds.upperBound, observedMax + span * headroomFraction)
            expanded = true
        }

        if upper <= lower {
            upper = lower + 10
        }

        let rawSpan = upper - lower
        let targetStep = rawSpan / Double(max(2, desiredTickCount - 1))
        let step = stepCandidates.first(where: { $0 >= targetStep })
            ?? stepCandidates.last
            ?? max(1.0, targetStep.rounded(.up))

        let snappedLower = max(hardBounds.lowerBound, floor(lower / step) * step)
        let snappedUpper = min(hardBounds.upperBound, max(snappedLower + step, ceil(upper / step) * step))

        var ticks: [Double] = []
        var tick = snappedLower
        var guardIterations = 0
        while tick <= snappedUpper + step * 0.001 && guardIterations < 20 {
            ticks.append(tick)
            tick += step
            guardIterations += 1
        }

        return ChartYDomain(
            range: snappedLower...snappedUpper,
            ticks: ticks,
            peakValue: peak,
            didExpand: expanded,
            clampedOutlierCount: outlierCount
        )
    }

    static func temperature(values: [Double], referenceValues: [Double] = [92]) -> ChartYDomain {
        compute(
            values: values,
            referenceValues: referenceValues,
            baseline: 30...100,
            hardBounds: 0...125,
            stepCandidates: [5, 10, 15, 20, 25],
            headroomFraction: 0.08,
            desiredTickCount: 6
        )
    }

    static func fanRPM(values: [Double], minHint: Int = 1200, maxHint: Int = 5600) -> ChartYDomain {
        let hasLowOrZero = values.contains(where: { $0.isFinite && $0 < Double(minHint) })
        let baseLower = hasLowOrZero ? 0.0 : Double(minHint)
        let baseUpper = Double(max(maxHint, minHint + 1000))
        return compute(
            values: values,
            baseline: baseLower...baseUpper,
            hardBounds: 0...7000,
            stepCandidates: [500, 1000, 1500],
            headroomFraction: 0.08,
            desiredTickCount: 5
        )
    }

    static func powerWatts(values: [Double], referenceValues: [Double] = []) -> ChartYDomain {
        compute(
            values: values,
            referenceValues: referenceValues,
            baseline: 0...120,
            hardBounds: 0...220,
            stepCandidates: [20, 25, 30, 40, 50],
            headroomFraction: 0.12,
            desiredTickCount: 5
        )
    }

    static func gpuPState(values: [Double]) -> ChartYDomain {
        let base = compute(
            values: values,
            baseline: 0...8,
            hardBounds: 0...16,
            stepCandidates: [2, 4],
            headroomFraction: 0.10,
            desiredTickCount: 4
        )
        return ChartYDomain(
            range: (base.range.lowerBound - 0.8)...(base.range.upperBound + 0.8),
            ticks: base.ticks,
            peakValue: base.peakValue,
            didExpand: base.didExpand,
            clampedOutlierCount: base.clampedOutlierCount
        )
    }
}

struct TBChartLegendItem: View {
    let color: Color
    let text: String
    var dashed: Bool = false

    init(color: Color, text: String, dashed: Bool = false) {
        self.color = color
        self.text = text
        self.dashed = dashed
    }

    var body: some View {
        HStack(spacing: 4) {
            if dashed {
                Path { path in
                    path.move(to: CGPoint(x: 0, y: 2))
                    path.addLine(to: CGPoint(x: 12, y: 2))
                }
                .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [3, 2]))
                .frame(width: 12, height: 4)
            } else {
                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
            }
            Text(text)
                .font(TBFont.micro)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct TBChartCard<HeaderTrailing: View, Content: View>: View {
    let title: String
    let icon: String
    var tint: Color? = nil
    var badgeColor: Color? = nil
    var peakBadge: String? = nil
    var peakBadgeColor: Color = .orange
    var glitchCount: Int = 0
    var isEmpty: Bool = false
    var emptyMessage: String = "等待遥测数据..."
    var emptyHeight: CGFloat = 140
    @ViewBuilder let headerTrailing: () -> HeaderTrailing
    @ViewBuilder let content: () -> Content

    init(
        title: String,
        icon: String,
        tint: Color? = nil,
        badgeColor: Color? = nil,
        peakBadge: String? = nil,
        peakBadgeColor: Color = .orange,
        glitchCount: Int = 0,
        isEmpty: Bool = false,
        emptyMessage: String = "等待遥测数据...",
        emptyHeight: CGFloat = 140,
        @ViewBuilder headerTrailing: @escaping () -> HeaderTrailing,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self.badgeColor = badgeColor
        self.peakBadge = peakBadge
        self.peakBadgeColor = peakBadgeColor
        self.glitchCount = glitchCount
        self.isEmpty = isEmpty
        self.emptyMessage = emptyMessage
        self.emptyHeight = emptyHeight
        self.headerTrailing = headerTrailing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                if let badgeColor {
                    TBIconBadge(symbol: icon, color: badgeColor, size: 24, cornerRadius: 6)
                    Text(title)
                        .font(TBFont.sectionTitle)
                        .lineLimit(1)
                } else {
                    Label(title, systemImage: icon)
                        .font(TBFont.sectionTitle)
                        .lineLimit(1)
                }

                if let peakBadge {
                    TBStatusPill(peakBadge, color: peakBadgeColor, compact: true)
                }

                if glitchCount > 0 {
                    TBStatusPill(
                        "已过滤 \(ThinkBookTheme.plainInt(glitchCount)) 毛刺",
                        icon: "waveform.badge.exclamationmark",
                        color: .orange,
                        compact: true
                    )
                }

                Spacer(minLength: 8)

                headerTrailing()
            }

            if isEmpty {
                HStack {
                    Spacer()
                    VStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(emptyMessage)
                            .font(TBFont.body)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .frame(height: emptyHeight)
            } else {
                content()
                    .padding(.top, 8)
                    .padding(.trailing, 12)
            }
        }
        .padding(TBSpacing.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tahoeCard(cornerRadius: TBRadius.card, tint: tint)
    }
}
