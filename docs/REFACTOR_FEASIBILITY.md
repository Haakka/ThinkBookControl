# ThinkBookControl 重构前研究与实施决策

2026-12-09，ThinkBook 16p Gen 6，9955HX / RTX 5060，macOS 26.7.3（25G342），x86_64。调查对象为 CPU 调优完成后的工作树，基于提交 `d9e05e4`，研究开始时有 20 个已跟踪文件修改、8 个未跟踪文件。当前 CLT 使用 Swift 6.3.3，包的最低系统为 macOS 15。本轮运行项目测试包装脚本，18 个套件、156 项测试通过。

**建议先批准一个单进程 AppKit 原型，保留八个页面、现有 Swift daemon 和 CLI。** 第一个可交付版本应能从菜单栏打开真实概览、绘制四张图、关闭并重新打开，同时保持历史记录和试运行通知。这样可以用一次小范围改造回答两个成本最高的问题：真实界面能省多少内存，以及窗口释放后哪些后台工作仍有必要。Rust 后端单独立项，决策依据是 UI 迁移后的整机预算、后台时延和维护目标。

## 一、实机证据与测量边界

| 证据 | 结果 | 可用于哪个决策 |
|---|---|---|
| 已运行约 1.5 小时的 UI，PID 9613；19:15:26 起每 5 秒采一次，共 13 次 | `ri_phys_footprint` 中位 **349.73 MiB**，范围 349.58–349.75，进程历史峰值 **381.60 MiB**。以一个逻辑核为 100%，60 秒平均 CPU **6.05%**，5 秒区间 5.60–6.50% | 确认大占用在本机仍可观察。采样期间档位为 smart，未控制窗口、弹窗、其他负载；这些值不能充当空闲或某个页面的验收值 |
| 同一 UI 的 `vmmap -summary` | IOKit 脏页约 **68.3 MiB**，MALLOC_LARGE 脏页约 **165.7 MiB**。本机 `QuartzCore/default.metallib` 文件为 **160,153,248 字节** | 与原报告的内存分区和库大小吻合。本轮没有重新追踪那块分配的持有者；具体引用链来自原报告 |
| 构建身份 | `sample` 所见运行中 UI 的 Mach-O UUID 以 **80D5E480** 开头。磁盘上的已安装 App 与工作树 release App 都是 **7538D9B7**，两份可执行文件 SHA-256 相同 | **正在运行的是另一个构建。** 下一轮 A/B 须记录运行映像的 UUID。应用名称、路径及 `2.0.0 (1)` 都不足以辨别版本 |
| root daemon，PID 23925 | 普通用户的 `proc_pid_rusage` 返回 EPERM；另一次 `top` 快照的 MEM 为 5444K。原报告另有冷启约 7.8 MB 与长跑 RSS 34,672 KB | 三种读数分开存档。双进程合计和 Rust 对照仍缺同时间、同口径的 daemon footprint |
| 当前 release 的 `ProcessScanner.scan()` 微基准 | 普通用户权限、无 GPU 进程输入，预热一次，再每 1.5 秒扫描，共 11 次，每次返回 372 条。每次进程 CPU 时间中位 **4.44 ms**，墙钟中位 **4.46 ms** | 单看扫描约占单核 **0.30%**。该数字没有计入 GPU IPC、调用方排序、图标和卡片绘制；资源页整体的 6%–7% 需要分段归因 |

