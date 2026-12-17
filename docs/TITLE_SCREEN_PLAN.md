# 标题画面里程碑计划（P4 入口 + P5 窗口，LEC 自写设计）

2026-12-17。基线 Horizon 654c3bc + P1–P3（见 IOS_PLATFORM_ANALYSIS.md）。
方法：静态追踪上游入口/资源加载/winit 0.30.13 iOS 源码 + P4 草案本机
`cargo check`（Linux 无 Apple SDK，C 库占位口径同前）。**未链接、未上
真机、未验证画面。** 不参考其他启动器实现，不含 Mojang 文件。

## 大白话结论

1. **标题画面不用自写状态机**：上游已有“世界资源不存在时可交互的标题”
   （`StartupMenu` + `Loading`），普通启动只是过渡态。title-only 的本质是
   让它成为终态，掐掉它前后的硬失败：窗口前的 `registries.json`、并行的
   core 表加载、失败后约 1 秒退出。
2. **谁拥有 App 已被 winit 源码定死**：winit iOS 的 `run_app` 自己调用
   `UIApplicationMain` 且永不返回，UIKit 先启动过它就 panic。所以“Swift
   启动器界面点按钮再调引擎”（方案 B）不可行。里程碑用方案 A：Rust/winit
   拥有 main 与唯一事件循环，循环内薄状态机 Shell → Engine → Error，
   UIKit 状态页/文件选择器作为同 run loop 里的窗口/模态页，资源确认后
   同一进程内切到引擎 handler。方案 C（自写平台层顶替 winit Window）是
   产品化候选，补丁面大一个量级，不挡标题画面。
3. **P4 草案已写并通过 iOS check**（`engine/patches/0004-*.patch`，未验证）：
   库入口 `ClientLaunch`/`prepare_client`/`start_result` + title-only 分叉。
   P4b/P4c 草案已补（0005/0006，iOS check 过），还差外壳改造与 P5，才能真机跑。

## 入口设计（P4）

桌面链：`horizon-game main → guest_stack::run_main → horizon_game::main
（菜单外观、prepare、mod-host main_with）→ entry::start → game::run_with
→ run_loading → EventLoop::run_app`。iOS 不能照搬的点：

- **guest stack**：现有入口要求主线程约 136 MiB 栈，iOS arm64 无换栈
  分支，不足直接 `exit(1)`。库入口不调 `prepare_main`；无 guest 时该
  要求不成立，引擎自身递归深度只能真机证实。
- **prepare()**：依赖 `current_exe`+argv+cwd+环境变量推导 home，iOS 全错。
  库入口显式传三个绝对路径：`resources`（资源根）、`game_dir`（可写，
  saves/options/缓存；引擎会把它设为进程 cwd）、`home`（日志/崩溃报告）。
- **mods**：空包不等于不扫——`run_with` 仍枚举 game_dir 的 mods 并现场
  读包，且 registration data 读 `registries.json`。title-only 整段跳过
  mods 选择/注册/seal；完整启动的 mods 关闭开关是 P4b 的事。
- **exit**：入口层 exit 点（prepare 失败、start 错误、RESTART、holder、
  wasm 编译子进程等）库入口一律改错误返回或不编。错误类型沿用上游
  `Box<dyn Error>`（无 anyhow），FFI 层映射成字符串。
- **契约**：`run_client(options) -> Result<()>` 只能在进程 main、主线程、
  `UIApplicationMain` 之前调用一次；成功进循环后不返回，`Err` 只表示
  进循环前失败。引擎大量 OnceLock（hooks seal、runtime environment、
  logging、menu style）决定**一次进程只启动引擎一次**，错误页提示重启
  App，不承诺热重启/回启动器再启动。

分层（为什么不能只放一个 crate）：`Startup`/`Options` 构造只能在
horizon-client；platform 回调在 mod-api，client 不能依赖 mod-host（反向
依赖）；horizon-game 是唯一汇合点。

- **P4a（草案已做，horizon-client）**：`entry::ClientLaunch` +
  `prepare_client`（绝对路径校验、资源目录存在校验、title-only 直接构造
  Options 不读进程状态）；`start` 拆 `start_result` 内核（错误返回，桌面
  包装保持报告+退出码语义）；iOS 跳过 power 采样线程。
- **P4b（草案已做，0005）**：`install_host() -> Result` +
  `start_without_code`（空 Runtime + no-op CodeRuntime）；iOS 不编
  mod-wasm/libloading/native_libraries，`main_with` 仅非 iOS。
  mod-host iOS check 通过（占位 C 口径）——wasmtime/rustc 1.97 挡路已除。
