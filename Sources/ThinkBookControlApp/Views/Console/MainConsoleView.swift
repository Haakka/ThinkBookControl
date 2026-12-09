import SwiftUI
import ThinkBookShared

struct MainConsoleView: View {
    @Bindable var store: ControlCenterStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var isSidebarCollapsed = false
    @State private var expandedSections: Set<ConsoleSidebarSection> = Set(ConsoleSidebarSection.allCases)

    var body: some View {
        HStack(spacing: 0) {
            if !isSidebarCollapsed {
                sidebarContent
                    .frame(width: 220)
                    .background(TBColor.sidebar(colorScheme))

                Rectangle()
                    .fill(TBColor.divider(colorScheme))
                    .frame(width: 1)
            }

            detailContainer
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(TBColor.canvas(colorScheme))
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(TBColor.canvas(colorScheme).ignoresSafeArea())
        .preferredColorScheme(store.preferences.appearanceMode.colorScheme)
    }

    // MARK: - 100% Opaque Collapsible 3-Group Sidebar

    private var sidebarContent: some View {
        VStack(spacing: 0) {
            // Leave comfortable breathing room under the macOS window traffic lights
            HStack(spacing: 8) {
                sidebarBrandHeader
                Spacer(minLength: 4)
                sidebarToggleButton
            }
            .padding(.horizontal, 14)
            .padding(.top, 38)
            .padding(.bottom, 12)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(ConsoleSidebarSection.allCases) { section in
                        sidebarSectionView(section)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
            }

            Spacer(minLength: 8)

            Rectangle()
                .fill(TBColor.divider(colorScheme))
                .frame(height: 1)

            SidebarHardwareCard(store: store)
                .padding(12)
        }
    }

    private var sidebarToggleButton: some View {
        Button {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                isSidebarCollapsed.toggle()
            }
        } label: {
            Image(systemName: "sidebar.left")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(TBColor.textSecondary(colorScheme))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isSidebarCollapsed ? "展开侧边栏" : "收起侧边栏")
    }

    private var sidebarBrandHeader: some View {
        HStack(spacing: 9) {
            TBIconBadge(
                symbol: "fanblades.fill",
                color: TBSubsystem.gpu.color(colorScheme),
                companionColor: TBSubsystem.cpu.color(colorScheme),
                size: 28,
                cornerRadius: 8
            )
            VStack(alignment: .leading, spacing: 1) {
                Text("ThinkBook Control")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(TBColor.textPrimary(colorScheme))
                    .lineLimit(1)
                Text("16p Gen 6 · v2.0")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(TBColor.textSecondary(colorScheme))
                    .lineLimit(1)
            }
        }
    }

