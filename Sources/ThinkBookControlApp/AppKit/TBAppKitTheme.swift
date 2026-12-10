import AppKit
import CoreGraphics
import Foundation
import ThinkBookShared

// MARK: - Pure AppKit Design Tokens (ThinkBook Design System v2.0)

enum TBAppKitSpacing {
    static let page: CGFloat = 20
    static let section: CGFloat = 14
    static let cardPadding: CGFloat = 14
    static let compactCardPadding: CGFloat = 12
    static let gridGap: CGFloat = 12
    static let controlGap: CGFloat = 8
    static let tightGap: CGFloat = 6
}

enum TBAppKitRadius {
    static let card: CGFloat = 12
    static let nested: CGFloat = 8
    static let chip: CGFloat = 8
}

enum TBAppKitFont {
    static let pageTitle = NSFont.systemFont(ofSize: 20, weight: .bold)
    static let pageSubtitle = NSFont.systemFont(ofSize: 12, weight: .regular)
    static let sectionTitle = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let heroMetric = roundedSystemFont(size: 26, weight: .bold)
    static let compactHeroMetric = roundedSystemFont(size: 21, weight: .bold)
    static let body = NSFont.systemFont(ofSize: 12.5, weight: .regular)
    static let caption = NSFont.systemFont(ofSize: 11, weight: .medium)
    static let micro = NSFont.systemFont(ofSize: 10, weight: .medium)
    static let monoDigits11 = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
    static let monoDigits10 = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)

    static func roundedSystemFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let base = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        if let desc = base.fontDescriptor.withDesign(.rounded) {
            return NSFont(descriptor: desc, size: size) ?? base
        }
        return base
    }
}

// MARK: - Dynamic AppKit Palette

enum TBAppKitColor {
    static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> NSColor {
        NSColor(srgbRed: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: a)
    }

    static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? dark : light
        }
    }

    static let canvas = dynamic(light: rgb(245, 246, 249), dark: rgb(17, 19, 24))
    static let sidebar = dynamic(light: rgb(245, 246, 248), dark: rgb(22, 24, 30))
    static let card = dynamic(light: rgb(255, 255, 255), dark: rgb(27, 30, 38))
    static let inset = dynamic(light: rgb(239, 241, 245), dark: rgb(36, 40, 51))
    static let hover = dynamic(light: NSColor.black.withAlphaComponent(0.04), dark: NSColor.white.withAlphaComponent(0.06))
    static let pill = dynamic(light: rgb(255, 255, 255), dark: rgb(36, 40, 51))
    static let border = dynamic(light: NSColor.black.withAlphaComponent(0.07), dark: NSColor.white.withAlphaComponent(0.09))
    static let borderStrong = dynamic(light: NSColor.black.withAlphaComponent(0.14), dark: NSColor.white.withAlphaComponent(0.16))
    static let divider = dynamic(light: rgb(226, 232, 240), dark: NSColor.white.withAlphaComponent(0.08))
    static let textPrimary = dynamic(light: rgb(17, 24, 39), dark: rgb(243, 246, 250))
    static let textSecondary = dynamic(light: rgb(82, 96, 113), dark: rgb(152, 164, 184))
    static let textTertiary = dynamic(light: rgb(138, 150, 168), dark: rgb(107, 119, 140))
    static let gridLine = dynamic(light: NSColor.black.withAlphaComponent(0.06), dark: NSColor.white.withAlphaComponent(0.07))
    static let track = dynamic(light: rgb(226, 232, 240), dark: NSColor.white.withAlphaComponent(0.10))

    static let cpuAccent = dynamic(light: rgb(0, 122, 255), dark: rgb(59, 158, 255))
    static let gpuAccent = dynamic(light: rgb(0, 179, 134), dark: rgb(30, 227, 181))
    static let memoryAccent = dynamic(light: rgb(124, 77, 255), dark: rgb(162, 123, 255))
    static let diskAccent = dynamic(light: rgb(245, 158, 11), dark: rgb(255, 184, 48))
    static let networkAccent = dynamic(light: rgb(16, 185, 129), dark: rgb(52, 211, 153))
    static let powerAccent = dynamic(light: rgb(52, 199, 89), dark: rgb(48, 209, 88))

    static let cyan = dynamic(light: rgb(6, 182, 212), dark: rgb(34, 211, 238))
    static let orange = dynamic(light: rgb(245, 158, 11), dark: rgb(251, 191, 36))
    static let red = dynamic(light: rgb(239, 68, 68), dark: rgb(248, 113, 113))
    static let indigo = dynamic(light: rgb(88, 86, 214), dark: rgb(129, 140, 248))
    static let purple = dynamic(light: rgb(147, 51, 234), dark: rgb(192, 132, 252))
    static let teal = dynamic(light: rgb(20, 184, 166), dark: rgb(45, 212, 191))
    static let green = dynamic(light: rgb(34, 197, 94), dark: rgb(74, 222, 128))
    static let blue = dynamic(light: rgb(59, 130, 246), dark: rgb(96, 165, 250))

    static func gpuUtilColor(_ percent: Int) -> NSColor {
        if percent >= 75 { return orange }
        if percent >= 30 { return gpuAccent }
        return cyan
    }
}

