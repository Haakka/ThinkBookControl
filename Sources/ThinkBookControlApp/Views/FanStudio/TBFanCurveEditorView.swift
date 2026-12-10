import AppKit
import CoreGraphics
import ThinkBookShared

enum TBFanCurveChannel: Int, CaseIterable {
    case cpu = 0
    case gpu = 1

    var title: String {
        switch self {
        case .cpu: return "CPU 曲线"
        case .gpu: return "GPU 曲线"
        }
    }

    var accent: NSColor {
        switch self {
        case .cpu: return TBAppKitColor.orange
        case .gpu: return TBAppKitColor.teal
        }
    }
}

@MainActor
final class TBFanCurveEditorView: NSView {
    var onCurvesChanged: (([FanCurvePoint], [FanCurvePoint]) -> Void)?

    private var cpuCurve: [FanCurvePoint] = ScenarioProfile.smart.cpuCurve
    private var gpuCurve: [FanCurvePoint] = ScenarioProfile.smart.gpuCurve
    private var activeChannel: TBFanCurveChannel = .cpu
    private var currentCpuTempC: Double?
    private var currentGpuTempC: Double?
    private var minRPM: Int = 1200
    private var maxRPM: Int = 5500
    private var cpuFanIndex: Int = 0
    private var cooperativeEnabled: Bool = false
    private var fan1FeedforwardRPM: Int = 0
    private var fan2FeedforwardRPM: Int = 0

    private var showComparison: Bool = true
    private var selectedIndex: Int?

