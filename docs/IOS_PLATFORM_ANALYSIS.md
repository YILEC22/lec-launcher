# Horizon 固定基线 iOS 平台条件分析（LEC 自有方案）

基线：`engine/UPSTREAM.toml` 的 654c3bc08bc45b3c138fefdc239d63f5cc3bf32b。
方法：先静态阅读（预期卡点一节），2026-12-17 用户同意后本机实测（文末实测一节）。
GitHub macOS 探针仍待分到机器；本机无 Apple SDK，实测口径见文末。
不参考、不搬用其他启动器的补丁。

## 预期卡点（按探针顺序）

1. **剪贴板 arboard（horizon-client-input）**：依赖只排除了 Android
   （`cfg(not(target_os = "android"))`，还带 wayland-data-control feature），
   `clipboard.rs` 全部系统剪贴板代码同条件。iOS 会被误伤：arboard 无 iOS 后端。
   好消息：Android 分支已有完整的进程内回退（copied 文本），接口不缺。
2. **键盘扩展（horizon-client-input + horizon-client）**：`keybinds.rs` 的
   `modifier_supplement`（key_without_modifiers）与 `scancode` 扩展、以及
   `window_handler.rs` 的 layout_key，条件都是 `not(android)`。winit 0.30 在 iOS
   是否提供这两个扩展需探针确认；若不提供，Android 分支（logical_key / 0）可直接
   作为语义回退。
3. **wgpu 后端 feature 统一（render / client-lib / client 三处 + horizon-hdr）**：
   三处都无条件 `vulkan+metal`，且 `cfg(not(macos))` 再加 `gles`；horizon-hdr
   无条件 wgpu vulkan、`not(macos)` 拉 ash，源码 Vulkan interop 也多为
   `not(macos)`。iOS 因此同时命中 vulkan/gles/ash。Cargo feature 是全图统一的，
   只改一处没用，四处必须一起收窄；`gfx.rs` 等 `not(macos)` 的 Vulkan 分支
   （如 native_multi_draw_limit）也要同步改条件，否则引用不存在的 hdr 函数。
4. **入口与进程模型（horizon-client entry / mod-package）**：holder 已正确排除
   非桌面平台，但 `prepare()` 仍用 `current_exe + args_os` 构造 LaunchArguments，
   且多处 `process::exit`；mod-package 有自拉起子进程路径。iOS 单进程 App 不能
   照搬：需要 LEC 自己的库入口，把资源目录/选项作为参数传入，错误以返回值
   交给外壳，而不是 exit。标题画面里程碑应绕开 mods/holder 全链。
5. **窗口/输入语义（winit）**：ApplicationHandler::resumed 建窗的形状对 iOS
   基本可用（Wayland/Windows 扩展都有正确 cfg），但 fullscreen/with_active/
   cursor grab/warp 是桌面语义，iOS 上多为无操作或失败回退；`captured` 依赖
   set_cursor_grab 成功，触控不能靠它。引擎无游戏内触控处理（window_handler
   只有测试里的 TouchPhase），触控层必须 LEC 自写并注入引擎输入接口。
6. **默认 features**：client 默认 audio(cpal)+controllers(gilrs+dualsense)+
   horizon-extras。dualsense 已有 iOS stub、narrator 无 iOS 时返回 Unsupported
   （安全），threads 大量 `target_vendor=apple` 且 process_memory 有 iOS 分支，
   是好迹象。探针已用 --no-default-features + system-allocator（避开 mimalloc C
   库）；cpal/gilrs 后续单独探针，不要混进第一轮。
7. **其他依赖待探针证实**：cap-std/cap-fs-ext、fs4、rustix(unix)、ureq tls、
   wasmtime（mod-wasm，JIT 在 iOS 不可行，pulley 解释器是唯一可能，第一版应关）。

## LEC 最小适配方案（自写，补丁集形态）

原则：补丁只改平台条件与入口，不改游戏逻辑；每个补丁一个主题、能向上游解释；
条件统一用“桌面”正向枚举或 `any(macos, ios)`，不再用 `not(macos)` 误伤。

- P1 clipboard：arboard 依赖与系统剪贴板代码收窄为桌面三平台；iOS 先用进程内
  回退，之后 LEC 外壳用 UIPasteboard 经桥接注入（不进引擎补丁）。
- P2 keyboard：modifier_supplement/scancode 按 winit 实际 iOS 支持决定；
  不支持则 iOS 走现有 Android 语义回退分支。
