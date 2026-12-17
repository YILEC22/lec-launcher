# 完整启动：进世界路径、角色卡、设置、设备端组装

2026-12-17 实现稿（副本，未推送、未真机验证）。方案来源
`docs/FULL_START_PLAN.md`；与方案的差异：slim 补丁编号用 **0013**
（0012 留给触控线），组装器直接依赖上游 `horizon-prepare` 的
`facts::assemble`（不抽代码、不自写等价实现）。

边界不变：不内置/不分发游戏文件与表内容；下载仍须正版所有权
验证（国内源）；离线游玩免登录。完整启动首次在 iOS 真跑的内存、
栈深、注册链行为**未经真机验证**，失败走错误页 + boot log，
不假装接通。

## 1. 完整资源根判定 + 模式切换

完整根 = 同一棵目录里有：

- `horizon-resources.json`（JSON 可解析、`schema=7`）
- 22 张计算表（21 张根表 + `worldgen/block_flags.json`，非空）
- `worldgen/presets.json` 或非空 `worldgen/biome_parameters/`
- `assets/minecraft/font/default.json`
- `data/minecraft/`

判定实现两份、同一规则：Swift `PreparedRoot.check`
（`PlayerAndTables.swift`，UI 文案与启动请求）与 Rust
`prepared::check`（`crates/lec-bridge`，**权威决定**）。这是
存在/形状门槛，不是内容校验：表哈希在导入/组装时已验，内容
对错由引擎 loader 判断（失败进 boot log，补丁 0013）。

启动顺序（`LaunchPlan.resolve`，模式在进程启动时定，选完/导入/
组装后重启生效）：

1. 自备文件夹（bookmark 解析）是完整根 → **完整启动**，该根。
2. `Documents/game/prepared-resources/`（设备端组装）完整 →
   **完整启动**，该根。
3. 在线下载标题子集齐全 → title-only，下载根。
4. 选过文件夹（不完整）→ title-only，该根（占位/真标题按字体）。
5. 组装根存在但不完整 → title-only，该根。
6. 都没有 → title-only，零资产占位。

bridge 收到请求模式后**复查根并决定有效模式**：完整必完整、
不完整必 title-only（绝不把缺 manifest 的根以完整模式交给
`run_client` 在进循环前 Err）。boot log 写三行：shell 计划、
有效模式（与请求模式）、完整启动缺什么（逐项列名）或
`prepared resources: Minecraft <版本>`。主页/版本页同文案显示
当前模式与缺项。

进世界：完整启动后标题菜单的进世界入口不再被 title-only 拦截
（补丁 0004 的 `queue_entry` 拒绝只在 title-only 生效），在标题
菜单选存档进世界。世界页点行直达游玩仍未接通，页面明示。

## 2. 离线角色卡接通

- 启动前 `OfflineProfile.loadOrCreate()`，名字与体型经 bridge
  配置尾部追加字段 `player_name` / `player_slim` 传入
  （ABI v2 append-only，旧 `struct_size` 仍接受、字段默认）。
- bridge 校验名字 3–16 位 `[A-Za-z0-9_]`，非法丢弃并记 boot
  log（引擎用自己生成的离线名），不崩。
- 名字 → `ClientLaunch.player_name` → `--name` →
  `Options.player_name`（既有通道）。**UUID 由引擎按名字派生**
  （`offline_uuid(name)`），角色卡里的本地 UUID 只展示、引擎
  不读；改名即换 UUID、换世界玩家数据，账号页已明示。
- 体型 → 补丁 0013 `ClientLaunch.player_slim` →
  `Options.player_slim` → 默认皮肤模型选择
  （`tab_list::default_skin_model`：同角色换 slim/wide 变体；
  本地玩家世界内皮肤与本地预览两处消费，他人不动）。账号/
  下载皮肤存在时仍以其为准。**自定义皮肤文件未接通**，皮肤
  选择仍是经典/纤细占位标签，页面明示。cape 未接通。

## 3. 设置接通

启动前把 `lec-settings.json` 翻译写入引擎真读的文件（单向
同步：每次启动启动器覆盖映射键，引擎内改这几项不保留，设置
页明示；其它行/键原样保留）：

| 启动器设置 | 落点 | 映射 |
|---|---|---|
| quality 0/1/2 | `game/options.txt` `graphicsPreset` | `"fast"`/`"fancy"`/`"fabulous"` |
| renderDistance | `options.txt` `renderDistance` | 钳 2..32 |
| fpsCap | `options.txt` `maxFps` | 钳 10..260、步进 10 |
| touchSensitivity | `game/horizon-touch.json` `sensitivity` | 钳 0.1..3.0 |
| showTouchControls | `horizon-touch.json` `button_visibility` | 全 0（跟随方案）/全 2（隐藏） |
| touchOpacity | `horizon-touch.json` `layouts[][].opacity` | 仅当已有 3×14 布局时逐个写；无布局时延后并在 boot log 明示（不伪造布局） |
| memoryLimitMB | — | **无引擎旋钮，不写入**；只在设置页给渲染距离建议，boot log 明示未应用 |

每项映射/未应用都写 boot log（`settings -> ...` 行）。

## 4. 设备端组装（下载子集 + 表包 → 完整根）

保留组装输入：

