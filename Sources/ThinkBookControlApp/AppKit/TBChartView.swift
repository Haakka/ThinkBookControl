import AppKit
import CoreGraphics
import CoreText
import Foundation

// MARK: - Chart Data Models

enum TBChartSeriesStyle {
    case line
    case scatterDots(radius: CGFloat, colorForValue: ((Double) -> NSColor)?)
}

struct TBChartSeries {
    let id: String
    let label: String
    let color: NSColor
    let values: [Double?]
    let timestamps: [Date]
    let dashed: Bool
    let dashPattern: [CGFloat]
    let lineWidth: CGFloat
    let fillGradient: Bool
    let style: TBChartSeriesStyle

    init(
        id: String,
        label: String,
        color: NSColor,
        values: [Double?],
        timestamps: [Date],
        dashed: Bool = false,
        dashPattern: [CGFloat] = [4, 3],
        lineWidth: CGFloat = 1.75,
        fillGradient: Bool = false,
        style: TBChartSeriesStyle = .line
    ) {
        self.id = id
        self.label = label
        self.color = color
        self.values = values
        self.timestamps = timestamps
        self.dashed = dashed
        self.dashPattern = dashPattern
        self.lineWidth = lineWidth
        self.fillGradient = fillGradient
        self.style = style
    }
}

struct TBChartRuleLine {
    let value: Double
    let label: String
    let color: NSColor
    let dashed: Bool

    init(value: Double, label: String, color: NSColor, dashed: Bool = true) {
        self.value = value
        self.label = label
        self.color = color
        self.dashed = dashed
    }
}

struct TBChartLegendSpec {
    let color: NSColor
    let text: String
    let dashed: Bool

    init(color: NSColor, text: String, dashed: Bool = false) {
        self.color = color
        self.text = text
        self.dashed = dashed
    }
}

struct TBChartYDomain: Equatable {
    let range: ClosedRange<Double>
    let ticks: [Double]
    let peakValue: Double?

