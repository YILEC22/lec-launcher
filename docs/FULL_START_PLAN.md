# 完整启动路径：离线角色卡 + 设置 + 数据表（实现方案）

2026-12-17 研究稿，未实现、未推送。目标：从 title-only 切到完整启动
（`title_only=0`），引擎读离线角色卡与启动器设置，数据表真正被消费，
能进世界。边界不变：不内置/不分发游戏文件与表内容；下载仍须正版
验证；离线游玩免登录。

## 现状（已核源码）

- `ios/LEC/LEC/main.swift` 硬编码 `title_only: 1`；资源根只有标题子集
  （自备文件夹或下载的 `Documents/game/title-resources`，仅 `assets/`）。
- 离线角色卡 `Documents/home/offline-profile.json`
  （name/uuid/slim/skin/cape，`PlayerAndTables.swift`）无人读；
  bridge 传 `player_name: None`（`crates/lec-bridge/src/lib.rs`）。
- 设置 `Documents/home/lec-settings.json`
  （quality/renderDistance/fpsCap/touchSensitivity/touchOpacity/
  memoryLimitMB/showTouchControls）无人读，页面已明示。
- 数据表导入到 `Documents/game/data-tables/`（21 张 + block_flags，
  白名单+校验+staging），但**与资源根分离**，且导入时丢弃了表包索引
  `horizon-facts.json`（含 manifest 与每表 SHA-256）。
- 下载器把 client jar 与资产索引留在 `download-staging/`，只解
  `assets/` 标题子集（lang/font 对象），jar 不保留为组装输入。

## 关键事实（上游基线 654c3bc）

1. **完整启动要一棵组装好的资源树，同根**：`horizon-resources.json`
   manifest（schema=7）+ `assets/` + `data/` + 21 张表 +
   `worldgen/`（bundles、biome 参数、blocks 表、structure 模板）+
   `block-tags/damage-tags/damage-types.json` + `asset-index.json`。
   缺 manifest 时 `run_client`（补丁 0006）在进循环前直接 Err；
   进循环后 `missing_resources` 也会拦。**只把 title_only 改 0 必失败。**
2. 组装契约现成：上游 `horizon-prepare::facts::assemble`
   （facts.rs:442）输入 = 表包 zip（索引含 manifest）+ 用户 client jar
   （SHA-256 与 manifest 钉死校验）+ 资产索引 + 资产库；纯 Rust 重建
   玩家文件（jar 内 assets/data、tags 三件、19 个 worldgen bundle、
   结构模板、资产对象），最后铺表、写 manifest 与 stamp。无 Java。
3. `prepare_client` 完整模式走 `Options::validate`（只校验不读文件）；
   `run_with` 内 `Options::read` 把 cwd 切到 game_dir。
   `options.txt` 在 `logging::player_dir()`（无 --player-dir 时 = cwd
   = game_dir）；home 由 `set_game_home(launch.context.home)` 注入。
   即：**设置落点是 `Documents/game/options.txt`**，不是 home。
4. 离线名已有通道：`ClientLaunch.player_name` → `--name` →
   `Options.player_name`；UUID 由引擎按
   `offline_uuid(name)`（MD5 "OfflinePlayer:"+name）派生，
   **角色卡里的 uuid 不被消费**——改名即换 UUID、换世界玩家数据，
   UI 必须明示。slim/skin/cape 无启动字段：默认皮肤由 UUID 决定
   （render skins.rs），要接角色卡体型需新补丁。
5. 设置键名（render settings.rs，options.txt）：`renderDistance`
   （2..32）、`maxFps`、`graphicsPreset`（fast/fancy/fabulous/custom）；
   触控在 `horizon-touch.json`（与 options.txt 同目录，render touch
   layout.rs 有 sensitivity/opacity/visible，上游已有触控层）。
   `--render-distance` 另有 distance_override（loading_window 消费）。
   内存上限无引擎旋钮——不能假装有效，只能做建议/钳制渲染距离。

## 方案（三步，可分开构建验证）

### 第 1 步：完整资源根判定 + 模式切换（最短进世界路径）

- 新增 `PreparedRoot` 判定（Swift，`PlayerAndTables.swift` 或新文件）：
  资源根含 manifest（JSON 可解析、schema=7）+ 21 张表 +
  `assets/minecraft/font/default.json` + `data/` → 完整根。