extension TBSubsystem {
    var nsColor: NSColor {
        switch self {
        case .cpu: TBAppKitColor.cpuAccent
        case .gpu: TBAppKitColor.gpuAccent
        case .memory: TBAppKitColor.memoryAccent
        case .disk: TBAppKitColor.diskAccent
        case .network: TBAppKitColor.networkAccent
        case .power: TBAppKitColor.powerAccent
        }
    }
}

final class TBFlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Pure CPU-backed CoreGraphics canvas view (`wantsUpdateLayer = true`).
/// Avoids overriding `draw(_:)` so macOS AppKit/QuartzCore never creates a
/// `CGDisplayList` -> `CA::CG::AccelRenderer` Metal context (which on NullMoth
/// NVMTL loads QuartzCore's 153 MB metallib + Vulkan stack and causes severe
/// serialized shader-compile frame drops).
@MainActor
class TBBitmapCanvasView: NSView {
    private static let sharedColorSpace = CGColorSpaceCreateDeviceRGB()

    private var lastRenderedSize: CGSize = .zero
    private var lastRenderedScale: CGFloat = 0

    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        if bounds.size != lastRenderedSize || scale != lastRenderedScale {
            needsDisplay = true
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            needsDisplay = true
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateLayer() {
        guard let layer else { return }
        let size = bounds.size
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        lastRenderedSize = size
        lastRenderedScale = scale

        guard size.width >= 1, size.height >= 1, shouldRenderBitmap() else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.contents = nil
            CATransaction.commit()
            return
        }

        let pxW = max(1, Int((size.width * scale).rounded()))
        let pxH = max(1, Int((size.height * scale).rounded()))
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: Self.sharedColorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return
        }

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(true)
        ctx.setShouldSmoothFonts(true)

        if isFlipped {
            ctx.translateBy(x: 0, y: CGFloat(pxH))
            ctx.scaleBy(x: scale, y: -scale)
        } else {
            ctx.scaleBy(x: scale, y: scale)
        }

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: isFlipped)
        let prevCtx = NSGraphicsContext.current
        NSGraphicsContext.current = nsCtx
        effectiveAppearance.performAsCurrentDrawingAppearance {
            renderBitmap(in: ctx, bounds: bounds)
        }
        NSGraphicsContext.current = prevCtx

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contentsScale = scale
        layer.contents = ctx.makeImage()
        CATransaction.commit()
    }

    func shouldRenderBitmap() -> Bool { true }

    func renderBitmap(in ctx: CGContext, bounds: CGRect) {}
}

// MARK: - Formatting & Domain Helpers

enum TBAppKitTheme {
    struct ProfileStyle {
        let id: String
        let title: String
        let icon: String
        let accent: NSColor
    }

    static func profileStyle(for profile: ScenarioProfile) -> ProfileStyle {
        switch profile.id {
        case ScenarioProfile.eco.id:
            return ProfileStyle(id: profile.id, title: "省电", icon: "leaf.fill", accent: TBAppKitColor.rgb(34, 197, 94))
        case ScenarioProfile.office.id:
            return ProfileStyle(id: profile.id, title: "办公", icon: "laptopcomputer", accent: TBAppKitColor.rgb(0, 122, 255))
        case ScenarioProfile.smart.id:
            return ProfileStyle(id: profile.id, title: "智能", icon: "gauge.with.dots.needle.50percent", accent: TBAppKitColor.rgb(88, 86, 214))
        case ScenarioProfile.beast.id:
            return ProfileStyle(id: profile.id, title: "野兽", icon: "flame.fill", accent: TBAppKitColor.rgb(255, 107, 0))
        case ScenarioProfile.auto.id:
            return ProfileStyle(id: profile.id, title: "原厂托管", icon: "shield.lefthalf.filled", accent: TBAppKitColor.rgb(100, 116, 139))
        default:
            return ProfileStyle(id: profile.id, title: profile.name, icon: "slider.horizontal.3", accent: TBAppKitColor.rgb(124, 77, 255))
        }
    }

    static func thermalColor(for celsius: Double?) -> NSColor {
        guard let celsius else { return TBAppKitColor.textSecondary }
        switch celsius {
        case ..<58: return TBAppKitColor.rgb(14, 165, 233)
        case 58..<77: return TBAppKitColor.rgb(34, 197, 94)
        case 77..<89: return TBAppKitColor.rgb(245, 158, 11)
        default: return TBAppKitColor.rgb(239, 68, 68)
        }
    }

