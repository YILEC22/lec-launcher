# LEC 引擎平台补丁（P1–P3）

基线：`engine/UPSTREAM.toml` 的 Horizon 提交
`654c3bc08bc45b3c138fefdc239d63f5cc3bf32b`。补丁由 LEC 根据本机探针的
实际错误自写，只改平台条件，不改游戏逻辑；不参考其他启动器的补丁。
Horizon 原代码为 LGPL-3.0-or-later，补丁文件含上游上下文行，分发时按上游
许可证处理（最终许可证安排待定，见 docs/DECISIONS.md）。

应用（在固定基线的上游副本里，按顺序）：

```sh
git apply 0001-clipboard-ios-in-process.patch
git apply 0002-keyboard-winit-extensions-ios.patch
git apply 0003-wgpu-apple-metal-only.patch
```

2026-12-17 已验证三张补丁能干净应用到基线干净副本（12 文件）。

- **0001 clipboard**：arboard 依赖与系统剪贴板代码排除 iOS（原条件只排除
  Android，arboard 的 wayland-data-control 在 iOS 上把 wayland-backend 拉进来
  并编译失败）。iOS 先用上游已有的进程内回退；系统剪贴板以后由 LEC 外壳经
  桥接注入，不进引擎补丁。
- **0002 keyboard**：winit 0.30.13 在 iOS 上不提供 `modifier_supplement` 与
  `scancode` 扩展（探针实测 unresolved import）。iOS 走上游已有的 Android
  语义回退（不学习布局、layout key 用 logical_key、物理键 raw code 为 0），
  含 horizon-client 的 window_handler 调用点。
- **0003 wgpu**：render / client-lib / client 三处 manifest 去掉无条件
  vulkan+metal，改为 Apple 只 metal、非 Apple vulkan+gles；horizon-hdr 的
  wgpu vulkan + ash 限非 Apple，其源码里表示“Metal、无 Vulkan”的
  `target_os = "macos"` 全部改 `target_vendor = "apple"`，调用方
  （gfx.rs 的 Vulkan multi-draw 分支、surface_setup 的 Vulkan 开设备路径）同步。
  原错误：horizon-hdr 14 个 `wgpu::hal::api::Vulkan` 不存在。

未包含：P4 入口/进程模型、P5 窗口语义、触控、音频/手柄默认 features、
wasmtime。实测范围与限制见 docs/IOS_PLATFORM_ANALYSIS.md 的实测一节——
本机 Linux 无 Apple SDK，C 库（mimalloc、ring 等）没有被真编译，链接与
运行完全未验证。

## 草案（未验证）

- **0004 entry/title-only（草案）**：P4a 库入口（`ClientLaunch` /
  `prepare_client` / `start_result`，错误返回不 exit）+ title-only 分叉
  （跳过 manifest/mods 注册链，loader 只载菜单包并以 `LoaderMsg::TitleOnly`
  为终态，菜单拒绝进世界/重载资源包）。2026-12-17 本机
  `cargo check -p horizon-client --no-default-features --features
  system-allocator --target aarch64-apple-ios` 通过（占位 C 口径）；
  已验证能与 0001–0003 一起干净应用到基线。**未链接、未运行、未上真机**。
- **0005 mod-host 无 code 启动（草案，P4b）**：安装部分抽
  `install_host() -> Result`（桌面 `main_with` 保持报告+退出）；
  `start_without_code` 空 Runtime + no-op CodeRuntime 调 `start_result`；
  iOS 不编 horizon-mod-wasm（wasmtime）与 libloading/native_libraries
  （动态加载），`main_with`/`compile_child` 仅非 iOS。iOS check 通过
  （占位 C 口径，`--no-default-features --features system-allocator`）。
- **0006 game run_client（草案，P4c）**：horizon-game 对外
  `run_client(ClientLaunch) -> Result`：完整模式先校验
  `horizon-resources.json` manifest（title-only 放行资产子集）→ LEC
  自备最小菜单 style 占位（中性面 + LEC 强调色、无自带字体，不用平台
  theme）→ `prepare_client` → `start_without_code`。iOS check 通过
  （同口径）。0001–0006 已验证一起干净应用到基线（21 文件）。
  **未链接、未运行、未上真机**；还差 P5 窗口清单与外壳入口改造，
  见 docs/TITLE_SCREEN_PLAN.md。
