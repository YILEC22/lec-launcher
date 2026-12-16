# 数据表与无 Java 资源组装

核查日期：2026-12-17。本文只记录 Horizon 上游公开源码中的文件名、格式、生产/消费关系和工程判断，**不含任何 Mojang 游戏文件、资产或实际游戏数据**，也不提供取得游戏文件的途径。资源前提始终是用户自备、已拥有的文件。文中结论尚未由本项目编译或真机验证。

上游基线：[horizon-rust/horizon](https://github.com/horizon-rust/horizon) `main` 提交 `654c3bc08bc45b3c138fefdc239d63f5cc3bf32b`（2026-12-16T17:51:44Z），即 PR [#24819](https://github.com/horizon-rust/horizon/pull/24819) 对 issue [#1750](https://github.com/horizon-rust/horizon/issues/1750) 的实现。以下路径均指该上游仓库。

## 结论先行

1. **“约 21 张核心数据表”基本属实，但不是全部。**`crates/horizon-prepare/src/facts.rs` 的 `TABLES` 常量正好列了资源根目录 21 张表，外加 `worldgen/block_flags.json`，共 22 个单文件；另有 3 个计算表目录和一个可选布局的 `worldgen/presets.json`。所以只补根目录 21 张仍可能缺世界生成表。
2. **上游刚落地“打包计算表 + 无 Java 组装”的代码，但没有发布任何计算表。**`pack-facts` 从一次已完成的完整准备中挑出计算表；`assemble` 只用 Rust 把表与用户自己的 client jar、资产索引和资产库组装成资源目录，组装过程不启动 Java。首次算表仍需要有 Java 的机器运行完整 `horizon-prepare`。PR #24819 与 `docs/prepare-without-java.md` 都明说：表能否发布仍是维护者未决的问题，本次改动不发布任何东西；#1750 核查时仍为 open。
3. **这改变了我们的路线优先级。**如果用户能在自己的电脑上完成一次准备并把自己生成的表包导入手机，设备端就不必先重写全部导出器，只需移植/适配必要的上游组装契约（或按契约自写组装层）并自写 iOS 导入体验。若要求“手机上从零、只凭自备 jar 完成全部准备”，那批表仍须逐张解决，难度没有消失。
4. **标题画面本身不需要这 21 张表，但未改的完整启动大概率仍会因缺表失败。**上游把 GUI 图集、字体、全景图和闪烁标语单独放在 `UiResources`，注释明说标题可在方块模型和玩法表就绪前出现；但同一启动流程并行加载世界核心表，核心加载错误最终会让 `load_resources` 返回错误。证据：`crates/horizon-client/src/game/runtime/resource_tables.rs`、`resource_load.rs`。缺表时标题能停留多久、错误如何呈现，未实测。

## 上游新机制到底做了什么

### `pack-facts`

`crates/horizon-prepare/src/facts.rs` 的 `pack_facts`：

- 只接受已完成、且布局 `SCHEMA` 与 `OUTPUT_VERSION` 都匹配当前 preparer 的准备目录（核查时 `crates/horizon-prepare/src/lib.rs` 中分别为 7 和 5）。
- 把每个文件分成计算表、玩家文件、运行时文件三类；未知文件直接报错，要求先在 `facts.rs` 分类。
- 写出确定性 zip：先放索引 `horizon-facts.json`（facts schema、游戏版本、output version、原准备 manifest、每张表 SHA-256），再按原相对路径放计算表。
- 玩家文件不进包：`assets/`、`data/`、`pack.png`、资产索引、`block-tags.json`、`damage-tags.json`、`damage-types.json`、世界生成注册表 bundle 和结构模板。运行时缓存、锁、日志、stamp 也不进包。

两个代码级保留：

- 完整性检查 `missing_required` 只强制 22 个单文件，以及 `worldgen/presets.json` 或 `worldgen/biome_parameters/` 二选一；它**不强制** `worldgen/blocks/` 和根目录 `biome-parameters/` 的具体文件齐全。正常完整准备应有这些文件，但“pack 成功”本身不是世界生成表齐全的充分证明，我们的导入校验应更严。
- 文档称声音步骤仍单独运行（约 380 MB，同样无 Java）；`assemble` 的可选导入覆盖全景图、字体、内置包和语言，不等于自动补齐全部声音。证据：`docs/prepare-without-java.md`、`crates/horizon-prepare/src/sounds.rs`。

### `assemble`

同文件的 `assemble`（也可作为 Rust 库函数 `horizon_prepare::facts::assemble` 调用）：

- 输入：计算表包、用户自己的 client jar、资产索引，可选资产库路径。
- 先校验表包 schema、布局、output version、成员集合与每张表 SHA-256，并校验 client jar 与 manifest 固定的 SHA-256 一致；不需要 server jar，因为代码注释称 client jar 同时含两侧数据包。
- 纯 Rust 重建玩家文件：解压 client jar 的 `assets/`、`data/` 和 `pack.png`；从 jar 内 JSON 重组方块标签、伤害标签和伤害类型；重建世界生成 bundle 与结构模板；按资产索引和 SHA-1 导入全景图、字体、内置包、语言等可选资产。
- 最后铺上计算表，写回 `horizon-resources.json` 与完成 stamp。上游文档称随后 `--check` 可通过；本项目未独立运行验证。

因此准确说法是：**“已有表包时，设备端组装真能无 Java”在源码层面成立；“无表包时设备端能从零准备”不成立。**上游 PR 自述在 Linux 上跑过 `horizon-prepare` 的 75 个库测试，但这不是 iOS 编译、真机内存或真实完整资源的独立验证。`horizon-prepare` 整个 crate 还包含 JVM、子进程、文件锁和桌面路径逻辑；依赖本身较轻（zip、sha1/sha2、crc32fast、regex，见其 `Cargo.toml`），但能否原样编进 iOS、是否要抽出 assemble 子集，未验证。

## 表清单

生产者缩写：Java exporter 指 Horizon 自研 Java 导出器在 JVM 中调用用户游戏代码（`crates/horizon-prepare/src/lib.rs` 的 `steps`，导出器源码在 `mods/horizon/src/test/java/dev/horizonlab/parity/`）；数据生成器指原版 `--reports`。消费方只列代表性上游路径。

分类口径：

- **运行**：现有证据下需要运行游戏代码或数据生成器才算得出来；不排除将来以其他合法方式重写，但不能当作普通 JSON 解压任务估算。
- **不确定**：输入的一部分是静态 JSON，或可在已有上游表时由 Rust 派生，但独立从自备 jar 复现同一契约尚未证明，需实验。
- **静态**：上游已有纯 Rust 代码证明可从用户自备文件重建，或可由已给定的表确定性派生。

### 根目录 21 张

| 表 | 格式 | 谁生产 | 代表性消费方 | 分类 |
|---|---|---|---|---|
| `attributes.json` | JSON | 实体属性 Java exporter | `crates/horizon-client/src/motion.rs`、`mobs.rs` | 运行 |
| `block-behaviours.json` | JSON | 方块行为 Java exporter | `crates/horizon-items/src/blocks.rs`、世界层行为 | 运行 |
| `cached-collision.nbt` | NBT | 碰撞形状 Java exporter | `crates/horizon-world/src/collision.rs` | 运行 |
| `command-registries.json` | JSON | 命令解析 Java exporter（独立 JVM） | `crates/horizon-client-core/src/registries.rs`、聊天/命令 | 运行 |
| `commands.json` | JSON | 原版数据生成器报告 | `crates/horizon-client/src/lan/commands.rs`、服务器 | 运行 |
| `creative-inventory.json` | JSON | 创造模式标签页 Java exporter（独立 JVM） | `crates/horizon-client/src/creative.rs` | 运行 |
| `damage-catalog.json` | JSON | 伤害/健康 Java exporter | `crates/horizon-world/src/damage_source/resources.rs` | 运行 |
| `datafix-tables.json` | JSON | 旧存档数据修复 Java exporter | `crates/horizon-world/src/datafix/tables.rs` | 运行 |
| `entity-models.json` | JSON | client 侧实体模型 Java exporter | `crates/horizon-client/src/mobs/model.rs` | 运行 |
| `entity-types.json` | JSON | 实体类型 Java exporter | `crates/horizon-client/src/mobs.rs` | 运行 |
| `facts.json` | JSON | 方块状态 Java exporter | 方块注册表/事实、世界与客户端多处 | 运行 |
| `gameplay-facts.json` | JSON | 逐状态玩法事实 Java exporter | `crates/horizon-world/src/gameplay_facts.rs` | 运行 |
| `items.json` | JSON | 数据生成器的物品组件报告经 Rust 合并 | `crates/horizon-world/src/item_defaults.rs` | 运行 |
| `landing-definitions.json` | JSON | 方块落地 Java exporter | `crates/horizon-client/src/landing.rs` | 运行 |
| `mob-data.json` | JSON | client 侧生物 AI/动画 Java exporter | `crates/horizon-client/src/mobs/data.rs` | 运行 |
| `model-states.json` | JSON | client 侧方块状态到模型绑定 Java exporter | `crates/horizon-client-render/src/models.rs` | 不确定 |
| `movement-properties.nbt` | NBT | 移动/属性 Java exporter | `crates/horizon-client/src/motion.rs` | 运行 |
| `occlusion.nbt` | NBT | 面可见性 Java exporter | `crates/horizon-client-render/src/models.rs`、`light.rs` | 不确定 |
| `player-float-ids.json` | JSON | 伤害/健康 Java exporter | `crates/horizon-client/src/health.rs` | 运行 |
| `registries.json` | JSON | 原版数据生成器报告 | 注册表、服务器与内容加载多处 | 运行 |
| `render-definitions.json` | JSON | 面可见性 Java exporter | `crates/horizon-client-render/src/models.rs` | 不确定 |

计数：21 张中 **18 张运行、3 张不确定、0 张已证明可独立静态导出**。

3 张不确定的理由：

- `model-states.json` 的模型定义材料在 client 资产 JSON 中，但现有导出器还依赖已初始化的方块注册表、状态属性 schema 和 multipart 选择语义（`VanillaBlockStateBindingOracle.java`）。若 `facts.json` 已给定，Rust 重写值得实验；只凭静态资产独立复现未证明。
- `occlusion.nbt` 与 `render-definitions.json` 由面可见性导出器结合碰撞/形状与标签算出（`lib.rs` 中其输入含 `block-tags.json`，源码哈希含碰撞导出器）。已有碰撞表时也许能 Rust 派生，但精确契约与边界情形未验证。

其余表为什么不能按“解压 JSON”估算，几个代表证据：`facts.json` 枚举已初始化的全部方块状态及默认状态；`gameplay-facts.json` 逐状态调用光照、硬度、声音等访问器；`creative-inventory.json` 实际构建创造标签页内容；`datafix-tables.json` 记录旧数据修复表在静态初始化时的注册顺序。见 `mods/horizon/src/test/java/dev/horizonlab/parity/` 下对应 Horizon 导出器。`items.json` 虽由 Rust 合并，但合并对象是数据生成器刚算出的组件报告（`lib.rs` 的 `install_datagen_reports`），不是 jar 里现成的一张表。

### 21 张之外的计算表

| 表/目录 | 格式 | 生产与消费 | 分类 |
|---|---|---|---|
| `worldgen/block_flags.json` | JSON | Rust 从 `facts.json` 每状态抽两列（`lib.rs` 的 `worldgen_tables`）；`crates/horizon-world/src/worldgen/generator/data.rs` 消费 | 静态派生（前提是已有 facts） |
| `biome-parameters/` | 多个 JSON | 数据生成器 biome parameter 报告的副本 | 运行；静态重算未证明 |
| `worldgen/biome_parameters/` | 多个 JSON | Rust 把上述报告复制到生成器布局 | 运行（来源同上） |
| `worldgen/presets.json` | JSON | 无报告时的 Java 量化表回退布局，与上一项二选一 | 运行 |
| `worldgen/blocks/block-properties.nbt`、`cached-collision.nbt`、`cached-support.nbt` | NBT | 简单方块 Java exporter；世界生成放置检查 | 运行 |
| `worldgen/blocks/survival-rules.json`、`survival-extra-definitions.json`、`placement-definitions.json` | JSON | 同上 | 运行 |
| `worldgen/blocks/structure-blocks.json` | JSON | 结构方块 Java exporter；`crates/horizon-world/src/worldgen/structure.rs` 等 | 运行 |

注意根目录与 `worldgen/blocks/` 下各有一份同名 `cached-collision.nbt`，生产步骤不同，不能假设可互换。上游注释还说明：缺世界生成方块行为文件时，生成器会跳过需要存活/支撑检查的放置特征——这是“能进世界但世界不对”的降级风险，不是等价替代（`lib.rs` 的 `export_block_behavior`）。

### 已证明可纯 Rust 静态重建的玩家文件

这些不是计算表，也不进表包，`assemble` 已证明路线：

- client jar 的 `assets/`、`data/`、`pack.png`；
- `block-tags.json`、`damage-tags.json`、`damage-types.json`（jar 内数据包 JSON 的重组）；
- 19 个世界生成 bundle（`lib.rs` 的 `WORLDGEN_BUNDLES`：noises、densities、rules、conditions、settings、carvers、biomes、world_presets、features、placed_features、state_providers、biome_tags、feature_tags、block_tags、fluid_tags、processor_lists、template_pools、structures、structure_sets）；
- `worldgen/structure/` 结构模板 NBT；
- 资产索引及按 SHA-1 校验的全景图、字体、内置包、语言；声音是单独的无 Java 步骤。

## 标题画面 vs 进世界

- **只画标题**：需要 GUI/字体图集、标题全景图、语言与标语等资产；21 张表一张都不在 `UiResources::load` 的输入里。client jar 内的全景图是占位图，完整全景图在资产库中（`crates/horizon-prepare/src/check.rs`、`sounds.rs`），所以标题里程碑也要处理资产索引导入，或接受占位/自写背景。
- **完整启动核心**：`resource_load.rs` 的 `load_core` 在进世界前就并行加载方块事实、方块行为、物品、模型/可见性、碰撞、生物群系和运动表等；其中多项失败会向上报错。`entity-models.json` 在该处是 `.ok()` 可选加载。
- **懒加载/可选迹象**：`datafix-tables.json` 注释称首次升级 1.13 以前数据时才读；`commands.json` 的命令树加载返回 `Option`；`mob-data.json` 消费方对缺文件有 `.ok()` 路径。它们可能不挡首次进新世界，但“可选”不等于功能等价，且其他消费方是否强制要求未逐一实测。
- **进世界/生成世界**：核心表之外还要世界生成 bundle、biome 参数、`block_flags.json` 和 `worldgen/blocks/`。创造物品栏、命令注册表、旧存档修复更像功能完整性门槛，而非标题门槛。

同类开发者“标题真机过关、没进世界、差约 21 张表”的转述与上游结构相容，但本项目没有独立验证其真机情况。

## 许可证与 EULA 边界（只提问题）

- `horizon-prepare` 代码本身在 `Cargo.toml` 标为 LGPL-3.0-or-later；移植或链接它要纳入引擎核心的 LGPL 义务审查。按契约自写组装层也不能自动消除其他义务。
- 上游 `docs/prepare-without-java.md` 的声明是：表包只有计算表，没有 Mojang 代码、资产、游戏 jar 或从中复制的文件；但**这些表到底能不能发布仍是维护者未决决定**，所以上游什么都没发布。#1750 的协作者评论同样把问题定性为法律而非技术：发布的表必须不含属于 Mojang 的内容，维护者先决定。
- 本文不作法律结论。待专业确认的问题至少包括：计算表是否构成游戏内容的衍生数据、个人自备文件在本机算表与分发表包的区别、把表包随 App 提供或由项目托管是否允许、LGPL 静态链接进 iOS 单 App 的义务。**在结论明确前，本仓库不存放、不分发表包或实际表内容。**

## 对 LEC 路线的含义

### 推荐顺序

1. **标题里程碑不被表卡住**：自写 iOS 导入与资产组装的最小子集（GUI、字体、语言、全景图），引擎侧明确做“只到标题”的启动模式，避免后台核心加载失败把标题带走。这是我们的适配设计，不是上游现成功能。
2. **进世界第一路线：用户电脑准备、手机组装。**用户在自己的电脑上用自备文件完成一次上游准备并 `pack-facts`，再把表包和自备 client jar/资产导入手机，设备端无 Java `assemble`。这绕开全套导出器重写，且表不由项目分发。代价是首次体验依赖电脑，导入体积、文件选择和校验体验要自写。
3. **自写 Rust 导出器降为长期研究线，不再是进世界的前置。**优先实验 3 张不确定表和 biome 参数；18 张运行类表在没有新证据前，不承诺纯静态复现。任何设备端从零准备的承诺都要逐张以同一 output version 的参考输出做语义对照（对照材料只留在用户本机，不进仓库）。
4. **缺表降级只作诊断，不作产品承诺。**可利用上游已有的可选/懒加载点定位卡点，但伪造空表或跳过生成检查会得到错误世界，不能算“进世界过关”。

### 仍缺什么

- 上游没有发布表包，也没有 CI 发布路线落地证据；我们不能假设将来会有。
- `assemble` 未在 iOS 编译/真机验证；整 crate 引入还是抽子集、文件锁与沙盒路径、数百 MB 导入的内存与耗时都未知。
- 表包完整性检查不强制 `worldgen/blocks/` 等目录齐全，我们要补自己的清单校验。
- 声音单独步骤、资产库导入形态（整库还是按索引挑文件）需要 iOS 产品设计。
- 版本耦合很紧：表包、preparer 的 `SCHEMA`/`OUTPUT_VERSION`、client jar SHA-256 必须全匹配；上游升级可能要求用户重新准备。

## 最小可验证实验

分两步，第一步不需要任何游戏文件：

1. **合成夹具编译探针**：在 CI 上把 `horizon-prepare` 的 assemble 所需子集（或整 crate）编到 `aarch64-apple-ios`，用上游 `facts.rs` 测试同类的合成小文件跑 pack/assemble 往返，断言成员、哈希和未知文件拒绝行为。验收：iOS 目标编译通过，合成往返一致；记录必须裁剪的桌面代码。
2. **用户本机真实往返**（材料不进仓库、不上传）：用户在自己电脑上以锁定上游提交完成一次完整准备，`pack-facts` 后在另一目录仅用表包 + 自备 client jar + 资产索引 `assemble`，比较两棵资源树的文件清单与哈希（预期差异只限声音、运行时缓存/日志等已声明项），并额外断言 `worldgen/blocks/` 7 个文件和 biome 参数齐全。验收：差异清单可逐项解释，`--check` 通过；然后同一表包才值得上真机测导入耗时、峰值内存和进世界。

在第 2 步完成前，“无 Java 组装可用于 LEC 真机进世界”仍是源码级判断，不是实测结论。

## 证据索引

- 上游提交与 PR：`654c3bc08bc45b3c138fefdc239d63f5cc3bf32b`、PR #24819、issue #1750
- 表分类与组装：`crates/horizon-prepare/src/facts.rs`
- 完整准备步骤、bundle 与世界生成表：`crates/horizon-prepare/src/lib.rs`
- 资产/声音/全景图：`crates/horizon-prepare/src/sounds.rs`、`check.rs`
- 上游说明与法律保留：`docs/prepare-without-java.md`、`docs/launcher-preparation.md`
- 启动加载顺序：`crates/horizon-client/src/game/runtime/resource_load.rs`、`resource_tables.rs`
- 导出器清单：`crates/horizon-prepare/src/exporters.rs`；导出器源码：`mods/horizon/src/test/java/dev/horizonlab/parity/`