    private func sidebarSectionView(_ section: ConsoleSidebarSection) -> some View {
        let isExpanded = expandedSections.contains(section)
        return VStack(alignment: .leading, spacing: 3) {
            Button {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                    if isExpanded {
                        expandedSections.remove(section)
                    } else {
                        expandedSections.insert(section)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(section.title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(TBColor.textTertiary(colorScheme))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(TBColor.textTertiary(colorScheme))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(spacing: 2) {
                    ForEach(section.tabs) { tab in
                        sidebarTabRow(tab)
                    }
                }
            }
        }
    }

    private func sidebarTabRow(_ tab: ConsoleTab) -> some View {
        let selected = store.selectedTab == tab
        let accent = sidebarAccentColor(for: tab)
        return Button {
            store.selectedTab = tab
        } label: {
            HStack(spacing: 8) {
                Image(systemName: tab.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(selected ? accent : TBColor.textSecondary(colorScheme))
                    .frame(width: 18)

                Text(tab.title)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? TBColor.textPrimary(colorScheme) : TBColor.textSecondary(colorScheme))
                    .lineLimit(1)

                Spacer(minLength: 4)

                if tab == .diagnostics && store.hasHealthWarning {
                    Circle()
                        .fill(healthIndicatorColor)
                        .frame(width: 7, height: 7)
                        .help("存在驱动异常或告警，点击查看诊断详情")
                } else if tab == .cpuTuning && store.isCooperativeEnabled && store.cooperativeStatus.cpuPowerShiftW != 0 {
                    Circle()
                        .fill(ThinkBookTheme.cooperativeRegimeColor(store.cooperativeStatus.regime))
                        .frame(width: 6, height: 6)
                        .help("CPU+GPU 协作：\(store.cooperativeStatus.regime.displayName)")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: TBRadius.nested, style: .continuous)
                        .fill(TBColor.card(colorScheme))
                        .overlay {
                            RoundedRectangle(cornerRadius: TBRadius.nested, style: .continuous)
                                .strokeBorder(TBColor.border(colorScheme), lineWidth: 0.75)
                        }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func sidebarAccentColor(for tab: ConsoleTab) -> Color {
        switch tab {
        case .dashboard: TBSubsystem.cpu.color(colorScheme)
        case .performance: TBSubsystem.memory.color(colorScheme)
        case .processes: TBSubsystem.gpu.color(colorScheme)
        case .history: TBSubsystem.disk.color(colorScheme)
        case .fanStudio: TBSubsystem.network.color(colorScheme)
        case .cpuTuning: TBSubsystem.cpu.color(colorScheme)
        case .diagnostics: store.hasHealthWarning ? healthIndicatorColor : .orange
        case .settings: .secondary
        }
    }

    private var healthIndicatorColor: Color {
        if store.snapshot.faultLatched != nil || store.snapshot.thermalFuseActive || store.daemonHealth.grade == .faulted {
            return .red
        }
        return ThinkBookTheme.healthGradeColor(store.daemonHealth.grade)
    }

    // MARK: - Detail Container

    private var detailContainer: some View {
        VStack(spacing: 0) {
            if isSidebarCollapsed {
                HStack(spacing: 10) {
                    sidebarToggleButton
                        .padding(.leading, 76) // Clear macOS traffic lights when sidebar is hidden
                    Text(store.selectedTab.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TBColor.textPrimary(colorScheme))
                    Spacer()
                }
                .frame(height: 38)
                .background(TBColor.canvas(colorScheme))
                Rectangle()
                    .fill(TBColor.divider(colorScheme))
                    .frame(height: 1)
            } else {
                Spacer().frame(height: 22)
            }

            if store.connectionState == .legacyPreview {
                HStack(spacing: 8) {
                    Image(systemName: "eye.fill")
                        .foregroundStyle(.orange)
                    Text("只读预览模式（数据来自 /tmp/thinkbook-thermald-status.json）。启动 thinkbook-controld 后解锁控制能力。")
                        .font(.system(size: 12))
                        .lineLimit(1)
                    Spacer()
                    Button("重连") { store.reconnect() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.12))
            }

            if let error = store.lastActionError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(error)
                        .font(.system(size: 12))
                        .lineLimit(2)
                    Spacer()
                    Button("清除") { store.lastActionError = nil }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.red.opacity(0.12))
            }

            Group {
                switch store.selectedTab {
                case .dashboard:
                    DashboardView(store: store)
                case .performance:
                    PerformanceView(store: store)
                case .processes:
                    ProcessesView(store: store)
                case .history:
                    HistoryView(store: store)
                case .fanStudio:
                    FanStudioView(store: store)
                case .cpuTuning:
                    CpuTuningView(store: store)
                case .diagnostics:
                    DiagnosticsView(store: store)
                case .settings:
                    SettingsView(store: store)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct SidebarHardwareCard: View {
    let store: ControlCenterStore
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let snap = store.snapshot
        let appearance = ThinkBookTheme.appearance(for: store.activeProfile)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(appearance.accent)
                    .frame(width: 7, height: 7)
                Text(appearance.title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(TBColor.textPrimary(colorScheme))
                    .lineLimit(1)

                Spacer(minLength: 4)

                Label(store.powerSource.shortTitle, systemImage: store.powerSource.icon)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(store.powerSource == .ac ? TBSubsystem.power.color(colorScheme) : .orange)
                    .lineLimit(1)
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("CPU / GPU")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(TBColor.textSecondary(colorScheme))
                    HStack(spacing: 3) {
                        Text(ThinkBookTheme.compactTemp(snap.ecCpuC))
                            .foregroundStyle(ThinkBookTheme.thermalColor(for: snap.ecCpuC))
                        Text("/")
                            .foregroundStyle(TBColor.textTertiary(colorScheme))
                        Text(ThinkBookTheme.compactTemp(snap.effectiveGpuC))
                            .foregroundStyle(ThinkBookTheme.thermalColor(for: snap.effectiveGpuC))
                    }
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                }

                Spacer(minLength: 4)

                VStack(alignment: .trailing, spacing: 1) {
                    Text("双风扇")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(TBColor.textSecondary(colorScheme))
                    Text("\(ThinkBookTheme.compactRPM(snap.fan1RPM)) / \(ThinkBookTheme.compactRPM(snap.fan2RPM))")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(TBSubsystem.cpu.color(colorScheme))
                        .lineLimit(1)
                }
            }

            if snap.faultLatched != nil && store.isConnected {
                Button {
                    store.clearFaultLatch(triggerHUD: true)
                } label: {
                    Label("解除故障锁死", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.mini)
            } else if !store.activeProfile.isFactoryAuto && store.isConnected {
                Button {
                    store.releaseAutoEC()
                } label: {
                    Label("还权 EC", systemImage: "shield.lefthalf.filled")
                        .font(.system(size: 11, weight: .medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            } else if !store.isConnected {
                Button {
                    store.reconnect()
                } label: {
                    Label("重连守护进程", systemImage: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(11)
        .tahoeCard(cornerRadius: TBRadius.card)
    }
}
