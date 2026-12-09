import SwiftUI
import ThinkBookAppCore
import ThinkBookShared

private enum CpuChartMode: String, CaseIterable, Hashable {
    case overview = "总览波形"
    case coreGrid = "32 逻辑核网格"
}

private enum GpuChartMode: String, CaseIterable, Hashable {
    case utilization = "核心占用"
    case powerAndClock = "功耗与频率"
    case vramAndCodec = "显存与编解码"
}

struct PerformanceView: View {
    @Bindable var store: ControlCenterStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var cpuChartMode: CpuChartMode = .overview
    @State private var gpuChartMode: GpuChartMode = .utilization

    private let specColumns = [
        GridItem(.adaptive(minimum: 168), spacing: 10),
    ]

    private let coreGridColumns = Array(
        repeating: GridItem(.flexible(), spacing: 6),
        count: 8
    )

    var body: some View {
        HStack(spacing: 0) {
            subsystemListColumn
                .frame(width: 208)
                .background(TBColor.sidebar(colorScheme))

            Rectangle()
                .fill(TBColor.divider(colorScheme))
                .frame(width: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: TBSpacing.section) {
                    detailHeader
                    detailContent
                }
                .padding(TBSpacing.page)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(TBColor.canvas(colorScheme))
        }
    }

    // MARK: - Left 208pt Subsystem Column

