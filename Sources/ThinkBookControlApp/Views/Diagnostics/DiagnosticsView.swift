import AppKit
import CThinkBookABI
import SwiftUI
import ThinkBookShared
import UniformTypeIdentifiers

struct DiagnosticsView: View {
    let store: ControlCenterStore

    @State private var showReleaseConfirm = false
    @State private var showResetCoConfirm = false
    @State private var isExporting = false

    private var snap: TelemetrySnapshot { store.snapshot }
    private var health: DaemonHealth { store.daemonHealth }

    private let healthGridColumns = [
        GridItem(.adaptive(minimum: 150), spacing: 10),
    ]

    private let firmwareGridColumns = [
        GridItem(.adaptive(minimum: 118), spacing: 10),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TBSpacing.section) {
                headerRow
                stabilityHealthCard
                fanDriverCard
                smuAndFirmwareCard
                nvrmCard
                emergencyActionsCard
            }
            .padding(TBSpacing.page)
        }
        .alert("确认立即释放风扇控制权还给 EC？", isPresented: $showReleaseConfirm) {
            Button("取消", role: .cancel) {}
            Button("立即释放", role: .destructive) {
                store.releaseAutoEC()
            }
        } message: {
            Text("将立刻切换为「原厂托管」并调用内核 releaseAuto，后续温控交由 ThinkBook EC 原厂固件负责。")
        }
        .alert("确认重置 CPU 负压归零 (CO = 0)？", isPresented: $showResetCoConfirm) {
            Button("取消", role: .cancel) {}
            Button("重置归零", role: .destructive) {
                store.resetCpuCoZero()
            }
        } message: {
            Text("将通过 ryzenadj 立刻把当前档位的 All-Core Curve Optimizer 复位至 0 并写入配置。")
        }
    }

    private var headerRow: some View {
        TBPageHeader(
            title: "内核驱动诊断与应急中心",
            subtitle: "ThinkBookFan.kext v2.0.0 · ThinkBookSMU.kext · NullMoth NVRM · 遥测稳定性健康"
        ) {
            HStack(spacing: 8) {
                TBStatusPill(
                    "健康：\(ThinkBookTheme.healthGradeTitle(health.grade))",
                    icon: ThinkBookTheme.healthGradeIcon(health.grade),
                    color: ThinkBookTheme.healthGradeColor(health.grade)
                )

                Text("守护状态：\(store.connectionState.label)")
                    .font(.system(size: 11.5, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .tahoeGlassPill(tint: store.isConnected ? .green : .orange, interactive: false)
            }
        }
    }

    // MARK: - Stability & Daemon Health Center

    private var stabilityHealthCard: some View {
        let gradeColor = ThinkBookTheme.healthGradeColor(health.grade)
        let smuLatencyText = health.smuLastDurationMs.map { "\(ThinkBookTheme.plainInt($0)) ms" } ?? "—"

        return TBSectionCard(
            title: "稳定性与遥测健康中心",
            icon: ThinkBookTheme.healthGradeIcon(health.grade),
            subtitle: "实时监控传感器毛刺过滤、EC 采样新鲜度、IOKit/IPC 重连韧性与 SMU 下发延迟",
            tint: gradeColor,
            highlighted: store.hasHealthWarning
        ) {
            HStack(spacing: 8) {
            HStack(spacing: 6) {
                if !health.raplAvailable {
                    TBStatusPill("RAPL 离线", color: .orange, compact: true)
                }
                if health.grade != .healthy {
                    TBStatusPill(
                        ThinkBookTheme.healthGradeTitle(health.grade),
                        icon: ThinkBookTheme.healthGradeIcon(health.grade),
                        color: gradeColor
                    )
                }
            }
            }
        } content: {
            // Prominent one-click Clear Fault Latch banner whenever faultLatched != nil
            if let fault = snap.faultLatched {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.octagon.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("风扇故障锁死保护已触发 (faultLatched)")
                            .font(.system(size: 13, weight: .bold))
                        Text("原因：\(fault)。风扇控制权已还给 EC 保障硬件安全；确认传感器恢复正常后可一键解除锁死。")
                            .font(TBFont.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button {
                        store.clearFaultLatch(triggerHUD: true)
                    } label: {
                        Label("解除故障锁死", systemImage: "checkmark.shield.fill")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(!store.isConnected)
                }
                .padding(TBSpacing.compactCardPadding)
                .tahoeCard(cornerRadius: TBRadius.nested, tint: .red, highlighted: true)
            }

            // Config recovered warning alert banner
            if let configWarning = health.configRecoveredWarning {
                HStack(spacing: 10) {
                    Image(systemName: "doc.badge.gearshape.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("配置文件已触发自动恢复")
                            .font(.system(size: 12, weight: .semibold))
                        Text(configWarning)
                            .font(TBFont.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                }
                .padding(TBSpacing.compactCardPadding)
                .tahoeCard(cornerRadius: TBRadius.nested, tint: .orange, highlighted: true)
            }

            // Metrics Grid
            LazyVGrid(columns: healthGridColumns, spacing: 10) {
                healthMetricTile(
                    title: "守护运行时长",
                    value: ThinkBookTheme.durationSummary(health.uptimeSec),
                    detail: "Tick \(ThinkBookTheme.plainInt(health.tickCount)) 次",
                    accent: .green
                )
                healthMetricTile(
                    title: "传感器毛刺拦截",
                    value: ThinkBookTheme.plainInt(health.sensorGlitchesRejected),
                    detail: "EC / 温度离群值过滤",
                    accent: health.sensorGlitchesRejected > 0 ? .orange : .secondary
                )
                healthMetricTile(
                    title: "RAPL 毛刺拦截",
                    value: ThinkBookTheme.plainInt(health.raplGlitchesRejected),
                    detail: "封装功耗跳变抑制",
                    accent: health.raplGlitchesRejected > 0 ? .orange : .secondary
                )
                healthMetricTile(
                    title: "重复 / 过期 EC 采样",
                    value: "\(ThinkBookTheme.plainInt(health.duplicateEcSweeps)) / \(ThinkBookTheme.plainInt(health.staleEcSweeps))",
                    detail: "EC 轮询新鲜度统计",
                    accent: health.staleEcSweeps > 0 ? .orange : .secondary
                )
                healthMetricTile(
                    title: "IOKit 风扇重连 / 连败",
                    value: "\(ThinkBookTheme.plainInt(health.fanReconnectCount)) / \(ThinkBookTheme.plainInt(health.fanConsecutiveFailures))",
                    detail: "内核连接自愈计数",
                    accent: health.fanConsecutiveFailures > 0 ? .red : (health.fanReconnectCount > 0 ? .orange : .cyan)
                )
                healthMetricTile(
                    title: "GPU 轮询失败 / 连败",
                    value: "\(ThinkBookTheme.plainInt(health.gpuPollFailures)) / \(ThinkBookTheme.plainInt(health.gpuConsecutiveFailures))",
                    detail: "NullMoth NVRM 采样",
                    accent: health.gpuConsecutiveFailures > 0 ? .orange : .secondary
                )
                healthMetricTile(
                    title: "SMU 下发 / 失败",
                    value: "\(ThinkBookTheme.plainInt(health.smuApplyCount)) / \(ThinkBookTheme.plainInt(health.smuFailureCount))",
                    detail: "最近耗时 \(smuLatencyText)",
                    accent: health.smuFailureCount > 0 ? .orange : .indigo
                )
                healthMetricTile(
                    title: "IPC 客户端重连",
                    value: ThinkBookTheme.plainInt(store.ipcReconnectCount),
                    detail: "Unix Socket 断线恢复",
                    accent: store.ipcReconnectCount > 0 ? .orange : .teal
                )
            }

            // Active warnings list
            if !health.activeWarnings.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("当前活跃告警 (\(ThinkBookTheme.plainInt(health.activeWarnings.count)))", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.orange)

                    ForEach(Array(health.activeWarnings.enumerated()), id: \.offset) { _, warning in
                        HStack(alignment: .top, spacing: 6) {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 5, height: 5)
                                .padding(.top, 5)
                            Text(warning)
                                .font(TBFont.caption)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(TBSpacing.compactCardPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: TBRadius.nested, style: .continuous))
            }
        }
    }

    private func healthMetricTile(title: String, value: String, detail: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(accent == .secondary ? .primary : accent)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(detail)
                .font(.system(size: 10))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(TBSpacing.compactCardPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tbNestedSurface(cornerRadius: TBRadius.nested)
    }

    // MARK: - ThinkBookFan.kext Card

    private var fanDriverCard: some View {
        let flags = snap.driverFlags
        let flagItems: [(String, UInt32, Color)] = [
            ("kFanStateOwned (已持租约)", UInt32(kFanStateOwned), .green),
            ("kFanStateRestorePending (待还原)", UInt32(kFanStateRestorePending), .yellow),
            ("kFanStateOffline (驱动离线)", UInt32(kFanStateOffline), .red),
            ("kFanStateAdminRevoked (管理员撤销)", UInt32(kFanStateAdminRevoked), .red),
            ("kFanStateFullSpeedBlocked (全速硬件锁)", UInt32(kFanStateFullSpeedBlocked), .orange),
        ]

        return TBSectionCard(
            title: "ThinkBookFan.kext v2.0.0",
            icon: "fan.desk.fill"
        ) {
            Text(String(format: "flags 0x%02x · last_kr 0x%08x", flags, snap.lastIOReturn))
                .font(TBFont.mono)
                .foregroundStyle(.secondary)
        } content: {
            TBFlowLayout(spacing: 8, lineSpacing: 6) {
                ForEach(flagItems, id: \.0) { label, mask, color in
                    let active = (flags & mask) != 0
                    HStack(spacing: 5) {
                        Circle()
                            .fill(active ? color : Color.secondary.opacity(0.3))
                            .frame(width: 6, height: 6)
                        Text(label)
                            .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .fixedSize(horizontal: true, vertical: false)
                    .background(
                        (active ? color : Color.secondary).opacity(active ? 0.14 : 0.08),
                        in: Capsule()
                    )
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                GridRow {
                    diagField("看门狗租约剩余", "\(ThinkBookTheme.plainInt(snap.leaseRemainingMs)) ms / 5000 ms")
                    diagField("驱动还权次数 (restoreCount)", ThinkBookTheme.plainInt(snap.restoreCount))
                    diagField("还权错误掩码 (restoreErrorMask)", String(format: "0x%08x", snap.restoreErrorMask))
                }
                GridRow {
                    diagField("固件满速开关 (fullSpeed)", snap.fullSpeed ? "已激活" : "正常")
                    diagField("失速锁死告警 (faultLatched)", snap.faultLatched ?? "无")
                    diagField("最新控制决策", "\(snap.action.rawValue) · \(snap.reason)")
                }
            }

            if let err = snap.driverError {
                Text("驱动错误：\(err)")
                    .font(TBFont.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    // MARK: - ThinkBookSMU.kext & Firmware Limits

    private var smuAndFirmwareCard: some View {
        let raplReady = snap.cpuPackagePowerW != nil || health.raplAvailable
        let orderedKeys: [(key: String, title: String, unit: String, isCrossLoad: Bool)] = [
            ("cpu_spl_w", "EC SPL", "W", false),
            ("cpu_sppt_w", "EC SPPT", "W", false),
            ("cpu_fppt_w", "EC FPPT", "W", false),
            ("cpu_cross_spl_w", "EC0.CCP2 Cross SPL", "W", true),
            ("cpu_tlim_c", "EC Tlim", "°C", false),
            ("gpu_ctgp_w", "GPU cTGP", "W", false),
            ("gpu_dboost_w", "DynBoost", "W", false),
        ]

        return TBSectionCard(
            title: "ThinkBookSMU.kext 与固件限制",
            icon: "cpu"
        ) {
            TBStatusPill(
                raplReady ? "v1.1.0 (RAPL 只读 MSR 已就绪)" : "v1.0.0（升级 v1.1.0 后点亮 RAPL 实时功耗）",
                color: raplReady ? .green : .secondary,
                compact: true
            )
        } content: {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 16)], alignment: .leading, spacing: 8) {
                diagField("当前生效 RAPL 功耗", ThinkBookTheme.wattsString(snap.cpuPackagePowerW))
                if let tuning = snap.cpuTuning {
                    diagField("SMU 功耗墙", "\(ThinkBookTheme.plainInt(tuning.stapmW)) / \(ThinkBookTheme.plainInt(tuning.slowW)) / \(ThinkBookTheme.plainInt(tuning.fastW)) W")
                    diagField(
                        "SMU 温度墙 / CO",
                        "\(ThinkBookTheme.plainInt(tuning.tctlC))°C · \(tuning.biosCoTakeover ? "BIOS 接管" : "CO \(ThinkBookTheme.plainInt(tuning.coAll)) (\(ThinkBookTheme.coHexString(tuning.coAll)))")"
                    )
                } else {
                    diagField("SMU 应用状态", snap.observeOnly || store.activeProfile.isFactoryAuto ? "观察/托管中" : "等待首次刷新")
                }
            }

            if let smuErr = snap.cpuTuningError {
                Text("SMU 错误：\(smuErr)")
                    .font(TBFont.caption)
                    .foregroundStyle(.orange)
            }

            Divider().opacity(0.35)

            HStack {
                Text("EC WQA9 固件上报限值")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let crossSpl = snap.firmwareLimits["cpu_cross_spl_w"] {
                    TBStatusPill("双烤交叉墙 EC0.CCP2：\(ThinkBookTheme.plainInt(crossSpl)) W", icon: "bolt.shield.fill", color: .indigo, compact: true)
                }
            }

            LazyVGrid(columns: firmwareGridColumns, spacing: 10) {
                ForEach(orderedKeys, id: \.key) { item in
                    let rawVal = snap.firmwareLimits[item.key]
                    let displayVal = rawVal.map { "\(ThinkBookTheme.plainInt($0)) \(item.unit)" } ?? "—"

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            Text(item.title)
                                .font(.system(size: 10, weight: item.isCrossLoad ? .semibold : .medium))
                                .foregroundStyle(item.isCrossLoad ? .indigo : .secondary)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            if item.isCrossLoad {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.indigo)
                            }
                        }

                        Text(displayVal)
                            .font(.system(size: 13.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(item.isCrossLoad ? .indigo : .primary)
                            .lineLimit(1)

                        Text(item.isCrossLoad ? "双烤 CPU 协作硬墙" : item.key)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        Spacer(minLength: 0)
                    }
                    .padding(TBSpacing.compactCardPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .tbNestedSurface(cornerRadius: TBRadius.chip, tint: item.isCrossLoad ? .indigo : nil)
                }
            }
        }
    }

    // MARK: - NullMoth NVRM Card

    private var nvrmCard: some View {
        TBSectionCard(
            title: "NullMoth NVRM (NVIDIA RTX 5060)",
            icon: "display.2"
        ) {
            if let pState = snap.gpuPState {
                TBStatusPill(pState, color: ThinkBookTheme.pStateColor(pState), compact: true)
            }
        } content: {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 16)], alignment: .leading, spacing: 8) {
                diagField("NVRM 核温", ThinkBookTheme.tempString(snap.nvrmGpuC))
                diagField("EC GPU 温度", ThinkBookTheme.tempString(snap.ecGpuC))
                diagField("闭环取大值 (effectiveGpuC)", ThinkBookTheme.tempString(snap.effectiveGpuC))
                diagField("采样延迟", snap.gpuSampleAgeSec.map { String(format: "%.2f s", $0) } ?? "—")
            }
        }
    }

    // MARK: - Emergency Safety Actions

    private var emergencyActionsCard: some View {
        TBSectionCard(
            title: "应急安全与诊断导出",
            icon: "cross.case.fill",
            tint: .orange
        ) {
            HStack(spacing: 12) {
                Button {
                    showReleaseConfirm = true
                } label: {
                    Label("立即释放风扇还权 EC", systemImage: "shield.lefthalf.filled")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .disabled(!store.isConnected)

                Button {
                    showResetCoConfirm = true
                } label: {
                    Label("重置 CPU 负压归零 (CO = 0)", systemImage: "arrow.uturn.backward.circle.fill")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(!store.isConnected || store.biosCoTakeover || store.snapshot.autoCoProbe.status == .running)

                Button {
                    presentExportSavePanel()
                } label: {
                    HStack {
                        if isExporting {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "square.and.arrow.up.fill")
                        }
                        Text("导出诊断包 (.tar.gz)")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .disabled(isExporting)
            }

            if let exportedURL = store.lastExportSuccessURL {
                HStack {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("已导出诊断归档：\(exportedURL.path)")
                        .font(TBFont.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("在访达中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting([exportedURL])
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    private func diagField(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(TBFont.micro)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12.5, weight: .semibold))
                .monospacedDigit()
        }
    }

    private func presentExportSavePanel() {
        let panel = NSSavePanel()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        panel.nameFieldStringValue = "ThinkBook-Diagnostics-\(formatter.string(from: Date())).tar.gz"
        panel.allowedContentTypes = [UTType.gzip]
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else { return }
        isExporting = true
        Task {
            _ = await store.exportDiagnostics(to: url)
            isExporting = false
        }
    }
}
