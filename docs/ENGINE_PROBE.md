# 引擎 iOS 编译探针

状态：探针已定义，**尚未运行过**。本文不声称任何 crate 能编过、CI 是绿的、或真机能跑。

## 这是什么

第一轮只测量、不移植：把固定的 Horizon 上游基线在 macOS runner 上逐 crate
`cargo check --target aarch64-apple-ios`，单项失败不中断，全部结果汇总成表。
目的是拿到一张「卡点地图」，再决定移植层的形状（fork / 补丁目录 / 自有适配
crate），而不是凭感觉动手。

基线固定在 `engine/UPSTREAM.toml`：`horizon-rust/horizon` 的 `main` 在
2026-12-17 只读核查时的 HEAD，提交 `654c3bc08bc45b3c138fefdc239d63f5cc3bf32b`
（2026-12-16T17:51:44Z）。CI 只克隆这个确切 SHA（公开源码的正常依赖获取，
不含任何游戏文件），永不追移动分支——输入会动的探针什么都证明不了。升级基线
要单独提交、写清理由、重跑探针。

核查到的上游事实（固定提交处）：edition 2024、`rust-version = 1.95`、
LGPL-3.0-or-later、无 `rust-toolchain.toml`（所以 CI 自己装工具链）；
`horizon-client` 用 winit 0.30.13、wgpu 30.0.1（vendored wgpu-hal/naga）；
默认 features 为 `audio, controllers, horizon-extras`；存在
`system-allocator` feature 并转发到 `horizon-threads`。

## 怎么跑

- CI：GitHub Actions → **Engine iOS compile probe** → Run workflow。手动触发是
  故意的：它在 macOS runner 上查约 15 个 crate，且预期有失败项，不该挂在每次
  push 上。输入 `strict=0` 可只报告不判红。
- 本地（需要 Mac + Xcode + Rust 1.95 + iOS target；当前 Linux 开发机没有
  cargo/rustc/Swift/Xcode，跑不了）：

  ```sh
  bash ci/fetch-upstream.sh /tmp/horizon
  bash ci/engine-probe.sh /tmp/horizon probe-output
  ```

## 看什么

产物 `engine-probe-<sha>` 里：

- `summary.md` / `results.tsv`：逐 crate 成败与耗时（也写进 job summary）。
  顺序从底层到完整客户端，所以表格直接读作「iOS 能爬到栈的哪一层」。
- `logs/<crate>.log`：完整 cargo 输出。分类失败时按这个顺序看：cfg 平台条件、
  依赖本身不支持 iOS、build script 假设宿主=目标、链接期问题（check 阶段
  大多看不到，见限制）。
- `environment.txt`：工具链、Xcode、SDK 版本——结果只对这个组合有效。

探针选择：`horizon-threads` 与 `horizon-client` 带 `system-allocator`
（先不跟 mimalloc 这个 C 库在 iOS 上打架）；`horizon-client` /
`horizon-client-lib` 用 `--no-default-features`，即第一轮关掉 audio、
controllers、`horizon-extras`，之后各自单独探。`--locked` 保证依赖图就是
上游锁定的那张；若 `--locked` 本身失败，那也是探针数据，先看日志再决定。

## 预期卡点与优先排查清单（思路级）

以下是从固定提交的清单直接读到的、或摸底已知的，**不是运行结果**：

1. **画面库平台条件误伤 iOS（已确认存在）**：`horizon-client` 对 wgpu 无条件
   开 `vulkan` + `metal`，又在 `cfg(not(target_os = "macos"))` 下开 `gles`。
   iOS 不是 macOS，于是三个后端全被要求。预期 client（可能还有 render 相关
   crate）在这里或附近失败；正解是在我们自己的移植层把条件收窄为 iOS 只
   Metal，并验证 vendored wgpu-hal 的 iOS 构建，而不是在探针里偷偷改上游。
