# Ryzen 9 9955HX / 8945HX 移动端 CPU 调优调研、实机只读探测与改进方向报告

> **调研日期**：2026-12-09
>
> **目标平台**：Lenovo ThinkBook 16p Gen 6（AMD Ryzen 9 9955HX + RTX 5060，macOS x86_64）
>
> **文档性质**：社区经验调研 + 本机只读环境/二进制探测验证 + ThinkBookControl 改进规划（未修改任何代码或 SMU 硬件状态）

---

## 一、调研背景与核心结论摘要

目前 `ThinkBookControl` 的 CPU 调优已经完成了 **STAPM / Slow / Fast 功耗墙 + Tctl 温度墙 + All-Core Curve Optimizer (`coAll`) + CPU/GPU 协同调度 + 30s Trial Mode + Auto-CO 甜点探测**。但参考社区在 **Ryzen 9 9955HX（Fire Range，Zen 5）** 及前代 **8945HX / 7945HX（Dragon Range，Zen 4）** 上的大量实战经验，双 CCD 移动旗舰在软件层仍有三块高价值提升空间：

1. **分 CCD 独立 Curve Optimizer（`CCD0` / `CCD1`）**：双 CCD 硅片体质普遍不对称，全核统一 `coAll` 会被较弱 CCD 中最弱的核心卡住上限；分 CCD 负压可在保证稳定的同时释放更好那颗 CCD 的能效余量。
2. **Fmax 频率上限控制（Boost Clock Limit）**：**“只降压不封顶”往往不会降低满载温度**，Precision Boost 2 会把省下的功耗/热余量用于冲击 5.4 GHz 峰值，反而诱发瞬态高压、HTFmax 抖动与轻载崩溃风险。社区普遍用 **“CO 负压 + 适度 Fmax 封顶 + 功耗墙甜点”** 代替粗暴关闭睿频。
3. **探测与容错机制升级**：需要识别 **Clock Stretching（假稳降分）**，并在 SMU 命令层面将基础功耗/温度墙与高阶 CO / Fmax 指令解耦，避免个别 OEM 固件拒绝特定命令时连带阻断基础控温。

---

## 二、社区调优经验调研（9955HX vs 8945HX / 7945HX）

### 2.1 架构共性与功耗甜点

- **架构继承**：7945HX（Dragon Range，Zen 4）→ 8945HX（Dragon Range Refresh，Zen 4，5.4 GHz）→ 9955HX（Fire Range，Zen 5，5.4 GHz）均采用同源桌面芯片下放的 **双 8 核 CCD + IOD（16C32T）** 封装，Tjmax 为 100 °C，标称 TDP 55 W（OEM 可配 55–75 W+，解锁后峰值可达 110–175 W）。
- **社区功耗甜点对比**：

| 调优维度 | 8945HX (Zen 4, Dragon Range Refresh) | 9955HX (Zen 5, Fire Range) |
| :--- | :--- | :--- |
| **典型稳定 CO 区间** | 全局 `-15 ~ -20`；分 CCD/分核 `-15 ~ -30` | 全局 `-15 ~ -25`；分 CCD/分核 `-20 ~ -30`（极佳体质可达 `-35`） |
| **游戏 Fmax 甜点上限** | `4.5 – 4.8 GHz` | `4.8 – 5.0 GHz` |
| **游戏功耗墙甜点** | `45 – 65 W` | `65 – 80 W`（保留约 95–98% 帧率，温控通常可压至 80–85 °C 以下） |
| **多核生产力甜点** | `~85 – 95 W` | `~100 W`（超过 100–110 W 至 140–175 W 仅换来约 3–5% 跑分增益，热噪急剧放大） |

### 2.2 经验一：分 CCD / 分核曲线优化（Per-CCD / Per-Core CO）