    static func cooperativeRegimeColor(_ regime: CooperativeRegime) -> NSColor {
        switch regime {
        case .disabled: TBAppKitColor.textSecondary
        case .suspended: TBAppKitColor.orange
        case .idle: TBAppKitColor.rgb(14, 165, 233)
        case .cpuHeavy: TBAppKitColor.rgb(0, 122, 255)
        case .gpuHeavy: TBAppKitColor.rgb(0, 179, 134)
        case .combinedLoad: TBAppKitColor.rgb(88, 86, 214)
        case .thermalSaturated: TBAppKitColor.rgb(239, 68, 68)
        case .battery: TBAppKitColor.rgb(34, 197, 94)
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

    static func cooperativePolicyColor(_ policy: CooperativePolicy) -> NSColor {
        switch policy {
        case .balanced: TBAppKitColor.rgb(88, 86, 214)
        case .gpuPriority: TBAppKitColor.rgb(0, 179, 134)
        case .cpuPriority: TBAppKitColor.rgb(0, 122, 255)
        case .quietSkin: TBAppKitColor.rgb(20, 184, 166)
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

    static func healthGradeColor(_ grade: HealthGrade) -> NSColor {
        switch grade {
        case .healthy: TBAppKitColor.rgb(34, 197, 94)
        case .degraded: TBAppKitColor.rgb(245, 158, 11)
        case .faulted: TBAppKitColor.rgb(239, 68, 68)
        }
    }

    static func pStateColor(_ pState: String?) -> NSColor {
        guard let pState else { return TBAppKitColor.textSecondary }
        if pState == "P0" || pState == "P1" || pState == "P2" { return TBAppKitColor.orange }
        if pState == "P3" || pState == "P4" || pState == "P5" { return TBAppKitColor.blue }
        if pState == "P8" || pState == "P10" || pState == "P12" { return TBAppKitColor.teal }
        return TBAppKitColor.textSecondary
    }

    static func plainInt(_ value: Int?) -> String { value.map(String.init) ?? "—" }
    static func plainInt(_ value: Int) -> String { String(value) }
    static func plainInt(_ value: UInt32) -> String { String(value) }
    static func plainInt(_ value: UInt64) -> String { String(value) }
    static func signedInt(_ value: Int) -> String { value > 0 ? "+\(value)" : String(value) }
    static func rpmPair(_ fan1: Int?, _ fan2: Int?) -> String { "\(plainInt(fan1)) / \(plainInt(fan2))" }

    static func tempString(_ temp: Double?) -> String {
        guard let temp, temp.isFinite else { return "—" }
        return "\(Int(temp.rounded()))°C"
    }

    static func compactTemp(_ temp: Double?) -> String {
        guard let temp, temp.isFinite else { return "--°" }
        return "\(Int(temp.rounded()))°"
    }

    static func compactRPM(_ rpm: Int?) -> String {
        guard let rpm else { return "--" }
        if rpm == 0 { return "0" }
        if rpm < 1000 { return String(rpm) }
        return String(format: "%.1fk", Double(rpm) / 1000.0)
    }

    static func wattsString(_ watts: Double?) -> String {
        guard let watts, watts.isFinite else { return "—" }
        return String(format: "%.1f W", watts)
    }

    static func coSummary(_ tuning: CpuTuningConfig) -> String {
        if tuning.biosCoTakeover { return "BIOS 接管" }
        if let offsets = tuning.ccdOffsets { return "CCD0 \(offsets.ccd0) · CCD1 \(offsets.ccd1)" }
        return "CO \(tuning.coAll)"
    }

    static func powerSpecSummary(for profile: ScenarioProfile) -> String {
        if profile.isFactoryAuto { return "EC 原厂策略" }
        guard let tuning = profile.cpuTuning else { return "仅风扇曲线" }
        return "\(tuning.stapmW)/\(tuning.slowW)/\(tuning.fastW)W · \(tuning.tctlC)°C"
    }

    @MainActor private static var symbolImageCache: [String: NSImage] = [:]
    private static let symbolColorSpace = CGColorSpaceCreateDeviceRGB()

    @MainActor
    static func colorCacheKey(_ color: NSColor?) -> String {
        guard let color else { return "nil" }
        guard let srgb = color.usingColorSpace(.sRGB) else {
            return color.description
        }
        let r = Int((srgb.redComponent * 255).rounded())
        let g = Int((srgb.greenComponent * 255).rounded())
        let b = Int((srgb.blueComponent * 255).rounded())
        let a = Int((srgb.alphaComponent * 255).rounded())
        return "\(r),\(g),\(b),\(a)"
    }

    @MainActor
    static func symbolImage(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .semibold, color: NSColor? = nil) -> NSImage? {
        let colorKey = colorCacheKey(color)
        let cacheKey = "\(name)|\(Int((pointSize * 10).rounded()))|\(Int((weight.rawValue * 1000).rounded()))|\(colorKey)"
        if let cached = symbolImageCache[cacheKey] {
            return cached
        }

        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else {
            return nil
        }

        let result: NSImage
        if let color {
            let size = base.size
            let scale: CGFloat = 2.0
            let pxW = max(1, Int((size.width * scale).rounded(.up)))
            let pxH = max(1, Int((size.height * scale).rounded(.up)))
            let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            if let ctx = CGContext(
                data: nil,
                width: pxW,
                height: pxH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: symbolColorSpace,
                bitmapInfo: bitmapInfo
            ) {
                ctx.scaleBy(x: scale, y: scale)
                let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
                let prev = NSGraphicsContext.current
                NSGraphicsContext.current = nsCtx
                let rect = NSRect(origin: .zero, size: size)
                base.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
                ctx.setBlendMode(.sourceAtop)
                ctx.setFillColor(color.cgColor)
                ctx.fill(rect)
                NSGraphicsContext.current = prev

                if let cgImage = ctx.makeImage() {
                    let img = NSImage(cgImage: cgImage, size: size)
                    img.isTemplate = false
                    result = img
                } else {
                    result = base
                }
            } else {
                result = base
            }
        } else {
            result = base
        }

        if symbolImageCache.count >= 256 {
            symbolImageCache.removeAll(keepingCapacity: true)
        }
        symbolImageCache[cacheKey] = result
        return result
    }

    static func makeLabel(_ text: String = "", font: NSFont, color: NSColor = TBAppKitColor.textPrimary, alignment: NSTextAlignment = .left) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = font
        field.textColor = color
        field.alignment = alignment
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        field.translatesAutoresizingMaskIntoConstraints = false
        return field
    }

    static func setTextIfChanged(_ label: NSTextField, _ text: String) {
        if label.stringValue != text {
            label.stringValue = text
        }
    }

    static func configureSmoothScrollView(_ scrollView: NSScrollView, documentView: NSView) {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = TBAppKitColor.canvas
        documentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = documentView
    }
}

@MainActor
final class TBLiveScrollGuard {
    private(set) var isLiveScrolling: Bool = false
    private var hasPendingUpdate: Bool = false
    private var startObserver: NSObjectProtocol?
    private var endObserver: NSObjectProtocol?
    private let onFlush: @MainActor () -> Void

    init(scrollView: NSScrollView, onFlush: @escaping @MainActor () -> Void) {
        self.onFlush = onFlush
        startObserver = NotificationCenter.default.addObserver(
            forName: NSScrollView.willStartLiveScrollNotification,
            object: scrollView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isLiveScrolling = true
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: NSScrollView.didEndLiveScrollNotification,
            object: scrollView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isLiveScrolling = false
                if self.hasPendingUpdate {
                    self.hasPendingUpdate = false
                    self.onFlush()
                }
            }
        }
    }

    func deferIfScrolling() -> Bool {
        if isLiveScrolling {
            hasPendingUpdate = true
            return true
        }
        return false
    }

    deinit {
        if let startObserver { NotificationCenter.default.removeObserver(startObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }
}

// MARK: - Native AppKit Components

class TBCardView: NSView {
    var cornerRadius: CGFloat {
        didSet {
            if abs(cornerRadius - oldValue) > 0.01 {
                layer?.cornerRadius = cornerRadius
            }
        }
    }
    var fillColor: NSColor = TBAppKitColor.card {
        didSet { updateLayerAppearance(force: false) }
    }
    var strokeColor: NSColor = TBAppKitColor.border {
        didSet { updateLayerAppearance(force: false) }
    }
    var strokeWidth: CGFloat = 1.0 {
        didSet {
            if abs(strokeWidth - oldValue) > 0.01 {
                layer?.borderWidth = strokeWidth
            }
        }
    }

    private var lastLayerAppearanceKey: String = ""

    init(cornerRadius: CGFloat = TBAppKitRadius.card, fillColor: NSColor = TBAppKitColor.card) {
        self.cornerRadius = cornerRadius
        self.fillColor = fillColor
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = strokeWidth
        updateLayerAppearance(force: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayerAppearance(force: true)
    }

    private func updateLayerAppearance(force: Bool) {
        guard let layer else { return }
        var key = ""
        var bgCG: CGColor?
        var borderCG: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            key = "\(TBAppKitTheme.colorCacheKey(fillColor))|\(TBAppKitTheme.colorCacheKey(strokeColor))|\(effectiveAppearance.name.rawValue)"
            if force || key != lastLayerAppearanceKey {
                bgCG = fillColor.cgColor
                borderCG = strokeColor.cgColor
            }
        }
        guard force || key != lastLayerAppearanceKey else { return }
        lastLayerAppearanceKey = key
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let bgCG { layer.backgroundColor = bgCG }
        if let borderCG { layer.borderColor = borderCG }
        CATransaction.commit()
    }
}

final class TBIconBadgeView: NSView {
    private let imageView = NSImageView()
    private var symbolName: String
    private var badgeColor: NSColor
    private let iconPointSize: CGFloat

    init(symbol: String, color: NSColor, size: CGFloat = 28, cornerRadius: CGFloat = 8, iconSize: CGFloat? = nil) {
        self.symbolName = symbol
        self.badgeColor = color
        self.iconPointSize = iconSize ?? (size * 0.48)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous

        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.imageScaling = .scaleProportionallyDown
        addSubview(imageView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        refreshAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(symbol: String, color: NSColor) {
        if symbolName == symbol && badgeColor == color { return }
        symbolName = symbol
        badgeColor = color
        refreshAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    private func refreshAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = badgeColor.withAlphaComponent(0.15).cgColor
            imageView.image = TBAppKitTheme.symbolImage(symbolName, pointSize: iconPointSize, weight: .semibold, color: badgeColor)
        }
    }
}

final class TBStatusPillView: NSView {
    private let stack = NSStackView()
    private let iconView = NSImageView()
    private let label = TBAppKitTheme.makeLabel("", font: TBAppKitFont.micro, color: TBAppKitColor.textPrimary)
    private var pillColor: NSColor = TBAppKitColor.textSecondary
    private var symbolName: String?

    init(text: String = "", icon: String? = nil, color: NSColor = TBAppKitColor.textSecondary) {
        self.pillColor = color
        self.symbolName = icon
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 999
        layer?.borderWidth = 0.75

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(label)
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        update(text: text, icon: icon, color: color)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var lastText: String = ""
    private var lastIcon: String?
    private var lastColorKey: String = ""

    func update(text: String, icon: String? = nil, color: NSColor) {
        var resolvedKey = ""
        effectiveAppearance.performAsCurrentDrawingAppearance {
            resolvedKey = TBAppKitTheme.colorCacheKey(color)
        }
        if lastText == text && lastIcon == icon && lastColorKey == resolvedKey {
            return
        }
        lastText = text
        lastIcon = icon
        lastColorKey = resolvedKey
        pillColor = color
        symbolName = icon
        if label.stringValue != text {
            label.stringValue = text
        }
        label.textColor = color
        iconView.isHidden = (icon == nil)
        refreshColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        lastColorKey = ""
        refreshColors()
    }

    private func refreshColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = pillColor.withAlphaComponent(0.14).cgColor
            layer?.borderColor = pillColor.withAlphaComponent(0.28).cgColor
            if let symbolName {
                iconView.image = TBAppKitTheme.symbolImage(symbolName, pointSize: 9.5, weight: .semibold, color: pillColor)
            }
        }
    }
}

final class TBProgressBarView: NSView {
    private let fillLayer = CALayer()
    private let barHeight: CGFloat
    private var lastColorKey: String = ""

    var progress: CGFloat = 0 {
        didSet {
            let clamped = min(1, max(0, progress))
            if abs(clamped - oldValue) > 0.001 || (clamped > 0.001 && fillLayer.bounds.width == 0) {
                needsLayout = true
            }
        }
    }
    var fillColor: NSColor = TBAppKitColor.cpuAccent {
        didSet { updateColors(force: false) }
    }

    init(height: CGFloat = 5) {
        self.barHeight = height
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = height / 2.0
        layer?.masksToBounds = true
        fillLayer.cornerRadius = height / 2.0
        layer?.addSublayer(fillLayer)
        heightAnchor.constraint(equalToConstant: height).isActive = true
        updateColors(force: true)
    }

    override convenience init(frame frameRect: NSRect) {
        self.init(height: 5)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let w = bounds.width * min(1, max(0, progress))
        fillLayer.frame = CGRect(x: 0, y: 0, width: w, height: bounds.height)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors(force: true)
    }

    private func updateColors(force: Bool) {
        var key = ""
        var trackCG: CGColor?
        var fillCG: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            key = "\(TBAppKitTheme.colorCacheKey(fillColor))|\(effectiveAppearance.name.rawValue)"
            if force || key != lastColorKey {
                trackCG = TBAppKitColor.track.cgColor
                fillCG = fillColor.cgColor
            }
        }
        guard force || key != lastColorKey else { return }
        lastColorKey = key
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let trackCG { layer?.backgroundColor = trackCG }
        if let fillCG { fillLayer.backgroundColor = fillCG }
        CATransaction.commit()
    }
}

final class TBSegmentedBarView: NSView {
    struct Segment {
        let fraction: Double
        let color: NSColor
    }

    private var segmentLayers: [CALayer] = []
    private var segments: [Segment] = []
    private let barHeight: CGFloat

    init(height: CGFloat = 10) {
        self.barHeight = height
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = height / 2.0
        layer?.masksToBounds = true
        heightAnchor.constraint(equalToConstant: height).isActive = true
        refreshTrack()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(segments: [Segment]) {
        self.segments = segments
        while segmentLayers.count < segments.count {
            let sub = CALayer()
            layer?.addSublayer(sub)
            segmentLayers.append(sub)
        }
        while segmentLayers.count > segments.count {
            segmentLayers.removeLast().removeFromSuperlayer()
        }
        refreshSegmentColors()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var x: CGFloat = 0
        let totalW = bounds.width
        let h = bounds.height
        for (idx, seg) in segments.enumerated() where idx < segmentLayers.count {
            let frac = min(1.0, max(0.0, seg.fraction))
            let w = min(max(0, totalW - x), totalW * CGFloat(frac))
            segmentLayers[idx].frame = CGRect(x: x, y: 0, width: w, height: h)
            x += w
        }
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshTrack()
        refreshSegmentColors()
    }

    private func refreshTrack() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = TBAppKitColor.track.cgColor
        }
    }

    private func refreshSegmentColors() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for (idx, seg) in segments.enumerated() where idx < segmentLayers.count {
                segmentLayers[idx].backgroundColor = seg.color.cgColor
            }
        }
        CATransaction.commit()
    }
}

