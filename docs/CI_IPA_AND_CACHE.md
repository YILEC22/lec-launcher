# CI 直产 IPA 与构建缓存优化

2026-12-17 本地实现，未推送 workflow、未在 CI 验证。目标：产物直接是
可签名的 IPA（不再手动把 .app 重新打包），且重复构建真正吃到缓存。

## 直产 IPA

- `ci/package-ipa.sh <LEC.app> <out.ipa>`：校验 Info.plist、bundle
  id、可执行文件，拒绝游戏文件形状内容（.jar/.class/.sav/level.dat），
  写 `Payload/LEC.app/...` 结构的 zip，条目排序、时间戳固定、保留
  unix 权限与符号链接、可执行位强制补齐；写完自检 CRC、顶层结构、
  可执行位，打印大小与 SHA-256。同一个 .app 产出字节一致的 IPA。
- `ci/build-engine-app.sh` 新增 `ENGINE_IPA_OUT`（未设时若有
  `ENGINE_APP_OUT` 则默认 `$ENGINE_APP_OUT/LEC.ipa`）。
- workflow 只上传 IPA 一个 artifact（`lec-ipa-unsigned-<commit>`），
  不再 .app+IPA 双份；`compression-level: 0`，IPA 本身已是 zip。
- IPA 未签名，签名仍由使用者自己的 Apple ID / 签名工具完成。

本地验证：用第 6 轮真实产物 `LEC.app` 打包两次，SHA-256 一致
（`793003e1…`），55,809,906 字节，条目与手动打包版一致且可执行位
正确（手动版可执行位是 0660，靠签名工具补；新脚本直接给 0775）；
缺失 .app、包内 .jar 两个负例均正确拒绝。

## 缓存为什么之前没生效

每轮 CI 都重新 checkout 本仓库、重新 fetch 上游，源码 mtime 全是
"现在"，比恢复出来的缓存产物新；cargo 按 mtime 判新鲜，于是引擎
crate 每轮重编，构建停在 44–61 分钟。另外旧缓存 key 含
`github.run_id`，每轮存一份新的多 GB 条目，互相 LRU 淘汰
（仓库缓存上限 10 GB），且 target/registry 未瘦身就整包上传。

## 优化方案（已实现）

1. `ci/source-stamp.sh`：target 内 stamp 记录全部构建输入的内容
   哈希（钉住提交、补丁、lec-bridge 源码、工作区清单+lockfile）。
   输入未变时把源码 mtime 回拨到固定过去时间，cargo 正确复用缓存
   产物；输入一变就不回拨，该重编的重编。仅 CI 生效
   （`LEC_NO_MTIME_NORMALIZE=1` 可关），本地手改上游不受影响。
   cargo 同时加 `--locked`，不在 CI 里漂移依赖。
2. 缓存拆分 + 稳定 key：registry 按 lockfile 哈希，target 按
   工具链+上游提交+补丁/lockfile/lec-bridge 哈希。Swift 壳文件
   不进 target key——纯界面轮次应精确命中、跳过重编也跳过缓存
   上传。精确命中不重复保存；构建失败仍保存（split restore/save）。
   target 恢复保留旧 key 的 restore-keys 兜底，首轮复用已编译的
   注册表依赖，不全冷。
3. `ci/prune-cargo-cache.sh` 保存前瘦身：删宿主 debug/release、
   incremental、examples、registry 的 .crate 包（源码已解压）；
   保留 release deps、fingerprint、build 脚本输出与 `.cargo-ok`。

本地验证：stamp 模拟（无 stamp 不回拨、记录后回拨、改桥接/改补丁
不回拨、非 CI 跳过）全过；prune 假目录测试（保留 .rlib 与
`.cargo-ok`、幂等、缺目录不报错）全过；`ci/check-repo.py` 全过。

## 预期与未验证

- 未在 CI 跑过：首轮（新 key）仍接近冷构建；之后纯 Swift 轮次
  预期只剩 checkout+工具链+xcodebuild+打包，量级约 5–15 分钟；
  改 lec-bridge 只重编桥接；改补丁重编受影响的引擎 crate。
  以上是推断，不是实测，首轮新 workflow 跑完才算数。
- 已知残留：某输入哈希首轮构建中途失败会把部分 target 存到该
  哈希下，之后精确命中不再补存，缺的 crate 每轮重编，直到任一
  哈希输入变化为止。
- 未做：sccache（需第三方 action 且本机无法验证，先看 stamp
  效果）、上游检出缓存（省约一分钟但占缓存配额）、skeleton.yml
  两个 mac job 的缓存（每轮约 1.5–2.5 分钟，收益小）、rustup
  工具链缓存。

## 推送方式（父代理处理）

普通代码（`ci/package-ipa.sh`、`ci/prune-cargo-cache.sh`、
`ci/source-stamp.sh`、`ci/build-engine-app.sh`、本文档）走官方连接
审批推送；`.github/workflows/engine-app.yml` 无 Workflows 权限，
须经 GitHub 网站上传覆盖。两者都上去后手动触发一次 Engine build
验证，并每 15 分钟检查状态。

## 增量审查（并行线 3 副本相对主版，2026-12-17）

以主版为基线对齐后，只保留以下确有改进的增量（其余与主版一致，
含稳定分拆缓存 key、IPA-only artifact、package-ipa 强制可执行位）：

- `ci/verify-artifact.sh`（新增）+ `build-engine-app.sh` 末尾接线
  `--require-symbols`：产物门——Info.plist 已展开、图标真编入
  （Assets.car + AppIcon png/CFBundleIcons）、`_lec_app_main` +
  `run_client` 符号、.app 与 IPA 内无游戏文件、IPA 结构/CRC/
  可执行位，打印大小与 SHA-256。主版只有构建过程中的符号检查，
  图标与 IPA 内部此前无人验。
- `package-ipa.sh`：游戏文件名单与 check-no-game-files 对齐
  （补 .mca/.mcc/.nbt/options.txt、大小写不敏感）；拒绝把 IPA
  写进 .app 内部；补 `Payload/LEC.app/` 目录条目（与 ditto 产物
  一致，IPA 字节因此与上文 `793003e1…` 不同）；大文件流式写入。
- `check-no-game-files.sh`：无参数/目录不存在改为失败，不再
  空转通过（路径打错时门禁不能假绿）。
- `prune-cargo-cache.sh`：拒绝 `/`、`.`、`$HOME` 等危险根目录；
  补删顶层 `target/incremental`；保存前打印缓存体积，超 8 GB
  发 `::warning::`（不拦构建）。
- `source-stamp.sh`：新增 `hash` 模式（非 CI 也可查）；输入集与
  workflow target key 对齐（补 Cargo.toml、`crates/**` 全量、
  `ci/build-engine-app.sh` 的 cargo 参数），workflow key 同步补
  这两项——否则 stamp 变而 key 不变时精确命中会恢复旧 stamp、
  永不回拨也永不补存。回拨时缺目录不再报错。
- workflow：构建日志 tee 并以 `lec-engine-app-logs` artifact
  始终上传（失败也传）；成功写 job summary（大小/SHA-256/钉住
  提交）；游戏文件检查覆盖 artifact 目录。IPA-only 与缓存
  设计不变。
- `check-repo.py`：校验 workflow 引用的 `ci/*.sh` 都存在，防
  workflow（网站上传）与脚本（连接推送）落地不一致。
