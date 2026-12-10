# ThinkBook Control

Native macOS thermal & CPU/GPU coordination control for the Lenovo ThinkBook 16p Gen 6 (Ryzen 9 9955HX + RTX 5060) Hackintosh — AppKit menu-bar app, Rust root daemon and CLI, and an SMU kernel extension.

Lenovo ThinkBook 16p Gen 6（Ryzen 9 9955HX + RTX 5060）黑苹果原生温控与 CPU/GPU 协同调控工具：包含 AppKit 菜单栏 App、Rust root 守护进程与 CLI，以及 SMU 内核扩展。

> **Experimental / 实验性质** — This software drives fans, power limits, and Curve Optimizer offsets through firmware interfaces specific to one machine model. Read the [Safety](#safety--隐私安全与隐私) notes before installing. / 本软件通过该机型专属固件接口驱动风扇、功耗墙与 Curve Optimizer 偏移，安装前请先阅读[安全说明](#safety--隐私安全与隐私)。

---

## English

### December 10, 2026 update

- The console and menu bar now use AppKit. History recording continues in the background after removal of the History page. Quitting the app flushes pending telemetry to SQLite.
- Release builds now ship the Rust daemon and CLI. They retain the Unix socket protocol and legacy status format. Switching to factory fan control preserves an administrator’s lease revocation.
- CPU tuning adds per-CCD Curve Optimizer trials and per-profile Fmax limits. Fmax diagnostics distinguish a successful readback from a verified change to the firmware limit.
- The installer can update the UI and backend separately. Release manifests verify artifact hashes, and the rollback script can restore the previous installation.

### Overview

ThinkBook Control replaces the legacy pair of thermal/CPU-tune daemons with a single root daemon (`thinkbook-controld`) that runs a 1 Hz control loop, an optional AppKit menu-bar app (`ThinkBook Control.app`), and a compatible CLI (`thinkbook-cli`). The daemon talks to the already-loaded `ThinkBookFan.kext` over IOKit (5-second lease/watchdog), to the SMU through trusted helpers, and to the GPU through the NullMoth NVRM RUSD shared-memory interface. CPU package power comes from a strictly read-only RAPL reader in `ThinkBookSMU.kext` v1.1.0.

```
ThinkBook Control.app ─┐
thinkbook-cli ─────────┼─ Unix socket /var/run/thinkbook-control.sock (JSON-RPC 2.0, root peer only)
                       ▼
            thinkbook-controld (root, 1 Hz tick)
              ├─ ThinkBookFan.kext   IOKit fan lease + EC sensors
              ├─ ThinkBookSMU.kext   SMU limits (via ryzenadj helper) + RAPL power
              └─ NVRM RUSD           GPU temp / power / P-State / per-process util
```

### Features

- **Scenario profiles** — `eco` / `office` / `smart` / `beast` presets that atomically apply CPU power limits (STAPM/Slow/Fast), temperature limits, fan curves, and display refresh rate; `auto` releases control back to the factory EC. Custom profiles are supported.
- **Fan control** — dual draggable fan curves with hysteresis, fall delay, ramp limits, manual override with timed restore, 60 s turbo blast, and a daemon-side thermal fuse (force full speed at critical temperatures) independent of the UI.
- **CPU tuning** — SMU power and temperature limits, all-core or per-CCD Curve Optimizer with a 30-second trial, and an optional per-profile Fmax cap with firmware readback and restoration. Auto-CO checks throughput regressions and protects against persisting unconfirmed offsets.
- **CPU+GPU cooperation** — combined power budget management with feedforward fan control and dynamic STAPM shifting under load.
- **Live telemetry (1 Hz)** — EC temperatures and fan RPMs, RAPL CPU package power, GPU temperature/power/P-State/utilization/clocks/VRAM, per-core CPU load, memory/disk/network, battery details, live FPS, and per-process GPU usage.
- **Local history** — SQLite (WAL) history in the app with 7/14/30-day retention and automatic top-5 process snapshots on thermal/throttle events.
- **Automation** — AC/battery automatic profile switching, optional battery refresh-rate reduction (same-resolution switching only — 3840×2400 HiDPI is never dropped), global hotkeys with HUD, and login-item startup.
- **Menu bar** — a single unified status item with a modular, customizable readout and a compact control/resources popover.

### Requirements

- Lenovo ThinkBook 16p Gen 6 with Ryzen 9 9955HX and RTX 5060 (the firmware/EC interfaces used here are specific to this model).
- macOS 15 or later (developed and tested on macOS 26, x86_64) and Command Line Tools Swift 6.3 — a full Xcode install is not required.
- Rust and Cargo are required for the daemon and CLI. The first build downloads the dependencies pinned in `rust/Cargo.lock`.
- SIP and AMFI remain enabled.
- External prerequisites **not** included in this repo: `ThinkBookFan.kext` v2 loaded, a NullMoth NVRM driver for the RTX 5060, and — for SMU power-limit control — a root-owned `ryzenadj` helper in `/Library/Application Support/ThinkBookThermal/`.

### Build & install

```bash
git clone https://github.com/Haakka/ThinkBookControl.git
cd ThinkBookControl

./scripts/test.sh            # unit tests
./scripts/build-app.sh       # release build + assemble "build/ThinkBook Control.app" (run as your normal user)

make -C kext/ThinkBookSMU    # build ThinkBookSMU.kext v1.1.0
sudo kext/ThinkBookSMU/stage-smu.sh   # stage it (backs up v1.0.0); reboot / approve in System Settings if prompted

sudo ./scripts/install-daemon.sh      # installs daemon + CLI + app, backs up legacy daemons
sudo ./scripts/rollback.sh            # restore the legacy daemons (--restore-smu also restores SMU v1.0.0)
```

`install-daemon.sh` requires the prebuilt artifacts from `build-app.sh`. The daemon can also run locally without installing: `thinkbook-controld --observe` (read-only) or `--once` / `--status-only`.

Build the RyzenAdj helper with `./scripts/build-ryzenadj.sh` and install it with `sudo ./scripts/install-daemon.sh --with-ryzenadj` to enable per-CCD tuning and Fmax on the 9955HX. The helper build pins RyzenAdj v0.19.0 and uses the existing ThinkBookSMU interface.

### CLI

```bash
thinkbook-cli status [--live]   # live status, or cached legacy status file
thinkbook-cli json              # full telemetry snapshot as JSON
thinkbook-cli eco|office|smart|beast|auto
thinkbook-cli blast [sec]       # 60 s turbo blast by default
thinkbook-cli manual <rpm1> <rpm2> [sec]
thinkbook-cli coop status|on|off|balanced|gpu|cpu|skin
thinkbook-cli co-probe quick|deep|status|apply|apply-all|cancel
thinkbook-cli co-all <offset> | co-ccd <ccd0> <ccd1>
thinkbook-cli co-trial status|confirm|cancel
thinkbook-cli cpu-tuning-readback
thinkbook-cli fmax status|apply-preset|off|<MHz> | fmax test <MHz>
thinkbook-cli clear-fault
```

The Fmax presets are 4750 MHz for `eco`, 5000 MHz for `office`, 5250 MHz for `smart`, and firmware control for `beast`. Apply a recommendation from CPU Tuning or with `thinkbook-cli fmax apply-preset`.

### Safety & privacy

- Fan leases auto-revert to the factory EC if the daemon stops renewing them; the thermal fuse, fan-fault latch, trial mode, and Auto-CO crash recovery are designed so failures fall back to safe states. Even so, this software changes real hardware limits — use it at your own risk, and keep the EC/firmware combinations it was tested on in mind.
- Telemetry stays on the local Unix socket; history is stored only in a local SQLite database. If you enable the public-IP lookup in Settings, the app queries public geo-IP services (ipinfo.io / api.ip.sb) from your network.
- Not affiliated with Lenovo. ThinkBook is a trademark of Lenovo.

### Project layout & development

| Target | Role |
| --- | --- |
| `CThinkBookABI` | Fan/SMU IOKit ABI headers shared by userspace and the kext |
| `CNvrmTelemetry` | C parser for NVRM RUSD shared memory (RM610/RM620) |
| `ThinkBookShared` | Models, profiles, thermal/cooperative controllers, IPC protocol |
| `ThinkBookAppCore` | App-side collectors and SQLite history (never linked into the daemon) |
| `thinkbook-controld` | Root daemon: 1 Hz loop, socket server, SMU/fan/GPU control |
| `thinkbook-cli` | Thin CLI client for the daemon socket |
| `ThinkBookControlApp` | AppKit menu-bar app and main console |
| `kext/ThinkBookSMU` | SMU kext: whitelisted limits + read-only RAPL MSR reads |

Run the full checks with `./scripts/verify-all.sh`. To also validate a Swift v2 rollback baseline, set `SWIFT_V2_BASELINE_DIR` to the directory containing its manifest and app bundle.

Run a single test suite with `./scripts/test.sh --filter ThermalControllerTests`. See `AGENTS.md` for contributor notes, and `docs/DESIGN_SPEC.md` / `docs/V2_BLUEPRINT.md` for design documents.

---

## 中文

### 2026 年 12 月 10 日更新

- 控制台和菜单栏已迁移到 AppKit。历史页已移除，App 在后台继续记录遥测和异常事件，退出时将待写采样保存到本地 SQLite。
- 发布包改用 Rust 守护进程和 CLI，兼容原有 Unix Socket 协议和旧版状态文件。切换到原厂风扇模式时会保留管理员撤销租约的状态。
- CPU 调校支持按 CCD 试用 Curve Optimizer 偏移量，并可为各档位设置 Fmax 上限。诊断界面会区分成功读回与实际写入验证。
- 安装脚本支持单独更新界面或后端，通过发布清单校验文件哈希，并支持从备份回滚到上一套安装。

### 概述

ThinkBook Control 用单个 root 守护进程（`thinkbook-controld`，1 Hz 控制循环）取代旧版热控/CPU 调校双守护进程，配套 AppKit 菜单栏 App（`ThinkBook Control.app`）与兼容 CLI（`thinkbook-cli`）。守护进程通过 IOKit 与已加载的 `ThinkBookFan.kext` 通信（5 秒租约看门狗），通过受信 helper 调用 SMU，并通过 NullMoth NVRM RUSD 共享内存读取 GPU 遥测；CPU 封装功耗来自 `ThinkBookSMU.kext` v1.1.0 的严格只读 RAPL 读取器。

### 功能

- **场景档位** —— `eco` / `office` / `smart` / `beast` 预设原子化联动 CPU 功耗墙（STAPM/Slow/Fast）、温度墙、双风扇曲线与屏幕刷新率；`auto` 将控制权交还原厂 EC；支持自定义档位。
- **风扇控制** —— 可拖拽双曲线（滞回、回落延时、升降速斜率）、手动定速定时恢复、60 秒一键强冷，以及独立于 UI 的守护层热熔断（临界温度强制满转）。
- **CPU 调校** —— SMU 功耗墙与温度墙、全核或分 CCD Curve Optimizer、30 秒试运行，以及支持固件读回和恢复的档位 Fmax 上限。Auto-CO 会复测吞吐回退，候选偏移需确认后才写入档位。
- **CPU+GPU 协同** —— 总功耗预算管理、前馈风扇补偿与负载下动态 STAPM 让渡。
- **实时遥测（1 Hz）** —— EC 温度/双扇转速、RAPL CPU 封装功耗、GPU 温度/功耗/P-State/占用/频率/显存、每核 CPU 占用、内存/磁盘/网络、电池详情、实时 FPS 与进程级 GPU 占用。
- **本地历史** —— App 内 SQLite（WAL）历史，保留 7/14/30 天，热控/限频事件自动抓拍 Top 5 进程现场。
- **自动化** —— AC/电池自动切档、电池可选降刷（仅同分辨率切换，绝不降低 3840×2400 HiDPI）、全局快捷键 + HUD、开机自启。
- **菜单栏** —— 单一统一状态项，模块可自由组合，紧凑双页弹窗（调控 / 资源）。

### 环境要求

- 联想 ThinkBook 16p Gen 6（Ryzen 9 9955HX + RTX 5060）；所用固件/EC 接口为该机型专属。
- 守护进程和 CLI 需要 Rust 和 Cargo。首次构建会下载 `rust/Cargo.lock` 锁定的依赖。
- macOS 15 或更高（开发测试环境为 macOS 26 x86_64），Command Line Tools Swift 6.3（无需完整 Xcode）。
- 全程保持 SIP + AMFI 开启。
- 仓库不包含的外部依赖：已加载的 `ThinkBookFan.kext` v2、RTX 5060 的 NullMoth NVRM 驱动，以及 SMU 控制所需的、位于 `/Library/Application Support/ThinkBookThermal/` 的 root 属主 `ryzenadj` helper。

### 构建与安装

```bash
git clone https://github.com/Haakka/ThinkBookControl.git
cd ThinkBookControl

./scripts/test.sh            # 单元测试
./scripts/build-app.sh       # release 构建 + 组装 "build/ThinkBook Control.app"（以普通用户运行）

make -C kext/ThinkBookSMU    # 构建 ThinkBookSMU.kext v1.1.0
sudo kext/ThinkBookSMU/stage-smu.sh   # 暂存安装（自动备份 v1.0.0）；如系统提示请重启并在系统设置中批准

sudo ./scripts/install-daemon.sh      # 安装守护进程 + CLI + App（自动备份旧守护进程）
sudo ./scripts/rollback.sh            # 回滚至旧守护进程（--restore-smu 同时恢复 SMU v1.0.0）
```

`install-daemon.sh` 依赖 `build-app.sh` 预先构建的产物。守护进程也可不经安装直接运行：`thinkbook-controld --observe`（只读）或 `--once` / `--status-only`。

9955HX 的分 CCD 和 Fmax 功能使用扩展版 RyzenAdj。运行 `./scripts/build-ryzenadj.sh` 构建，再用 `sudo ./scripts/install-daemon.sh --with-ryzenadj` 安装。构建采用固定版本 v0.19.0 和现有 ThinkBookSMU 接口。

### CLI

```bash
thinkbook-cli status [--live]   # 实时状态，或缓存的旧版状态文件
thinkbook-cli json              # 全量遥测快照 JSON
thinkbook-cli eco|office|smart|beast|auto
thinkbook-cli blast [sec]       # 默认强冷 60 秒
thinkbook-cli manual <rpm1> <rpm2> [sec]
thinkbook-cli coop status|on|off|balanced|gpu|cpu|skin
thinkbook-cli co-probe quick|deep|status|apply|apply-all|cancel
thinkbook-cli co-all <offset> | co-ccd <ccd0> <ccd1>
thinkbook-cli co-trial status|confirm|cancel
thinkbook-cli cpu-tuning-readback
thinkbook-cli fmax status|apply-preset|off|<MHz> | fmax test <MHz>
thinkbook-cli clear-fault
```

Fmax 建议值为省电 4750 MHz、办公 5000 MHz、智能 5250 MHz，野兽档跟随固件。在「CPU 调校」页采用建议，或运行 `thinkbook-cli fmax apply-preset` 应用到当前档位。

### 安全与隐私

- 风扇租约在守护进程停止续约时自动交还 EC；热熔断、故障锁死、试运行模式与 Auto-CO 崩溃恢复均设计为向安全状态回退。尽管如此，本软件会真实改变硬件限制，请自行承担风险，并注意所用 EC/固件组合应与测试环境一致。
- 遥测仅走本地 Unix Socket，历史仅存本地 SQLite 数据库。若在设置中启用公网 IP 查询，App 会从你的网络请求公共地理 IP 服务（ipinfo.io / api.ip.sb）。
- 本项目与联想无隶属关系。ThinkBook 为联想商标。

### 工程结构与开发

| 目标 | 职责 |
| --- | --- |
| `CThinkBookABI` | 用户态与内核扩展共享的风扇/SMU IOKit ABI 头文件 |
| `CNvrmTelemetry` | NVRM RUSD 共享内存 C 解析器（RM610/RM620） |
| `ThinkBookShared` | 数据模型、档位、温控/协同控制器、IPC 协议 |
| `ThinkBookAppCore` | App 侧采集器与 SQLite 历史（绝不链接进守护进程） |
| `thinkbook-controld` | root 守护进程：1 Hz 循环、Socket 服务、SMU/风扇/GPU 控制 |
| `thinkbook-cli` | 守护进程 Socket 的轻量 CLI 客户端 |
| `ThinkBookControlApp` | AppKit 菜单栏 App 与主控制台 |
| `kext/ThinkBookSMU` | SMU 扩展：白名单功耗墙写入 + 只读 RAPL MSR 读取 |

运行单个测试套件：`./scripts/test.sh --filter ThermalControllerTests`。贡献者说明见 `AGENTS.md`，设计文档见 `docs/DESIGN_SPEC.md` 与 `docs/V2_BLUEPRINT.md`。

## License / 许可证

MIT — see [LICENSE](LICENSE). / 见 [LICENSE](LICENSE)。