- `main.swift`：自备文件夹若是完整根 → `title_only=0`；
  否则维持 title-only。模式在进程启动时定（引擎一次启动契约不变），
  选完/导入后重启生效，文案明示当前模式与缺项。
- 这样用户电脑准备好的整棵资源目录导入即可完整启动，
  不等设备端组装。风险：完整启动的注册链/mod 密封/信号处理
  （0004 只在 title-only 跳过）首次在 iOS 真跑，内存与栈深未知；
  失败走既有 pre-loop Err → 错误页 + boot log，不假装。

### 第 2 步：角色卡 + 设置接通（与第 1 步同轮可做）

- 角色卡：Swift 启动前 `OfflineProfile.loadOrCreate()`，名字经
  bridge 配置尾部追加字段 `player_name`（ABI append-only，struct_size
  校验）传给 `ClientLaunch.player_name`。校验沿用 3-16 位规则，
  非法回退 "Player" 并记 boot log。uuid 字段保留展示，
  注明引擎按名字派生。slim/皮肤：新补丁 0012 给 `ClientLaunch`
  加 `player_slim: Option<bool>`，线程到默认皮肤选择；
  自定义皮肤文件导入后置（需皮肤纹理注入点研究）。
- 设置：Swift 启动前把 `lec-settings.json` 翻译写入
  `Documents/game/options.txt`（只写映射键、保留其它行：
  quality→graphicsPreset fast/fancy/fabulous，
  renderDistance→renderDistance 钳 2..32，fpsCap→maxFps）与
  `horizon-touch.json`（touchSensitivity→sensitivity，
  touchOpacity→opacity，showTouchControls→visible 总开关，
  格式以 layout.rs serde 为准、写前先读合并）。
  memoryLimitMB：不写引擎，只在设置页做渲染距离建议，
  文案改诚实。引擎内改设置会回写 options.txt，
  启动器下次启动以 lec-settings 为准覆盖映射键（单向同步，明示）。

### 第 3 步：设备端组装（下载子集 + 表包 → 完整根）

- 保留组装输入：下载器保留 client jar + `asset-index.json` +
  资产对象库到 `Documents/game/download-inputs/`（现 staging 改名
  保留）；表包导入保留原始 zip 或至少索引
  `horizon-facts.json` 到 `Documents/game/data-tables-index.json`。
  注意版本钉死：表包 manifest 的 client_sha256 必须与下载 jar 一致，
  不一致时组装拒绝并明示（下载的是最新 release，表包可能对不上——
  这是真风险，UI 要显示两边版本）。
- 组装器：优先抽上游 `horizon-prepare` 的 assemble 子集编 iOS
  （LGPL 义务随引擎核心一并审查），不行则按契约自写 Swift/Rust
  等价实现（解 assets/data、tags 三件重组、worldgen bundles、
  结构模板、资产对象铺设、铺表、写 manifest/stamp）。
  输出 `Documents/game/prepared-resources/`，staging 验证后原子替换，
  与表包导入同一纪律。体积数百 MB：进度、剩余空间检查、断点续做。
- 组装完成 → 下次启动第 1 步判定为完整根 → 完整启动。

## 验证计划（每步）

- 本地：`ci/check-repo.py`、无游戏文件检查、bridge host 测试；
  Swift 逻辑用合成夹具（假 manifest/假表/假 options.txt）单测判定
  与翻译，不碰真实游戏文件。
- CI：Skeleton + Engine build（每 15 分钟查），产物打包 IPA。
- 真机：第 1 步用自备完整根看完整标题→进世界；boot log 增
  模式/名字/设置映射三行。失败先看 log，不猜。

## 文件清单（实现时动）

- 改：`ios/LEC/LEC/main.swift`（模式判定、名字/设置注入）
- 改：`ios/LEC/LEC/PlayerAndTables.swift`（完整根判定、设置翻译、
  保留表包索引）
- 改：`ios/LEC/LEC/ResourceDownloader.swift`（保留 jar/索引/对象库）
- 改：`ios/LEC/LEC/ShellPages.swift` / `LauncherViewController.swift`
  （模式与缺项文案、改名换 UUID 提示）
- 改：`crates/lec-bridge/src/lib.rs` + `include/lec_bridge.h`
  （配置尾加 player_name；boot log 增行）
- 新：`engine/patches/0012-player-slim.patch`（体型接通，可后置）
- 新（第 3 步）：组装器文件（Swift 或 bridge 内 Rust）+ pbxproj 引用
- 改：`docs/RESOURCES.md`、`engine/patches/README.md` 同步