final class TBKpiTileView: TBCardView {
    private let badgeView: TBIconBadgeView
    private let titleLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
    let topAccessoryStack = NSStackView()
    private let heroLabel: NSTextField
    private let unitLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
    private let secondaryTopLabel = TBAppKitTheme.makeLabel("", font: NSFont.monospacedDigitSystemFont(ofSize: 13.5, weight: .bold), color: TBAppKitColor.textPrimary, alignment: .right)
    private let secondarySubLabel = TBAppKitTheme.makeLabel("", font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium), color: TBAppKitColor.textSecondary, alignment: .right)
    private let progressSection = NSStackView()
    private let progressLeadLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits10, color: TBAppKitColor.textSecondary)
    private let progressTrailLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits10, color: TBAppKitColor.textSecondary, alignment: .right)
    private let progressBar = TBProgressBarView()
    private let dividerView = NSView()
    let footerAccessoryStack = NSStackView()
    private let footerLeadLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits10, color: TBAppKitColor.textSecondary)
    private let footerTrailLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits10, color: TBAppKitColor.textSecondary, alignment: .right)

    init(icon: String, title: String, badgeColor: NSColor, compactHero: Bool = false) {
        self.badgeView = TBIconBadgeView(symbol: icon, color: badgeColor, size: 26, cornerRadius: 7)
        self.heroLabel = TBAppKitTheme.makeLabel("—", font: compactHero ? TBAppKitFont.compactHeroMetric : TBAppKitFont.heroMetric)
        super.init(cornerRadius: TBAppKitRadius.card)
        titleLabel.stringValue = title

        setupLayout()
    }

    private func setupLayout() {
        // Keep all internal labels compressible so equal-width grid columns never jitter or resize when digits change.
        for lbl in [titleLabel, heroLabel, unitLabel, secondaryTopLabel, secondarySubLabel, progressLeadLabel, progressTrailLabel, footerLeadLabel, footerTrailLabel] {
            lbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            lbl.allowsDefaultTighteningForTruncation = true
        }
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 8
        root.translatesAutoresizingMaskIntoConstraints = false
        addSubview(root)

        let headerRow = NSStackView()
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 6
        headerRow.addArrangedSubview(badgeView)
        headerRow.addArrangedSubview(titleLabel)
        let spacer1 = NSView()
        spacer1.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer1.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        headerRow.addArrangedSubview(spacer1)
        topAccessoryStack.orientation = .horizontal
        topAccessoryStack.spacing = 4
        headerRow.addArrangedSubview(topAccessoryStack)
        root.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        let heroRow = NSStackView()
        heroRow.orientation = .horizontal
        heroRow.alignment = .lastBaseline
        heroRow.spacing = 4
        heroLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        heroLabel.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(400), for: .horizontal)
        heroRow.addArrangedSubview(heroLabel)
        heroRow.addArrangedSubview(unitLabel)
        let spacer2 = NSView()
        spacer2.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer2.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        heroRow.addArrangedSubview(spacer2)

        let rightStack = NSStackView()
        rightStack.orientation = .vertical
        rightStack.alignment = .trailing
        rightStack.spacing = 1
        rightStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        rightStack.addArrangedSubview(secondaryTopLabel)
        rightStack.addArrangedSubview(secondarySubLabel)
        heroRow.addArrangedSubview(rightStack)
        root.addArrangedSubview(heroRow)
        heroRow.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        progressSection.orientation = .vertical
        progressSection.alignment = .leading
        progressSection.spacing = 4
        let progLabels = NSStackView()
        progLabels.orientation = .horizontal
        progLabels.spacing = 4
        progLabels.addArrangedSubview(progressLeadLabel)
        let spacer3 = NSView()
        spacer3.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer3.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        progLabels.addArrangedSubview(spacer3)
        progressTrailLabel.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(350), for: .horizontal)
        progLabels.addArrangedSubview(progressTrailLabel)
        progressSection.addArrangedSubview(progLabels)
        progLabels.widthAnchor.constraint(equalTo: progressSection.widthAnchor).isActive = true
        progressSection.addArrangedSubview(progressBar)
        progressBar.widthAnchor.constraint(equalTo: progressSection.widthAnchor).isActive = true
        progressSection.isHidden = true
        root.addArrangedSubview(progressSection)
        progressSection.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        // Flexible spacer keeps divider + footer cleanly aligned at the bottom when tiles match row height.
        let flexSpacer = NSView()
        flexSpacer.translatesAutoresizingMaskIntoConstraints = false
        flexSpacer.setContentHuggingPriority(.defaultLow, for: .vertical)
        flexSpacer.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        flexSpacer.heightAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
        root.addArrangedSubview(flexSpacer)

        dividerView.translatesAutoresizingMaskIntoConstraints = false
        dividerView.wantsLayer = true
        dividerView.heightAnchor.constraint(equalToConstant: 1).isActive = true
        root.addArrangedSubview(dividerView)
        dividerView.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        let footerRow = NSStackView()
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY
        footerRow.spacing = 6
        footerAccessoryStack.orientation = .horizontal
        footerAccessoryStack.spacing = 4
        footerAccessoryStack.isHidden = true
        footerRow.addArrangedSubview(footerAccessoryStack)
        footerRow.addArrangedSubview(footerLeadLabel)
        let spacer4 = NSView()
        spacer4.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer4.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        footerRow.addArrangedSubview(spacer4)
        footerRow.addArrangedSubview(footerTrailLabel)
        root.addArrangedSubview(footerRow)
        footerRow.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TBAppKitSpacing.compactCardPadding),
            root.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TBAppKitSpacing.compactCardPadding),
            root.topAnchor.constraint(equalTo: topAnchor, constant: TBAppKitSpacing.compactCardPadding),
            root.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TBAppKitSpacing.compactCardPadding),
        ])
        refreshDividerColor()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshDividerColor()
    }

    private func refreshDividerColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            dividerView.layer?.backgroundColor = TBAppKitColor.divider.cgColor
        }
    }

    func update(
        title: String? = nil,
        icon: String? = nil,
        badgeColor: NSColor? = nil,
        hero: String,
        heroColor: NSColor,
        unit: String = "",
        secondaryTop: String = "",
        secondaryTopColor: NSColor = TBAppKitColor.textPrimary,
        secondarySub: String = "",
        progress: Double? = nil,
        progressColor: NSColor = TBAppKitColor.cpuAccent,
        progressLeading: String = "",
        progressTrailing: String = "",
        footerLeading: String = "",
        footerLeadingColor: NSColor = TBAppKitColor.textSecondary,
        footerTrailing: String = "",
        footerTrailingColor: NSColor = TBAppKitColor.textSecondary
    ) {
        if let title { TBAppKitTheme.setTextIfChanged(titleLabel, title) }
        if let icon, let badgeColor { badgeView.update(symbol: icon, color: badgeColor) }
        TBAppKitTheme.setTextIfChanged(heroLabel, hero)
        heroLabel.textColor = heroColor
        TBAppKitTheme.setTextIfChanged(unitLabel, unit)
        unitLabel.isHidden = unit.isEmpty
        TBAppKitTheme.setTextIfChanged(secondaryTopLabel, secondaryTop)
        secondaryTopLabel.textColor = secondaryTopColor
        secondaryTopLabel.isHidden = secondaryTop.isEmpty
        TBAppKitTheme.setTextIfChanged(secondarySubLabel, secondarySub)
        secondarySubLabel.isHidden = secondarySub.isEmpty

        if let progress {
            progressSection.isHidden = false
            progressBar.progress = progress
            progressBar.fillColor = progressColor
            TBAppKitTheme.setTextIfChanged(progressLeadLabel, progressLeading)
            TBAppKitTheme.setTextIfChanged(progressTrailLabel, progressTrailing)
        } else {
            progressSection.isHidden = true
        }

        TBAppKitTheme.setTextIfChanged(footerLeadLabel, footerLeading)
        footerLeadLabel.textColor = footerLeadingColor
        TBAppKitTheme.setTextIfChanged(footerTrailLabel, footerTrailing)
        footerTrailLabel.textColor = footerTrailingColor
    }
}