- **P4c（草案已做，0006）**：`run_client` 校验 manifest（完整模式，
  title-only 放行）→ LEC 自备最小 style 占位（中性面+LEC 强调色、
  fonts=None 用资源字体，不用平台 theme）→ `prepare_client` →
  `start_without_code`。game iOS check 通过。字体仍是占位：boot 文字
  靠资源字体，LEC 自备字体后补。
- 前置探针实测（2026-12-17，占位 C 口径）：horizon-theme iOS check
  通过；horizon-mod-host / horizon-game 在编译前就被挡住——mod-wasm
  无条件拉 wasmtime/cranelift，要求 rustc 1.97 > 基线钉住的 1.95。
  这实证 P4b 的 cfg 排除（iOS 不编 wasm/native 动态加载）是硬前置，
  不是优化项。

## title-only 最小资源需求

完整启动三关（几乎全是 Result 错误，panic 是例外）：

0. 窗口前 manifest 检查（`horizon-resources.json` 存在/合法）——不查表；
   缺失走独立无资源窗口（iOS 必须在进循环前拦掉，它吃唯一 EventLoop）。
1. 窗口前无条件读根目录 `registries.json`，缺失即 Err，**标题根本不
   出现**。这是最容易被忽略的一关。
2. 并行加载：UI 包先好标题先上屏，core（facts/注册表/物品/模型/碰撞/
   gameplay/light/motion/creative 等）失败发 `Done(Err)`，标题最多闪现
   首帧或 1 秒（`TITLE_FRAME_WAIT`）后退出。

title-only 跳过：core 全部、rest 线程、GameCpuResources、pack 组装、
音频（标题过渡态本来无声，`Audio` 在 handoff 才建）、mods 注册链。
硬依赖只有菜单包：GUI 图集 + panorama + splashes + 语言/metadata +
Settings（缺文件用默认值）。

资产类别（只碰 `assets/`，缺图多为静默不画、不报错）：

- logo 与 GUI sprite（按钮/图标等）及其 `.mcmeta`；
- 字体 `font/default.json` + 字页/unihex——**缺字体不报错但文字全
  不可见**，是标题可读性的硬门槛；
- panorama 六面（失败降级灰色立方体，占位图尺寸合法即可用）；
- 语言 `lang/en_us.json` 等（Horizon 自有字符串编译进二进制）；
- splashes 可无；options.txt 缺失用默认值（路径须可写）。
- 内存提醒：完整图集扫 11 个纹理目录约 144 MB，标题只用一小部分；
  第一版先用完整图集换正确性，真机测内存后再瘦身。

结论：**零资产可做上屏冒烟**（boot/无资源画面，winit+Metal 通路验证）；
**标题里程碑至少 gui+font+lang**（panorama 可占位/灰色）。21 张数据表
title-only 一张都不需要——这正是先冲标题、数据表并行研究的依据。

草案实现（0004）：`Options.title_only`（仅库入口设置）→ `run_with` 在
manifest/注册链之前分叉（放行缺 manifest，目录不存在由库入口先拒）→
loader 只跑 `UiResources::load + with_splashes` 直读给定根目录（不做
pack/mods 根解析）→ 新终态消息 `LoaderMsg::TitleOnly`（`loaded` 恒
None，永不 handoff，channel 关闭不误报 panic）→ 菜单门控：不排队进
世界/服务器、资源包重载禁用。未门控：Realms/mod browser 等网络动作、
建世界等子画面对注册表的深层触达（应直接禁用，不要赌）。

## 窗口与共存（P5）

普通路径天然单循环单窗口：`run_loading` 先起 loader 线程，`resumed`
建窗+boot renderer，资源就绪同循环同窗口交接 `Game`。形状对 iOS 是
对的。必修清单：

1. **建窗尺寸与方向**（用户要求 2026-12-17：**启动器锁竖屏、进游戏
   横屏**）：现状传 1280×720 logical，iPhone 横屏约 850×390 pt，窗口
   远超屏幕、surface 近 4K；fullscreen 属性救不回来。iOS 不传
   inner_size（或传屏幕 bounds）。方向分工：外壳状态页/AppDelegate
   `.portrait` 锁竖屏；引擎窗口（loading 与 game 两处 resumed）经
   winit `WindowAttributesExtIOS::with_valid_orientations(Landscape)`
   锁横屏（0007 草案，winit 把它映射到其 VC 的
   supportedInterfaceOrientations 并 attemptRotation）。Info.plist
   必须同时列 Portrait + LandscapeLeft/Right，否则 iOS 在 App 层
   禁掉一侧。方案 A 下外壳状态的呈现 VC 也须竖屏锁、文件选择器随
   呈现者方向；错误页在横屏上呈现。**进游戏时自动旋转、surface
   尺寸随旋转更新、回外壳转回竖屏均真机待验**；尺寸口径不一致
   （inner_size 扣安全区、Resized 是全屏 bounds），刘海遮挡 LEC 在
   UI 层处理。