1. **为什么分 CCD 收益明显**：
   - 两颗 8 核 CCD 来自不同晶粒区域，漏电特性、最高加速上限与最小稳压下限几乎必然不对称。通常 `CCD0` 为 CPPC 首选核心所在（在 9955HX3D 上则为 V-Cache CCD），耐负压更深（如 `-20 ~ -30`）；`CCD1` 往往更早触及电压下限（如 `-10 ~ -20`）。
   - 在工具选择上，Windows 社区最初用 `UXTU / G-Helper` 做全局 `-15 ~ -20`，遇到兼容性或极限调校需求时普遍转向 **`SMUDebugTool (Ryzen SDT)`**（基于 `ZenStates-Core`）直接对 16 个核心做分核/分 CCD 写入，或使用 `Smokeless UMAF` 解锁隐藏 BIOS 菜单中的 Per-CCD CO。
2. **踩坑点与排查经验**：
   - **轻载瞬态崩溃**：很多参数在 Cinebench R23 满载下稳如泰山，却在看网页、闲置或轻载切重载瞬间黑屏重启（WHEA 18/19），因此必须结合**单核轮询脉冲**与轻/重载切换验证。
   - **Clock Stretching（时钟拉伸 / 假稳）**：当负压过深但尚未蓝屏时，核心内部会触发防掉压/纠错保护导致有效时钟下降，表现为“表面没崩、主频看着很高，但多核跑分反而比上一档下降”。

### 2.3 经验二：频率上限控制（Fmax / Boost Limit）

1. **为什么不直接关 Turbo Boost，而是限制 Fmax**：
   - 禁用睿频（如 Windows 电源计划设为 99%）会把频率锁死在 2.5 GHz 基准频，造成游戏帧率大幅下跌（约 10–20%）。
   - 限制 **Fmax 上限**（例如 9955HX 限在 `4.8–5.0 GHz`，8945HX 限在 `4.5–4.8 GHz`）则保留了高 IPC 与中轻载响应，同时削掉了 5.0–5.4 GHz 最耗电、最易触及 **HTFmax（高温度频率限制器）** 的那一段陡峭电压曲线。
   - Bilibili 等社区实测反馈：9955HX 在配合 CO 负压后将上限压在 ~5.0 GHz，高室温下游戏温度可再降约 **5–8 °C**，1% Low 帧更稳，且负压不容易在高频峰值瞬间崩掉。
2. **Windows 工具实现方式**：
   - `ZenStates-Core` / `SMUDebugTool` 通过 SMU 命令 `SetBoostLimitAllCore`（封装为 `SetFMax(uint frequency)`，单位 MHz）直接设置最高加速上限，而非固定死频（`OC Mode`）。
   - 上游 `FlyGoat/RyzenAdj` 目前聚焦在功率/电流/温度墙和 CO（`--set-coall` / `--set-coper`），并未暴露 `SetBoostLimitAllCore` 参数。

### 2.4 经验三：其他 9 系特性与移动端取舍

- **Curve Shaper（Zen 5 新增 5 频段 × 3 温区共 15 点矩阵）**：可实现“中高频降压、低温/空闲与高温保稳”。但移动端 BIOS 普遍隐藏该入口，且跨 AGESA 版本的 SMU opcode（社区逆向多见于 `0x84` / `0xA6` 一带）尚未进入 `RyzenAdj` 主线，短期不建议作为项目强依赖。
- **关闭 CCD1 / 进程绑核（Process Lasso）**：部分玩家会在 BIOS 关掉 CCD1 或在 Windows 把游戏绑在 CCD0 上减少跨 CCD 延迟。macOS 下无 Process Lasso 式的动态核心拓扑绑核机制，BIOS 关 CCD1 亦属重启级静态操作，软件侧不适合照搬，应聚焦在分 CCD CO 与 Fmax。
- **8940HX / 8945HX 的固件拒码教训**：社区在 UXTU 反馈过部分机型对特定高阶 SMU 命令返回拒绝状态码（如 status 95 / `0xFE`）。软件侧不能将所有 SMU 命令视为全成功/全失败的单一黑盒，必须做好错误隔离。

### 2.5 Windows 主流调优工具实现机制与底层路径对照

为了给 `ThinkBookControl` 的 macOS 实现提供参考，下面梳理 Windows 社区四类主流方案到底在底层做了什么：