    static func compute(
        values: [Double],
        referenceValues: [Double] = [],
        baseline: ClosedRange<Double>,
        hardBounds: ClosedRange<Double>,
        stepCandidates: [Double] = [5, 10, 15, 20, 25, 50, 100, 250, 500, 1000],
        headroomFraction: Double = 0.10,
        desiredTickCount: Int = 5
    ) -> TBChartYDomain {
        var peak: Double?
        var observedMin = Double.infinity
        var observedMax = -Double.infinity
        for value in values where value.isFinite {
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
        if observedMin < lower {
            let span = max(1.0, upper - observedMin)
            lower = max(hardBounds.lowerBound, observedMin - span * headroomFraction)
        }
        if observedMax > upper {
            let span = max(1.0, observedMax - lower)
            upper = min(hardBounds.upperBound, observedMax + span * headroomFraction)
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
        return TBChartYDomain(range: snappedLower...snappedUpper, ticks: ticks, peakValue: peak)
    }

    static func temperature(values: [Double], referenceValues: [Double] = [92, 96]) -> TBChartYDomain {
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

    static func fanRPM(values: [Double], minHint: Int = 1200, maxHint: Int = 5600) -> TBChartYDomain {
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

    static func powerWatts(values: [Double], referenceValues: [Double] = []) -> TBChartYDomain {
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

    static func gpuPState(values: [Double]) -> TBChartYDomain {
        let base = compute(
            values: values,
            baseline: 0...8,
            hardBounds: 0...16,
            stepCandidates: [2, 4],
            headroomFraction: 0.10,
            desiredTickCount: 4
        )
        return TBChartYDomain(
            range: (base.range.lowerBound - 0.8)...(base.range.upperBound + 0.8),
            ticks: base.ticks,
            peakValue: base.peakValue
        )
    }
}

// MARK: - CoreGraphics + CoreText Plot View (O(1) Decoupled Crosshair Overlay)

@MainActor
final class TBChartView: TBBitmapCanvasView {
    private let overlayView = TBChartCrosshairOverlayView()

    private var seriesList: [TBChartSeries] = []
    private var ruleLines: [TBChartRuleLine] = []
    private var xDomain: ClosedRange<Date> = Date().addingTimeInterval(-30)...Date()
    private var yDomain: TBChartYDomain = TBChartYDomain(range: 0...100, ticks: [0, 25, 50, 75, 100], peakValue: nil)
    private var yTickFormatter: (Double) -> String = { "\(Int($0.rounded()))" }
    private var xTickDates: [Date] = []

    private var cachedYTickKey: String = ""
    private var cachedYLines: [(Double, CTLine)] = []
    private var cachedXTickKey: String = ""
    private var cachedXLines: [(Date, CTLine)] = []
    private var cachedAppearanceIsDark: Bool?

    private let plotInsets = NSEdgeInsets(top: 10, left: 44, bottom: 20, right: 10)
    private(set) var chartRedrawCount: Int = 0

    var onHoverTimestamp: ((Date?) -> Void)?

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private static let shortTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "mm:ss"
        return f
    }()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        overlayView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(overlayView)
        NSLayoutConstraint.activate([
            overlayView.leadingAnchor.constraint(equalTo: leadingAnchor),
            overlayView.trailingAnchor.constraint(equalTo: trailingAnchor),
            overlayView.topAnchor.constraint(equalTo: topAnchor),
            overlayView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        overlayView.onHoverX = { [weak self] viewX in
            self?.handleHoverX(viewX)
        }
    }

    func updateData(
        series: [TBChartSeries],
        rules: [TBChartRuleLine],
        xDomain: ClosedRange<Date>,
        yDomain: TBChartYDomain,
        yTickFormatter: @escaping (Double) -> String
    ) {
        self.seriesList = series
        self.ruleLines = rules
        self.xDomain = xDomain
        self.yDomain = yDomain
        self.yTickFormatter = yTickFormatter
        self.xTickDates = Self.computeXTickDates(for: xDomain, count: 5)
        rebuildTickCacheIfNeeded()
        overlayView.plotRect = plotRect(for: bounds)
        overlayView.xDomain = xDomain
        needsDisplay = true
    }

    func updateCrosshair(timestamp: Date?, calloutSegments: [(String, NSColor)]?, isHoveredChart: Bool) {
        overlayView.plotRect = plotRect(for: bounds)
        overlayView.xDomain = xDomain
        overlayView.inspectedTimestamp = timestamp
        overlayView.calloutSegments = isHoveredChart ? calloutSegments : nil
        overlayView.needsDisplay = true
    }

    override func layout() {
        super.layout()
        overlayView.plotRect = plotRect(for: bounds)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        cachedAppearanceIsDark = nil
        rebuildTickCacheIfNeeded()
        needsDisplay = true
        overlayView.needsDisplay = true
    }

    private func plotRect(for rect: NSRect) -> CGRect {
        let w = max(10, rect.width - plotInsets.left - plotInsets.right)
        let h = max(10, rect.height - plotInsets.bottom - plotInsets.top)
        return CGRect(x: plotInsets.left, y: plotInsets.bottom, width: w, height: h)
    }

    private static func computeXTickDates(for domain: ClosedRange<Date>, count: Int) -> [Date] {
        let span = max(1, domain.upperBound.timeIntervalSince(domain.lowerBound))
        let n = max(2, count)
        return (0..<n).map { i in
            domain.lowerBound.addingTimeInterval(span * Double(i) / Double(n - 1))
        }
    }

    private func isDarkAppearance() -> Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func rebuildTickCacheIfNeeded() {
        let isDark = isDarkAppearance()
        let appearanceChanged = cachedAppearanceIsDark != isDark
        cachedAppearanceIsDark = isDark

        let font = CTFontCreateWithName("HelveticaNeue" as CFString, 10, nil)
        var labelColor = TBAppKitColor.textSecondary.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            labelColor = TBAppKitColor.textSecondary.cgColor
        }
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): labelColor,
        ]

        let yLabels = yDomain.ticks.map { ($0, yTickFormatter($0)) }
        let yKey = yLabels.map { "\($0.0):\($0.1)" }.joined(separator: "|")
        if appearanceChanged || yKey != cachedYTickKey {
            cachedYTickKey = yKey
            cachedYLines = yLabels.map { value, text in
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
                return (value, line)
            }
        }

        let span = xDomain.upperBound.timeIntervalSince(xDomain.lowerBound)
        let fmt = span >= 3600 ? Self.timeFormatter : Self.shortTimeFormatter
        let xLabels = xTickDates.map { ($0, fmt.string(from: $0)) }
        let xKey = xLabels.map { "\(Int($0.0.timeIntervalSince1970)):\($0.1)" }.joined(separator: "|")
        if appearanceChanged || xKey != cachedXTickKey {
            cachedXTickKey = xKey
            cachedXLines = xLabels.map { date, text in
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
                return (date, line)
            }
        }
    }

    override func renderBitmap(in ctx: CGContext, bounds: CGRect) {
        chartRedrawCount &+= 1
        rebuildTickCacheIfNeeded()

        let plot = plotRect(for: bounds)
        let yMin = yDomain.range.lowerBound
        let ySpan = max(1e-6, yDomain.range.upperBound - yMin)
        let xMin = xDomain.lowerBound.timeIntervalSinceReferenceDate
        let xSpan = max(1e-3, xDomain.upperBound.timeIntervalSinceReferenceDate - xMin)

        func xFor(_ date: Date) -> CGFloat {
            let t = (date.timeIntervalSinceReferenceDate - xMin) / xSpan
            return plot.minX + plot.width * CGFloat(t)
        }

        func yFor(_ val: Double) -> CGFloat {
            let t = (val - yMin) / ySpan
            return plot.minY + plot.height * CGFloat(t)
        }

        let gridColor = TBAppKitColor.gridLine.cgColor
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        // Horizontal Y gridlines + cached CTLine Y labels
        for (tickVal, ctLine) in cachedYLines {
            let y = yFor(tickVal)
            guard y >= plot.minY - 1 && y <= plot.maxY + 1 else { continue }
            ctx.saveGState()
            ctx.setStrokeColor(gridColor)
            ctx.setLineWidth(0.5)
            ctx.setLineDash(phase: 0, lengths: [3, 3])
            ctx.strokeLineSegments(between: [CGPoint(x: plot.minX, y: y), CGPoint(x: plot.maxX, y: y)])
            ctx.restoreGState()

            let bounds = CTLineGetBoundsWithOptions(ctLine, [])
            ctx.saveGState()
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: plot.minX - 6 - bounds.width, y: y - 3.5)
            CTLineDraw(ctLine, ctx)
            ctx.restoreGState()
        }

        // Vertical X gridlines + cached CTLine X labels
        for (index, item) in cachedXLines.enumerated() {
            let x = xFor(item.0)
            ctx.saveGState()
            ctx.setStrokeColor(gridColor)
            ctx.setLineWidth(0.5)
            ctx.strokeLineSegments(between: [CGPoint(x: x, y: plot.minY), CGPoint(x: x, y: plot.maxY)])
            ctx.restoreGState()

            let lineBounds = CTLineGetBoundsWithOptions(item.1, [])
            var textX = x - lineBounds.width * 0.5
            if index == 0 {
                textX = max(plot.minX, textX)
            } else if index == cachedXLines.count - 1 {
                textX = min(plot.maxX - lineBounds.width, textX)
            }
            ctx.saveGState()
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: textX, y: plot.minY - 14)
            CTLineDraw(item.1, ctx)
            ctx.restoreGState()
        }

        // Clip plot contents strictly inside plot rect
        ctx.saveGState()
        ctx.clip(to: plot)

        // Reference rule lines (e.g. 92°C fuse, 96°C emergency)
        for rule in ruleLines {
            let y = yFor(rule.value)
            guard y >= plot.minY && y <= plot.maxY else { continue }
            ctx.saveGState()
            ctx.setStrokeColor(rule.color.cgColor)
            ctx.setLineWidth(1.0)
            if rule.dashed {
                ctx.setLineDash(phase: 0, lengths: [5, 4])
            }
            ctx.strokeLineSegments(between: [CGPoint(x: plot.minX, y: y), CGPoint(x: plot.maxX, y: y)])
            ctx.restoreGState()
        }

        // Series paths (preserving nil-gap breaks)
        for series in seriesList {
            let count = min(series.values.count, series.timestamps.count)
            guard count > 0 else { continue }

            switch series.style {
            case .scatterDots(let radius, let colorForValue):
                for idx in 0..<count {
                    guard let v = series.values[idx], v.isFinite else { continue }
                    let pt = CGPoint(x: xFor(series.timestamps[idx]), y: yFor(v))
                    let dotColor = colorForValue?(v) ?? series.color
                    ctx.setFillColor(dotColor.cgColor)
                    ctx.fillEllipse(in: CGRect(x: pt.x - radius, y: pt.y - radius, width: radius * 2, height: radius * 2))
                }
            case .line:
                var segmentPath: CGMutablePath?
                var segFirstX: CGFloat = 0
                var segLastX: CGFloat = 0
                var segments: [(CGPath, CGFloat, CGFloat)] = []

                for idx in 0..<count {
                    if let v = series.values[idx], v.isFinite {
                        let px = xFor(series.timestamps[idx])
                        let py = yFor(v)
                        if let path = segmentPath {
                            path.addLine(to: CGPoint(x: px, y: py))
                            segLastX = px
                        } else {
                            let path = CGMutablePath()
                            path.move(to: CGPoint(x: px, y: py))
                            segmentPath = path
                            segFirstX = px
                            segLastX = px
                        }
                    } else if let finished = segmentPath {
                        segments.append((finished, segFirstX, segLastX))
                        segmentPath = nil
                    }
                }
                if let finished = segmentPath {
                    segments.append((finished, segFirstX, segLastX))
                }

                for (path, firstX, lastX) in segments {
                    if series.fillGradient, let area = path.mutableCopy() {
                        area.addLine(to: CGPoint(x: lastX, y: plot.minY))
                        area.addLine(to: CGPoint(x: firstX, y: plot.minY))
                        area.closeSubpath()

                        let topColor = series.color.withAlphaComponent(0.24).cgColor
                        let bottomColor = series.color.withAlphaComponent(0.0).cgColor
                        if let gradient = CGGradient(
                            colorsSpace: colorSpace,
                            colors: [topColor, bottomColor] as CFArray,
                            locations: [0.0, 1.0]
                        ) {
                            ctx.saveGState()
                            ctx.addPath(area)
                            ctx.clip()
                            ctx.drawLinearGradient(
                                gradient,
                                start: CGPoint(x: 0, y: plot.maxY),
                                end: CGPoint(x: 0, y: plot.minY),
                                options: []
                            )
                            ctx.restoreGState()
                        }
                    }

                    ctx.saveGState()
                    ctx.setStrokeColor(series.color.cgColor)
                    ctx.setLineWidth(series.lineWidth)
                    ctx.setLineJoin(.round)
                    ctx.setLineCap(.round)
                    if series.dashed {
                        ctx.setLineDash(phase: 0, lengths: series.dashPattern)
                    }
                    ctx.addPath(path)
                    ctx.strokePath()
                    ctx.restoreGState()
                }
            }
        }

        ctx.restoreGState() // plot clip
    }