2. **exit() 是空操作**：winit iOS `ActiveEventLoop::exit` 只打 warn。
   上游所有结束（建窗/renderer 失败、加载错误、Quit、关窗保存完成）
   都靠它，iOS 上会冻在最后一帧。全部改状态转移（错误页/回外壳状态）。
   `run_app` 之后的代码（narrator stop、报告、hooks shutdown、日志
   flush）在 iOS 是死代码，保存/清理靠生命周期回调。
3. **触控最小翻译**：winit iOS 投递 `WindowEvent::Touch`，上游零处理；
   cursor grab/warp iOS 不支持、`captured` 恒 false，触控不能挂鼠标
   视角链。标题“能看不能点”与“能点”差这一层（touch → 菜单鼠标语义）。
4. **生命周期**：winit 映射 DidBecomeActive→Resumed、WillResignActive
   →Suspended（来电也触发，不等于后台）、MemoryWarning→
   `memory_warning`、后台只给 Occluded。上游 `suspended`/
   `memory_warning` 没实现。P5 补：suspended 停画+清输入（不做重存档）；
   进后台同步存档/flush 是唯一可靠存档点（通知当下做，配
   beginBackgroundTask）；resumed 清停画与帧计时、surface 按实测决定
   是否重建；memory_warning 先诚实记录+清自有缓存。
5. **redraw 节拍未证实**：winit 建窗时 Metal-backed 判断恒 false，
   `request_redraw` 走 setNeedsDisplay→drawRect。可能照常工作，但帧
   节拍/present 上屏是真机第一测量项，不预设好坏。
6. **lec-bridge 契约改向**：现注释“外壳拥有 UIApplication”与 winit
   现实冲突。改：Swift main（去 `@main`）做启动前准备后交控制权给
   Rust；Rust→Swift 回调表（呈现文件选择器、security scope 开关且
   引擎读取期间保持打开、错误页、background task、剪贴板）。
   生命周期不需要 Swift 转发（winit 自己收通知）。

## 验证顺序

1. ~~探针 horizon-theme~~（已过）；~~mod-host/game iOS check~~（P4b/P4c 后已过，占位口径）。
2. ~~外壳入口改造（方案 A 状态机）~~ + ~~桥静态库链接进 App~~（Skeleton #11 全绿，lec-bridge 真链入）。
3. 引擎链入（2026-12-17 已备，CI 待验）：lec-bridge `engine` feature 依赖打补丁的 horizon-game `run_client`（default-features 关：音频/手柄/extras 不进；system-allocator 关 mimalloc 全局分配器，但 libmimalloc-sys 仍无条件编译链接），ENGINE_NOT_EMBEDDED 返回只剩 shell-only 构建。ci/prepare-upstream.sh 克隆固定基线+打 0001–0007 到 engine/upstream（gitignored；cargo 解析 workspace 就需要它在，shell-only job 也要先备）；ci/build-engine-app.sh 编引擎静态库、用 rustc 报的 native-static-libs 链接 App、nm 验 _lec_app_main 与 run_client 符号；手动 workflow engine-app.yml（缓存失败也存）。根 Cargo.toml 镜像上游 [patch.crates-io]（wgpu-hal/naga/libmimalloc-sys 指 third_party），否则会静默链未打补丁的 crates.io 版——上游 wgpu-hal 补丁含 Metal 崩溃修复。resources 未选时引擎跑 LEC 自有空目录（零资产 boot 冒烟），picker 循环内接线未做。主线程栈：库入口不调 prepare_main（无 guest），引擎递归深度真机待测。
4. 零资产上屏冒烟：boot 画面 + redraw/present 测量 + 回前台 surface。
5. 合成最小资产目录（自制 PNG + 最小 font/lang，不用 Mojang 文件）
   桌面/真机验 title-only 不退出、菜单可点（触控翻译后）。
6. 真资产标题画面：内存、启动阻塞段（resumed/finish 同步建 renderer
   在主线程）、watchdog。

仍未验证：引擎 App 真 Mac 链接（engine-app workflow 首跑）、C 库真 SDK 编译（mimalloc/ring）、Metal surface、
主线程栈深度、图集真实内存、IME 事件形态、标题子画面深层触达。