| 工具 / 方案 | 底层通道与驱动 | 核心实现机制 | 对 ThinkBookControl 的参考价值 |
| :--- | :--- | :--- | :--- |
| **SMUDebugTool / Ryzen SDT** (`irusanov/ZenStates-Core`) | **SMN 邮箱直通 + MSR**；新版本用签名驱动 **PawnIO** 替代旧版 `WinRing0`（避免安全拦截） | 不依赖 `RyzenAdj` 封装，直接按代号映射读写 **MP1 / RSMU / PSMU** 邮箱、Power Table 与拓扑 Fuse；CO 通过核/CCD 掩码下发，Fmax 通过 `GetBoostLimitFrequency` / `SetBoostLimitAllCore`（MHz）直接读写 | **最接近本项目架构**：证明只要邮箱打通，不改 BIOS 也能实现分核/分 CCD CO 与动态 Fmax 封顶；且 `ThinkBookSMU.kext` 已自带白名单保护，安全模型优于早期 `WinRing0` |
| **UXTU** (`Universal x86 Tuning Utility`) | `RyzenAdj` 参数映射 / 内置 SMU 后端 + `PawnIO` + WMI 拓扑查询 | 以 `RyzenAdj` 同源命令集为核心（STAPM/PPT/Tctl + `--set-coall` / `--set-coper`），并对多 CCD 处理器扩展至每 CCD 最多 12 核的 Per-Core/Per-CCD UI 管理 | **可直接复用其 CO 编码与 CCD 分组逻辑**；同时也暴露了 `8940HX/8945HX` 上个别命令被拒（如 status 95）时需要降级的教训 |
| **G-Helper**（ASUS 笔记本生态） | OEM ACPI / WMI + 配套 `RyzenAdj` 风格 CO 钩子 | 主体通过厂商 ACPI/WMI 调功耗与风扇，并在支持的机型上叠加软件级 CO 调节，同时处理与原厂后台服务的控制权冲突 | 验证了**功耗墙/风扇闭环 + CO 协同**的轻量路线，与本项目当前 Daemon 架构思路一致 |
| **Smokeless UMAF**（BIOS 隐藏菜单解锁） | 启动前 UEFI Shell 修改隐藏 NVRAM 表单（`AMD CBS` / `AMD Overclocking`） | 在进系统前直接静态配置 `PBO -> Curve Optimizer (Per CCD)`、`Boost Clock Override` 甚至禁用 `CCD1`；优点是不受 OS 运行时 SMU 锁限制，缺点是必须重启且调崩恢复成本高 | 说明了为何本项目保留 **「BIOS 负压接管模式」** 至关重要：若用户走 UMAF 静态路线，软件侧只需管好功耗墙、风扇与 Fmax 即可 |
| **Windows 电源最大频率 + Process Lasso** | OS 调度层（CPPC / 电源注册表最大频率项 + 线程 CPU 亲和掩码） | 不经由 SMU，直接让 OS 调度器把最高请求频率限制在设定 MHz（如 `4800 MHz`），或把游戏进程绑死在 `CCD0` | macOS 没有类似用户态注册表/Process Lasso 接口，因此 macOS 上要实现 Fmax 封顶**必须走 SMU（`SetBoostLimitAllCore`）或固件层** |

---

## 三、本机只读探测验证结果

> **合规与安全声明**：以下所有检查均在普通用户权限下以只读方式完成（`sysctl`、`ioreg`、`kextstat`、`otool`/`strings`/`nm` 检查本地二进制、`thinkbook-cli` 只读状态查询及读取 `/tmp/thinkbook-thermald-status.json`），**未执行任何 root 提权、未向 SMU 写入任何寄存器、未改变系统运行状态**。

### 3.1 CPU 拓扑与固件/驱动运行环境