    // Toolbar UI
    private let channelSegment = NSSegmentedControl(labels: ["CPU 曲线", "GPU 曲线"], trackingMode: .selectOne, target: nil, action: nil)
    private let comparisonCheck = NSButton(checkboxWithTitle: "叠加对比曲线", target: nil, action: nil)
    private let feedforwardPill = TBStatusPillView(text: "", icon: "sparkles", color: TBAppKitColor.indigo)
    private let selectedInfoLabel = TBAppKitTheme.makeLabel("", font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold))
    private let deletePointButton = NSButton(title: "删除节点", target: nil, action: nil)
    private let hintLabel = TBAppKitTheme.makeLabel("拖拽节点调节 · 双击空白插点 · 100 RPM 步进", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary, alignment: .right)

    // Canvas & chip strip
    private let canvasView = TBFanCurveCanvasView()
    private let chipScrollView = NSScrollView()
    private let chipStack = NSStackView()

    private var activePoints: [FanCurvePoint] {
        activeChannel == .cpu ? cpuCurve : gpuCurve
    }

    private var inactivePoints: [FanCurvePoint] {
        activeChannel == .cpu ? gpuCurve : cpuCurve
    }

    private var liveTempForChannel: Double? {
        activeChannel == .cpu ? currentCpuTempC : currentGpuTempC
    }

    private var activeFeedforwardRPM: Int {
        guard cooperativeEnabled else { return 0 }
        switch activeChannel {
        case .cpu: return cpuFanIndex == 0 ? fan1FeedforwardRPM : fan2FeedforwardRPM
        case .gpu: return cpuFanIndex == 0 ? fan2FeedforwardRPM : fan1FeedforwardRPM
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var lastChipKey: String = ""

    func update(
        cpuCurve: [FanCurvePoint],
        gpuCurve: [FanCurvePoint],
        currentCpuTempC: Double?,
        currentGpuTempC: Double?,
        minRPM: Int,
        maxRPM: Int,
        cpuFanIndex: Int,
        cooperativeEnabled: Bool,
        fan1FeedforwardRPM: Int,
        fan2FeedforwardRPM: Int
    ) {
        self.cpuCurve = cpuCurve
        self.gpuCurve = gpuCurve
        self.currentCpuTempC = currentCpuTempC
        self.currentGpuTempC = currentGpuTempC
        self.minRPM = minRPM
        self.maxRPM = maxRPM
        self.cpuFanIndex = cpuFanIndex
        self.cooperativeEnabled = cooperativeEnabled
        self.fan1FeedforwardRPM = fan1FeedforwardRPM
        self.fan2FeedforwardRPM = fan2FeedforwardRPM

        if let sel = selectedIndex, !activePoints.indices.contains(sel) {
            selectedIndex = nil
        }
        let chipKey = "\(activeChannel.rawValue)|\(selectedIndex ?? -1)|\(activePoints.map { "\(Int($0.tempC.rounded())):\($0.rpm)" }.joined(separator: ","))"
        let needChips = (chipKey != lastChipKey)
        lastChipKey = chipKey
        refreshView(rebuildChips: needChips)
    }

    private func setupUI() {
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 12
        root.translatesAutoresizingMaskIntoConstraints = false
        addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: leadingAnchor),
            root.trailingAnchor.constraint(equalTo: trailingAnchor),
            root.topAnchor.constraint(equalTo: topAnchor),
            root.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        // Toolbar
        let toolbar = NSStackView()
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 10
        toolbar.translatesAutoresizingMaskIntoConstraints = false

        channelSegment.segmentStyle = .rounded
        channelSegment.controlSize = .small
        channelSegment.selectedSegment = 0
        channelSegment.target = self
        channelSegment.action = #selector(channelChanged)
        channelSegment.widthAnchor.constraint(equalToConstant: 184).isActive = true

        comparisonCheck.state = .on
        comparisonCheck.font = TBAppKitFont.body
        comparisonCheck.target = self
        comparisonCheck.action = #selector(comparisonToggled)

        feedforwardPill.isHidden = true

        deletePointButton.bezelStyle = .rounded
        deletePointButton.controlSize = .small
        deletePointButton.image = TBAppKitTheme.symbolImage("trash", pointSize: 11, weight: .medium, color: .systemRed)
        deletePointButton.imagePosition = .imageLeading
        deletePointButton.contentTintColor = .systemRed
        deletePointButton.target = self
        deletePointButton.action = #selector(deleteSelectedClicked)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        toolbar.addArrangedSubview(channelSegment)
        toolbar.addArrangedSubview(comparisonCheck)
        toolbar.addArrangedSubview(feedforwardPill)
        toolbar.addArrangedSubview(spacer)
        toolbar.addArrangedSubview(selectedInfoLabel)
        toolbar.addArrangedSubview(deletePointButton)
        toolbar.addArrangedSubview(hintLabel)

        root.addArrangedSubview(toolbar)
        toolbar.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        // Interactive Canvas
        canvasView.translatesAutoresizingMaskIntoConstraints = false
        canvasView.heightAnchor.constraint(equalToConstant: 240).isActive = true
        canvasView.onSelectIndex = { [weak self] idx in
            guard let self else { return }
            self.selectedIndex = idx
            self.refreshView(rebuildChips: true)
        }
        canvasView.onMovePoint = { [weak self] idx, rawTemp, rawRPM in
            self?.updatePoint(at: idx, rawTemp: rawTemp, rawRPM: rawRPM)
        }
        canvasView.onInsertPoint = { [weak self] rawTemp, rawRPM in
            self?.insertPoint(rawTemp: rawTemp, rawRPM: rawRPM)
        }
        canvasView.onDeleteSelected = { [weak self] in
            self?.deleteSelectedClicked()
        }
        root.addArrangedSubview(canvasView)
        canvasView.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        // Horizontal Chip Strip
        chipScrollView.drawsBackground = false
        chipScrollView.hasHorizontalScroller = false
        chipScrollView.hasVerticalScroller = false
        chipScrollView.borderType = .noBorder
        chipScrollView.translatesAutoresizingMaskIntoConstraints = false
        chipScrollView.heightAnchor.constraint(equalToConstant: 32).isActive = true

        chipStack.orientation = .horizontal
        chipStack.alignment = .centerY
        chipStack.spacing = 6
        chipStack.translatesAutoresizingMaskIntoConstraints = false

        let docView = TBFlippedView()
        docView.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(chipStack)
        NSLayoutConstraint.activate([
            chipStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor),
            chipStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor),
            chipStack.topAnchor.constraint(equalTo: docView.topAnchor, constant: 2),
            chipStack.bottomAnchor.constraint(equalTo: docView.bottomAnchor, constant: -2),
        ])
        chipScrollView.documentView = docView
        root.addArrangedSubview(chipScrollView)
        chipScrollView.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
    }

    @objc private func channelChanged() {
        activeChannel = TBFanCurveChannel(rawValue: channelSegment.selectedSegment) ?? .cpu
        selectedIndex = nil
        refreshView(rebuildChips: true)
    }

    @objc private func comparisonToggled() {
        showComparison = (comparisonCheck.state == .on)
        refreshView(rebuildChips: false)
    }

    @objc private func deleteSelectedClicked() {
        guard let idx = selectedIndex else { return }
        deletePoint(at: idx)
    }

    private func updatePoint(at index: Int, rawTemp: Double, rawRPM: Double) {
        var next = activePoints
        guard next.indices.contains(index) else { return }

        let minAllowedTemp = index > 0 ? next[index - 1].tempC + 2.0 : 35.0
        let maxAllowedTemp = index + 1 < next.count ? next[index + 1].tempC - 2.0 : 100.0
        let clampedTemp = min(max(rawTemp.rounded(), minAllowedTemp), maxAllowedTemp)

        let minAllowedRPM = index > 0 ? max(minRPM, next[index - 1].rpm) : minRPM
        let maxAllowedRPM = index + 1 < next.count ? min(maxRPM, next[index + 1].rpm) : maxRPM
        let clampedRPM = min(max(quantizeRPM(rawRPM), minAllowedRPM), maxAllowedRPM)

        next[index] = FanCurvePoint(clampedTemp, clampedRPM)
        commitPoints(next)
    }

    private func insertPoint(rawTemp: Double, rawRPM: Double) {
        guard activePoints.count < 24 else { return }
        let snappedTemp = min(max(rawTemp.rounded(), 35.0), 100.0)
        guard !activePoints.contains(where: { abs($0.tempC - snappedTemp) < 2.0 }) else { return }

        var next = activePoints
        let snappedRPM = quantizeRPM(rawRPM)
        let insertIndex = next.firstIndex(where: { $0.tempC > snappedTemp }) ?? next.endIndex
        let leftRPM = insertIndex > 0 ? next[insertIndex - 1].rpm : minRPM
        let rightRPM = insertIndex < next.count ? next[insertIndex].rpm : maxRPM
        let clampedRPM = min(max(snappedRPM, leftRPM), rightRPM)

        next.insert(FanCurvePoint(snappedTemp, clampedRPM), at: insertIndex)
        selectedIndex = insertIndex
        commitPoints(next)
    }

    private func deletePoint(at index: Int) {
        var next = activePoints
        guard next.count > 2, next.indices.contains(index) else { return }
        next.remove(at: index)
        selectedIndex = nil
        commitPoints(next)
    }

    private func commitPoints(_ points: [FanCurvePoint]) {
        if activeChannel == .cpu {
            cpuCurve = points
        } else {
            gpuCurve = points
        }
        onCurvesChanged?(cpuCurve, gpuCurve)
        refreshView(rebuildChips: true)
    }

    private func quantizeRPM(_ rpm: Double) -> Int {
        let snapped = Int((rpm / 100.0).rounded()) * 100
        return min(max(snapped, minRPM), maxRPM)
    }

    private func refreshView(rebuildChips: Bool) {
        if cooperativeEnabled && (fan1FeedforwardRPM > 0 || fan2FeedforwardRPM > 0) {
            feedforwardPill.isHidden = false
            let text = activeFeedforwardRPM > 0
                ? "协作前馈 +\(activeFeedforwardRPM) RPM"
                : "协作前馈 +\(fan1FeedforwardRPM) / +\(fan2FeedforwardRPM)"
            feedforwardPill.update(text: text, icon: "sparkles", color: TBAppKitColor.indigo)
        } else {
            feedforwardPill.isHidden = true
        }

        if let idx = selectedIndex, activePoints.indices.contains(idx) {
            let pt = activePoints[idx]
            selectedInfoLabel.stringValue = "已选: \(Int(pt.tempC.rounded()))°C → \(pt.rpm) RPM"
            selectedInfoLabel.textColor = activeChannel.accent
            selectedInfoLabel.isHidden = false
            deletePointButton.isHidden = false
            deletePointButton.isEnabled = activePoints.count > 2
            hintLabel.isHidden = true
        } else {
            selectedInfoLabel.isHidden = true
            deletePointButton.isHidden = true
            hintLabel.isHidden = false
        }

        canvasView.update(
            activePoints: activePoints,
            inactivePoints: inactivePoints,
            activeChannel: activeChannel,
            showComparison: showComparison,
            liveTemp: liveTempForChannel,
            minRPM: minRPM,
            maxRPM: maxRPM,
            activeFeedforwardRPM: activeFeedforwardRPM,
            selectedIndex: selectedIndex
        )

        if rebuildChips {
            for sub in chipStack.arrangedSubviews {
                chipStack.removeArrangedSubview(sub)
                sub.removeFromSuperview()
            }
            for (idx, pt) in activePoints.enumerated() {
                let chip = TBFanPointChipView(
                    index: idx,
                    point: pt,
                    accent: activeChannel.accent,
                    selected: selectedIndex == idx,
                    canDelete: activePoints.count > 2,
                    onSelect: { [weak self] i in
                        guard let self else { return }
                        self.selectedIndex = (self.selectedIndex == i) ? nil : i
                        self.refreshView(rebuildChips: true)
                    },
                    onDelete: { [weak self] i in
                        self?.deletePoint(at: i)
                    }
                )
                chipStack.addArrangedSubview(chip)
            }
        }
    }
}

