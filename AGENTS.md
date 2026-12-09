# ThinkBookControl — agent notes

Lenovo ThinkBook 16p Gen 6 (Ryzen 9 9955HX + RTX 5060, NullMoth/hackintosh, x86_64) macOS fan/CPU-coordination control: root daemon + menu-bar app + CLI + one kext. SIP/AMFI stay on; 3840×2400 HiDPI must never degrade. No Xcode project, no CI/lint config — SwiftPM + shell scripts only.

Check `git status` first: v2 work may be uncommitted. Trust the working tree and executable config over `docs/` where they conflict. `undefined/` is stray browser-profile junk — ignore it, along with generated `.build/` and `build/`.

## Commands

- Tests (use the wrapper, not bare `swift test` — it points DYLD/framework search at the CLT install): `./scripts/test.sh` (123 tests). Single suite, args pass through: `./scripts/test.sh --filter ThermalControllerTests`
- App bundle: `./scripts/build-app.sh` as your regular user. Runs `swift build -c release` for all products, generates the icon inline, assembles + ad-hoc-signs `build/ThinkBook Control.app` (space in name). It does **not** install the daemon or kext.
- Kext: `make -C kext/ThinkBookSMU` (x86_64 kernel build via `xcrun`, ad-hoc signed).
- Install daemon (root, after `build-app.sh`): `sudo ./scripts/install-daemon.sh` — requires prebuilt `.build/release/{thinkbook-controld,thinkbook-cli}` and the signed app; installs to `/Library/Application Support/ThinkBookThermal/` + `/Applications/ThinkBook Control.app`, LaunchDaemon `local.thinkbook.controld`, log `/var/log/thinkbook-controld.log`, smoke-checks `thinkbook-cli status --live`. `sudo ./scripts/rollback.sh [--restore-smu]` restores the legacy thermald/cpu-tune daemons (and SMU v1.0.0 backup).
- Stage kext v1.1.0 (root): `sudo kext/ThinkBookSMU/stage-smu.sh` — backs up v1.0.0 first, then `kmutil load` may need reboot/extension approval. Deployment scripts share a lock at `/var/run/thinkbook-control-deploy.lock`; don't clear it blindly.
- Daemon without installing: `thinkbook-controld [--observe] [--once|--status-only]`; normal run requires root, `--status-only` does not. `scripts/antigravity-guard/` is an unrelated standalone LaunchAgent (built with raw `swiftc`, mutates the Dock) — not part of `Package.swift`.

## Layout (Package.swift is the map)

- `CThinkBookABI` — fan + SMU IOKit ABI headers shared by Swift, the daemon, and the kext (`kext/Makefile` includes them). Renaming/renumbering selectors or changing struct sizes breaks the kernel boundary; the headers carry `static_assert` size checks.
- `CNvrmTelemetry` — C parser for NullMoth NVRM RUSD shared memory (RM610/RM620 layouts); pure-buffer parser is what `NvrmRusdParserTests` exercises.
- `ThinkBookShared` — models, scenario profiles, `ThermalController`, cooperative CPU+GPU controller, `SensorSanitizer`, and the IPC wire types. Pure Swift/Darwin — no AppKit, no IOKit clients.
- `ThinkBookAppCore` — app-side only: per-core/process/battery/volume collectors, SQLite history (`HistoryDatabase`/`HistoryRecorder`). Never link from the daemon.
- `thinkbook-controld` — root daemon; `ControlDaemon` in `main.swift` is `@MainActor`, 1s tick. `IOKitFanClient` (fan kext), `GpuPoller`+`RaplReader` (telemetry), `SmuController` (spawns helpers), `SocketServer`, `AutoCoRunner`.
- `thinkbook-cli` — thin socket client (`status [--live]|json|eco|office|smart|beast|auto|blast|manual …|coop …|co-probe …|clear-fault`); falls back to the legacy status file when the socket is down.
- `ThinkBookControlApp` — SwiftUI/AppKit app, single `UnifiedStatusItemController`; views under `Views/{Console,Dashboard,Performance,Processes,History,FanStudio,CpuTuning,Diagnostics,Settings,MenuBar}`, design tokens in `Theme/ThinkBookTheme.swift`.
- `kext/ThinkBookSMU` — the only kext built here (v1.1.0). `ThinkBookFan.kext` and NullMoth NVRM are external dependencies, not in this repo.

