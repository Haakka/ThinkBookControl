# ThinkBook Control

Native macOS thermal & CPU/GPU coordination control for the **Lenovo ThinkBook 16p Gen 6 (Ryzen 9 9955HX + RTX 5060)** Hackintosh — built with a pure AppKit menu-bar app, a Rust root daemon & CLI, and an SMU kernel extension.

适用于 **Lenovo ThinkBook 16p Gen 6（Ryzen 9 9955HX + RTX 5060）** 黑苹果的原生温控与 CPU/GPU 协同调控工具：包含纯 AppKit 菜单栏应用、Rust root 守护进程与 CLI，以及 SMU 内核扩展。

[English](#english) · [中文](#中文)

> **Experimental / 实验性质** — This software writes real fan targets, power limits, Curve Optimizer offsets, and boost-clock caps through firmware interfaces specific to this model. Read [Safety & privacy](#safety--privacy) before installing.
>
> 本软件通过该机型专属固件接口调节风扇转速、功耗墙、Curve Optimizer 偏移与加速频率上限，安装前请先阅读[安全与隐私](#安全与隐私)。

---

## English

### Release History

#### v2.1.0 (2026-12-10) — Pure AppKit UI, Rust Backend & 9955HX Advanced Tuning

A major architecture and tuning overhaul focused on lower resource overhead, safer upgrades, and deeper Ryzen 9 9955HX control:

- **Pure AppKit Console & Menu Bar (Zero SwiftUI / Charts / Metal)**
  - Rebuilt the main console and menu bar in pure AppKit + CoreGraphics/CoreText, removing SwiftUI, Swift Charts, and Metal dependencies to eliminate `default.metallib` memory bloat and avoid unintended RTX 5060 wakeups.
  - Streamlined the console to 7 core tabs (Dashboard, Performance, Processes, Fan Studio, CPU & Cooperation, Diagnostics, Settings), keeping only the active page alive in memory.
  - Removed the standalone History tab while preserving background SQLite telemetry and thermal-event Top-5 process snapshots (flushing pending records cleanly on quit).
- **Rust Root Daemon & CLI (`thinkbook-controld` / `thinkbook-cli`)**
  - Release builds now ship the Rust daemon and CLI (`rust/`), maintaining 100% compatibility with the Unix socket JSON-RPC 2.0 protocol and `/tmp/thinkbook-thermald-status.json` fallback file, validated against shared golden protocol & replay fixtures (`protocol/`).
  - Hardened factory EC (`auto`) fan handoff so lease release and revocation states stay consistent.
- **Advanced Ryzen 9 9955HX CPU Tuning**
  - **Per-CCD Curve Optimizer (`CCD0` / `CCD1`)**: Tune each 8-core CCD independently to match asymmetric silicon quality, with 16-core readback, 30-second trial auto-rollback, and safe fallback to all-core CO if firmware rejects per-core writes.
  - **Per-Profile Fmax Boost Cap**: Cap maximum boost frequency via SMU (`build-ryzenadj.sh`, pinned to RyzenAdj v0.19.0) with firmware readback verification and clean restoration to stock (`5450 MHz`). Includes validated presets (`eco` 4750 MHz / `office` 5000 MHz / `smart` 5250 MHz / `beast` stock) to prevent low-power clock stretching and trim inefficient 5.4 GHz voltage/heat spikes.
  - **Upgraded Auto-Tuning Wizard (`co-probe quick` / `deep`)**: Detects throughput regressions (clock stretching), profiles dual-CCD CO and 4-profile Fmax sweeps, and supports one-click apply to the current profile or all four profiles.
  - **Isolated SMU Capability Diagnostics**: Separates readback health from verified write capability so unsupported advanced SMU commands never block base power/thermal limits or fan control.
- **Modular Deployment, Manifest Checks & Safe Rollback**
  - `build-app.sh` produces a unified release bundle with `build/release-manifest.json` (SHA-256 + Mach-O UUID verification).
  - `install-daemon.sh` verifies manifest hashes and supports split updates (`--ui-only`, `--backend-only`, `--with-ryzenadj`).
  - Added `scripts/rollback-swift-v2.sh` to restore the previous Swift v2 install independently, and `./scripts/verify-all.sh` for full end-to-end verification (tests, Clippy, AppKit linkage audit, manifest check, and live CLI interop).

#### v2.0.0 (2026-12-09) — Initial Public Release

The initial public release establishing the unified control stack for the ThinkBook 16p Gen 6:

- **Unified Control Architecture**: Replaced legacy separate thermal and CPU-tuning daemons with a single 1 Hz root daemon (`thinkbook-controld`), menu-bar app (`ThinkBook Control.app`), and CLI (`thinkbook-cli`) over a root-verified Unix socket.
- **Scenario Profiles & Fan Control**: Atomic `eco` / `office` / `smart` / `beast` / `auto` and custom presets coordinating STAPM/Slow/Fast power limits, Tctl caps, dual draggable fan curves (hysteresis, fall delay, ramp limits, manual override, 60 s turbo blast), and same-resolution refresh-rate switching (preserving 3840×2400 HiDPI), protected by a 5-second fan lease watchdog and daemon-side thermal fuse.
- **CPU+GPU Cooperation & Telemetry**: Included `ThinkBookSMU.kext` v1.1.0 (strictly read-only RAPL package power), `CNvrmTelemetry` (NullMoth NVRM RUSD shared-memory GPU telemetry), combined power-budget management with feedforward fan boost and dynamic STAPM shifting, plus all-core Curve Optimizer with 30-second trial and crash-recovery rollback.
- **Live Monitoring & Local History**: Real-time 1 Hz hardware telemetry, per-core CPU & per-process GPU usage, live FPS monitoring, and local SQLite (WAL) retention with automatic Top-5 process capture on thermal/throttle events.

---

### Overview

ThinkBook Control coordinates fans, CPU power/frequency limits, and CPU+GPU power budgets through a single 1 Hz root daemon (`thinkbook-controld`), paired with an optional pure AppKit menu-bar app (`ThinkBook Control.app`) and CLI (`thinkbook-cli`).

```
ThinkBook Control.app (AppKit) ─┐
thinkbook-cli (Rust) ───────────┼─ Unix socket /var/run/thinkbook-control.sock (JSON-RPC 2.0)
                                ▼
                   thinkbook-controld (Rust, root, 1 Hz)
                     ├─ ThinkBookFan.kext   IOKit fan lease (5 s watchdog) + EC sensors
                     ├─ ThinkBookSMU.kext   SMU limits (via ryzenadj helper) + read-only RAPL
                     └─ NVRM RUSD           GPU temp / power / P-State / per-process util
```

### Features

- **Scenario profiles** — `eco` / `office` / `smart` / `beast` and custom presets atomically apply CPU power walls (STAPM/Slow/Fast), temperature limits, Fmax caps, dual fan curves, and display refresh rates; `auto` hands fan control back to the factory EC.
- **Fan studio & safety fuse** — Dual draggable fan curves with hysteresis, fall delay, ramp-rate limits, timed manual override, 60 s turbo blast, and an independent daemon-side thermal fuse that forces full speed at critical temperatures.
- **9955HX CPU tuning** — SMU power/temperature limits, all-core or per-CCD (`CCD0` / `CCD1`) Curve Optimizer with 30-second trial confirmation, BIOS CO takeover switch, per-profile Fmax boost cap with readback verification, and an Auto-Tuning wizard with clock-stretching detection.
- **CPU+GPU cooperation** — Combined power budget control with feedforward fan compensation and dynamic STAPM shifting under sustained GPU load.
- **Live telemetry (1 Hz)** — EC temps and dual fan RPMs, RAPL CPU package power, GPU temp/power/P-State/utilization/clocks/VRAM, per-core CPU load, memory/disk/network, battery details, live FPS, and per-process GPU usage.
- **Background local history** — App-side SQLite (WAL) recording with 7/14/30-day retention and automatic Top-5 process snapshots on thermal/throttle events.
- **Automation & menu bar** — AC/battery profile switching, optional battery refresh-rate drop (strictly same-resolution — 3840×2400 HiDPI is never degraded), global hotkeys with native HUD, login-item startup, and a modular single status-bar readout with a compact Control/Resources popover.

### Requirements

- **Hardware**: Lenovo ThinkBook 16p Gen 6 (Ryzen 9 9955HX + RTX 5060) — EC/SMU interfaces are model-specific.
- **macOS & Toolchains**: macOS 15 or later (developed and tested on macOS 26, `x86_64`), Command Line Tools Swift 6.3 (full Xcode not required), and Rust + Cargo (first build downloads dependencies pinned in `rust/Cargo.lock`).
- **System Security**: SIP and AMFI stay enabled.
- **External prerequisites** (not bundled in this repo): loaded `ThinkBookFan.kext` v2, NullMoth NVRM driver for the RTX 5060, and a root-owned `ryzenadj` helper in `/Library/Application Support/ThinkBookThermal/` (can be built locally with `./scripts/build-ryzenadj.sh`).

### Build, Install & Rollback

```bash
git clone https://github.com/Haakka/ThinkBookControl.git
cd ThinkBookControl

# 1. Build pure AppKit app + Rust daemon/CLI + release manifest (as regular user)
./scripts/build-app.sh

# Optional: build extended RyzenAdj v0.19.0 helper for per-CCD CO & Fmax on 9955HX
./scripts/build-ryzenadj.sh

# 2. Build & stage ThinkBookSMU.kext v1.1.0 (backs up v1.0.0; approve/reboot if prompted)
make -C kext/ThinkBookSMU
sudo kext/ThinkBookSMU/stage-smu.sh

# 3. Install (daemon + CLI + app; add --with-ryzenadj to install the helper too)
sudo ./scripts/install-daemon.sh [--with-ryzenadj]
```

Split updates and rollbacks:

```bash
# Update only the AppKit app or only the Rust backend
sudo ./scripts/install-daemon.sh --ui-only
sudo ./scripts/install-daemon.sh --backend-only [--with-ryzenadj]

# Roll back to the previous Swift v2 install (--ui-only / --backend-only supported)
sudo ./scripts/rollback-swift-v2.sh

# Roll back to the legacy thermald/cpu-tune daemons (--restore-smu also restores SMU v1.0.0)
sudo ./scripts/rollback.sh [--restore-smu]
```

`install-daemon.sh` verifies `build/release-manifest.json` generated by `build-app.sh`. You can also run the daemon locally without installing: `thinkbook-controld --observe` (read-only), `--once`, or `--status-only`.

### CLI

```bash
# Telemetry & status
thinkbook-cli status [--live]                         # live socket status, or cached fallback
thinkbook-cli json                                    # full telemetry snapshot as JSON

# Profiles & fan override
thinkbook-cli eco|office|smart|beast|auto
thinkbook-cli blast [sec]                             # 60 s turbo blast by default
thinkbook-cli manual <rpm1> <rpm2> [sec]
thinkbook-cli coop status|on|off|balanced|gpu|cpu|skin
thinkbook-cli clear-fault

# 9955HX CPU tuning (CO, Fmax & Auto-Tuning)
thinkbook-cli co-all <offset> | co-ccd <ccd0> <ccd1>
thinkbook-cli co-trial status|confirm|cancel
thinkbook-cli fmax status|apply-preset|off|<MHz> | fmax test <MHz>
thinkbook-cli co-probe quick|deep|status|apply|apply-all|cancel
thinkbook-cli cpu-tuning-readback
```

Built-in Fmax presets: `4750 MHz` (`eco`), `5000 MHz` (`office`), `5250 MHz` (`smart`), and firmware default (`beast`). Apply them from **CPU & Cooperation** or via `thinkbook-cli fmax apply-preset`.

### Safety & privacy

- **Fail-safe hardware boundaries**: Fan leases automatically revert to the factory EC if the daemon stops renewing them; the thermal fuse, fan-fault latch, 30-second CO trial mode, Fmax restoration log, and Auto-CO crash recovery all fall back to safe defaults on failure. Still, this software modifies live hardware limits — use at your own risk and match the tested EC/firmware setup.
- **Local-first privacy**: All telemetry stays on the local Unix socket and history is stored exclusively in a local SQLite database. The only outbound network request occurs if you explicitly enable public-IP lookup in Settings (`ipinfo.io` / `api.ip.sb`).
- Not affiliated with Lenovo. ThinkBook is a trademark of Lenovo.

### Project layout & development

| Component | Role |
| --- | --- |
| `rust/crates/thinkbook-controld` | Production Rust root daemon: 1 Hz control loop, socket server, fan/SMU/GPU control |
| `rust/crates/thinkbook-cli` | Production Rust CLI client with legacy status fallback |
| `rust/crates/tb-core` / `tb-protocol` / `tb-sys` | Shared Rust thermal/coop/Auto-CO logic, JSON-RPC wire types, IOKit/RUSD bindings |
| `Sources/ThinkBookControlApp` | Pure AppKit menu-bar app, HUD, and 7-tab main console |
| `Sources/ThinkBookAppCore` | App-side system collectors and SQLite history recorder |
| `Sources/ThinkBookShared` | Swift models, IPC protocol, and reference controllers |
| `Sources/CThinkBookABI` & `CNvrmTelemetry` | Shared C IOKit ABI headers and NullMoth NVRM RUSD parser |
| `Sources/thinkbook-controld` & `thinkbook-cli` | Swift reference daemon/CLI kept for protocol parity & test fixtures |
| `helpers/ryzenadj` | macOS SMU transport & diagnostic extensions for RyzenAdj v0.19.0 |
| `protocol/` | Cross-language golden IPC cases and deterministic controller replay fixtures |
| `kext/ThinkBookSMU` | SMU kernel extension: whitelisted limit writes + read-only RAPL MSR reads |

Run full verification (shell lint, Swift tests, Rust tests & Clippy, pure AppKit Mach-O audit, manifest check, and live CLI interop):

```bash
./scripts/verify-all.sh
```

Run Swift unit tests or a single suite with `./scripts/test.sh` (e.g., `./scripts/test.sh --filter ThermalControllerTests`). See `AGENTS.md` for contributor notes, and `docs/` (`DESIGN_SPEC.md`, `V2_BLUEPRINT.md`, `CPU_TUNING_RESEARCH_REPORT.md`, `REFACTOR_FEASIBILITY.md`) for architecture and tuning research.

---

## 中文

### 版本更新说明

#### v2.1.0（2026-12-10）— 纯 AppKit 控制台、Rust 后端与 9955HX 进阶调优

围绕**更低资源占用、更深度 CPU 调优、更安全平滑的升级与回滚**完成的一次核心架构升级：

- **纯 AppKit 重写界面，告别高内存与误唤醒独显**
  - 主控制台与菜单栏全部改用原生 AppKit + CoreGraphics/CoreText 绘制，彻底移除 SwiftUI、Swift Charts 与 Metal 依赖，规避 `default.metallib` 带来的数百 MB 内存开销及潜在 RTX 5060 唤醒。
  - 主控制台精简为 7 个核心页面（总览 / 性能 / 进程 / 风扇工坊 / CPU 与协同 / 驱动诊断 / 设置），同一时间仅保活当前页面以压低常驻内存。
  - 移除独立「历史」页面，但后台 SQLite 遥测记录与热控异常 Top-5 进程抓拍继续工作，退出应用时自动刷盘落库。
- **守护进程与 CLI 全面切换至 Rust**
  - 发布包中的 `thinkbook-controld` 与 `thinkbook-cli` 改由 `rust/` 工作区构建，100% 兼容原有 Unix Socket（JSON-RPC 2.0）协议与 `/tmp/thinkbook-thermald-status.json` 状态文件，并通过跨语言黄金协议用例与回放测试（`protocol/`）保障行为一致。
  - 完善切回原厂 EC 风扇模式（`auto`）时的租约撤销与状态保持逻辑，避免模式切换状态错乱。
- **针对 Ryzen 9 9955HX 的分 CCD 降压、Fmax 封顶与自动调优升级**
  - **分 CCD 独立 Curve Optimizer（`CCD0` / `CCD1`）**：针对双 CCD 硅片体质差异支持分别调校与 16 核逐核读回；继续提供 30 秒试运行确认与超时/重启自动回滚；若固件拒绝逐核命令，自动安全回退到全核 CO，不影响基础功耗墙与温控。
  - **按档位设置 Fmax 频率上限**：配套扩展版 RyzenAdj（锁定 v0.19.0，通过 `./scripts/build-ryzenadj.sh` 构建）直接通过 SMU 限制最高加速频率，实机验证可消除低功耗时钟拉伸并削减 5.4 GHz 峰值功耗与升温。内置四档推荐值（`eco` 4750 MHz / `office` 5000 MHz / `smart` 5250 MHz / `beast` 跟随固件），支持写入后固件回读验证及关闭/切档时自动恢复原厂上限（5450 MHz）。
  - **新一代自动调优向导（`co-probe quick` / `deep`）**：引入吞吐回退检测（识别 Clock Stretching 假稳），精简为「快速调优」与「全量调优（双 CCD CO + 四档 Fmax 扫频）」，支持一键应用至当前档位或全部四档。
  - **固件能力诊断与错误隔离**：诊断视图明确区分“读回正常”与“写入已验证”，并将高级 SMU 指令与基础功耗/温度墙解耦。
- **模块化部署、清单校验与无痛回滚**
  - `build-app.sh` 统一打包纯 AppKit 应用与 Rust 后端，并生成含 SHA-256 与 Mach-O UUID 的 `build/release-manifest.json`。
  - `install-daemon.sh` 安装前自动校验清单哈希，支持 `--ui-only`、`--backend-only` 与 `--with-ryzenadj` 拆分更新。
  - 新增 `scripts/rollback-swift-v2.sh` 支持单独或整体回退至上一版 Swift v2 安装；新增 `./scripts/verify-all.sh` 一键完成测试、Clippy、纯 AppKit 链接审计、清单校验与实机 CLI 互通检查。

#### v2.0.0（2026-12-09）— 首个公开发布版

奠定 ThinkBook 16p Gen 6 一体化原生温控与协同调控体系的首个公开版本：

- **统一守护进程架构**：用单个 1 Hz root 守护进程（`thinkbook-controld`）取代旧版分离的热控与 CPU 调校守护进程，通过校验权限的本地 Unix Socket 服务于菜单栏 App 与 CLI。
- **场景档位与风扇闭环**：提供 `eco` / `office` / `smart` / `beast` / `auto` 及自定义档位，原子化联动 CPU 功耗墙（STAPM/Slow/Fast）、温度墙、双风扇自定义曲线（支持滞回、回落延时、升降速斜率、手动定速、60 秒一键强冷）及同分辨率刷新率切换（绝不破坏 3840×2400 HiDPI），底层配备 5 秒风扇租约看门狗与独立热熔断保护。
- **CPU+GPU 协同与原生遥测**：引入 `ThinkBookSMU.kext` v1.1.0（严格只读 RAPL 封装功耗）与 `CNvrmTelemetry`（NullMoth NVRM RUSD 共享内存 GPU 遥测），支持总功耗预算管理、前馈风扇补偿、负载下动态 STAPM 让渡，以及全核 Curve Optimizer 30 秒试运行与崩溃归零恢复。
- **全链路监控与本地留存**：支持 1 Hz 硬件遥测、每核 CPU 占用、进程级 GPU 占用与实时 FPS，并在 App 侧以 SQLite（WAL）留存历史数据与热控异常 Top-5 进程现场。

---

### 概述

ThinkBook Control 通过单个 1 Hz root 守护进程（`thinkbook-controld`）统一管理风扇、CPU 功耗/频率上限与 CPU+GPU 功耗协同，配套轻量级纯 AppKit 菜单栏应用（`ThinkBook Control.app`）与命令行工具（`thinkbook-cli`）。

```
ThinkBook Control.app (AppKit) ─┐
thinkbook-cli (Rust) ───────────┼─ Unix Socket /var/run/thinkbook-control.sock (JSON-RPC 2.0)
                                ▼
                   thinkbook-controld (Rust, root, 1 Hz)
                     ├─ ThinkBookFan.kext   IOKit 风扇租约（5 秒看门狗）+ EC 传感器
                     ├─ ThinkBookSMU.kext   SMU 功耗/频率限制（经 ryzenadj）+ 只读 RAPL
                     └─ NVRM RUSD           GPU 温度 / 功耗 / P-State / 进程级占用
```

### 核心功能

- **场景档位** —— `eco` / `office` / `smart` / `beast` 及自定义档位原子化联动 CPU 功耗墙（STAPM/Slow/Fast）、温度墙、Fmax 上限、双风扇曲线与屏幕刷新率；`auto` 将风扇交还原厂 EC。
- **风扇工坊与热熔断** —— 可拖拽双曲线（滞回、回落延时、升降速斜率）、手动定速定时恢复、60 秒一键强冷，以及独立于 UI 的守护层热熔断（临界温度强制满转）。
- **9955HX CPU 调校** —— SMU 功耗与温度墙、全核或分 CCD（`CCD0` / `CCD1`）Curve Optimizer、30 秒试运行确认、BIOS 负压接管开关、支持固件回读与恢复的档位 Fmax 上限，以及带时钟拉伸检测的自动调优向导。
- **CPU+GPU 协同** —— 总功耗预算管理、前馈风扇补偿与 GPU 负载下动态 STAPM 让渡。
- **1 Hz 实时遥测** —— EC 温度/双扇转速、RAPL CPU 封装功耗、GPU 温度/功耗/P-State/占用/频率/显存、每核 CPU 占用、内存/磁盘/网络、电池详情、实时 FPS 与进程级 GPU 占用。
- **后台本地历史** —— App 侧 SQLite（WAL）后台留存（7/14/30 天滚动清理），热控/限频异常自动抓拍 Top-5 进程现场。
- **自动化与菜单栏** —— AC/电池自动切档、电池可选降刷（仅同分辨率切换，绝不降低 3840×2400 HiDPI）、全局快捷键 + 原生 HUD、开机自启，以及可自由组合模块的单一状态栏项与紧凑双页弹窗（调控 / 资源）。

### 环境要求

- **机型**：联想 ThinkBook 16p Gen 6（Ryzen 9 9955HX + RTX 5060），所用 EC/SMU 接口为该机型专属。
- **系统与工具链**：macOS 15 或更高（开发测试环境为 macOS 26 `x86_64`），Command Line Tools Swift 6.3（无需完整 Xcode），以及 Rust 与 Cargo（首次构建会下载 `rust/Cargo.lock` 锁定的依赖）。
- **系统安全**：全程保持 SIP + AMFI 开启。
- **外部依赖**（仓库不包含）：已加载的 `ThinkBookFan.kext` v2、RTX 5060 的 NullMoth NVRM 驱动，以及位于 `/Library/Application Support/ThinkBookThermal/` 的 root 属主 `ryzenadj` helper（可通过 `./scripts/build-ryzenadj.sh` 本地构建）。

### 构建、安装与回滚

```bash
git clone https://github.com/Haakka/ThinkBookControl.git
cd ThinkBookControl

# 1. 构建纯 AppKit 应用 + Rust 守护进程/CLI + 发布清单（以普通用户运行）
./scripts/build-app.sh

# 可选：构建扩展版 RyzenAdj v0.19.0 helper，用于开启 9955HX 分 CCD CO 与 Fmax
./scripts/build-ryzenadj.sh

# 2. 构建并暂存 ThinkBookSMU.kext v1.1.0（自动备份 v1.0.0；如提示请批准并重启）
make -C kext/ThinkBookSMU
sudo kext/ThinkBookSMU/stage-smu.sh

# 3. 安装守护进程 + CLI + App（如需一并安装 helper 请加上 --with-ryzenadj）
sudo ./scripts/install-daemon.sh [--with-ryzenadj]
```

拆分更新与回滚：

```bash
# 仅更新前端 App 或仅更新 Rust 后端
sudo ./scripts/install-daemon.sh --ui-only
sudo ./scripts/install-daemon.sh --backend-only [--with-ryzenadj]

# 回滚到上一版 Swift v2 安装（同样支持 --ui-only / --backend-only）
sudo ./scripts/rollback-swift-v2.sh

# 回滚到更早的旧版 thermald/cpu-tune 守护进程（--restore-smu 同时恢复 SMU v1.0.0）
sudo ./scripts/rollback.sh [--restore-smu]
```

`install-daemon.sh` 会校验 `build-app.sh` 生成的 `build/release-manifest.json`。守护进程也可不经安装直接本地运行：`thinkbook-controld --observe`（只读）、`--once` 或 `--status-only`。

### CLI 常用命令

```bash
# 状态与遥测
thinkbook-cli status [--live]                         # 实时状态，或回退读取缓存状态文件
thinkbook-cli json                                    # 输出全量遥测 JSON 快照

# 档位与风扇覆盖
thinkbook-cli eco|office|smart|beast|auto
thinkbook-cli blast [sec]                             # 默认强冷 60 秒
thinkbook-cli manual <rpm1> <rpm2> [sec]
thinkbook-cli coop status|on|off|balanced|gpu|cpu|skin
thinkbook-cli clear-fault

# 9955HX CPU 调校（CO、Fmax 与自动调优）
thinkbook-cli co-all <offset> | co-ccd <ccd0> <ccd1>
thinkbook-cli co-trial status|confirm|cancel
thinkbook-cli fmax status|apply-preset|off|<MHz> | fmax test <MHz>
thinkbook-cli co-probe quick|deep|status|apply|apply-all|cancel
thinkbook-cli cpu-tuning-readback
```

Fmax 内置建议值：`eco` 4750 MHz、`office` 5000 MHz、`smart` 5250 MHz、`beast` 跟随固件。可在控制台「CPU 与协同」页一键采用，或通过 `thinkbook-cli fmax apply-preset` 应用到当前档位。

### 安全与隐私

- **硬件安全兜底**：守护进程停止续约时风扇租约自动交还原厂 EC；热熔断、风扇故障锁死、30 秒 CO 试运行、Fmax 恢复日志与 Auto-CO 崩溃归零恢复均会在异常时回退到安全状态。即便如此，本软件会真实修改硬件限制，请自行评估风险并确认 EC/固件环境匹配。
- **本地优先隐私**：遥测数据仅经本地 Unix Socket 传输，历史数据仅存本地 SQLite 数据库。仅当你在设置中主动开启公网 IP 查询时，App 才会访问公共地理 IP 服务（`ipinfo.io` / `api.ip.sb`）。
- 本项目与联想无隶属关系。ThinkBook 为联想商标。

### 项目结构与开发

| 模块 | 职责 |
| --- | --- |
| `rust/crates/thinkbook-controld` | 生产版 Rust root 守护进程：1 Hz 主循环、Socket 服务、风扇/SMU/GPU 控制 |
| `rust/crates/thinkbook-cli` | 生产版 Rust CLI 客户端，支持旧版状态文件回退 |
| `rust/crates/tb-core` / `tb-protocol` / `tb-sys` | Rust 温控/协同/Auto-CO 核心算法、JSON-RPC 协议定义与 IOKit/RUSD 绑定 |
| `Sources/ThinkBookControlApp` | 纯 AppKit 菜单栏应用、原生 HUD 与 7 页主控制台 |
| `Sources/ThinkBookAppCore` | App 侧系统资源采集器与 SQLite 后台历史记录器 |
| `Sources/ThinkBookShared` | Swift 数据模型、IPC 协议与参考控制逻辑 |
| `Sources/CThinkBookABI` & `CNvrmTelemetry` | 共享 C 语言 IOKit ABI 头文件与 NullMoth NVRM RUSD 解析器 |
| `Sources/thinkbook-controld` & `thinkbook-cli` | Swift 参考版守护进程/CLI，用于跨语言协议一致性与夹具校验 |
| `helpers/ryzenadj` | 面向 RyzenAdj v0.19.0 的 macOS SMU 传输与诊断扩展 |
| `protocol/` | 跨语言黄金 IPC 用例与确定性控制器回放测试集 |
| `kext/ThinkBookSMU` | SMU 内核扩展：白名单功耗墙写入 + 只读 RAPL MSR 读取 |

一键运行全链路验证（脚本语法、Swift 测试、Rust 测试与 Clippy、纯 AppKit 链接审计、发布清单校验与实机 CLI 互通）：

```bash
./scripts/verify-all.sh
```

运行 Swift 单元测试或单个测试套件：`./scripts/test.sh`（如 `./scripts/test.sh --filter ThermalControllerTests`）。贡献者指南见 `AGENTS.md`，架构与调优调研见 `docs/` 目录（`DESIGN_SPEC.md`、`V2_BLUEPRINT.md`、`CPU_TUNING_RESEARCH_REPORT.md`、`REFACTOR_FEASIBILITY.md`）。

## License / 许可证

[MITNC-1.0](LICENSE) applies to original work by Haakka. Separately licensed files retain their own terms.

Haakka 的原创部分适用 [MITNC-1.0](LICENSE)，另有许可声明的文件沿用各自条款。
