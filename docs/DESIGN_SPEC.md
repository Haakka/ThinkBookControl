# ThinkBook Control v1.0 — 专属设计规格书与实施蓝图

> **目标机型**：Lenovo ThinkBook 16p Gen 6（AMD Ryzen 9 9955HX + NVIDIA RTX 5060 Laptop，macOS 26.7.3 x86_64 / NullMoth v3.3）  
> **安全底线**：全程保持 **SIP + AMFI 开启**、**`3840 × 2400` HiDPI + Metal 4** 零降级；Phase 1–4 复用现有已加载内核驱动零重启联调，Phase 5 统一定点升级一次 `ThinkBookSMU.kext v1.1.0` 点亮实时 CPU 封装功耗（W）。  
> **工程位置**：仓库根目录（独立 SwiftPM 全栈工程，包含共享协议层、root 守护进程、兼容 CLI、原生 SwiftUI App 与 `ThinkBookSMU` 内核扩展源码）。

---

## 1. 产品定位与分层体验（“小白看场景，极客看参数”）

`ThinkBook Control` 采用 **macOS 26 原生质感**（深浅色自适应、半透明材质、中文为主），以 **「菜单栏常驻快捷面板 + 按需展开主控制台窗口」** 为核心交互形态，平时隐藏 Dock 图标、极低后台开销、绝不唤醒 RTX 5060 `P0`。

### 1.1 表层直觉：经典 4 档场景模式 + 原厂托管

面向日常高频切换，菜单栏弹窗以清晰的 **2×2 场景卡片** 呈现，隐藏晦涩底层缩写，用「噪音 / 性能 / 续航」直观表达，切换时**原子化同步下发 CPU 功耗墙、温度墙、负压、双风扇曲线及屏幕刷新率**：

| 场景档位 | 适用场景 | CPU 功耗墙 (`STAPM/Slow/Fast`) | `Tctl` 墙 | 双风扇策略 | 刷新率联动 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| 🔋 **省电** (`eco`) | 拔电出门、文档阅读、极限续航 | `25W / 35W / 45W` | `72°C` | 极致静音（`1500–2200 RPM`） | 离电可选自动切 `60Hz` / `120Hz` |
| 💼 **办公** (`office`) | 深夜码字、会议、网页开发、几乎无声 | `40W / 50W / 60W` | `78°C` | 低噪曲线（`1800–2600 RPM`） | 保持 `240Hz` |
| ⚖️ **智能** (`smart`) | 默认全能主力，日常开发/多任务甜点 | `55W / 65W / 75W` | `82°C` | 均衡平滑（`1900–3500 RPM`） | 保持 `240Hz` |
| 🔥 **野兽** (`beast`) | 240W 电源大型编译、渲染、游戏满血 | `85W / 105W / 120W` | `92°C` | 积极强冷（`2400–5500 RPM`） | 保持 `240Hz` |
| 🛡 **原厂托管** (`auto`) | 立即释放内核租约交还 EC，排查对比 | 可选重置或保持默认 | 默认 | 立即调用 `releaseAuto` | 不干预 |

- **自定义档位**：支持在主窗口新建、复制、重命名与编辑自定义场景档位（自定义功耗墙、温度墙、CO 与双风扇曲线），并在菜单栏快速切换。
- **临时风扇覆写**：菜单栏底部快捷条提供 **「💨 一键强冷（5500 RPM 吹扫 60 秒后自动恢复）」** 与 **「临时手动定速」**（支持独立/同步双扇滑块、常用转速预设与定时恢复自动）。

### 1.2 菜单栏遥测与 `Stats` 协同

- 专职补齐现有 `Stats` 在黑苹果上的硬件盲区（EC 温度、双风扇 RPM、GPU P-State、RAPL 实时 CPU 封装功耗）。
- **默认紧凑样式**：`65° 52° · 2.5k`（升级 `ThinkBookSMU v1.1` 后可显示如 `65° 28W · 2.5k`）。
- **可自由勾选组合**：设置中可独立开关「模式图标」「CPU/GPU 温度」「CPU 实时功耗 (W)」「双扇/单扇 RPM」「GPU P-State 徽标 `[P8]`」。

---

## 2. 系统架构（纯 Swift 6.3 统一工程）

利用本机已安装的 Command Line Tools（Swift 6.3.3，无完整 Xcode 依赖），用单个 SwiftPM 仓库统一构建守护进程、App、CLI 与单元测试，彻底消除 Python 常驻内存与跨语言 JSON 漂移：