    private var subsystemListColumn: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 8) {
                ForEach(TBSubsystem.allCases) { sub in
                    SubsystemListCard(store: store, subsystem: sub)
                }
            }
            .padding(12)
        }
    }

    // MARK: - Right Detail Header & Content

    private var detailHeader: some View {
        let sub = store.selectedPerformanceSubsystem
        let color = sub.color(colorScheme)
        let subtitle: String = switch sub {
        case .cpu: "AMD Ryzen 9 9955HX · 16 核 32 线程 · SMU & RAPL 实时遥测"
        case .gpu: "NVIDIA GeForce RTX 5060 Laptop · NullMoth NVRM RUSD 共享内存直读"
        case .memory: "物理内存分配、压缩、Swap 与压力等级实时监视"
        case .disk: "APFS 卷容量与块设备读写吞吐"
        case .network: "活跃网卡上下行带宽、本地 IP 与公网出口信息"
        case .power: "供电适配器、整机功率与智能电池健康度"
        }

        return TBPageHeader(title: sub.title, subtitle: subtitle) {
            HStack(spacing: 8) {
                TBIconBadge(symbol: sub.icon, color: color, companionColor: sub.companion(colorScheme), size: 30, cornerRadius: 8)
            }
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch store.selectedPerformanceSubsystem {
        case .cpu: cpuDetailView
        case .gpu: gpuDetailView
        case .memory: memoryDetailView
        case .disk: diskDetailView
        case .network: networkDetailView
        case .power: powerDetailView
        }
    }

    // MARK: - 1. CPU Detail (9955HX + 32 Logical Core Grid)

    private var cpuDetailView: some View {
        let cpu = store.perCoreCpu
        let snap = store.snapshot
        let tuning = snap.cpuTuning ?? store.activeProfile.cpuTuning
        let coop = store.cooperativeStatus
        let cpuColor = TBSubsystem.cpu.color(colorScheme)

        return VStack(alignment: .leading, spacing: TBSpacing.section) {
            TBSectionCard(
                title: "CPU 利用率与核心负载",
                icon: TBSubsystem.cpu.icon,
                subtitle: String(format: "总占用 %.1f%% · 用户 %.1f%% · 系统 %.1f%% · 空闲 %.1f%%", cpu.totalPct, cpu.userPct, cpu.systemPct, cpu.idlePct),
                badgeColor: cpuColor,
                badgeCompanionColor: TBSubsystem.cpu.companion(colorScheme)
            ) {
                TBSegmentedPill(
                    options: CpuChartMode.allCases,
                    selection: $cpuChartMode,
                    horizontalPadding: 10,
                    verticalPadding: 4
                ) { mode, isSelected in
                    Text(mode.rawValue)
                        .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                }
                .frame(width: 220)
            } content: {
                if cpuChartMode == .overview {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(String(format: "%.1f%%", cpu.totalPct))
                                .font(TBFont.heroMetric)
                                .monospacedDigit()
                                .foregroundStyle(cpuColor)
                            Text("32 逻辑线程")
                                .font(TBFont.caption)
                                .foregroundStyle(TBColor.textSecondary(colorScheme))
                            Spacer()
                            if let watts = snap.cpuPackagePowerW {
                                Text("封装功耗 \(ThinkBookTheme.wattsString(watts))")
                                    .font(TBFont.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(cpuColor)
                            }
                        }

                        TBSparkline(
                            values: cpu.history,
                            color: cpuColor,
                            minBound: 0,
                            maxBound: 100,
                            lineWidth: 1.75
                        )
                        .equatable()
                        .frame(height: 150)
                        .padding(10)
                        .tbNestedSurface(cornerRadius: TBRadius.nested)

                        HStack(spacing: 14) {
                            legendBadge(color: cpuColor, label: String(format: "用户态 %.1f%%", cpu.userPct))
                            legendBadge(color: TBColor.rgb(245, 158, 11), label: String(format: "内核态 %.1f%%", cpu.systemPct))
                            legendBadge(color: TBColor.textTertiary(colorScheme), label: String(format: "空闲 %.1f%%", cpu.idlePct))
                        }
                    }
                } else {
                    if cpu.cores.isEmpty {
                        Text("正在采集 32 逻辑核心基线...")
                            .font(TBFont.body)
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                            .frame(maxWidth: .infinity, minHeight: 120)
                    } else {
                        LazyVGrid(columns: coreGridColumns, spacing: 6) {
                            ForEach(cpu.cores) { core in
                                coreCell(core, accent: cpuColor)
                            }
                        }
                    }
                }
            }

            TBSectionCard(title: "9955HX 硬件规格与 SMU 策略", icon: "list.bullet.rectangle", badgeColor: cpuColor) {
                let effectiveStapm = coop.enabled ? (coop.targetCpuStapmW ?? tuning?.stapmW) : tuning?.stapmW
                let stapmText = effectiveStapm.map { "\(ThinkBookTheme.plainInt($0)) W" } ?? "—"
                let slowFastText = tuning.map { "\(ThinkBookTheme.plainInt($0.slowW)) / \(ThinkBookTheme.plainInt($0.fastW)) W" } ?? "—"
                let coText = tuning.map { $0.biosCoTakeover ? "BIOS 接管" : "CO \(ThinkBookTheme.plainInt($0.coAll))" } ?? "—"
                let shiftText = coop.enabled ? "\(ThinkBookTheme.signedInt(coop.cpuPowerShiftW)) W" : "未开启"

                LazyVGrid(columns: specColumns, spacing: 10) {
                    specTile("封装温度 (EC)", ThinkBookTheme.tempString(snap.ecCpuC), color: ThinkBookTheme.thermalColor(for: snap.ecCpuC))
                    specTile("RAPL 封装功耗", ThinkBookTheme.wattsString(snap.cpuPackagePowerW), color: cpuColor)
                    specTile("有效 STAPM 墙", stapmText)
                    specTile("Slow / Fast 墙", slowFastText)
                    specTile("Curve Optimizer", coText)
                    specTile("协作功率偏移", shiftText, color: coop.enabled ? ThinkBookTheme.cooperativeRegimeColor(coop.regime) : nil)
                    specTile("负载均值 (1/5/15m)", String(format: "%.2f / %.2f / %.2f", cpu.loadAverage1m, cpu.loadAverage5m, cpu.loadAverage15m))
                    specTile("进程 / 线程总数", "\(ThinkBookTheme.plainInt(cpu.processCount)) / \(ThinkBookTheme.plainInt(cpu.threadCount))")
                    specTile("系统运行时间", ThinkBookTheme.durationSummary(cpu.uptimeSeconds))
                }
            }
        }
    }

    private func coreCell(_ core: CoreLoadSample, accent: Color) -> some View {
        let pct = min(100, max(0, core.totalPct))
        let cellColor: Color = pct >= 85 ? TBColor.rgb(239, 68, 68) : (pct >= 60 ? TBColor.rgb(245, 158, 11) : accent)

        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("#\(core.id)")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(TBColor.textSecondary(colorScheme))
                Spacer()
                Text("\(Int(pct.rounded()))%")
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(TBColor.textPrimary(colorScheme))
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(TBColor.track(colorScheme))
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(cellColor)
                        .frame(width: max(0, geo.size.width * (pct / 100.0)))
                }
            }
            .frame(height: 5)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .tbNestedSurface(cornerRadius: 6)
    }

    // MARK: - 2. GPU Detail (RTX 5060 RUSD)

    private var gpuDetailView: some View {
        let snap = store.snapshot
        let gpuColor = TBSubsystem.gpu.color(colorScheme)
        let vramUsed = snap.gpuVramUsedBytes ?? 0
        let vramTotal = snap.gpuVramTotalBytes ?? 0
        let vramFrac = vramTotal > 0 ? min(1, max(0, Double(vramUsed) / Double(vramTotal))) : 0

        return VStack(alignment: .leading, spacing: TBSpacing.section) {
            TBSectionCard(
                title: "RTX 5060 Laptop 实时状态",
                icon: TBSubsystem.gpu.icon,
                subtitle: "核心 \(ThinkBookTheme.tempString(snap.effectiveGpuC)) · P-State \(snap.gpuPState ?? "—") · \(ThinkBookTheme.throttleReasonsDescription(snap.gpuThrottleReasons))",
                badgeColor: gpuColor,
                badgeCompanionColor: TBSubsystem.gpu.companion(colorScheme)
            ) {
                TBSegmentedPill(
                    options: GpuChartMode.allCases,
                    selection: $gpuChartMode,
                    horizontalPadding: 8,
                    verticalPadding: 4
                ) { mode, isSelected in
                    Text(mode.rawValue)
                        .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                }
                .frame(width: 280)
            } content: {
                switch gpuChartMode {
                case .utilization:
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(snap.gpuUtilPct ?? 0)%")
                                .font(TBFont.heroMetric)
                                .monospacedDigit()
                                .foregroundStyle(gpuColor)
                            Text("GPU 核心占用")
                                .font(TBFont.caption)
                                .foregroundStyle(TBColor.textSecondary(colorScheme))
                            Spacer()
                            if let fps = store.frameRateState.roundedHardwareFps {
                                TBStatusPill("\(fps) FPS", icon: "speedometer", color: TBSubsystem.network.color(colorScheme), compact: true)
                            }
                        }

                        TBSparkline(
                            values: store.gpuUtilHistory,
                            color: gpuColor,
                            minBound: 0,
                            maxBound: 100,
                            lineWidth: 1.75
                        )
                        .equatable()
                        .frame(height: 145)
                        .padding(10)
                        .tbNestedSurface(cornerRadius: TBRadius.nested)

                        HStack(spacing: 12) {
                            progressTile("显存控制器", value: snap.gpuMemoryUtilPct ?? 0, color: TBSubsystem.memory.color(colorScheme))
                            progressTile("NVENC 编码", value: snap.gpuEncodeUtilPct ?? 0, color: TBSubsystem.cpu.color(colorScheme))
                            progressTile("NVDEC 解码", value: snap.gpuDecodeUtilPct ?? 0, color: TBSubsystem.disk.color(colorScheme))
                        }
                    }

                case .powerAndClock:
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(ThinkBookTheme.wattsString(snap.gpuPowerW))
                                .font(TBFont.heroMetric)
                                .monospacedDigit()
                                .foregroundStyle(gpuColor)
                            if let limit = snap.gpuPowerLimitW {
                                Text("/ TGP 上限 \(ThinkBookTheme.plainInt(Int(limit.rounded()))) W")
                                    .font(TBFont.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(TBColor.textSecondary(colorScheme))
                            }
                            Spacer()
                            if let clk = snap.gpuGraphicsClockMHz {
                                Text("\(ThinkBookTheme.plainInt(clk)) MHz")
                                    .font(TBFont.compactMetric)
                                    .monospacedDigit()
                                    .foregroundStyle(TBSubsystem.cpu.color(colorScheme))
                            }
                        }

                        TBSparkline(
                            values: store.gpuPowerHistory,
                            color: gpuColor,
                            minBound: 0,
                            lineWidth: 1.75
                        )
                        .equatable()
                        .frame(height: 145)
                        .padding(10)
                        .tbNestedSurface(cornerRadius: TBRadius.nested)
                    }

                case .vramAndCodec:
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(vramTotal > 0 ? String(format: "%.2f / %.2f GB", Double(vramUsed) / 1_073_741_824.0, Double(vramTotal) / 1_073_741_824.0) : "—")
                                .font(TBFont.heroMetric)
                                .monospacedDigit()
                                .foregroundStyle(gpuColor)
                            Text("VRAM 已用")
                                .font(TBFont.caption)
                                .foregroundStyle(TBColor.textSecondary(colorScheme))
                            Spacer()
                            Text("\(Int((vramFrac * 100).rounded()))%")
                                .font(TBFont.compactMetric)
                                .monospacedDigit()
                                .foregroundStyle(TBColor.textPrimary(colorScheme))
                        }

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(TBColor.track(colorScheme))
                                Capsule().fill(gpuColor).frame(width: max(0, geo.size.width * vramFrac))
                            }
                        }
                        .frame(height: 8)

                        HStack(spacing: 12) {
                            progressTile("GPU 核心", value: snap.gpuUtilPct ?? 0, color: gpuColor)
                            progressTile("NVENC 编码", value: snap.gpuEncodeUtilPct ?? 0, color: TBSubsystem.cpu.color(colorScheme))
                            progressTile("NVDEC 解码", value: snap.gpuDecodeUtilPct ?? 0, color: TBSubsystem.disk.color(colorScheme))
                        }
                    }
                }
            }

            TBSectionCard(title: "RTX 5060 详细参数", icon: "cpu.fill", badgeColor: gpuColor) {
                let targetClk = snap.gpuGraphicsTargetClockMHz.map { " / 目标 \(ThinkBookTheme.plainInt($0)) MHz" } ?? ""
                LazyVGrid(columns: specColumns, spacing: 10) {
                    specTile("GPU 核心温度", ThinkBookTheme.tempString(snap.effectiveGpuC), color: ThinkBookTheme.thermalColor(for: snap.effectiveGpuC))
                    specTile("显存温度", ThinkBookTheme.tempString(snap.gpuMemoryC), color: ThinkBookTheme.thermalColor(for: snap.gpuMemoryC))
                    specTile("瞬时 / 平均功耗", "\(ThinkBookTheme.wattsString(snap.gpuPowerW)) / \(ThinkBookTheme.wattsString(snap.gpuPowerAvgW))")
                    specTile("TGP 动态上限", snap.gpuPowerLimitW.map { String(format: "%.0f W", $0) } ?? "—")
                    specTile("Graphics 频率", (snap.gpuGraphicsClockMHz.map { "\(ThinkBookTheme.plainInt($0)) MHz" } ?? "—") + targetClk)
                    specTile("Memory / Video 频率", "\(snap.gpuMemoryClockMHz.map { "\(ThinkBookTheme.plainInt($0))" } ?? "—") / \(snap.gpuVideoClockMHz.map { "\(ThinkBookTheme.plainInt($0))" } ?? "—") MHz")
                    specTile("P-State 状态", snap.gpuPState ?? "—", color: ThinkBookTheme.pStateColor(snap.gpuPState))
                    specTile("限频原因", ThinkBookTheme.throttleReasonsDescription(snap.gpuThrottleReasons))
                    specTile("实时渲染帧率", store.frameRateState.roundedHardwareFps.map { "\($0) FPS" } ?? "—")
                }
            }
        }
    }

    // MARK: - 3. Memory Detail (Purple)

    private var memoryDetailView: some View {
        let mem = store.systemResources.memory
        let memColor = TBSubsystem.memory.color(colorScheme)
        let total = max(1.0, Double(mem.totalBytes))
        let appFrac = min(1.0, Double(mem.appBytes) / total)
        let wiredFrac = min(max(0, 1.0 - appFrac), Double(mem.wiredBytes) / total)
        let compFrac = min(max(0, 1.0 - appFrac - wiredFrac), Double(mem.compressedBytes) / total)

        return VStack(alignment: .leading, spacing: TBSpacing.section) {
            TBSectionCard(
                title: "内存使用走势与结构构成",
                icon: TBSubsystem.memory.icon,
                subtitle: "\(SystemResourceFormatter.memorySize(mem.usedBytes)) / \(SystemResourceFormatter.memorySize(mem.totalBytes)) · 压力：\(mem.pressure.chineseLabel)",
                badgeColor: memColor,
                badgeCompanionColor: TBSubsystem.memory.companion(colorScheme)
            ) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(mem.usedPercentInt)%")
                        .font(TBFont.heroMetric)
                        .monospacedDigit()
                        .foregroundStyle(memColor)
                    Text("已使用 \(SystemResourceFormatter.memorySize(mem.usedBytes))")
                        .font(TBFont.caption)
                        .foregroundStyle(TBColor.textSecondary(colorScheme))
                    Spacer()
                    Text("可用 \(SystemResourceFormatter.memorySize(mem.availableBytes))")
                        .font(TBFont.caption)
                        .monospacedDigit()
                        .foregroundStyle(TBColor.textSecondary(colorScheme))
                }

                TBSparkline(
                    values: store.systemResources.memoryHistory,
                    color: memColor,
                    minBound: 0,
                    maxBound: 100,
                    lineWidth: 1.75
                )
                .equatable()
                .frame(height: 145)
                .padding(10)
                .tbNestedSurface(cornerRadius: TBRadius.nested)

                VStack(alignment: .leading, spacing: 6) {
                    GeometryReader { geo in
                        HStack(spacing: 1) {
                            Rectangle().fill(memColor).frame(width: geo.size.width * appFrac)
                            Rectangle().fill(TBColor.rgb(245, 158, 11)).frame(width: geo.size.width * wiredFrac)
                            Rectangle().fill(TBColor.rgb(236, 72, 153)).frame(width: geo.size.width * compFrac)
                            Rectangle().fill(TBColor.track(colorScheme))
                        }
                        .clipShape(Capsule())
                    }
                    .frame(height: 10)

                    HStack(spacing: 14) {
                        legendBadge(color: memColor, label: "App \(SystemResourceFormatter.memorySize(mem.appBytes))")
                        legendBadge(color: TBColor.rgb(245, 158, 11), label: "联动核心 \(SystemResourceFormatter.memorySize(mem.wiredBytes))")
                        legendBadge(color: TBColor.rgb(236, 72, 153), label: "已压缩 \(SystemResourceFormatter.memorySize(mem.compressedBytes))")
                        legendBadge(color: TBColor.textTertiary(colorScheme), label: "可用 \(SystemResourceFormatter.memorySize(mem.availableBytes))")
                    }
                }
            }

            TBSectionCard(title: "内存与交换空间规格", icon: "square.stack.3d.up", badgeColor: memColor) {
                LazyVGrid(columns: specColumns, spacing: 10) {
                    specTile("物理内存总量", SystemResourceFormatter.memorySize(mem.totalBytes))
                    specTile("已用内存", SystemResourceFormatter.memorySize(mem.usedBytes), color: memColor)
                    specTile("可用内存", SystemResourceFormatter.memorySize(mem.availableBytes))
                    specTile("App 内存", SystemResourceFormatter.memorySize(mem.appBytes))
                    specTile("联动核心 (Wired)", SystemResourceFormatter.memorySize(mem.wiredBytes))
                    specTile("已压缩内存", SystemResourceFormatter.memorySize(mem.compressedBytes))
                    specTile("Swap 已用 / 总量", "\(SystemResourceFormatter.memorySize(mem.swapUsedBytes)) / \(SystemResourceFormatter.memorySize(mem.swapTotalBytes))")
                    specTile("内存压力等级", mem.pressure.chineseLabel, color: mem.pressure == .critical ? .red : (mem.pressure == .warning ? .orange : TBSubsystem.power.color(colorScheme)))
                }
            }
        }
    }

    // MARK: - 4. Disk Detail (Amber)

    private var diskDetailView: some View {
        let disk = store.systemResources.disk
        let diskColor = TBSubsystem.disk.color(colorScheme)
        let readColor = TBColor.rgb(14, 165, 233)
        let volumes = store.systemResources.volumes

        return VStack(alignment: .leading, spacing: TBSpacing.section) {
            TBSectionCard(
                title: "磁盘读写吞吐 (NVMe / APFS)",
                icon: TBSubsystem.disk.icon,
                subtitle: "写入 \(SystemResourceFormatter.rate(disk.writeBytesPerSec)) · 读取 \(SystemResourceFormatter.rate(disk.readBytesPerSec))",
                badgeColor: diskColor,
                badgeCompanionColor: TBSubsystem.disk.companion(colorScheme)
            ) {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("写入速率")
                            .font(TBFont.caption)
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                        Text(SystemResourceFormatter.rate(disk.writeBytesPerSec))
                            .font(TBFont.heroMetric)
                            .monospacedDigit()
                            .foregroundStyle(diskColor)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("读取速率")
                            .font(TBFont.caption)
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                        Text(SystemResourceFormatter.rate(disk.readBytesPerSec))
                            .font(TBFont.heroMetric)
                            .monospacedDigit()
                            .foregroundStyle(readColor)
                    }
                    Spacer()
                }

                TBSparkline(
                    values: store.systemResources.diskHistory.map(\.up),
                    secondaryValues: store.systemResources.diskHistory.map(\.down),
                    color: diskColor,
                    secondaryColor: readColor,
                    minBound: 0,
                    lineWidth: 1.75
                )
                .equatable()
                .frame(height: 150)
                .padding(10)
                .tbNestedSurface(cornerRadius: TBRadius.nested)

                HStack(spacing: 14) {
                    legendBadge(color: diskColor, label: "写入 (Write)")
                    legendBadge(color: readColor, label: "读取 (Read)")
                }
            }

            TBSectionCard(title: "本地已挂载卷", icon: "externaldrive.fill", badgeColor: diskColor) {
                if volumes.isEmpty {
                    volumeRow(
                        name: disk.volumeName,
                        mountPath: "/",
                        fsType: "apfs",
                        used: disk.usedBytes,
                        total: disk.totalBytes,
                        available: disk.availableBytes,
                        color: diskColor
                    )
                } else {
                    VStack(spacing: 10) {
                        ForEach(volumes) { vol in
                            volumeRow(
                                name: vol.name,
                                mountPath: vol.mountPath,
                                fsType: vol.fileSystemType,
                                used: vol.usedBytes,
                                total: vol.totalBytes,
                                available: vol.availableBytes,
                                color: diskColor
                            )
                        }
                    }
                }
            }
        }
    }

    private func volumeRow(
        name: String,
        mountPath: String,
        fsType: String,
        used: UInt64,
        total: UInt64,
        available: UInt64,
        color: Color
    ) -> some View {
        let frac = total > 0 ? min(1.0, Double(used) / Double(total)) : 0
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name)
                    .font(.system(size: 12.5, weight: .semibold))
                Text("\(mountPath) · \(fsType.uppercased())")
                    .font(TBFont.micro)
                    .foregroundStyle(TBColor.textSecondary(colorScheme))
                Spacer()
                Text("\(SystemResourceFormatter.diskSize(used)) / \(SystemResourceFormatter.diskSize(total)) · 可用 \(SystemResourceFormatter.diskSize(available))")
                    .font(TBFont.caption)
                    .monospacedDigit()
                    .foregroundStyle(TBColor.textSecondary(colorScheme))
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(TBColor.track(colorScheme))
                    Capsule().fill(color).frame(width: max(0, geo.size.width * frac))
                }
            }
            .frame(height: 6)
        }
        .padding(10)
        .tbNestedSurface(cornerRadius: TBRadius.nested)
    }

    // MARK: - 5. Network Detail (Emerald)

    private var networkDetailView: some View {
        let net = store.systemResources.network
        let netColor = TBSubsystem.network.color(colorScheme)
        let upColor = TBColor.rgb(14, 165, 233)
        let interfaces = store.systemResources.interfaces

        return VStack(alignment: .leading, spacing: TBSpacing.section) {
            TBSectionCard(
                title: "网络实时速率与活跃接口",
                icon: TBSubsystem.network.icon,
                subtitle: net.interfaceName.isEmpty ? "等待网络接口..." : "主接口：\(net.interfaceName) · 本地 IP：\(net.localIP ?? "—")",
                badgeColor: netColor,
                badgeCompanionColor: TBSubsystem.network.companion(colorScheme)
            ) {
                Button("刷新公网 IP") {
                    store.refreshPublicIP()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!store.preferences.systemMenuBar.fetchPublicIP)
            } content: {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("下行下载")
                            .font(TBFont.caption)
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                        Text("↓ \(SystemResourceFormatter.rate(net.downloadBytesPerSec))")
                            .font(TBFont.heroMetric)
                            .monospacedDigit()
                            .foregroundStyle(netColor)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("上行上传")
                            .font(TBFont.caption)
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                        Text("↑ \(SystemResourceFormatter.rate(net.uploadBytesPerSec))")
                            .font(TBFont.heroMetric)
                            .monospacedDigit()
                            .foregroundStyle(upColor)
                    }
                    Spacer()
                }

                TBSparkline(
                    values: store.systemResources.networkHistory.map(\.down),
                    secondaryValues: store.systemResources.networkHistory.map(\.up),
                    color: netColor,
                    secondaryColor: upColor,
                    minBound: 0,
                    lineWidth: 1.75
                )
                .equatable()
                .frame(height: 150)
                .padding(10)
                .tbNestedSurface(cornerRadius: TBRadius.nested)

                HStack(spacing: 14) {
                    legendBadge(color: netColor, label: "下行 (Download)")
                    legendBadge(color: upColor, label: "上行 (Upload)")
                }
            }

            TBSectionCard(title: "网络地址与活跃网卡", icon: "wifi", badgeColor: netColor) {
                LazyVGrid(columns: specColumns, spacing: 10) {
                    specTile("主接口", net.interfaceName.isEmpty ? "—" : net.interfaceName)
                    specTile("本机 IPv4", net.localIP ?? "—")
                    specTile(
                        "公网 IP",
                        store.preferences.systemMenuBar.fetchPublicIP
                            ? (net.publicIP.map { "\(net.countryFlag) \($0)".trimmingCharacters(in: .whitespaces) } ?? (net.publicIPFetching ? "查询中..." : "—"))
                            : "已在设置中关闭"
                    )
                }

                if !interfaces.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(interfaces) { iface in
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(iface.isPrimary ? netColor : TBColor.textTertiary(colorScheme))
                                    .frame(width: 7, height: 7)
                                Text(iface.displayName)
                                    .font(.system(size: 12, weight: .semibold))
                                Text(iface.name)
                                    .font(TBFont.mono)
                                    .foregroundStyle(TBColor.textSecondary(colorScheme))
                                if let ip = iface.ipv4 {
                                    Text(ip)
                                        .font(TBFont.mono)
                                        .foregroundStyle(TBColor.textSecondary(colorScheme))
                                }
                                Spacer()
                                Text("↓\(SystemResourceFormatter.rate(iface.downloadBytesPerSec, compactZero: true)) · ↑\(SystemResourceFormatter.rate(iface.uploadBytesPerSec, compactZero: true))")
                                    .font(TBFont.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(TBColor.textSecondary(colorScheme))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .tbNestedSurface(cornerRadius: TBRadius.nested)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 6. Battery & Power Detail (Green)

    private var powerDetailView: some View {
        let bat = store.batteryDetail
        let powerColor = TBSubsystem.power.color(colorScheme)
        let watts = bat?.systemWatts ?? store.batterySystemWatts
        let statusText: String = {
            guard let bat, bat.isPresent else { return store.powerSource.title }
            if bat.isCharging { return "交流电充电中" }
            if bat.isFullyCharged && bat.isPluggedIn { return "已充满 · 外接交流电" }
            return bat.isPluggedIn ? "外接交流电" : "电池放电中"
        }()

        return VStack(alignment: .leading, spacing: TBSpacing.section) {
            TBSectionCard(
                title: "整机供电与电池状态",
                icon: TBSubsystem.power.icon,
                subtitle: statusText,
                badgeColor: powerColor,
                badgeCompanionColor: TBSubsystem.power.companion(colorScheme)
            ) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(bat.map { "\($0.chargePercent)%" } ?? "—")
                        .font(TBFont.heroMetric)
                        .monospacedDigit()
                        .foregroundStyle(powerColor)
                    if let watts {
                        Text(String(format: "实时整机 %.1f W", watts))
                            .font(TBFont.compactMetric)
                            .monospacedDigit()
                            .foregroundStyle(TBColor.textPrimary(colorScheme))
                    }
                    Spacer()
                    if let rem = bat?.timeRemainingMinutes {
                        Text("预计剩余 \(rem / 60)h \(rem % 60)m")
                            .font(TBFont.caption)
                            .monospacedDigit()
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                    }
                }

                TBSparkline(
                    values: store.batteryPowerHistory,
                    color: powerColor,
                    minBound: 0,
                    lineWidth: 1.75
                )
                .equatable()
                .frame(height: 145)
                .padding(10)
                .tbNestedSurface(cornerRadius: TBRadius.nested)
            }

            TBSectionCard(title: "AppleSmartBattery 健康与电气参数", icon: "battery.100percent", badgeColor: powerColor) {
                LazyVGrid(columns: specColumns, spacing: 10) {
                    specTile("供电模式", statusText)
                    specTile("电池健康度", bat?.healthPercent.map { String(format: "%.1f%%", $0) } ?? "—", color: powerColor)
                    specTile("循环次数", bat?.cycleCount.map { "\(ThinkBookTheme.plainInt($0)) 次" } ?? "—")
                    specTile("当前 / 最大 / 设计容量", formatCapacity(bat))
                    specTile("电池温度", ThinkBookTheme.tempString(bat?.temperatureC))
                    specTile("电压 / 电流", formatVoltageAmps(bat))
                    specTile("适配器额定功率", bat?.adapterWatts.map { "\($0) W" } ?? "—")
                    specTile("整机功率", watts.map { String(format: "%.1f W", $0) } ?? "—")
                }
            }
        }
    }

    // MARK: - Helpers

    private func formatCapacity(_ bat: BatteryDetailSnapshot?) -> String {
        guard let bat else { return "—" }
        let cur = bat.currentCapacityMah.map { ThinkBookTheme.plainInt($0) } ?? "—"
        let maxCap = bat.maxCapacityMah.map { ThinkBookTheme.plainInt($0) } ?? "—"
        let des = bat.designCapacityMah.map { ThinkBookTheme.plainInt($0) } ?? "—"
        return "\(cur) / \(maxCap) / \(des) mAh"
    }

    private func formatVoltageAmps(_ bat: BatteryDetailSnapshot?) -> String {
        guard let bat else { return "—" }
        let v = bat.voltageV.map { String(format: "%.2f V", $0) } ?? "—"
        let a = bat.amperageMa.map { "\($0) mA" } ?? "—"
        return "\(v) · \(a)"
    }

    private func specTile(_ title: String, _ value: String, color: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(TBFont.micro)
                .foregroundStyle(TBColor.textSecondary(colorScheme))
                .lineLimit(1)
            Text(value)
                .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(color ?? TBColor.textPrimary(colorScheme))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .tbNestedSurface(cornerRadius: TBRadius.nested)
    }

    private func progressTile(_ title: String, value: Int, color: Color) -> some View {
        let clamped = min(100, max(0, value))
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                    .font(TBFont.caption)
                    .foregroundStyle(TBColor.textSecondary(colorScheme))
                Spacer()
                Text("\(clamped)%")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(color)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(TBColor.track(colorScheme))
                    Capsule().fill(color).frame(width: max(0, geo.size.width * (Double(clamped) / 100.0)))
                }
            }
            .frame(height: 5)
        }
        .frame(maxWidth: .infinity)
        .padding(10)
        .tbNestedSurface(cornerRadius: TBRadius.nested)
    }

    private func legendBadge(color: Color, label: String) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(label)
                .font(TBFont.caption)
                .monospacedDigit()
                .foregroundStyle(TBColor.textSecondary(colorScheme))
        }
    }
}