| 探测项 | 实测输出 / 结论 | 来源 |
| :--- | :--- | :--- |
| **处理器型号** | `AMD Ryzen 9 9955HX 16-Core Processor` | `sysctl -n machdep.cpu.brand_string` |
| **CPUID Family / Model** | `family: 26 (0x1A)`, `model: 68 (0x44)`, `stepping: 0` | `sysctl machdep.cpu.*` |
| **物理核 / 逻辑线程** | `16` 物理核 / `32` 逻辑线程（`1` Package） | `sysctl hw.physicalcpu / hw.logicalcpu` |
| **缓存拓扑实证** | `hw.cacheconfig: 32 2 2 16 0 ...`；`hw.cachesize: ... 32768 1048576 33554432` | 每 2 线程共享 L1/L2，每 16 线程（8 个物理核）共享 32 MiB L3，对应双 8 核 CCD。SMU 选择器经后续逐核读回校验。 |
| **启动参数 (`nmsmn`)** | `kern.bootargs` 含 `nmsmn=1` | `sysctl kern.bootargs` |
| **Kext 加载状态** | `local.thinkbook.SMUBridge (1.1.0)`、`local.thinkbook.FanBridge (2.0.0)`、`NVRM (3.3)` 已加载 | `kextstat` |
| **IOKit 服务句柄** | `LocalThinkBookSMU` active，当前由 `thinkbook-contro` (pid 283) 持有 `LocalThinkBookSMUClient` | `ioreg -r -c LocalThinkBookSMU` |
| **守护进程当前状态** | `profile: eco`，`Tuning: 25/35/45 W · 72 °C · CO -15`，`smuApplyCount: 351`，`smuFailureCount: 0`，`smuLastDurationMs: 74 ms`，`raplAvailable: true` | `thinkbook-cli status/json` 与 `/tmp/thinkbook-thermald-status.json` |

### 3.2 内核白名单策略核查

核查 `kext/ThinkBookSMU/nmsmn_policy.h`：
- 已明确放行 **Dragon Range 与 Fire Range** 的两套 SMU 邮箱寄存器：
  - **MP1 邮箱**：`msg = 0x3B10530`, `rsp = 0x3B1057C`, `arg0..5 = 0x3B109C4..`
  - **PSMU 邮箱**：`msg = 0x3B10524`, `rsp = 0x3B10570`, `arg0..5 = 0x3B10A40..`
- 仍受限于 `ThinkBookSMU.cpp` 的进程白名单校验（SMU 写操作只允许已安装的 `ryzenadj` 进程执行）以及无通用 MSR 写接口（`kTBSMUReadRapl` 为只读 RAPL）。

### 3.3 已安装 `/Library/Application Support/ThinkBookThermal/ryzenadj` 二进制逆向探测

对本机 `/Library/Application Support/ThinkBookThermal/ryzenadj`（`Version: v0.19.0`，链接 `IOKit` / `CoreFoundation`，接入 `LocalThinkBookSMU`）进行只读符号与机器码反汇编验证（`nm` / `strings` / `otool -tv`）：

1. **`--set-coall` (`_set_coall` @ `0x100002a50`) — 已支持 Fire Range**
   - 通过位掩码 `0x8800`（bit 11 = `FAM_DRAGONRANGE`, bit 15 = `FAM_FIRERANGE`）匹配后，向 `ry->psmu` 发送命令 **`0x7`**。
   - 与当前 `SmuController.swift` 中 `smuFailureCount = 0`（已成功下发 351 次）的运行态完全一致。
2. **`--set-coper` (`_set_coper` @ `0x100002b10`) — 已编译支持 Fire Range！**
   - 机器码中同样检查位掩码 **`0x8800`（bit 11 & bit 15）**，匹配后向 `ry->psmu` 发送命令 **`0x6`**（与上游 `FlyGoat/RyzenAdj` `lib/api.c` 一致）。
   - 这意味着**本机已安装的 `ryzenadj` 二进制无需重新编译、且 `ThinkBookSMU.kext` 无需修改白名单**，就已经具备向 9955HX 下发分核/分 CCD CO 的代码路径！
3. **`--oc-clk` / `--per-core-oc-clk` / `--enable-oc` / `--max-performance` — 均不支持 Fire Range**
   - `_set_oc_clk` (`0x100002690`) 与 `_set_per_core_oc_clk` (`0x100002750`) 均检查 `family <= 7` 且位掩码仅 `0xAC`（早期 Zen 2/3 APU）；
   - `_set_enable_oc` (`0x1000029d0`) 仅允许 family `2, 3, 5, 7`；
   - `_set_max_performance` (`0x100002600`) 显式判断 `family > 0xe` 即返回失败（rejects family 15 `FAM_FIRERANGE`）。
   - 同时，二进制中**不存在** `SetBoostLimitAllCore` / `Fmax` 相关的符号或字符串。