```mermaid
flowchart TB
    subgraph APP["用户态原生 App (ThinkBook Control.app — SwiftUI + Swift Charts)"]
        MB["菜单栏状态项 + 2×2 场景快捷 Popover"]
        WIN["主控制台窗口 (仪表盘 / 曲线工坊 / CPU与自动探测 / 自动化 / 诊断)"]
        SYS["系统联动层 (AC/电池监听 / CoreGraphics 刷新率 / 全局快捷键+HUD / 开机自启)"]
    end

    subgraph IPC["本地安全 IPC (/var/run/thinkbook-control.sock)"]
        SOCK["Unix Domain Socket + LOCAL_PEERCRED 管理员UID校验\nJSON-RPC 指令 + 1Hz 遥测流推送"]
    end

    subgraph DAEMON["统一特权守护进程 (thinkbook-controld — root LaunchDaemon, ~4 MB RSS)"]
        SM["统一状态机 (场景联动 / 手动定速+硬熔断 / 60s强冷 / 休眠唤醒恢复)"]
        FAN["风扇闭环引擎 (直连 IOKit ABI / 5s租约续约 / 滞回与防锁死降速)"]
        SMU["9955HX SMU 管理器 (调用 ryzenadj + 30s Trial Mode + BIOS接管开关)"]
        CO["自动负压甜点探测引擎 (单核脉冲 + 全核能效压测 + 崩机恢复状态机)"]
        TELEM["遥测聚合器 (EC/Fan + gpu-readonly + RAPL MSR 实时瓦数)"]
    end

    subgraph KERNEL["内核驱动与固件层 (SIP + AMFI 开启)"]
        K1["ThinkBookFan.kext v2.0.0\n(5s 看门狗 / 崩溃与休眠自动还权 EC)"]
        K2["ThinkBookSMU.kext v1.0 -> v1.1\n(SMU 白名单邮箱 + v1.1 只读 RAPL MSR)"]
        NV["NullMoth NVRM (RTX 5060 P-State & 温度)"]
    end

    MB <--> SOCK
    WIN <--> SOCK
    SYS --> SOCK
    SOCK <--> SM
    SM --> FAN --> K1
    SM --> SMU --> K2
    SM --> CO --> SMU
    TELEM --> K1
    TELEM --> K2
    TELEM --> NV
```

### 关键架构决策
1. **合并双 LaunchDaemon**：以单个 `local.thinkbook.controld` 取代原有的 `local.thinkbook.thermald`（Python）与 `local.thinkbook.cpu-tune`（每 30 秒刷一次的 shell 脚本），消除定时覆盖冲突。
2. **100% 向后兼容**：守护进程持续原子写入 `/tmp/thinkbook-thermald-status.json`，并提供升级版 `thinkbook-mode` CLI（走 Unix Socket 免重拉守护进程），保持现有命令习惯不断档。
3. **CoreGraphics 刷新率安全切换**：电池低刷功能采用 CoreGraphics `same_size` 同分辨率匹配逻辑，在用户态 App 执行 `kCGConfigureForSession`，严格锁定 `3840×2400` 物理像素与 `1920×1200` 逻辑缩放，仅切换刷新率（`240Hz` ↔ `60Hz`/`120Hz`）。

---

## 3. 核心进阶模块设计

### 3.1 自动负压甜点探测器（Auto-CO Sweet Spot Finder）

面向 Ryzen 9 9955HX 的零变砖渐进式负压探索向导，解决“手动试错怕黑屏循环重启、也不知道到底省了多少电/快了多少”的痛点：

```mermaid
stateDiagram-v2
    [*] --> Idle
    Idle --> Baseline: 启动探测 (快速 ~3m / 深度 ~10m)
    Baseline --> StepProbe: 记录 CO=0 基线 (吞吐/温度/RAPL功耗/风扇)
    StepProbe --> SingleCorePulse: 临时应用候选 CO (绝不写开机持久化)
    SingleCorePulse --> AllCoreEval: 单核高频瞬态切载通过
    AllCoreEval --> StepProbe: 通过 -> 写盘 last_passed_co，下探下一档
    AllCoreEval --> Recommend: 到达上限 (-25) 或收益拐点
    SingleCorePulse --> CrashReboot: 硅片触底黑屏重启 (SMU自动归零)
    AllCoreEval --> CrashReboot: 满载异常重启 (SMU自动归零)
    CrashReboot --> Recommend: 下次开机检测未完成探测 -> 标记失败红线，自动回退安全余量
    Recommend --> [*]: 展示对比曲线与推荐值 (用户确认后持久化)
```