private struct SubsystemListCard: View {
    let store: ControlCenterStore
    let subsystem: TBSubsystem
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let selected = store.selectedPerformanceSubsystem == subsystem
        let color = subsystem.color(colorScheme)
        let summary = subsystemSummary

        return Button {
            store.selectedPerformanceSubsystem = subsystem
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    TBIconBadge(
                        symbol: subsystem.icon,
                        color: color,
                        companionColor: subsystem.companion(colorScheme),
                        size: 24,
                        cornerRadius: 6
                    )

                    VStack(alignment: .leading, spacing: 1) {
                        Text(subsystem.shortTitle)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(TBColor.textPrimary(colorScheme))
                        Text(summary.subtitle)
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 2)

                    Text(summary.hero)
                        .font(.system(size: 13.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(color)
                        .lineLimit(1)
                }

                TBSparkline(
                    values: summary.values,
                    secondaryValues: summary.secondaryValues,
                    color: color,
                    secondaryColor: summary.secondaryColor,
                    minBound: summary.minBound,
                    maxBound: summary.maxBound,
                    lineWidth: 1.5
                )
                .equatable()
                .frame(height: 28)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .tahoeCard(
                cornerRadius: TBRadius.nested,
                tint: selected ? color : nil,
                highlighted: selected,
                interactive: true
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private struct SubsystemCardSummary {
        let hero: String
        let subtitle: String
        let values: [Double]
        var secondaryValues: [Double]? = nil
        var secondaryColor: Color? = nil
        var minBound: Double? = nil
        var maxBound: Double? = nil
    }

    private var subsystemSummary: SubsystemCardSummary {
        switch subsystem {
        case .cpu:
            let snap = store.snapshot
            let pct = Int(store.perCoreCpu.totalPct.rounded())
            let watts = snap.cpuPackagePowerW.map { "\(Int($0.rounded()))W" } ?? ThinkBookTheme.tempString(snap.ecCpuC)
            return SubsystemCardSummary(
                hero: "\(pct)%",
                subtitle: "\(ThinkBookTheme.tempString(snap.ecCpuC)) · \(watts)",
                values: store.perCoreCpu.history,
                minBound: 0,
                maxBound: 100
            )
        case .gpu:
            let snap = store.snapshot
            let pct = snap.gpuUtilPct.map { "\($0)%" } ?? (snap.gpuPState ?? "--")
            let watts = snap.gpuPowerW.map { "\(Int($0.rounded()))W" } ?? "--"
            return SubsystemCardSummary(
                hero: pct,
                subtitle: "\(ThinkBookTheme.tempString(snap.effectiveGpuC)) · \(watts)",
                values: store.gpuUtilHistory,
                minBound: 0,
                maxBound: 100
            )
        case .memory:
            let sys = store.systemResources
            let mem = sys.memory
            return SubsystemCardSummary(
                hero: "\(mem.usedPercentInt)%",
                subtitle: "\(SystemResourceFormatter.memorySize(mem.usedBytes))",
                values: sys.memoryHistory,
                minBound: 0,
                maxBound: 100
            )
        case .disk:
            let sys = store.systemResources
            let rw = sys.disk.readBytesPerSec + sys.disk.writeBytesPerSec
            return SubsystemCardSummary(
                hero: "\(sys.disk.usedPercentInt)%",
                subtitle: SystemResourceFormatter.rate(rw, compactZero: true),
                values: sys.diskHistory.map(\.up),
                secondaryValues: sys.diskHistory.map(\.down),
                secondaryColor: TBColor.rgb(14, 165, 233),
                minBound: 0
            )
        case .network:
            let sys = store.systemResources
            let net = sys.network
            return SubsystemCardSummary(
                hero: "↓\(SystemResourceFormatter.rate(net.downloadBytesPerSec, compactZero: true))",
                subtitle: "↑\(SystemResourceFormatter.rate(net.uploadBytesPerSec, compactZero: true))",
                values: sys.networkHistory.map(\.down),
                secondaryValues: sys.networkHistory.map(\.up),
                secondaryColor: TBColor.rgb(14, 165, 233),
                minBound: 0
            )
        case .power:
            let bat = store.batteryDetail
            let pct = bat.map { "\($0.chargePercent)%" } ?? store.powerSource.shortTitle
            let watts = (bat?.systemWatts ?? store.batterySystemWatts).map { String(format: "%.0fW", $0) } ?? store.powerSource.shortTitle
            return SubsystemCardSummary(
                hero: pct,
                subtitle: watts,
                values: store.batteryPowerHistory,
                minBound: 0
            )
        }
    }
}