2. **剪贴板/桌面小库的平台条件**：同类开发者经验（用户转述，未独立验证）说
   剪贴板库与画面库的 cfg 误伤 iOS 是常见首卡点。排查法：日志里搜
   `target_os` 相关报错与「not supported on this platform」类信息；凡是
   `cfg(not(macos))`、`cfg(unix)`、`cfg(not(windows))` 这种否定式/大类条件，
   都要怀疑它把 iOS 划进了桌面分支。剪贴板、打开浏览器、文件对话框这类功能
   在 iOS 上应由自写外壳提供，引擎侧先 stub 或关 feature。
3. **unix 大类条件**：如 `cfg(unix)` 下的 rustix（process/fs/time）——iOS 是
   unix，但沙盒与可用系统调用不同，编译过了也不等于行为对。
4. **build script**：`horizon-client` 的 build-dependencies 含
   `horizon-game-discovery`、`horizon-mod-api-gen`、`winresource`。build
   script 在宿主跑，但若它按目标 OS 嵌资源或找游戏文件，交叉编译时可能直接
   失败或做出错误假设。日志里先分清失败在 build script 还是 crate 本体。
5. **音频/手柄/模组运行时**：第一轮已关 audio/controllers；cpal 的 iOS 后端
   与 AVAudioSession、gilrs、wasmtime（Cranelift 生成原生代码在 iOS 上不可行，
   理论上要解释器后端）都留到后续单独探，不要让它们污染第一张地图。
6. **runner 资源**：约 80 个 crate 的 workspace 在 7 GB 级 runner 上可能
   OOM 或超时。探针已关增量与 dev 调试信息；若仍爆，先降并行度
   （`CARGO_BUILD_JOBS`）再谈其他。

## 已知限制

- `cargo check` 不链接：符号缺失、框架链接、静态库进 App 的问题全部看不到。
  check 全绿也只是「可以开始谈链接」。
- 不运行任何东西：生命周期、Metal 表面、触控、内存、发热都必须真机验。
- 探针不打补丁。失败行是数据；修复发生在后续移植层，且每处修复应能指回
  某次探针日志。
- 缓存：restore/save 拆开且 save 用 `if: always()`，构建失败也存缓存（同类
  开发者经验，未独立验证；机制本身是 actions/cache 的标准行为）。但 job 被
  超时取消时 always() 步骤不保证跑完，缓存也有仓库级容量上限，target 目录
  可能被淘汰——缓存是加速，不是承诺。
- 自动重排：GitHub Actions 没有受支持的安全自重排方式；让 workflow 循环
  自触发是滥用形态，可能导致 Actions 被禁用。我们用 `workflow_dispatch`、
  有限但宽裕的 timeout、concurrency 防堆积、失败也存缓存来让手动重跑便宜。
  排队太久被取消时，点 Re-run jobs——这是平台的真实限制，写在这里而不是
  用脚本绕。
- 游戏文件检查：`ci/check-no-game-files.sh` 对本仓与探针产物是硬门
  （`*.jar`、`*.class`、存档类文件等）；上游源码树只报告不拦截（那是上游的
  树，我们只编译、不上传它的任何文件）。LEC 不内置、不下载游戏文件；资源
  只能是用户自备文件，且不存在绕过正版验证的路径。

## 骨架的另一半

`.github/workflows/skeleton.yml` 查本仓自己：YAML/TOML/plist/脚本静态检查、
`lec-bridge` 宿主测试 + iOS target 静态库、手写 Xcode 工程的未签名构建。
未签名构建变绿只证明 Xcode 能编外壳，不证明能签名、能装机、能玩。外壳现在
显示「引擎未接入 · 资源未就绪」，文件导入用系统原生
`UIDocumentPickerViewController`（同类开发者转述 SwiftUI 文件选择器在侧载
App 上可能点「打开」没反应，未独立验证；原生选择器绕开该路径，仍需真机验）。
Rust 桥接库尚未链进 App target——先有探针结果，再谈链接方式。