- P3 wgpu：四处 manifests 一起改——Apple 平台只 metal，vulkan/gles/ash 限
  非 Apple；hdr 的 Vulkan interop 条件从 `not(macos)` 改为非 Apple，调用方同步。
- P4 entry：新增库入口（参数：资源目录、选项、只到标题模式），桌面 main 不动；
  iOS 不编 holder/子进程路径，exit 改错误返回（仅入口层）。
- P5 window：iOS 跳过 cursor grab/warp/fullscreen 桌面语义，resumed 只建窗+
  renderer；生命周期（suspend/resume、内存警告）由 LEC 外壳转发。
- 触控、文件、账号、界面全部在 LEC 自有层，不进引擎补丁。

## 验证顺序

探针分到 Mac 后先看 15 crate 原始结果对账本文预期 → 按 P1–P3 做条件补丁重探
input/render → P4/P5 入口 → 静态库链入外壳 → 真机标题画面。编译通过不等于
能跑：链接、Metal surface、内存都只能真机/CI 证实。

## 实测结果（2026-12-17，本机 Linux，用户同意试编上游）

环境：Linux、Rust 1.95.0、`aarch64-apple-ios`、`cargo check --locked
--keep-going`、探针同清单/同 features（client/client-lib
`--no-default-features`，threads/client `system-allocator`）、
`CARGO_BUILD_JOBS=2`、无 Apple SDK/Xcode。未出现超时或 OOM（单 crate 最长
约 7 分钟，多数时间在依赖与 mod-vocab 上）。

三轮口径，必须分清：

1. **原始轮**：4/15 过（core、simd、assets、chunk-store）。其余 11 个全被
   `libmimalloc-sys` 的 build script 挡住（cc-rs 找不到 `xcrun`）——这是本机
   无 SDK，不是引擎错误；但也证实 `system-allocator` 是空 feature，mimalloc
   仍是无条件依赖，Mac CI 上它会真编 C，结果待定。render 起另有 ring 同样
   因无 SDK 失败。--keep-going 同时暴露两个真 cfg 错误（下）。
2. **占位 C 编译器轮（未打补丁）**：只为测 Rust 层，C 编译调用被占位脚本
   直接产出空文件（不证明任何 C 库能编）。10/15 过；input/render/gameplay/
   client-lib/client 失败，错误只有两组：wayland-backend 5 个错误（arboard
   wayland feature 误伤 iOS）和 horizon-hdr 14 个 Vulkan hal 不存在。
3. **P1–P3 补丁后（同占位口径）**：**15/15 全部 cargo check 通过**，含
   horizon-client（`--no-default-features --features system-allocator`）。
   中间步骤也实测确认：只打 P1 后 input 暴露 winit `modifier_supplement` /
   `scancode` 在 iOS 不存在（P2 的依据）；打完 P3 后 render 过。桌面侧
   只复查了宿主 `cargo check -p horizon-hdr` 通过，其余桌面回归未跑。

逐 crate（原始 / 占位未补丁 / 补丁后）：

| crate | 原始 | 占位未补丁 | P1–P3 后 |
|---|---|---|---|
| horizon-core | pass | pass | pass |
| horizon-simd | pass | pass | pass |
| horizon-threads | SDK(mimalloc) | pass | pass |
| horizon-world | SDK | pass | pass |
| horizon-protocol | SDK | pass | pass |
| horizon-assets | pass | pass | pass |
| horizon-items | SDK | pass | pass |
| horizon-command | SDK | pass | pass |
| horizon-chunk-store | pass | pass | pass |
| horizon-client-core | SDK | pass | pass |
| horizon-client-input | SDK+wayland | wayland | pass |
| horizon-client-render | SDK+ring+wayland+hdr | wayland+hdr | pass |
| horizon-gameplay | 同上 | wayland+hdr | pass |
| horizon-client-lib | 同上 | wayland+hdr | pass |
| horizon-client | 同上 | wayland+hdr | pass |

预期对账：剪贴板、键盘扩展、wgpu/hdr 三处预期全部命中且只有这三处
（在关默认 features 的口径内）；cap-std/fs4/rustix/ureq 等待证实依赖在
check 阶段没有报错。补丁在 `engine/patches/`（0001–0003 + 说明），已验证
能干净应用到基线干净副本。

仍只能等 Mac CI / 真机：mimalloc、ring 等 C 库用真 SDK 编译；全部链接
（check 不链接，符号/框架问题看不到）；默认 features（audio cpal、
controllers、extras）与 wasmtime；P4 入口、P5 窗口、触控；Metal surface、
生命周期、内存。**15/15 check 通过不等于能链接、能上屏或能玩。**