- **0007 window/touch/exit（草案，P5）**：iOS 建窗不传桌面
  1280×720 logical 尺寸与 fullscreen（窗口即屏幕，loading 与 game
  两处 resumed）；`EventLoopCtl::exit` 在 iOS 改为记录请求，
  `Loading::about_to_wait` 转 terminal 状态（停 redraw/输入、Wait，
  不再冻帧轮询；错误页经桥接回调呈现待引擎链入 App）；引擎窗口横屏锁（`with_valid_orientations(Landscape)`，
  loading 与 game 两处；启动器外壳竖屏锁在 ios/ 侧，Info.plist
  两侧都列）与标题菜单最小触控翻译（单指 Touch → CursorMoved + Left 按下/释放，只进
  菜单鼠标语义，不挂游戏内视角链）。2026-12-17 本机
  `cargo check -p horizon-client --no-default-features --features
  system-allocator --target aarch64-apple-ios` 通过（占位 C 口径，
  无警告）；0001–0007 已验证一起干净应用到基线。
  **未链接、未运行、未上真机**；生命周期（suspended/后台存档/
  memory_warning）、redraw 节拍、Game 侧 exit 终态与游戏内触控
  仍未做，见 docs/TITLE_SCREEN_PLAN.md。
- **0008 renderer future boxed**：`loading_renderer`/`build_renderer`
  的 `Renderer::new` future 用 `Box::pin` 放堆上。2026-12-17 真机首启
  实测主线程栈溢出（EXC_BAD_ACCESS Stack Guard，崩在
  loading_renderer，约 0.3 秒、零帧）；主修在 lec-bridge 自写
  aarch64 大栈切换（mmap 256 MiB、同主线程切 sp 进引擎），本补丁是
  双保险，减小 renderer 构造的栈占用。
- **0009 title-only 可见占位 + boot 阶段日志**：2026-12-17 真机
  第二版实测横屏黑屏——零资产路径本来就画纯黑（boot 黑填充 +
  无字体，gui 到达后空全景仍黑），黑屏无法区分「帧没上屏」与
  「画的就是黑」。title-only 时改画 LEC 自写占位（酒红底 + 金色
  矩形条 + 金框，`batch.fill` 白精灵染色，不需字体资产），gui
  到达前后都画；同时 resumed / renderer 建成（含 surface 与
  window 尺寸）/ 首帧 render Ok 三个阶段经桥接设的 `LEC_BOOT_LOG`
  环境变量追加进 `lec-boot.log`。Info.plist 同轮开文件共享，
  日志可从文件 App 导出。
  同补丁在 loading `resumed` 建窗后经桥接
  `lec_shell_present_launcher` 呈现竖屏红金启动页（方案 A：同
  run loop 内模态，点「进入游戏」dismiss 露出横屏引擎占位；
  启动页含 logo/标题/资源状态/选自备资源文件夹/进入入口，
  LEC 自写界面）。资源选择目前只存 bookmark 并更新状态文案，
  引擎 title-only 不读该文件夹，内容校验未做。
- **0010 iOS Metal backend order**：2026-12-17 真机第三版实测全黑屏，
  `lec-boot.log` 显示 renderer 失败为「No Vulkan or OpenGL graphics
  driver found … Vulkan surface / OpenGL surface 均无法创建」。根因：
  0003 已把 Apple 的 wgpu 编译成只含 Metal，但运行时
  `backend_order` 只对 `os == "macos"` 走默认后端，iOS（`os == "ios"`）
  落到 Auto 的 Vulkan+GL，两个后端都没编进包，surface 必失败。本补丁
  让 iOS 无条件只试 `Backends::METAL`（含 `WGPU_BACKEND` 已设时），
  并同步一致性：`backends_name` 认 Metal、`NO_GPU_DRIVER` 的 Metal
  文案扩到 `target_vendor = "apple"`、`vulkan_req` 的 Vulkan 收集限
  非 Apple；gfx 测试新增 iOS 断言（所有 GraphicsApi 的
  `backend_order` 与 `device_search` 都只有 Metal）。
