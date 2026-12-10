import AppKit
import Foundation
import ThinkBookShared

// MARK: - Design System Tokens (ThinkBook Design System v2.0 - Pure AppKit)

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

// MARK: - Hardware Subsystems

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
        case .cpu: return "CPU 处理器"
        case .gpu: return "GPU 显卡"
        case .memory: return "内存"
        case .disk: return "磁盘存储"
        case .network: return "网络"
        case .power: return "电池与电源"
        }
    }

    var shortTitle: String {
        switch self {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .memory: return "内存"
        case .disk: return "磁盘"
        case .network: return "网络"
        case .power: return "电池"
        }
    }

    var icon: String {
        switch self {
        case .cpu: return "cpu.fill"
        case .gpu: return "display.2"
        case .memory: return "memorychip.fill"
        case .disk: return "internaldrive.fill"
        case .network: return "network"
        case .power: return "bolt.batteryblock.fill"
        }
    }
}

// MARK: - AppAppearanceMode UI Bridging

extension AppAppearanceMode {
    var nsAppearance: NSAppearance? {
        switch self {
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        case .system: return nil
        }
    }
}

// MARK: - Pure AppKit Colors

enum TBColor {
    static func nsRGB(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> NSColor {
        NSColor(srgbRed: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: a)
    }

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

// MARK: - ThinkBookTheme (Pure AppKit & Foundation Formatters)

enum ThinkBookTheme {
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

    struct ModeAppearance {
        let id: String
        let title: String
        let shortTag: String
        let subtitle: String
        let icon: String
        let accent: NSColor
        let secondaryAccent: NSColor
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
                accent: TBColor.nsRGB(34, 197, 94),
                secondaryAccent: TBColor.nsRGB(20, 184, 166)
            )
        case ScenarioProfile.office.id:
            return ModeAppearance(
                id: id,
                title: "办公",
                shortTag: "OFFICE",
                subtitle: "轻量静音 · 日常办公",
                icon: "laptopcomputer",
                accent: TBColor.nsRGB(0, 122, 255),
                secondaryAccent: TBColor.nsRGB(56, 189, 248)
            )
        case ScenarioProfile.smart.id:
            return ModeAppearance(
                id: id,
                title: "智能",
                shortTag: "SMART",
                subtitle: "均衡响应 · 全能主力",
                icon: "gauge.with.dots.needle.50percent",
                accent: TBColor.nsRGB(88, 86, 214),
                secondaryAccent: TBColor.nsRGB(59, 130, 246)
            )
        case ScenarioProfile.beast.id:
            return ModeAppearance(
                id: id,
                title: "野兽",
                shortTag: "BEAST",
                subtitle: "满血释放 · 强劲散热",
                icon: "flame.fill",
                accent: TBColor.nsRGB(255, 107, 0),
                secondaryAccent: TBColor.nsRGB(255, 59, 48)
            )
        case ScenarioProfile.auto.id:
            return ModeAppearance(
                id: id,
                title: "原厂托管",
                shortTag: "AUTO",
                subtitle: "释放租约 · EC 接管",
                icon: "shield.lefthalf.filled",
                accent: TBColor.nsRGB(100, 116, 139),
                secondaryAccent: TBColor.nsRGB(71, 85, 105)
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
                accent: TBColor.nsRGB(124, 77, 255),
                secondaryAccent: TBColor.nsRGB(88, 86, 214)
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

    static func cooperativeRegimeIcon(_ regime: CooperativeRegime) -> String {
        switch regime {
        case .disabled: return "circle.slash"
        case .suspended: return "pause.circle.fill"
        case .idle: return "sparkles"
        case .cpuHeavy: return "cpu.fill"
        case .gpuHeavy: return "display.2"
        case .combinedLoad: return "arrow.triangle.2.circlepath"
        case .thermalSaturated: return "flame.fill"
        case .battery: return "leaf.fill"
        }
    }

    static func cooperativeRegimeShortTag(_ regime: CooperativeRegime) -> String {
        switch regime {
        case .disabled: return "关"
        case .suspended: return "让权"
        case .idle: return "空闲"
        case .cpuHeavy: return "CPU"
        case .gpuHeavy: return "GPU"
        case .combinedLoad: return "双烤"
        case .thermalSaturated: return "热限"
        case .battery: return "电池"
        }
    }

    static func cooperativePolicyIcon(_ policy: CooperativePolicy) -> String {
        switch policy {
        case .balanced: return "scale.3d"
        case .gpuPriority: return "display.2"
        case .cpuPriority: return "cpu"
        case .quietSkin: return "thermometer.snowflake"
        }
    }

    static func healthGradeTitle(_ grade: HealthGrade) -> String {
        switch grade {
        case .healthy: return "健康"
        case .degraded: return "降级"
        case .faulted: return "故障"
        }
    }

    static func healthGradeIcon(_ grade: HealthGrade) -> String {
        switch grade {
        case .healthy: return "checkmark.shield.fill"
        case .degraded: return "exclamationmark.shield.fill"
        case .faulted: return "xmark.shield.fill"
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

    static func coSummary(_ tuning: CpuTuningConfig) -> String {
        if tuning.biosCoTakeover { return "BIOS 接管" }
        if let offsets = tuning.ccdOffsets { return coSummary(offsets) }
        return "CO \(plainInt(tuning.coAll))"
    }

    static func coSummary(_ offsets: CpuCcdOffsets) -> String {
        "CCD0 \(plainInt(offsets.ccd0)) · CCD1 \(plainInt(offsets.ccd1))"
    }

    static func remainingSeconds(until date: Date, now: Date = Date()) -> Int {
        max(0, Int(ceil(date.timeIntervalSince(now))))
    }
}