    private func handleHoverX(_ viewX: CGFloat?) {
        guard let viewX else {
            onHoverTimestamp?(nil)
            return
        }
        let plot = plotRect(for: bounds)
        guard viewX >= plot.minX, viewX <= plot.maxX, plot.width > 0 else {
            onHoverTimestamp?(nil)
            return
        }
        let fraction = Double((viewX - plot.minX) / plot.width)
        let span = xDomain.upperBound.timeIntervalSince(xDomain.lowerBound)
        let date = xDomain.lowerBound.addingTimeInterval(span * min(1, max(0, fraction)))
        onHoverTimestamp?(date)
    }
}

// MARK: - Lightweight Crosshair Overlay (Never Rebuilds Chart Paths)

@MainActor
private final class TBChartCrosshairOverlayView: TBBitmapCanvasView {
    var plotRect: CGRect = .zero
    var xDomain: ClosedRange<Date> = Date().addingTimeInterval(-30)...Date()
    var inspectedTimestamp: Date?
    var calloutSegments: [(String, NSColor)]?
    var onHoverX: ((CGFloat?) -> Void)?
    private var trackingArea: NSTrackingArea?

    override func shouldRenderBitmap() -> Bool {
        inspectedTimestamp != nil && plotRect.width > 1
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let options: NSTrackingArea.Options = [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect]
        let area = NSTrackingArea(rect: bounds, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        onHoverX?(pt.x)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverX?(nil)
    }

    override func renderBitmap(in ctx: CGContext, bounds: CGRect) {
        guard let inspectedTimestamp, plotRect.width > 1 else { return }

        let xMin = xDomain.lowerBound.timeIntervalSinceReferenceDate
        let xSpan = max(1e-3, xDomain.upperBound.timeIntervalSinceReferenceDate - xMin)
        let t = (inspectedTimestamp.timeIntervalSinceReferenceDate - xMin) / xSpan
        guard t >= -0.001 && t <= 1.001 else { return }
        let absX = plotRect.minX + plotRect.width * CGFloat(min(1, max(0, t)))

        ctx.saveGState()
        ctx.setStrokeColor(TBAppKitColor.textPrimary.withAlphaComponent(0.32).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokeLineSegments(between: [CGPoint(x: absX, y: plotRect.minY), CGPoint(x: absX, y: plotRect.maxY)])
        ctx.restoreGState()

        if let calloutSegments, !calloutSegments.isEmpty {
            let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
            let attrString = NSMutableAttributedString()
            for (index, seg) in calloutSegments.enumerated() {
                if index > 0 {
                    attrString.append(NSAttributedString(string: "  ", attributes: [.font: font]))
                }
                attrString.append(NSAttributedString(string: seg.0, attributes: [
                    .font: font,
                    .foregroundColor: seg.1,
                ]))
            }
            let textSize = attrString.size()
            let pillW = min(max(80, plotRect.width - 12), textSize.width + 16)
            let pillH: CGFloat = 22
            let clampedX = min(max(absX - pillW * 0.5, plotRect.minX + 4), plotRect.maxX - pillW - 4)
            let pillRect = CGRect(x: clampedX, y: plotRect.maxY - pillH - 4, width: pillW, height: pillH)

            let pillPath = CGPath(roundedRect: pillRect, cornerWidth: pillH * 0.5, cornerHeight: pillH * 0.5, transform: nil)
            ctx.saveGState()
            ctx.addPath(pillPath)
            ctx.setFillColor(TBAppKitColor.pill.withAlphaComponent(0.95).cgColor)
            ctx.fillPath()
            ctx.addPath(pillPath)
            ctx.setStrokeColor(TBAppKitColor.borderStrong.cgColor)
            ctx.setLineWidth(0.75)
            ctx.strokePath()
            ctx.restoreGState()

            attrString.draw(in: CGRect(
                x: pillRect.minX + 8,
                y: pillRect.minY + (pillH - textSize.height) * 0.5,
                width: pillRect.width - 16,
                height: textSize.height
            ))
        }
    }
}

// MARK: - Chart Card Container

@MainActor
final class TBChartCardView: TBCardView {
    private let iconBadge: TBIconBadgeView
    private let titleLabel: NSTextField
    private let peakPill = TBStatusPillView()
    private let glitchPill = TBStatusPillView()
    private let legendStack = NSStackView()
    private let emptyContainer = NSView()
    private let emptySpinner = NSProgressIndicator()
    private let emptyLabel: NSTextField
    let chartView = TBChartView()

    init(
        title: String,
        icon: String,
        badgeColor: NSColor,
        chartHeight: CGFloat,
        emptyMessage: String,
        legends: [TBChartLegendSpec]
    ) {
        self.iconBadge = TBIconBadgeView(symbol: icon, color: badgeColor, size: 24, cornerRadius: 6)
        self.titleLabel = TBAppKitTheme.makeLabel(title, font: TBAppKitFont.sectionTitle)
        self.titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        self.emptyLabel = TBAppKitTheme.makeLabel(emptyMessage, font: TBAppKitFont.body, color: TBAppKitColor.textSecondary)
        super.init(cornerRadius: TBAppKitRadius.card)

        let headerRow = NSStackView()
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 8
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        headerRow.addArrangedSubview(iconBadge)
        headerRow.addArrangedSubview(titleLabel)
        peakPill.isHidden = true
        glitchPill.isHidden = true
        headerRow.addArrangedSubview(peakPill)
        headerRow.addArrangedSubview(glitchPill)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        headerRow.addArrangedSubview(spacer)

        legendStack.orientation = .horizontal
        legendStack.alignment = .centerY
        legendStack.spacing = 10
        for item in legends {
            legendStack.addArrangedSubview(Self.makeLegendItem(item))
        }
        headerRow.addArrangedSubview(legendStack)

        addSubview(headerRow)
        addSubview(chartView)
        addSubview(emptyContainer)

        emptyContainer.translatesAutoresizingMaskIntoConstraints = false
        emptySpinner.style = .spinning
        emptySpinner.controlSize = .small
        emptySpinner.translatesAutoresizingMaskIntoConstraints = false
        let emptyStack = NSStackView(views: [emptySpinner, emptyLabel])
        emptyStack.orientation = .vertical
        emptyStack.alignment = .centerX
        emptyStack.spacing = 6
        emptyStack.translatesAutoresizingMaskIntoConstraints = false
        emptyContainer.addSubview(emptyStack)

        NSLayoutConstraint.activate([
            headerRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TBAppKitSpacing.cardPadding),
            headerRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TBAppKitSpacing.cardPadding),
            headerRow.topAnchor.constraint(equalTo: topAnchor, constant: TBAppKitSpacing.cardPadding),

            chartView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TBAppKitSpacing.cardPadding),
            chartView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TBAppKitSpacing.cardPadding),
            chartView.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 10),
            chartView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TBAppKitSpacing.cardPadding),
            chartView.heightAnchor.constraint(equalToConstant: chartHeight),

            emptyContainer.leadingAnchor.constraint(equalTo: chartView.leadingAnchor),
            emptyContainer.trailingAnchor.constraint(equalTo: chartView.trailingAnchor),
            emptyContainer.topAnchor.constraint(equalTo: chartView.topAnchor),
            emptyContainer.bottomAnchor.constraint(equalTo: chartView.bottomAnchor),

            emptyStack.centerXAnchor.constraint(equalTo: emptyContainer.centerXAnchor),
            emptyStack.centerYAnchor.constraint(equalTo: emptyContainer.centerYAnchor),
        ])
    }

    func setHeaderStatus(peakText: String?, peakColor: NSColor, glitchCount: Int, isEmpty: Bool) {
        if let peakText {
            peakPill.isHidden = false
            peakPill.update(text: peakText, color: peakColor)
        } else {
            peakPill.isHidden = true
        }
        if glitchCount > 0 {
            glitchPill.isHidden = false
            glitchPill.update(
                text: "已过滤 \(TBAppKitTheme.plainInt(glitchCount)) 毛刺",
                icon: "waveform.badge.exclamationmark",
                color: TBAppKitColor.orange
            )
        } else {
            glitchPill.isHidden = true
        }
        emptyContainer.isHidden = !isEmpty
        chartView.isHidden = isEmpty
        if isEmpty {
            emptySpinner.startAnimation(nil)
        } else {
            emptySpinner.stopAnimation(nil)
        }
    }

    func setLegends(_ legends: [TBChartLegendSpec]) {
        for view in legendStack.arrangedSubviews {
            legendStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for item in legends {
            legendStack.addArrangedSubview(Self.makeLegendItem(item))
        }
    }

    private static func makeLegendItem(_ item: TBChartLegendSpec) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 4

        let swatch = LegendSwatchView(color: item.color, dashed: item.dashed)
        let label = TBAppKitTheme.makeLabel(item.text, font: TBAppKitFont.micro, color: TBAppKitColor.textSecondary)
        row.addArrangedSubview(swatch)
        row.addArrangedSubview(label)
        return row
    }
}

private final class LegendSwatchView: TBBitmapCanvasView {
    private let color: NSColor
    private let dashed: Bool

    init(color: NSColor, dashed: Bool) {
        self.color = color
        self.dashed = dashed
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: dashed ? 12 : 6).isActive = true
        heightAnchor.constraint(equalToConstant: dashed ? 4 : 6).isActive = true
    }

    override func renderBitmap(in ctx: CGContext, bounds: CGRect) {
        if dashed {
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(2)
            ctx.setLineCap(.round)
            ctx.setLineDash(phase: 0, lengths: [3, 2])
            ctx.strokeLineSegments(between: [CGPoint(x: 0, y: bounds.midY), CGPoint(x: bounds.maxX, y: bounds.midY)])
        } else {
            ctx.setFillColor(color.cgColor)
            ctx.fillEllipse(in: bounds)
        }
    }
}