- **双档时长**：
  - **快速模式（~3 分钟）**：步进 `-10 → -15 → -20 → -25`，每档 20s 单核脉冲 + 25s 全核算力/温控采样。
  - **深度模式（~10 分钟）**：步进 `-5 → -10 → -15 → -18 → -20 → -22 → -25`，每档 45s 多核轮询单核瞬态脉冲（类 CoreCycler 逻辑，专抓轻载高频切频虚稳）+ 40s 全核稳态压测。
- **安全余量与零循环重启**：
  - 探测全程只将当前状态写入 `/Library/Application Support/ThinkBookThermal/co-probe-state.json`，**绝不写入开机自启 CO 参数**；任何重启都会由硬件自动恢复 `CO=0`。
  - 若某档（如 `-22`）触发重启，下次开机软件弹窗提示「探测已自动定位体质红线：`-22` 不稳，上次稳定通过 `-20`」，并自动给出带安全余量的推荐长期甜点值（如 `-15` 或 `-17`）。
- **能效量化报告**：汇总每档 CO 的「单/多核吞吐得分、稳态 CPU 温度、平均风扇 RPM、以及 RAPL 实时封装功耗（W）与 Perf/Watt 能效比」，一目了然看到真正甜点。
- **与「路线 1（BIOS/UMAF）」无缝共存**：主界面提供 **「BIOS 负压接管模式」** 开关；打开后屏蔽自动探测与 `--set-coall` 下发，仅由软件负责功耗墙、温度墙、风扇曲线和刷新率，绝不重复叠加负压。

### 3.2 风扇曲线工坊与硬核安全护栏

- **交互式双曲线编辑器**：鼠标直接拖拽 CPU 曲线与 GPU 曲线的 `[温度°C, RPM]` 控制点，图上实时叠加当前温度垂直标线与目标转速点；支持调节滞回温差（`hysteresis_c`）、回落延时（`fall_delay_sec`）、升/降速斜率限制与共享热管最小转速差（`shared_heatsink_delta_rpm`）。
- **守护层强制热熔断（不依赖 UI 存活）**：
  - 手动定速压低转速时，若 `EC_CPU ≥ 92°C` 或 `EC_GPU ≥ 88°C`，守护进程立即强制覆盖并拉升转速，UI 高亮提示「高温安全介入」。
  - `EC_CPU ≥ 96°C` 或 `EC_GPU ≥ 94°C` 时直接绕过斜率限制强制拉满 `5500 RPM`。
  - 保留原有转速表失速锁死检测（tach mismatch fault latch）与 `ThinkBookFan.kext` 5 秒内核看门狗。
- **30 秒试运行保护（Trial Mode）**：手动把 CO 调向更激进值时，先临时生效并弹出 30 秒确认倒计时；超时未确认或中途死机重启则自动回退至上一个已验证稳定档。

### 3.3 智能自动化与系统联动

- **AC / 电池自动切档**：通过 IOKit Power Sources 可靠监听交流供电与电池切换（完全忽略黑苹果 `SMCBatteryManager` 伪报的 `60W` 占位值），可分别指定「插电默认档（如智能/野兽）」与「电池默认档（如省电/办公）」。
- **电池可选低刷省电**：开关默认关闭或仅在切入电池/省电模式时生效，支持离电自动切 `60Hz` 或 `120Hz`、插电秒切回 `240Hz`。
- **全局快捷键 + 轻量 HUD**：默认绑定可自定义的全局快捷键（如 `⌃⌥⌘1` 省电、`⌃⌥⌘2` 办公、`⌃⌥⌘3` 智能、`⌃⌥⌘4` 野兽、`⌃⌥⌘0` 强冷 60s），切换时屏幕中下方弹出类似 macOS 原生音量条的轻量半透明 HUD。
- **开机自启与休眠唤醒恢复**：App 支持 `SMAppService` / LaunchAgent 登录自启；合盖休眠时内核自动还权 EC，唤醒后守护进程重采 3 帧有效温度再平滑接管风扇并重新下发当前档位的 SMU 参数。

### 3.4 `ThinkBookSMU.kext v1.1.0` 实时 RAPL 功耗升级（Phase 5）