原报告保存的两个探针源程序可以区分 AppKit、Canvas 与 Charts。其 `.out` 文件记录了 PID 和模式，没有每次的 footprint 或堆引用树。原报告的约 100–104 MB 无 logging 图表探针与约 25–30 MB AppKit 探针支持优先改变绘制路径。完整产品包含控件、文本缓存、历史数据库和多个窗口，25–40 MB 仍是预测。即使从本次 349.7 MiB 粗减原报告归到驱动的约 234 MiB，仍约有 116 MiB；该跨进程算式只说明第二部分也值得量，不能预测释放量。堆占用、可回收页、分区脏页和 RSS 应各自记录，避免重复加总。原始诊断（本地资料 `resource_diagnosis_report.md`） · 原始升级计划（本地资料 `refactor_plan_rust_appkit.md`） · 探针对照源码（本地资料 `probe_metallib.swift`） · [Apple 内存分区与 footprint](https://developer.apple.com/documentation/xcode/analyzing-the-memory-usage-of-your-metal-app)

### 活跃 UI 的调用栈

19:24 对同一旧版 UI 另取 5 秒调用栈，采样间隔 3 ms。主线程约 1,610 个样本中有 1,551 个在等待 RunLoop 事件。活跃栈里能辨认出状态栏图像刷新和符号着色（`renderStatusImage`、`NSImage.tinted`），以及性能页、侧栏、`TBSparkline` 和 Core Animation 提交。各活跃路径命中次数较少，而且此次采样与前面的 60 秒 CPU 计量处于不同时间段。真实窗口原型应分别记录菜单栏实际重画次数、可见图表重画次数及耗时、GPU 进程 RPC 往返、进程扫描和结果发布，才有依据判断该先优化哪一段。[状态栏实现](../Sources/ThinkBookControlApp/App/UnifiedStatusItemController.swift) · [性能页](../Sources/ThinkBookControlApp/Views/Performance/PerformanceView.swift)

### HiDPI 四图的离线绘制成本

在本机编译优化版 CoreGraphics/CoreText 原型，用 1160 × 760 逻辑点的同一块 RGBA 位图，每帧重画温度、风扇、功耗、GPU P-state 四图。使用合成数据，包含 11 条折线、3 处渐变填充、虚线、缺测断点、P-state 散点和缓存的纵轴标签。180 点是现有概览默认的每序列绘制上限，1,800 点是跳过降采样的压力场景。每组各启动三次独立进程，变换测试顺序，每次预热 5 帧后连续测 60 帧。下表时间列取三轮统计值的中位数，内存列给出三轮结束时的范围。[基准源码](../scripts/research/benchmark-dashboard-drawing.swift) · [实际图表与标记类型](../Sources/ThinkBookControlApp/Views/Dashboard/DashboardView.swift) · [采样点上限](../Sources/ThinkBookControlApp/Store/TelemetryRingBuffer.swift)

| 比例与每序列点数 | 每帧墙钟 p50 | 每帧墙钟 p95 | 每帧平均 CPU 时间 | 最后一帧后的进程 footprint |
|---|---:|---:|---:|---:|
| 1×，180 点 | 2.76 ms | 2.93 ms | 2.78 ms | 5.01–5.54 MiB |
| 2×，180 点 | 6.40 ms | 6.77 ms | 6.44 ms | 16.36–17.22 MiB |
| 1×，1,800 点 | 7.19 ms | 7.29 ms | 7.14 ms | 5.39–5.99 MiB |
| 2×，1,800 点 | 11.44 ms | 12.22 ms | 11.50 ms | 19.57–21.63 MiB |

在 2×、180 点下，若每秒完整重画一次，绘制部分约占一个逻辑核的 **0.64%**。单次重画的 6.40 ms 已超过 240 Hz 下每帧的 4.17 ms，因此保留当前“悬停只更新十字线”的行为，遥测更新沿用 1 Hz。该实验把四图同时画在一块位图上，生产页面则垂直滚动并按可见区域绘制。2× 时仅这块位图就占 **13.45 MiB**。真实 NSView、窗口合成、文本布局、IPC、历史记录、开关窗后的内存以及驱动是否被激活，仍需用同一 release 的完整 App 测量。

在仓库根目录可复测 HiDPI 默认场景。两个参数分别为比例（1 或 2）和每序列点数（180 或 1800）。

```sh
bench_dir="$(mktemp -d)"
xcrun swiftc -O scripts/research/benchmark-dashboard-drawing.swift -o "$bench_dir/draw-bench"
"$bench_dir/draw-bench" 2 180
```

## 二、UI 范围与最有价值的第一批改动

当前 App target 有 30 个 Swift 文件、18,430 行，其中 16 个文件直接导入 SwiftUI。源码有 10 个 Chart 构造点（概览 4、历史 4、风扇编辑 1、自动调优 1），另有 1 个 Canvas 实现和 10 个 sparkline 调用点（性能 8、进程 2）。这些是静态位置，一张概览页的四张图可能共用同一进程级驱动资源，不能按图表个数累计预计收益。[包依赖](../Package.swift) · [概览](../Sources/ThinkBookControlApp/Views/Dashboard/DashboardView.swift) · [Sparkline](../Sources/ThinkBookControlApp/Theme/ThinkBookTheme.swift)

| 顺序 | 改动与复用点 | 容易漏掉的行为与验证 |
|---|---|---|
| 1. 窗口与所有权 | AppDelegate 启动时已构造主窗和 hosting controller。改成菜单栏与 Finder 重开共用一个惰性入口，关闭后由持有者释放 controller。HUD 首次显示才创建 hosting view，也应有独立原生路径 | 保留窗口位置、外观、激活策略、最小化/遮挡后的停采、Finder 重开、关闭重开后的订阅数。将风扇曲线等未提交草稿的恢复策略定下来。关闭主窗时，菜单栏、daemon 的 30 秒倒计时和已启用的历史记录仍应工作。[窗口入口](../Sources/ThinkBookControlApp/App/AppDelegate.swift) · [主窗生命周期](../Sources/ThinkBookControlApp/App/MainWindowController.swift) · [HUD](../Sources/ThinkBookControlApp/App/HUDPanelController.swift) |
| 2. 真实绘图原型 | 现有弹窗已用 AppKit/CoreGraphics，进程表主体是 NSTableView。复用它们的绘制经验，在纯 AppKit 主窗放入概览四图、真实状态栏和真实遥测。按可见数据和脏矩形更新，同一图形组件供历史与 sparkline 使用 | A/B 各用新进程。单独移除一个 Chart、在旧 hosting 树嵌一个 NSView 都不能证明完整 App 的下限。测第一次开窗、缩放、滚动、悬停、切深浅色；在 3840×2400 HiDPI 上核对清晰度、线宽和坐标命中。[原生弹窗](../Sources/ThinkBookControlApp/Views/MenuBar/NativeMenuBarCardViewController.swift) · [Apple 自定义绘制](https://developer.apple.com/documentation/appkit/nsview/draw%28_%3A%29) |
| 3. 菜单栏与采样 | 状态项已有相等 RenderKey 跳过重画。优先统计实际重画次数，缓存受颜色、尺寸、外观影响的符号；分别计算采样频率和显示频率。FPS 模块隐藏时现在仍可每 1.5 秒轮询，概览也会消费 FPS | 主窗关闭且模块隐藏时核对消费者数。多屏逐屏 FPS 另走可选 ScreenCaptureKit，有授权、拒绝、断屏和停止流等路径；单面板计数与多屏采集分开量。以已有 daemon 遥测观察 GPU P-state，对照相同桌面负载，单个 P0 样本不能归因于 App。[状态项](../Sources/ThinkBookControlApp/App/UnifiedStatusItemController.swift) · [FPS 来源与生命周期](../Sources/ThinkBookControlApp/Services/LiveFrameRateMonitor.swift) |
| 4. 进程与磁盘 | 弹窗可先遍历基础计数、合并已有 GPU 利用率，再仅为前三名补路径和图标。完整进程页仍需搜索、排序、树和选中项。UID 名称已有每轮缓存，架构查询也是逐 PID 的成本。磁盘展示可复用已有 statfs 容量换算 | 弹窗按 `max(CPU, 1.2 × GPU)`、内存、PID 排序，历史事件 Top-5 使用另一套评分。保留 PID 加启动时间校验和在途扫描代次。APFS 即时可用容量与“重要用途可用容量”语义不同，替换时同步校准标签。公网 IP 沿用用户开关、取消与过期策略。[采样调用方](../Sources/ThinkBookControlApp/Store/ControlCenterStore.swift) · [进程采集器](../Sources/ThinkBookAppCore/ProcessScanner.swift) · [卷统计](../Sources/ThinkBookAppCore/VolumeAndInterfaceReader.swift) · [Apple 容量语义](https://developer.apple.com/documentation/foundation/checking-volume-storage-capacity) |

**页面迁移建议。** 先做概览、历史、性能，验证四类图的缺测断点、多序列、单位、悬停、时间窗口、导出及长时间更新。再做进程和风扇工坊，验收键盘与 VoiceOver、筛选后的行操作、双击插点、100 RPM 步进、单调约束及“编辑后应用”。CPU 调优页要展示分 CCD、全核回退、Fmax 回读、试运行、探测和四档建议，关闭重开能从 daemon 重建状态。最后核对诊断导出、故障复位确认、登录项、热键与设置迁移。系统原生控件优先，自绘交互要提供焦点、可访问值和动作。[风扇交互](../Sources/ThinkBookControlApp/Views/FanStudio/FanCurveEditorView.swift) · [调优界面](../Sources/ThinkBookControlApp/Views/CpuTuning/CpuTuningView.swift) · [AppKit 视图与控件](https://developer.apple.com/documentation/appkit/views-and-controls)

**后台工作要有明确所有者。** 窗口可释放页面模型和图表缓存；App 进程持续拥有菜单栏、配置、socket 订阅、1,800 样本环形缓冲和已启用的历史写入。现在异常事件会按需捕捉 Top-5，退出 App 会刷盘。因此关窗时统一停止 recorder 或清掉所有缓存会丢历史。在单进程原型确认存在仅靠关窗无法回收的显著内存后，再评估独立控制台进程，并把数据库唯一写入者、重复采样、激活路由和签名包纳入成本。[Store](../Sources/ThinkBookControlApp/Store/ControlCenterStore.swift) · [历史记录器](../Sources/ThinkBookAppCore/HistoryRecorder.swift)

## 三、冻结接口前应更正的六项事实

1. **协议有 27 个方法。** 以 `IPCMethod.allCases` 检查夹具覆盖率。原计划漏了 `setCpuBoostLimit` 和 `testCpuBoostLimit`。夹具还要覆盖 `getCpuTuningReadback` 的 16 核读回、`applyAllProfiles`、可选 CCD/Fmax、试运行到期和完整探测结果。CLI 的 `status` 可回退 legacy 文件，`status --live` 失败应返回错误，保留命令别名和退出码。[IPC 定义](../Sources/ThinkBookShared/IPCProtocol.swift) · [CLI](../Sources/thinkbook-cli/main.swift)
2. **兼容要用两个真实客户端方向验证。** Swift 客户端连候选服务，候选客户端连 Swift 服务。覆盖订阅确认后推送、拆包/粘包、慢读者丢遥测但保留 RPC 回复、断线重订阅、错误中携带状态、数字/字符串 ID 和错误回复中的显式 null。输出保留已约定的日期、键排序和斜杠规则；普通 JSON 数据按字段、类型及旧值缺省语义比较；换行、帧长边界等真正依赖字节的地方做精确比较。含换行的上限为 512 KiB。[编码与帧](../Sources/ThinkBookShared/IPCProtocol.swift) · [服务端](../Sources/thinkbook-controld/SocketServer.swift) · [App 客户端](../Sources/ThinkBookControlApp/Services/DaemonClient.swift)
3. **权限有两个方向。** 客户端检查服务端 UID 为 root。服务端接受 root 或 admin 成员，处理补充组，并在独立队列回退到目录服务查询。socket 的 0666 模式、单实例锁、旧 socket 清理和慢连接上限共同构成现有行为。daemon 配置和持久化备份使用 **0600**，公开的 legacy 状态为 **0644**；发布流程要分别验证。[SocketServer](../Sources/thinkbook-controld/SocketServer.swift) · [原子文件写入](../Sources/thinkbook-controld/AtomicJSONFile.swift)
4. **恢复资料超出主配置文件。** 加入 `co-probe-state.json`、`fmax-restore.json`、boot ID、原始频率、恢复到 CO 0 的标记，以及各文件相应的备份/隔离行为。往返测试覆盖升级前文件、同次开机服务重启、跨开机恢复、写入中断和休眠。App 侧另有 UserDefaults、SQLite WAL、保留周期和导出格式。前次审查发现的确认期间取消、已回退曲线和批量确认等边界，先写期望结果，避免将现有缺陷固化成跨语言规范。[Auto-CO](../Sources/thinkbook-controld/AutoCoRunner.swift) · [Fmax 日志](../Sources/thinkbook-controld/SmuBoostLimit.swift) · [用户设置](../Sources/ThinkBookControlApp/Store/AppPreferences.swift)
5. **硬件访问要沿用实际调用者。** 风扇经 daemon 续租，当前请求 5 秒租约，控制 tick 为 1 秒。SMU 写连接由受信目录的 `ryzenadj` 打开，daemon 使用独立的只读 RAPL 连接；kext 检查调用进程。Rust 可以链接现有 RUSD C 库，须管理映射所有权、休眠关闭、重新映射和字段新鲜度。C/Rust 边界同时检查结构体大小、对齐、字段偏移和选择器值。显示切换只在 App 校验逻辑与像素尺寸；保留 AppKit 初始化前与 bundle 中两处 NVMTL 环境设置。[风扇客户端](../Sources/thinkbook-controld/IOKitFanClient.swift) · [SMU 调用者检查](../kext/ThinkBookSMU/ThinkBookSMU.cpp) · [显示模式匹配](../Sources/ThinkBookControlApp/Services/DisplayRefreshController.swift) · [应用入口](../Sources/ThinkBookControlApp/App/main.swift)
6. **现有回滚的目的地是 legacy 服务。** `rollback.sh` 恢复原 thermald/cpu-tune；切回本次 Swift v2 需要独立保存已签名 App、daemon、CLI、匹配的 helper、plist 和可读配置/恢复日志。切换前结束在途探测/试运行、完成恢复与刷盘，部署锁下先停旧服务，再启动唯一写入者。先各做一次“新 UI＋旧 daemon”和“旧 UI＋候选 daemon”的演练，从启动失败也能退回 v2。历史库若将来更改 schema，另验旧 App 的读写兼容或恢复副本。[部署脚本](../scripts/install-daemon.sh) · [现有回滚](../scripts/rollback.sh)

**先固定安全边界的测试输入。** 在 CPU/GPU 手动风扇保护的 92/88 °C 两侧、全速阈值 96/94 °C 两侧及更低的用户紧急阈值分别做回放，记录请求转速、租约和回退 EC 的时刻。再加入休眠中断续租、恢复失败、创建 `/tmp/skip-cpu-tune`、daemon 在 CO 试运行期间退出等序列，断言写命令及重启后的恢复顺序。通过录制的输入和写命令记录器即可执行这些用例。[热保护实现](../Sources/ThinkBookShared/ThermalController.swift) · [SMU 写入开关](../Sources/thinkbook-controld/SmuController.swift)

## 四、Rust 后端的决策条件

`x86_64-apple-darwin` 可通过 Rust 官方工具链构建；从 Rust 1.90 起为 **Tier 2 with host tools**，项目分发编译器和标准库，上游自动测试覆盖没有 Tier 1 保证。本机当前 PATH 没有 rustc/cargo/rustup。若立项，固定编译器版本、Cargo.lock、SDK 和与 Swift 相同的最低部署版本，在本机用 CLT 验证 release 链接、签名、启动及 FFI；以同样的遥测与负载实测 3–6 MB 目标。[Rust 发布说明](https://blog.rust-lang.org/2025/09/18/Rust-1.90.0/) · [Apple Darwin 构建说明](https://doc.rust-lang.org/rustc/platform-support/apple-darwin.html)

| 阶段 | 可以独立验收的产物 | 继续的条件 |
|---|---|---|
| 契约与核心逻辑 | 从当前 Swift 导出脱敏夹具和输入序列。Rust 先做协议/CLI 或离线控制器，回放温度、功耗、时间、GPU 字段新鲜度、手动/强冷与失联 | 比较每一 tick 的 RPM、接管/释放、功耗上限、试运行状态及恢复动作；把硬件写入接到记录器。CLI 是短时进程，其节省不能计入常驻收益 |
| I/O 与调度 | 单一控制状态所有者；将 SMU 写队列、GPU 回退 helper、阻塞鉴权、持久化和高负载 Auto-CO 基准的执行时间与续租路径隔离。设计 IOKit 睡眠通知、应答和唤醒回调接入事件循环的方式 | 测 helper 超时、慢订阅者、基准满核、配置落盘、睡眠与退出同时发生。记录 tick 间隔 p99/最大值、租约最小余量，受控运行中意外失租为零；重复/晚到回调不能复活已取消操作 |
| 单机切换 | 先以同一录制输入在隔离路径运行，再做单一写入者切换。保留 Swift v2 发布物及回退演练结果 | 现有 `--observe` 仍争用同一 socket 锁，`--status-only` 会调用 GPU poll，`--once` 可写 legacy 状态。影子验证优先回放同一输入，避免双 daemon、重复 GPU 映射及受采样时刻影响的伪差异 |

若纯 AppKit 已满足双进程预算、后台租约与错误恢复也达标，保留 Swift 后端可以直接发布 UI 升级。若后台仍超预算，先区分 RUSD 映射、helper、编码、堆和框架常驻的贡献，再用带真实协议和遥测的 Rust 原型测净收益。若另有长期维护 Rust 控制核心的目标，可作为独立立项理由。[GPU 采集与降级](../Sources/thinkbook-controld/GpuPoller.swift) · [daemon 生命周期](../Sources/thinkbook-controld/main.swift)

## 五、原型的验收与停止条件

| 场景 | 操作 | 记录与判定 |
|---|---|---|
| 冷启、菜单栏 | 固定签名 release、菜单栏模块、历史开关、电源、显示器/Hz、系统外观和桌面负载。新进程静置两分钟，分别测默认与全模块 | 运行映像 UUID、同一时刻 App/daemon 的 footprint、CPU 时间差、唤醒次数，以及 1 Hz tick 数据。原案菜单栏 <25 MB、空闲 CPU <0.5% 作为首轮目标 |
| 真实窗口与弹窗 | 分开测 HUD、资源弹窗、概览四图的 30 分钟窗口、历史页的近 7 天查询、逐页遍历，再做十次开关窗；在关窗后 60 秒和 5 分钟采样 | 每场景至少三轮，记录中位、峰值和重复开关后的增长趋势；资源弹窗 CPU <1.5%、全页 <50 MB 为原案目标。用 vmmap 的脏页与分配栈定位新驱动池。合法的大数据导出、位图分配可以进入 MALLOC_LARGE，单独看该分区是否为零会误判 |
| 成本与连续性 | 固定历史数据量，执行缩放、悬停、风扇草稿编辑、CPU 试运行界面重开、进程排序和诊断导出。另测多屏录屏授权/拒绝、显示器插拔、休眠唤醒 | 记录输入响应及主线程阻塞，核对趋势图缺测、历史连续性、草稿、恢复通知和实际显示模式，比较操作前后 P-state 轨迹与对照。长跑至少覆盖原报告的两小时窗口 |
| 发布预算 | 同一采样点相加 App 与 daemon 的 `phys_footprint`，报告稳态和峰值，另列短时 helper、导出及探测峰值 | 产品目标使用原报告“总量 <100 MB”。建议明确采用十进制字节，即 **100,000,000 B（95.37 MiB）**；原计划的双进程 <60 MB 单列为更严格目标。由实测决定开放单进程全页迁移、继续压缩缓存，或验证独立控制台 |

采样时用 `sample <pid> 1` 的 Binary Images 核实运行 UUID，与 `xcrun dwarfdump --uuid <release可执行文件>` 对应；用 `vmmap -summary <pid>` 记录分区，CPU 取进程用户态加内核态时间增量除以墙钟间隔。堆栈日志只用于根因定位，常规性能对照关闭该选项。整理脱敏输入和摘要，保留原始计量单位。由此可在 UI 原型完成时作出发布决策，也能给任何后端改写提供同口径基准。
