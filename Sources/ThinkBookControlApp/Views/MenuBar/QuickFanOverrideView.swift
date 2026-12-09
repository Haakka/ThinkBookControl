import SwiftUI
import ThinkBookShared

struct QuickFanOverrideView: View {
    let store: ControlCenterStore

    @State private var syncFans = true
    @State private var fan1RPM: Double = 3000
    @State private var fan2RPM: Double = 3000
    @State private var durationSeconds: TimeInterval? = 900
    @State private var seeded = false

    private let presets = [2000, 2800, 3600, 4500, 5500]
    private let durations: [(String, TimeInterval?)] = [
        ("切档前有效", nil),
        ("5 分钟", 300),
        ("15 分钟", 900),
        ("30 分钟", 1800),
    ]

    private var fan1Range: ClosedRange<Double> {
        let limits = store.snapshot.fanLimits ?? .reference
        return Double(limits.minimum.fan1)...Double(limits.maximum.fan1)
    }

    private var fan2Range: ClosedRange<Double> {
        let limits = store.snapshot.fanLimits ?? .reference
        return Double(limits.minimum.fan2)...Double(limits.maximum.fan2)
    }

    private var canControl: Bool {
        store.isConnected && !store.activeProfile.isFactoryAuto && store.snapshot.faultLatched == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("临时手动定速", systemImage: "slider.horizontal.2.square")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Toggle("同步双扇", isOn: $syncFans)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.system(size: 11))
            }

            if let manual = store.snapshot.manualFan {
                TimelineView(.periodic(from: .now, by: 1.0)) { context in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(store.snapshot.thermalFuseActive ? Color.red : Color.cyan)
                            .frame(width: 6, height: 6)
                        Text("当前定速：\(ThinkBookTheme.plainInt(manual.fan1RPM)) / \(ThinkBookTheme.plainInt(manual.fan2RPM)) RPM")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                        Spacer()
                        if let expiresAt = manual.expiresAt {
                            Text("剩余 \(ThinkBookTheme.plainInt(ThinkBookTheme.remainingSeconds(until: expiresAt, now: context.date)))s")
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        } else {
                            Text("手动锁定")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.cyan.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }

            VStack(spacing: 8) {
                fanSliderRow(
                    label: syncFans ? "双扇目标" : "风扇 1 (左侧)",
                    value: $fan1RPM,
                    range: fan1Range
                )
                .onChange(of: fan1RPM) { _, newValue in
                    if syncFans {
                        fan2RPM = min(max(newValue, fan2Range.lowerBound), fan2Range.upperBound)
                    }
                }

                if !syncFans {
                    fanSliderRow(label: "风扇 2 (右侧)", value: $fan2RPM, range: fan2Range)
                }
            }

            HStack(spacing: 5) {
                ForEach(presets, id: \.self) { rpm in
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            fan1RPM = min(max(Double(rpm), fan1Range.lowerBound), fan1Range.upperBound)
                            fan2RPM = min(max(Double(rpm), fan2Range.lowerBound), fan2Range.upperBound)
                        }
                    } label: {
                        Text(ThinkBookTheme.compactRPM(rpm))
                            .font(.system(size: 10.5, weight: .medium))
                            .monospacedDigit()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .tint(Int(fan1RPM.rounded()) == rpm ? .cyan : .secondary)
                }
            }

            HStack(spacing: 6) {
                Text("定时恢复")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Picker("", selection: Binding(
                    get: { durationSeconds ?? -1 },
                    set: { durationSeconds = $0 < 0 ? nil : $0 }
                )) {
                    ForEach(durations, id: \.0) { title, secs in
                        Text(title).tag(secs ?? -1)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.mini)

                Spacer()

                if store.snapshot.manualFan != nil {
                    Button("恢复曲线") {
                        store.clearManualFan()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!canControl)
                }

                Button("应用定速") {
                    let f1 = Int(fan1RPM.rounded())
                    let f2 = syncFans ? f1 : Int(fan2RPM.rounded())
                    store.setManualFan(fan1: f1, fan2: f2, seconds: durationSeconds)
                }
                .buttonStyle(.borderedProminent)
                .tint(.cyan)
                .controlSize(.small)
                .disabled(!canControl)
            }

            Text("注：守护进程内置高热硬熔断（CPU ≥ 92°C 或 GPU ≥ 88°C 自动拉高转速）。")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .padding(TBSpacing.cardPadding)
        .tahoeCard(cornerRadius: TBRadius.card, tint: store.snapshot.manualFan != nil ? .cyan : nil, highlighted: store.snapshot.manualFan != nil)
        .onAppear {
            guard !seeded else { return }
            seeded = true
            if let manual = store.snapshot.manualFan {
                fan1RPM = Double(manual.fan1RPM)
                fan2RPM = Double(manual.fan2RPM)
                syncFans = manual.fan1RPM == manual.fan2RPM
            } else {
                let f1 = Double(store.snapshot.fan1RPM ?? 2800)
                let f2 = Double(store.snapshot.fan2RPM ?? 2800)
                let snapped1 = (f1 / 100.0).rounded() * 100.0
                let snapped2 = (f2 / 100.0).rounded() * 100.0
                fan1RPM = min(max(snapped1, fan1Range.lowerBound), fan1Range.upperBound)
                fan2RPM = min(max(snapped2, fan2Range.lowerBound), fan2Range.upperBound)
            }
        }
    }

    private func fanSliderRow(label: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(ThinkBookTheme.plainInt(Int(value.wrappedValue.rounded()))) RPM")
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
            }
            Slider(value: value, in: range, step: 100)
                .controlSize(.small)
                .tint(.cyan)
        }
    }
}