---

## 四、当前项目 CPU 调优模块代码现状梳理

- **`ThinkBookShared/Models.swift` (`CpuTuningConfig`)**：
  - 仅含 `stapmW (15...85)`、`slowW (stapm...105)`、`fastW (slow...120)`、`tctlC (60...95)`、`coAll (-25...0)`、`biosCoTakeover`。
- **`thinkbook-controld/SmuController.swift`**：
  - `applyProfile` 每次把功耗墙、温度墙和 `--set-coall` 打包在单次 `ryzenadj` 调用中；
  - `coOption(_ offset: Int)` 将 `-25...0` 编码为 `0x100000 + clamped`。
- **`ThinkBookShared/AutoCoStateMachine.swift` & `AutoCoRunner.swift`**：
  - 已有完善的双阶段探测（`singleCorePulse` → `allCoreThroughput`）与崩溃重启归零恢复（`recoverAfterReboot`、`holdCOAtZero`），但仅针对单一 `coAll`（下限 `-25`），无分 CCD 探测，也无基于性能回退的 Clock Stretching 判定。
- **`ThinkBookControlApp/Views/CpuTuning/CpuTuningView.swift`**：
  - 已提供 BIOS 负压接管开关、30s Trial Mode 倒计时、CPU+GPU 协同参数、SMU 滑块与 Auto-CO 向导。

---

## 五、适合本项目的改进方向（路线图建议）

### 阶段一（P0，零 Kext / 零额外硬件依赖，可优先实施）

1. **接入「分 CCD 独立 Curve Optimizer（`CCD0` / `CCD1`）」**
   - **协议与模型层**：在 `CpuTuningConfig` 保持兼容 `coAll` 的前提下，扩展可选模式（如 `coMode: .allCore | .perCcd` 与 `coCcd0`、`coCcd1`，可选评估将合法范围从 `-25...0` 审慎放宽到 `-30...0` 或 `-35...0`，保留默认保守值并在跨线时强制走 30s Trial Mode）。
   - **下发层（`SmuController`）**：通过扩展 RyzenAdj 将逐核命令串行下发，两个 CCD 各有本地核心编号 `0...7`。选择器采用 `(ccd << 28) | (core << 20) | (offset & 0xFFFF)`，每组写入结束后逐核回读。
   - **必须先补的一次 root 实机校验**：确认 ThinkBook 16p Gen 6 BIOS 是否放行 PSMU `0x6`（即 `ryzenadj --set-coper=...` 返回 `0` 而非 `rejected by SMU`），以及逻辑核/物理核索引 `0...15` 的核心编号映射是否连续。
   - **UI 层**：在 `CpuTuningView` 中增加「全核 / 分 CCD」切换开关与 `CCD0 (Core 0–7)` / `CCD1 (Core 8–15)` 独立滑块。

2. **升级 Auto-CO 为「分 CCD 甜点探测 + Clock Stretching 识别」**
   - 保留现有 `singleCorePulse + allCoreThroughput + recoverAfterReboot` 安全骨架，支持依次探测 `CCD0` 和 `CCD1`（探测其中一颗 CCD 时将另一颗保持在 `0` 或已验证的安全值）。
   - 在 `allCoreThroughput` 阶段记录相对于 `baseline` 及上一档的吞吐/能效比趋势：若加深负压后吞吐出现明显倒退（触发 Clock Stretching），立即停止该 CCD 下探并自动回退到上一档有效值，而不是等到崩溃才止步。

### 阶段二（P1，命令隔离与固件能力探测）

3. **SMU 命令分层与降级容错**
   - 将基础墙（`--stapm-limit / --slow-limit / --fast-limit / --tctl-temp`）与高级调优项（`--set-coper`、未来 `Fmax`）拆分为可独立汇报状态的步骤或支持失败降级。
   - 启动/首次应用时记录固件对各高级能力的支持情况，若 `--set-coper` 被固件拒绝则自动回退到 `--set-coall` 并在 `CpuTuningView` 提示，确保风扇闭环和功耗墙控制不受影响。