final class TBAlertBannerView: NSView {
    private let stack = NSStackView()
    private let iconView = NSImageView()
    private let messageLabel = TBAppKitTheme.makeLabel("", font: NSFont.systemFont(ofSize: 12, weight: .medium))
    private let primaryButton = NSButton(title: "", target: nil, action: nil)
    private let secondaryButton = NSButton(title: "", target: nil, action: nil)
    private var tintColor: NSColor = TBAppKitColor.orange
    private var symbolName: String = "exclamationmark.triangle.fill"
    private var primaryHandler: (() -> Void)?
    private var secondaryHandler: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false

        iconView.translatesAutoresizingMaskIntoConstraints = false
        messageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        primaryButton.bezelStyle = .rounded
        primaryButton.controlSize = .small
        primaryButton.target = self
        primaryButton.action = #selector(primaryClicked)

        secondaryButton.bezelStyle = .rounded
        secondaryButton.controlSize = .small
        secondaryButton.target = self
        secondaryButton.action = #selector(secondaryClicked)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(messageLabel)
        stack.addArrangedSubview(spacer)
        stack.addArrangedSubview(secondaryButton)
        stack.addArrangedSubview(primaryButton)
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
        ])
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var lastBannerKey: String = ""

    func configure(
        visible: Bool,
        icon: String = "exclamationmark.triangle.fill",
        tint: NSColor = TBAppKitColor.orange,
        message: String = "",
        primaryTitle: String? = nil,
        primaryAction: (() -> Void)? = nil,
        secondaryTitle: String? = nil,
        secondaryAction: (() -> Void)? = nil
    ) {
        isHidden = !visible
        guard visible else {
            lastBannerKey = ""
            return
        }
        primaryHandler = primaryAction
        secondaryHandler = secondaryAction
        var tintKey = ""
        effectiveAppearance.performAsCurrentDrawingAppearance {
            tintKey = TBAppKitTheme.colorCacheKey(tint)
        }
        let key = "\(icon)|\(tintKey)|\(message)|\(primaryTitle ?? "")|\(secondaryTitle ?? "")"
        if key == lastBannerKey { return }
        lastBannerKey = key
        symbolName = icon
        tintColor = tint
        messageLabel.stringValue = message
        if let primaryTitle {
            primaryButton.title = primaryTitle
            primaryButton.isHidden = false
        } else {
            primaryButton.isHidden = true
        }
        if let secondaryTitle {
            secondaryButton.title = secondaryTitle
            secondaryButton.isHidden = false
        } else {
            secondaryButton.isHidden = true
        }
        refreshAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        lastBannerKey = ""
        refreshAppearance()
    }

    private func refreshAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = tintColor.withAlphaComponent(0.12).cgColor
            iconView.image = TBAppKitTheme.symbolImage(symbolName, pointSize: 13, weight: .semibold, color: tintColor)
        }
    }

    @objc private func primaryClicked() { primaryHandler?() }
    @objc private func secondaryClicked() { secondaryHandler?() }
}