`thinkbook-controld` and `ThinkBookControlApp` are pinned to Swift language mode v5 in `Package.swift` while the rest is Swift 6 — don't bump casually.

## Runtime contracts (constants live in `ThinkBookShared` Models/IPCProtocol — reuse them)

- IPC: Unix socket `/var/run/thinkbook-control.sock`, newline-delimited JSON-RPC 2.0, 512 KiB frame cap, peer UID must be root (`getpeereid`). Dates are ms-since-1970; encoder uses sorted keys. Add new methods to `IPCMethod` rather than inventing side channels.
- Daemon config: `/Library/Application Support/ThinkBookThermal/control-config.json` (atomic writes). Helpers `ryzenadj`/`gpu-readonly` are executed **only** from that root-owned directory (`runInstalledHelper` verifies ownership/mode) — never resolve helpers via `PATH`.
- Legacy status: daemon atomically writes `/tmp/thinkbook-thermald-status.json` (0644) every tick; app and CLI parse it as fallback — keep the snake_case shape in `legacyJSON()` compatible.
- App history: `~/Library/Application Support/ThinkBookControl/history.db` (SQLite WAL, app side only).
- Touching `/tmp/skip-cpu-tune` inhibits all SMU writes.
- App entrypoint sets NVMTL/NVRM env overrides (`App/main.swift`, duplicated in the bundle `Info.plist` + `LSEnvironment`) **before** AppKit/Metal init — don't move them after `NSApplication` setup.

## Safety invariants — do not weaken

- Fan lease: the fan kext auto-releases to EC if the lease isn't renewed (ABI allows 2–15 s); the daemon renews on every tick and relinquishes on sleep/shutdown/fault. Thermal fuse in `ThermalController` (intervene ≥92/88 °C CPU/GPU, full speed ≥96/94 °C) is the last line of defense — changes need tests in `ThermalControllerTests`/`ThermalControllerHardeningTests`.
- Keep `thinkbook-controld` minimal and non-blocking: no SQLite, no process-table scans, no kill APIs, no extra NVRM/Metal clients. GPU work reuses the one mapped RUSD page; `getGpuProcesses` is on-demand and read-only. App-side collectors run only while their view/module is visible in the app. Never wake the RTX 5060 (P0) from the app.
- SMU writes stay whitelisted (`kext/ThinkBookSMU/nmsmn_policy.h` + caller-process check); `kTBSMUReadRapl` is strictly read-only MSR sampling. Changing the ABI means changing header, kext, and Swift readers together.
- Auto-CO probing and trial mode (30 s confirm) must never persist an unconfirmed CO value; a crash mid-probe must leave the machine at CO=0 and be reconciled at next startup (`reconcileAtStartup`).
- Display refresh-rate switching happens only in the app via same-size CoreGraphics matching — resolution and logical scaling stay locked, only Hz changes.
- Validate with `./scripts/test.sh` after daemon/shared changes and `./scripts/build-app.sh` after app/packaging changes; run `make -C kext/ThinkBookSMU` when the kext or ABI headers change.

## References

- `docs/DESIGN_SPEC.md` — v1 spec: scenario profiles, IPC/daemon design, Auto-CO state machine.
- `docs/V2_BLUEPRINT.md` — v2 UI rules (neutral cards, color only on accents/data/alerts, status pills only when attention is needed, no implicit animation on 1 Hz values, `ThinkBookTheme.plainInt` formatting) and architecture boundaries.