// MARK: - Interactive Curve Canvas (Pure CoreGraphics)

private final class TBFanCurveCanvasView: TBBitmapCanvasView {
    var onSelectIndex: ((Int?) -> Void)?
    var onMovePoint: ((Int, Double, Double) -> Void)?
    var onInsertPoint: ((Double, Double) -> Void)?
    var onDeleteSelected: (() -> Void)?

    private var activePoints: [FanCurvePoint] = []
    private var inactivePoints: [FanCurvePoint] = []
    private var activeChannel: TBFanCurveChannel = .cpu
    private var showComparison: Bool = true
    private var liveTemp: Double?
    private var minRPM: Int = 1200
    private var maxRPM: Int = 5500
    private var activeFeedforwardRPM: Int = 0
    private var selectedIndex: Int?
    private var draggingIndex: Int?

    private var currentDomain = TBChartYDomain(range: 1200...5600, ticks: [1500, 2500, 3500, 4500, 5500], peakValue: nil)
    private let tempMin: Double = 35
    private let tempMax: Double = 100
    private let insets = NSEdgeInsets(top: 14, left: 48, bottom: 26, right: 16)

    override var acceptsFirstResponder: Bool { true }

    func update(
        activePoints: [FanCurvePoint],
        inactivePoints: [FanCurvePoint],
        activeChannel: TBFanCurveChannel,
        showComparison: Bool,
        liveTemp: Double?,
        minRPM: Int,
        maxRPM: Int,
        activeFeedforwardRPM: Int,
        selectedIndex: Int?
    ) {
        self.activePoints = activePoints
        self.inactivePoints = inactivePoints
        self.activeChannel = activeChannel
        self.showComparison = showComparison
        self.liveTemp = liveTemp
        self.minRPM = minRPM
        self.maxRPM = maxRPM
        self.activeFeedforwardRPM = activeFeedforwardRPM
        self.selectedIndex = selectedIndex

        let rawTargetRPM = liveTemp.map { interpolateRPM(at: $0, curve: activePoints) }
        let boostedTargetRPM: Int? = {
            guard let rawTargetRPM, activeFeedforwardRPM > 0 else { return nil }
            return min(maxRPM, rawTargetRPM + activeFeedforwardRPM)
        }()

        var allRPMs = activePoints.map { Double($0.rpm) }
        if showComparison {
            allRPMs.append(contentsOf: inactivePoints.map { Double($0.rpm) })
        }
        if let rawTargetRPM { allRPMs.append(Double(rawTargetRPM)) }
        if let boostedTargetRPM { allRPMs.append(Double(boostedTargetRPM)) }

        let lowerHint = min(1200, max(0, minRPM - 200))
        let upperHint = max(5600, maxRPM + 200)
        self.currentDomain = TBChartYDomain.fanRPM(values: allRPMs, minHint: lowerHint, maxHint: upperHint)
        needsDisplay = true
    }