### 阶段三（P2，待实机 SMU 调研确认后推进）

4. **调研并接入「Fmax 动态频率上限」**
   - 在实机上对比测试 `ZenStates-Core` 中 Granite Ridge / Dragon Range / Fire Range 的 `SetBoostLimitAllCore` SMU opcode（需确认具体属于 MP1 还是 PSMU 邮箱，确保落在 `nmsmn_policy.h` 已有白名单内，以及 ThinkBook 16p Gen 6 BIOS 是否允许修改且不返回 `0xFE`）。
   - 若固件放行，则在本地维护的 `ryzenadj` 源码中新增 `--set-fmax=<MHz>`（避免修改 `ThinkBookSMU.cpp` 的进程校验策略），并在预设档位中引入推荐上限：
     - **静音 / 办公 (`eco` / `office`)**：`4200–4500 MHz`
     - **均衡 / CPU+GPU 协同游戏 (`smart`)**：`4800–5000 MHz`
     - **狂暴 / 极限多核 (`beast`)**：不限制（或由 Tctl/PPT 自主调节）

### 暂不推荐的方向（低性价比或受限于平台）
- **Zen 5 Curve Shaper（15 点矩阵）**：移动端 BIOS 普遍屏蔽且上游 `ryzenadj` 尚未跟进，跨 AGESA 差异大、维护风险高。
- **动态关闭 CCD1 / 进程级 CCD 绑核**：macOS 缺乏 Windows `Process Lasso` 式用户态拓扑调度能力，收益与可控性均不如「分 CCD CO + Fmax 上限 + CPU/GPU 协同限功」。

---

## 六、本机验收记录（2026-12-09）

- 分 CCD 选择器使用独立的 CCD 位域和 CCD 内核心编号。实现使用 `(ccd << 28) | (core << 20) | (offset & 0xFFFF)`，其中每颗 CCD 的本地核心编号均为 `0…7`。
- 通过 `thinkbook-cli co-ccd` 分别将 CCD0 和 CCD1 从 `−15` 试调到 `−14`，逐核读回确认另一颗 CCD 维持 `−15`。取消两次试运行后，16 核均恢复 `−15`。另一轮试运行在 30.8 秒到期，也恢复了全部 16 核。
- 确认分 CCD 试运行前后的实际值和档位值独立更新。保存需要显式确认，验证后已恢复 `office` 档的全核 `−15`。
- `thinkbook-cli fmax test 5400` 实测固件接受 `5400 MHz`，并回读确认恢复至 `5450 MHz`。随后验证 `office` 档保存 `5400 MHz`、活体读回，以及 `fmax off` 清除配置并恢复 `5450 MHz`。两轮测试前后的 16 核 CO 一致。
- 档位联动实测为 `office 4500 MHz → eco 5450 MHz → office 4500 MHz`。验收结束清除临时上限，恢复原 `office` 档、16 核 CO 和 `5450 MHz`。
- 分 CCD Auto-CO 在实机进入 CCD0 基线时，两颗 CCD 的读回值均为 `0`。在基线阶段取消后恢复全部 16 核、Fmax 及原档位配置。守护进程端到端测试覆盖 CCD 切换、每档写入前记录状态、吞吐复测、原配置恢复，以及风扇租约丢失和进程重启。完整实机 Auto-CO 压测由用户按需启动。

### 阶段二的固件降级验收

守护进程启动后做一次只读能力检查。读回成功与写入验证分别记录。在启用已保存档位时，逐核命令失效会尝试应用较浅的全核 CO，功耗和温度墙继续按已确认结果执行。试运行和 Auto-CO 仍需验证实际请求的偏移。固件明确拒绝某能力后，本次守护进程会话停止自动重发该高级命令，保留显式重试。

拒绝、忙碌、部分写入后恢复失败、CO 回退失败等路径由 helper 模拟和守护进程测试覆盖。CPU 调优页分别显示各高级能力、基础限制错误和已确认的全核回退值。

### 阶段三的 Fmax 档位建议