- **0011 真标题资源接通（占位只在无字体时）**：0009 的占位在
  title-only 时无条件画，会盖住真标题。本补丁在 `StartupMenu::new`
  按资源根下 `assets/minecraft/font/default.json` 是否存在决定
  `lec_placeholder`：无字体（零资产）画酒红金条占位，有字体则
  落回上游真标题绘制。资源根由外壳在引擎启动前解析已存 bookmark
  传入（启动页选文件夹、重启 App 生效，引擎一次进程只启动一次）；
  启动页按字体/语言/全景/界面四类校验并明示缺项。资源形态与
  在线下载评估见 docs/RESOURCES.md。
- **0012 注册输入源的 tick 移动**：上游 `InputSource` 已让注册源
  回答 holds/look/frame（手柄同路），但游戏 tick 的移动
  `input_move_for_tick` 只问内部手柄适配器，注册源能转视角、能
  按按钮、走不了路。本补丁在有注册源时让 tick 改问源的
  `move_vector`，形状与手柄一致（八方向键、外部服务器走
  heading、muted 时静止）。LEC 触控层经此注入摇杆，设计见
  docs/TOUCH.md。
- **0013 离线体型 + 完整启动失败面**：`ClientLaunch.player_slim`
  （离线角色卡经典/纤细）线程到 `Options.player_slim`，本地玩家
  默认皮肤按体型选同角色 slim/wide 变体
  （`tab_list::default_skin_model`；世界内皮肤与本地预览两处，
  他人不动，账号/下载皮肤仍优先；自定义皮肤文件未接通）。
  同时完整启动失败不黑屏：loader 失败/成功写 boot log，
  loading renderer 创建失败经 `horizon_threads::lec_present_error`
  报到外壳错误面（bridge ERROR 状态 + present_error +
  `lec-last-error.txt`），`lec_boot_log` 提为 `pub(crate)`。
  模式判定（完整根 → 完整启动、缺项 → title-only 并在 boot log
  列缺什么）与设备端组装在 bridge/外壳侧，见
  docs/ENGINE_FULL_START.md。编号说明：0012 留给触控线，本补丁
  用 0013；已验证 0001–0012 后顺序应用干净（0012 只动
  play_input.rs，与本补丁无同文件冲突）。
- **0014 进游戏链深审计修复**（2026-12-18）：① Game 阶段菜单/标题
  触控转鼠标左键（0007 只在 Loading 阶段转，handoff 后标题/暂停/
  死亡/容器菜单点不动，进世界成了和资源加载赛跑）；游玩中不转，
  触控归外壳 overlay。② 注册输入源按钮边沿派发：`holds()` 原先
  没有消费者，overlay 的跳/潜行/疾跑/攻击/使用/背包/丢弃/副手
  全是死的；`input_frame` 每帧边沿检测后经 `mapped_key`/
  `mouse_mapping`（Source::Pad）派发，另加 key.pause（Escape 边沿）
  与 key.hotbarNext（hotbar_step）。③ loader 失败除 boot log 外经
  `lec_present_error` 弹错误面并写 last-error，不再冻结标题屏。
  ④ iOS 上 missing_resources 直接返回 Err 给 bridge 错误面，不进
  no-resources 窗口（其 exit 在 iOS 是空转标志且被启动页盖住）。
  已验证：0013 之后顺序应用干净（reverse check 通过）；未编译
  上游整仓、未上真机。
- **0015 Loading 收尾通知**（2026-12-18）：Loading→Game handoff 时经
  `lec_engine_ready` 通知外壳（启动页盖住引擎窗口，加载完成原先
  静默无提示）；finish 返回无 game / 失败时立即 `lec_present_error`
  + boot log，不再静默退出或等 run_client 返回才报错。已验证：
  0014 之后顺序应用干净（reverse check 通过）；未编译上游整仓、
  未上真机。
- **0016 旧 prepare 合成**（2026-12-19）：用户自备根是旧版 prepare
  产物，`block-behaviours.json` 缺新键 `fluid_state_definitions`，
  引擎硬失败「re-run horizon-prepare」。该表由已校验的 vanilla
  流体注册表确定性决定，缺键时内存合成（present 但损坏仍报错）；
  同理旧碰撞表缺 `canonical` 标识时按几何（空/整块）重绑。
  behaviours 快照 VERSION 6→7。未上真机。