    private func plotRect() -> CGRect {
        CGRect(
            x: insets.left,
            y: insets.bottom,
            width: max(40, bounds.width - insets.left - insets.right),
            height: max(40, bounds.height - insets.top - insets.bottom)
        )
    }

    private func xForTemp(_ temp: Double, in rect: CGRect) -> CGFloat {
        let frac = (temp - tempMin) / (tempMax - tempMin)
        return rect.minX + CGFloat(frac) * rect.width
    }

    private func yForRPM(_ rpm: Double, in rect: CGRect) -> CGFloat {
        let lower = currentDomain.range.lowerBound
        let span = max(1, currentDomain.range.upperBound - lower)
        let frac = (rpm - lower) / span
        return rect.minY + CGFloat(frac) * rect.height
    }

    private func tempForX(_ x: CGFloat, in rect: CGRect) -> Double {
        let frac = Double((x - rect.minX) / max(1, rect.width))
        return tempMin + frac * (tempMax - tempMin)
    }

    private func rpmForY(_ y: CGFloat, in rect: CGRect) -> Double {
        let frac = Double((y - rect.minY) / max(1, rect.height))
        let lower = currentDomain.range.lowerBound
        return lower + frac * (currentDomain.range.upperBound - lower)
    }

    private func nearestNodeIndex(to pt: CGPoint, maxDistance: CGFloat) -> Int? {
        let rect = plotRect()
        var bestIdx: Int?
        var bestDist = maxDistance
        for (idx, p) in activePoints.enumerated() {
            let px = xForTemp(p.tempC, in: rect)
            let py = yForRPM(Double(p.rpm), in: rect)
            let d = hypot(px - pt.x, py - pt.y)
            if d <= bestDist {
                bestDist = d
                bestIdx = idx
            }
        }
        return bestIdx
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let local = convert(event.locationInWindow, from: nil)
        let rect = plotRect()

        if event.clickCount == 2 {
            if rect.contains(local), nearestNodeIndex(to: local, maxDistance: 22) == nil {
                onInsertPoint?(tempForX(local.x, in: rect), rpmForY(local.y, in: rect))
            }
            return
        }

        if let hit = nearestNodeIndex(to: local, maxDistance: 26) {
            draggingIndex = hit
            selectedIndex = hit
            onSelectIndex?(hit)
        } else {
            draggingIndex = nil
            selectedIndex = nil
            onSelectIndex?(nil)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let idx = draggingIndex else { return }
        let local = convert(event.locationInWindow, from: nil)
        let rect = plotRect()
        let cx = min(max(local.x, rect.minX), rect.maxX)
        let cy = min(max(local.y, rect.minY), rect.maxY)
        onMovePoint?(idx, tempForX(cx, in: rect), rpmForY(cy, in: rect))
    }

    override func mouseUp(with event: NSEvent) {
        draggingIndex = nil
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117 {
            onDeleteSelected?()
            return
        }
        super.keyDown(with: event)
    }

    override func renderBitmap(in ctx: CGContext, bounds: CGRect) {
        let rect = plotRect()
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let activeColor = activeChannel.accent
        let compColor = activeChannel == .cpu ? TBAppKitColor.teal : TBAppKitColor.orange

        // Plot background card
        let bgPath = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.setFillColor(TBAppKitColor.inset.cgColor)
        ctx.addPath(bgPath)
        ctx.fillPath()
        ctx.setStrokeColor(TBAppKitColor.border.cgColor)
        ctx.setLineWidth(0.75)
        ctx.addPath(bgPath)
        ctx.strokePath()

        // Horizontal RPM grid lines & Y axis labels
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium),
            .foregroundColor: TBAppKitColor.textSecondary,
        ]
        for tick in currentDomain.ticks {
            let y = yForRPM(tick, in: rect)
            ctx.saveGState()
            ctx.setStrokeColor(TBAppKitColor.gridLine.cgColor)
            ctx.setLineWidth(0.75)
            ctx.setLineDash(phase: 0, lengths: [3, 3])
            ctx.move(to: CGPoint(x: rect.minX, y: y))
            ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
            ctx.strokePath()
            ctx.restoreGState()

            let txt = "\(Int(tick.rounded()))" as NSString
            let sz = txt.size(withAttributes: labelAttrs)
            txt.draw(at: CGPoint(x: rect.minX - 6 - sz.width, y: y - sz.height / 2), withAttributes: labelAttrs)
        }