final class TBSparklineView: TBBitmapCanvasView {
    var values: [Double] = [] {
        didSet {
            if values != oldValue { needsDisplay = true }
        }
    }
    var strokeColor: NSColor = TBAppKitColor.cpuAccent {
        didSet {
            if strokeColor != oldValue { needsDisplay = true }
        }
    }
    /// Optional fixed vertical scale (e.g. `0...100` for percentages). When nil, auto-scales with optional zero baseline.
    var fixedDomain: ClosedRange<Double>? {
        didSet {
            if fixedDomain != oldValue { needsDisplay = true }
        }
    }
    /// Keeps lower bound at 0 when `fixedDomain == nil` so small fluctuations don't fill 100% height.
    var anchorMinToZero: Bool = true {
        didSet {
            if anchorMinToZero != oldValue { needsDisplay = true }
        }
    }
    /// Target horizontal slot count (right-aligned when fewer samples have arrived so 5 samples don't stretch full width).
    var capacity: Int = 60 {
        didSet {
            if capacity != oldValue { needsDisplay = true }
        }
    }
    var fillArea: Bool = true {
        didSet {
            if fillArea != oldValue { needsDisplay = true }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }

    override func shouldRenderBitmap() -> Bool {
        !values.isEmpty
    }

    override func renderBitmap(in ctx: CGContext, bounds: CGRect) {
        guard !values.isEmpty else { return }
        let minV: Double
        let maxV: Double
        if let fixed = fixedDomain {
            minV = fixed.lowerBound
            maxV = fixed.upperBound
        } else {
            let rawMin = values.min() ?? 0
            let rawMax = values.max() ?? 1
            minV = anchorMinToZero ? min(0, rawMin) : rawMin
            maxV = max(minV + 1.0, rawMax * 1.15)
        }
        let span = max(1e-4, maxV - minV)
        let padY: CGFloat = 2
        let w = bounds.width
        let h = max(1, bounds.height - padY * 2)

        // Subtle baseline
        ctx.saveGState()
        ctx.setStrokeColor(TBAppKitColor.gridLine.cgColor)
        ctx.setLineWidth(0.75)
        ctx.move(to: CGPoint(x: 0, y: padY))
        ctx.addLine(to: CGPoint(x: w, y: padY))
        ctx.strokePath()
        ctx.restoreGState()

        let effectiveCount = max(2, max(capacity, values.count))
        let startSlot = effectiveCount - values.count

        let linePath = CGMutablePath()
        var firstPt = CGPoint.zero
        var lastPt = CGPoint.zero

        for (idx, val) in values.enumerated() {
            let slot = startSlot + idx
            let x = w * CGFloat(slot) / CGFloat(effectiveCount - 1)
            let clamped = min(maxV, max(minV, val))
            let y = padY + h * CGFloat((clamped - minV) / span)
            let pt = CGPoint(x: x, y: y)
            if idx == 0 {
                firstPt = pt
                linePath.move(to: pt)
            } else {
                linePath.addLine(to: pt)
            }
            lastPt = pt
        }

        if values.count == 1 {
            // Draw a crisp dot + short tail so single-sample state is immediately visible
            let tailX = max(0, lastPt.x - max(4, w / CGFloat(effectiveCount - 1)))
            linePath.move(to: CGPoint(x: tailX, y: lastPt.y))
            linePath.addLine(to: lastPt)
            firstPt = CGPoint(x: tailX, y: lastPt.y)
        }

        if fillArea {
            let areaPath = CGMutablePath()
            areaPath.addPath(linePath)
            areaPath.addLine(to: CGPoint(x: lastPt.x, y: padY))
            areaPath.addLine(to: CGPoint(x: firstPt.x, y: padY))
            areaPath.closeSubpath()

            ctx.saveGState()
            ctx.addPath(areaPath)
            ctx.clip()
            let colors = [
                strokeColor.withAlphaComponent(0.24).cgColor,
                strokeColor.withAlphaComponent(0.02).cgColor,
            ] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                ctx.drawLinearGradient(
                    grad,
                    start: CGPoint(x: 0, y: padY + h),
                    end: CGPoint(x: 0, y: padY),
                    options: []
                )
            }
            ctx.restoreGState()
        }

        ctx.setStrokeColor(strokeColor.cgColor)
        ctx.setLineWidth(1.5)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.addPath(linePath)
        ctx.strokePath()
    }
}