- 下载器（正版验证后）把 client jar、资产索引、下载的资产对象
  （lang/font/全景/内置包，对象库布局 `assets/objects/<2>/<hash>`）
  保留在 `Documents/game/download-inputs/`，并写
  `download-info.json`（版本、jar 名、jar SHA-1/SHA-256、索引
  SHA-1）。旧 `download-staging/` 仍被组装就绪检查认（对象库
  为空，可选导入跳过）。
- 表包导入保留原始 zip（文件夹导入则用自写 stored-zip 从已
  校验的表 + 索引重建）到 `Documents/game/data-tables-pack.zip`，
  索引保留到 `data-tables-index.json`；无索引的导入清掉旧保留
  输入，组装不可用并明示。
- **版本钉死**：表包索引 manifest 的 `client_sha256` 必须与已
  下载 jar 的 SHA-256 一致。Swift 侧先查并明示两边版本，组装
  内部（上游 assemble）再验一次，拒绝不可绕过。下载的是最新
  release、表包可能对不上——这是真风险，版本页显示两边版本。

组装入口：版本页「组装完整资源根」→ Swift
`ResourceAssembly.assemble`（输入齐全检查、版本预检、剩余空间
估算检查：jar×4 + 表包×2 + 512 MB）→ bridge
`lec_assemble_resources`（engine 构建才有；外壳构建诚实返回
未接入）→ 上游 `horizon_prepare::facts::assemble`（纯 Rust
无 Java：jar 内 assets/data、tags 三件、worldgen bundles 与
结构模板、资产对象可选导入、铺表、写 manifest 与 stamp）→
staging 目录 → 完整根判定通过才原子替换
`prepared-resources/`（旧根先挪走、失败回滚）。进度回调
（fraction + log 行）驱动版本页进度条，组装 log 同步进 boot
log；panic 被 bridge 兜住转错误，不带崩启动器。

未做/诚实标注：

- 声音资产对象未下载（音频 feature 关），assemble 的可选导入
  会 log 跳过；完整根判定不要求声音。
- 断点续做未做：组装中断重跑即可（staging 丢弃，旧根不动）；
  下载本身有断点续传。
- `horizon-prepare` 整 crate 依赖（Java/exporter 路径在 iOS
  永不调用）；LGPL 义务随引擎核心一并审查。
- 根 `Cargo.lock` 随之新增 `horizon-prepare` 条目（其依赖
  zip/sha1/sha2/regex/crc32fast 原已在锁内），CI `--locked`
  需要这份锁更新一并合入。

## 5. 启动失败不黑屏

- 进循环前失败（`run_client` Err、大栈分配失败等）：bridge 写
  boot log + `home/lec-last-error.txt`，返回后 Swift 落到外壳
  启动器，主页顶部红字显示失败原因与重启提示（present_error
  在 UIApplicationMain 前无 presenter，靠这个文件兜底）。
- 循环内 renderer 创建失败（补丁 0013）：boot log +
  `lec_present_error` → bridge ERROR 状态 + present_error 回调
  + last-error 文件；启动器页切回主页可见原因。注意启动器
  模态已呈现时 alert 可能被 UIKit 挡下（ShellCallbacks 的
  presenter 是根 VC，本轮范围外未改），last-error 文件与主页
  红字是可靠落点。
- 完整启动 loader 失败/成功（补丁 0013）：boot log 记
  `resource loader failed: <原因>` / `... done`。
- panic：boot log + last-error 文件（bridge panic hook）。
- 每次成功进入引擎启动时清掉旧 last-error，避免旧错误挂在
  本次启动器主页上。

## 6. 文件清单

- `crates/lec-bridge/{src/lib.rs,include/lec_bridge.h,Cargo.toml}`
  （模式判定、角色卡字段、组装入口、错误文件、测试补全）
- `ios/LEC/LEC/main.swift`（计划/角色卡/设置注入）
- `ios/LEC/LEC/PlayerAndTables.swift`（完整根判定、LaunchPlan、
  设置翻译、表包保留、StoredZip、组装入口、BootLog）
- `ios/LEC/LEC/ResourceDownloader.swift`（保留组装输入）
- `ios/LEC/LEC/ShellPages.swift` / `LauncherViewController.swift`
  （模式/缺项/错误文案、组装入口、账号/设置诚实文案）
- `engine/patches/0013-player-slim-full-start-errors.patch`
  （slim 线程 + loader/renderer 失败面；对 0001–0011 后状态
  校验，且已验证 0012 后顺序应用干净，0012 只动 play_input.rs）
- `engine/patches/README.md`、`docs/ENGINE_FULL_START.md`（本文）
- `Cargo.lock`（horizon-prepare 条目，机械更新）

未改：pbxproj、ShellCallbacks、AppDelegate、ci/（prepare 脚本
以 `0*.patch` glob 应用补丁，0013 自动纳入；脚本注释里的
0001–0011 字样未更新，属 ci 范围外）。

## 7. 验证（本地，见合入报告）

check-repo、无游戏文件检查、bridge host 测试（合成完整根/
缺项/名字/组装输入校验）、补丁 apply 校验、Rust check
（占位 C 口径）。Swift 无本地工具链，未编译；真机完整启动、
组装、进世界均未验证。