        // Vertical Temperature grid & X labels
        for tempTick in stride(from: 40.0, through: 100.0, by: 10.0) {
            let x = xForTemp(tempTick, in: rect)
            ctx.saveGState()
            ctx.setStrokeColor(TBAppKitColor.gridLine.cgColor)
            ctx.setLineWidth(0.75)
            ctx.setLineDash(phase: 0, lengths: [3, 3])
            ctx.move(to: CGPoint(x: x, y: rect.minY))
            ctx.addLine(to: CGPoint(x: x, y: rect.maxY))
            ctx.strokePath()
            ctx.restoreGState()

            let txt = "\(Int(tempTick))°C" as NSString
            let sz = txt.size(withAttributes: labelAttrs)
            txt.draw(at: CGPoint(x: x - sz.width / 2, y: rect.minY - sz.height - 5), withAttributes: labelAttrs)
        }

        // Comparison curve (dashed)
        if showComparison && inactivePoints.count >= 2 {
            ctx.saveGState()
            let compPath = CGMutablePath()
            for (idx, pt) in inactivePoints.enumerated() {
                let p = CGPoint(x: xForTemp(pt.tempC, in: rect), y: yForRPM(Double(pt.rpm), in: rect))
                if idx == 0 { compPath.move(to: p) } else { compPath.addLine(to: p) }
            }
            ctx.setStrokeColor(compColor.withAlphaComponent(0.38).cgColor)
            ctx.setLineWidth(1.6)
            ctx.setLineDash(phase: 0, lengths: [5, 4])
            ctx.addPath(compPath)
            ctx.strokePath()
            ctx.restoreGState()
        }