本机确认 4450、4500 和 5000 MHz 能精确写入并恢复。省电、办公和智能档分别采用这三个值作为建议，野兽档建议跟随固件。建议值在用户显式采用时写入档位。

通过 `thinkbook-cli fmax apply-preset` 为 `smart` 档保存 5000 MHz，并核对固件读回。清除上限后，档位配置、16 核 CO 和 5450 MHz 均恢复到验收前状态。

本机尝试 4200、4250、4300、4350 和 4400 MHz 时，固件应答成功，但读回未能确认请求值。每次均恢复到 5450 MHz。设置失败时，helper 会一并报告请求值、可用的写入后读回值和恢复结果。

---

## 七、实机全量标定与自动化调优固化（2026-12-09）

### 7.1 双 CCD 负压分层与三功耗点长测（`45 W / 60 W / 100 W`）

- 逐 CCD 隔离护航探测（`CCD0` 与 `CCD1` 各自测试 `-15 / -18 / -20 / -22`，另一颗保持 `0`）显示：
  - `CCD0` 对负压增益明显，`-15 → -20` 全核吞吐提升 `+0.61%`，`-22` 仍稳但边际增益降至 `+0.09%`；
  - `CCD1` 在 `-18` 以后增益趋缓、到 `-22` 已平顶；双 CCD 联合对比中 **`CCD0 -20 / CCD1 -18`** 在吞吐与能效上均优于 `-20 / -20` 与 `-15 / -15`。
- 随后在 `smart` 协同（`45 W`）、`smart` 无协同（`60 W`）与 `beast`（`100 W`）三个功耗点上，使用 3 分钟复合压测（75s 32 线程三算子脉冲 + 75s 爆发/STAPM 稳态全核 + 30s 阶跃切换）对比 `-15 / -15` 与 **`-20 / -18`**，三组均零校验错误通过，全核稳态吞吐稳定提升 `+0.57% ~ +0.78%`，单核脉冲平均功耗降低 `1.84 ~ 2.89 W`。

### 7.2 四档位 × 两档 CO × 五频点（40 组）实机 Fmax 扫频结论

- 验证 `4500 / 4750 / 5000 / 5250 MHz` 均可通过固件精确写入与回读（`5450 MHz` 为原厂默认上限）。
- **低功耗 Clock Stretching 实证**：在 `eco (25 W)` 下，`-20 / -18` 叠加不限频 `5450 MHz` 触发严重时钟拉伸（单核暴跌 `-24.7%`、全核暴跌 `-13.9%`）；改用 `-15 / -15 + 4750 MHz` 完全消除掉分且能效最高。
- **高频能耗墙实证**：在 `office / smart / beast` 上，`5250 → 5450 MHz` 全核几乎零增益，但单核功耗骤增 `13 ~ 15 W`、单核温度上升 `4 ~ 5 °C`。
- **本机最终固化并写入的四档位配置**：
  - `eco`：`CCD0 -15 / CCD1 -15` · Fmax `4750 MHz`
  - `office`：`CCD0 -20 / CCD1 -18` · Fmax `5000 MHz`
  - `smart`：`CCD0 -20 / CCD1 -18` · Fmax `5250 MHz`
  - `beast`：`CCD0 -20 / CCD1 -18` · Fmax 跟随固件（`5450 MHz`）

### 7.3 固化至产品「CPU 自动化测试与调优」向导

- 将上述实机验证流程固化进 `AutoCoStateMachine` / `AutoTuningRecommender`、`AutoCoRunner`、`thinkbook-cli co-probe` 与 `AutoCoWizardView`：
  - 精简为 **快速调优（当前档 CO + Fmax）** 与 **全量调优（双 CCD CO + 联合阶跃复核 + 四档 Fmax 扫频）** 两张模式卡；
  - 默认稳妥步进上限收敛至 `-22`（`-10 → -15 → -18 → -20 → -22`，安全余量 `+2`，并自动识别弱 CCD 平顶留足余量）；
  - 结果页展示四档推荐矩阵与 Fmax 扫频明细，自动为低功耗 Clock Stretching 档位回退保守 CO，支持 **一键应用全部四档** 或 **仅应用当前档**。