- 在现有 `ThinkBookSMU.cpp` 基础上新增**严格只读**的 `kTBSMUReadRapl` selector：
  - 内核态只读采样 AMD Zen 5 RAPL MSR：`0xC0010299`（`MSR_RAPL_PWR_UNIT`）与 `0xC001029B`（`MSR_PKG_ENERGY_STAT`）及单调时间戳 `clock_get_uptime`。
  - 保持所有 SMU 写操作仍严格限定在 `nmsmn_policy.h` 白名单 + `ryzenadj` 进程名校验；`kTBSMUReadRapl` 允许 root 权限下的 `thinkbook-controld` 只读调用，零扩大写攻击面。
  - 用户态守护进程对连续两次采样做 32-bit 溢出安全差分：$\text{Power (W)} = \frac{\Delta E \times 2^{-\text{ESU}}}{\Delta t}$，以 1Hz 平滑输出实时 CPU 封装功耗（W）。
  - 在 v1.0.0 旧驱动上自动优雅降级为 `nil`（显示生效功耗墙），升级 v1.1.0 并重启授权一次后全界面自动点亮实时功耗与功耗趋势曲线。

---

## 4. 工程目录结构与分阶段实施计划

```text
ThinkBookControl/
├── Package.swift                      # SwiftPM 统一工程 (macOS 15/26, x86_64)
├── Sources/
│   ├── CThinkBookABI/                 # 纳入 thinkbook_fan_abi.h 与 thinkbook_smu_abi.h
│   ├── ThinkBookShared/               # 共享模型、预设配置、IPC JSON-RPC 协议、温控状态机
│   ├── thinkbook-controld/            # root 统一守护进程 (IOKit / ryzenadj / Socket / Auto-CO / RAPL)
│   ├── thinkbook-cli/                 # 兼容 thinkbook-mode 的轻量 CLI
│   └── ThinkBookControlApp/           # 原生 SwiftUI App (菜单栏 / 主窗口 / 图表 / 曲线编辑 / 自动化)
├── Tests/
│   └── ThinkBookSharedTests/          # 完整移植 7 项温控状态机自测 + 手动熔断/Auto-CO/RAPL 差分测试
├── kext/
│   └── ThinkBookSMU/                  # ThinkBookSMU.kext v1.1.0 源码、Makefile 与回滚备份脚本
└── scripts/
    ├── build-app.sh                   # SwiftPM 编译 + 打包 /Applications/ThinkBook Control.app
    ├── install-daemon.sh              # 一键切换至统一守护进程（保留旧配置备份）
    └── rollback.sh                    # 一键回滚至原双 LaunchDaemon 方案
```

### 分阶段实施里程碑（每阶段均可独立编译、测试与验收）

- **Phase 1 — 工程初始化、共享内核状态机与统一守护进程 (`thinkbook-controld`)**
  - 建立独立 SwiftPM 仓库，完成 `CThinkBookABI`、`ThinkBookShared`（完整移植并通过全部 7 项原有温控自测 + 新增手动高温熔断/60s强冷/模式联动单测）、`thinkbook-controld`（IOKit 闭环 + `ryzenadj` SMU 控制 + Unix Socket JSON-RPC + 1Hz 遥测推送 + 兼容状态文件）与 `thinkbook-cli`。
  - *全程零改动 Kext、零重启。*
- **Phase 2 — 原生 SwiftUI 菜单栏 + 经典 4 档场景面板 + 实时仪表盘 (MVP 可用版)**
  - 完成 `ThinkBook Control.app` 打包脚本、菜单栏自定义状态指示器、2×2 场景快捷弹窗（省电/办公/智能/野兽 + 原厂托管 + 60s 强冷 + 手动定速）、主窗口实时仪表盘与驱动健康/应急安全中心。
- **Phase 3 — 曲线工坊、CPU 调压与自动负压甜点探测器**
  - 完成 Swift Charts 5m/30m 多维历史趋势图、鼠标可拖拽双风扇曲线编辑器、自定义档位管理、CPU SMU 滑块 + 30s Trial Mode + BIOS 负压接管开关、以及完整向导式「自动负压甜点探测器」（单核脉冲 + 全核评估 + 崩溃重启恢复状态机）。
- **Phase 4 — 智能自动化与体验打磨**
  - 完成 AC/电池自动切档、电池可选低刷（CoreGraphics 同分辨率切换）、全局快捷键 + 轻量 HUD、开机自启与一键安装/回滚脚本。
- **Phase 5 — `ThinkBookSMU.kext v1.1.0` RAPL 实时封装功耗点亮**
  - 扩展 `ThinkBookSMU` 增加只读 RAPL MSR 采样接口，编译签名并协助完成单次驱动替换与重启验证；全界面自动点亮实时 CPU 封装功耗（W）与自动探测能效比报告。