        // Active area gradient + stroke
        if activePoints.count >= 2 {
            let linePath = CGMutablePath()
            let areaPath = CGMutablePath()
            for (idx, pt) in activePoints.enumerated() {
                let p = CGPoint(x: xForTemp(pt.tempC, in: rect), y: yForRPM(Double(pt.rpm), in: rect))
                if idx == 0 {
                    linePath.move(to: p)
                    areaPath.move(to: CGPoint(x: p.x, y: rect.minY))
                    areaPath.addLine(to: p)
                } else {
                    linePath.addLine(to: p)
                    areaPath.addLine(to: p)
                }
                if idx == activePoints.count - 1 {
                    areaPath.addLine(to: CGPoint(x: p.x, y: rect.minY))
                    areaPath.closeSubpath()
                }
            }

            ctx.saveGState()
            ctx.addPath(areaPath)
            ctx.clip()
            let gradColors = [
                activeColor.withAlphaComponent(0.24).cgColor,
                activeColor.withAlphaComponent(0.02).cgColor,
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: gradColors, locations: [0, 1]) {
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: 0, y: rect.maxY),
                    end: CGPoint(x: 0, y: rect.minY),
                    options: []
                )
            }
            ctx.restoreGState()

            ctx.saveGState()
            ctx.setStrokeColor(activeColor.cgColor)
            ctx.setLineWidth(2.5)
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            ctx.addPath(linePath)
            ctx.strokePath()
            ctx.restoreGState()
        }

        // Live temperature vertical marker + feedforward delta
        if let liveTemp {
            let rawRPM = interpolateRPM(at: liveTemp, curve: activePoints)
            let clampedTemp = min(max(liveTemp, tempMin), tempMax)
            let lx = xForTemp(clampedTemp, in: rect)
            let thermalCol = TBAppKitTheme.thermalColor(for: liveTemp)

            ctx.saveGState()
            ctx.setStrokeColor(thermalCol.cgColor)
            ctx.setLineWidth(1.5)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.move(to: CGPoint(x: lx, y: rect.minY))
            ctx.addLine(to: CGPoint(x: lx, y: rect.maxY))
            ctx.strokePath()
            ctx.restoreGState()

            let rawY = yForRPM(Double(rawRPM), in: rect)
            if activeFeedforwardRPM > 0 {
                let boostedRPM = min(maxRPM, rawRPM + activeFeedforwardRPM)
                if boostedRPM > rawRPM {
                    let boostY = yForRPM(Double(boostedRPM), in: rect)
                    ctx.saveGState()
                    ctx.setStrokeColor(TBAppKitColor.indigo.cgColor)
                    ctx.setLineWidth(2.0)
                    ctx.setLineDash(phase: 0, lengths: [3, 2])
                    ctx.move(to: CGPoint(x: lx, y: rawY))
                    ctx.addLine(to: CGPoint(x: lx, y: boostY))
                    ctx.strokePath()
                    ctx.restoreGState()

                    ctx.setFillColor(TBAppKitColor.indigo.cgColor)
                    ctx.fillEllipse(in: CGRect(x: lx - 4.5, y: boostY - 4.5, width: 9, height: 9))
                }
            }

            ctx.setFillColor(thermalCol.cgColor)
            ctx.fillEllipse(in: CGRect(x: lx - 4, y: rawY - 4, width: 8, height: 8))
        }

        // Active draggable handles
        for (idx, pt) in activePoints.enumerated() {
            let px = xForTemp(pt.tempC, in: rect)
            let py = yForRPM(Double(pt.rpm), in: rect)
            let highlighted = (selectedIndex == idx || draggingIndex == idx)

            if highlighted {
                ctx.setFillColor(activeColor.withAlphaComponent(0.25).cgColor)
                ctx.fillEllipse(in: CGRect(x: px - 10, y: py - 10, width: 20, height: 20))
            }

            let r: CGFloat = highlighted ? 5.5 : 4.5
            ctx.setFillColor(activeColor.cgColor)
            ctx.fillEllipse(in: CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2))
            ctx.setStrokeColor(isDark ? NSColor.black.withAlphaComponent(0.5).cgColor : NSColor.white.withAlphaComponent(0.95).cgColor)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2))
        }
    }

    private func interpolateRPM(at temp: Double, curve: [FanCurvePoint]) -> Int {
        guard let first = curve.first, let last = curve.last else { return minRPM }
        if temp <= first.tempC { return first.rpm }
        if temp >= last.tempC { return last.rpm }
        for (lower, upper) in zip(curve, curve.dropFirst()) where lower.tempC <= temp && temp <= upper.tempC {
            let fraction = (temp - lower.tempC) / max(1, upper.tempC - lower.tempC)
            let raw = Double(lower.rpm) + fraction * Double(upper.rpm - lower.rpm)
            let snapped = Int((raw / 100.0).rounded()) * 100
            return min(max(snapped, minRPM), maxRPM)
        }
        return last.rpm
    }
}

private final class TBFanPointChipView: TBCardView {
    private let index: Int
    private let canDelete: Bool
    private let onSelect: (Int) -> Void
    private let onDelete: (Int) -> Void

    init(
        index: Int,
        point: FanCurvePoint,
        accent: NSColor,
        selected: Bool,
        canDelete: Bool,
        onSelect: @escaping (Int) -> Void,
        onDelete: @escaping (Int) -> Void
    ) {
        self.index = index
        self.canDelete = canDelete
        self.onSelect = onSelect
        self.onDelete = onDelete
        super.init(cornerRadius: TBAppKitRadius.chip)
        strokeColor = selected ? accent.withAlphaComponent(0.55) : TBAppKitColor.border
        strokeWidth = selected ? 1.25 : 0.75
        fillColor = selected ? accent.withAlphaComponent(0.12) : TBAppKitColor.card

        let tempLbl = TBAppKitTheme.makeLabel("\(Int(point.tempC.rounded()))°C", font: TBAppKitFont.monoDigits11, color: TBAppKitColor.textSecondary)
        let dotLbl = TBAppKitTheme.makeLabel("·", font: TBAppKitFont.caption, color: TBAppKitColor.textTertiary)
        let rpmLbl = TBAppKitTheme.makeLabel(TBAppKitTheme.plainInt(point.rpm), font: TBAppKitFont.monoDigits11, color: selected ? accent : TBAppKitColor.textPrimary)

        let stack = NSStackView(views: [tempLbl, dotLbl, rpmLbl])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])

        if canDelete {
            let menu = NSMenu()
            let item = NSMenuItem(title: "删除节点 (\(Int(point.tempC.rounded()))°C)", action: #selector(deleteMenuClicked), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
            self.menu = menu
        }
    }

    override func mouseDown(with event: NSEvent) {
        onSelect(index)
    }

    @objc private func deleteMenuClicked() {
        onDelete(index)
    }
}
