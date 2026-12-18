# 资源形态与在线下载评估（LEC 自写）

2026-12-17。真机已上屏（酒红金条占位，Metal 通）。下一步真标题画面。
不下载、不分发 Mojang 文件；不做无正版验证的游戏文件下载。

## title-only 读什么

引擎启动即以注入的资源根跑菜单包加载（`UiResources::load`，补丁
0004）：GUI 图集 + panorama + splashes，字体/语言随图集与菜单读。
资源根形态（准备好的资源目录）：

```
<资源根>/
  assets/minecraft/
    font/default.json        # 字体：缺了不报错但文字全不可见，硬门槛
    lang/en_us.json          # 语言（zh_cn 亦可）
    textures/gui/title/background/panorama_0..5.png
    textures/gui/sprites/... # 按钮等界面图
  horizon-resources.json     # 完整启动才查；title-only 放行缺失
  registries.json 等数据表    # 进世界才需要，标题不需要
```

启动页校验即按字体/语言/全景/界面四类查上表，缺项明示。
选文件夹只存 bookmark；引擎一次进程只启动一次且启动即加载，
所以**选完重启 App 生效**：下次启动外壳在引擎前解析 bookmark、
保持 security-scoped 访问、把根路径注入。无资源/无字体时画
酒红金条占位（补丁 0011），有字体则画真标题。

用户自备资源的来源（任一）：自己电脑上准备好的资源目录整夹导入；
或下节在线下载组装出的目录。仓库与 App 都不内置游戏文件。

## 在线下载（已实现，参考 NCLR 思路，不抄代码）

2026-12-17 用户拍板：有正版账号，国内源下载。实现
`ios/LEC/LEC/ResourceDownloader.swift` + 启动页入口/进度：
微软官方登录页（应用内 ASWebAuthenticationSession，输账号密码，LEC 不收集密码；OAuth 授权码+PKCE，重定向 lec-launcher://auth 需在 Azure 应用注册里配好）→ Xbox/XSTS → Minecraft 令牌 → entitlements
所有权验证（无所有权不下载）→ BMCLAPI 国内镜像取版本清单、
client jar、资产索引与标题子集（lang/font 对象），官方 CDN
URL 一律改写到镜像；逐文件 SHA-1 校验、Range 断点续传、
重试；自写 zip 读取把 jar 内 `assets/` 解到沙盒
`Documents/game/title-resources`，资产对象按路径铺好；
下次启动引擎自动读该根（选过自备文件夹时以自备为准）。
刷新令牌只存 Keychain。未内置任何游戏文件。

前置：LEC 自己的微软应用注册 client ID，由开发侧一次性配好并
随 App 内置（Info.plist `LECMicrosoftClientID`），不让用户去
Azure 注册或填 ID（借鉴同类启动器「账号可选、一键登录、令牌
复用」的思路，不抄代码/界面，也不借用他人的 client ID）。
未开通时入口明示未开通并引导自备材料 + 离线账号，不索要
配置、更不绕过验证；高级入口保留 ID 填写仅供开发调试。
真机下载/登录尚未验证；数据表仍不在下载范围内。

## 在线下载评估（历史）

其他 iOS 启动器证明了「设备端下载 + 组装」在 iOS 可行（断点续传、
校验、server.jar 内层 jar 等经验）。LEC 只借思路，自写实现，
且守边界：**先验证正版所有权，再下载（用户拍板国内镜像源）**。

可行链路（自写）：

1. **正版验证**：Microsoft 账号 OAuth（应用内微软官方登录页输账号密码，授权码+PKCE，不用设备码，App 不收集密码）→
   Xbox Live / XSTS → Minecraft 服务令牌 → 查游戏所有权
   （entitlements）。无所有权不下载。这是与「国内源无账号下载」
   的根本区别，后者不做。
2. **官方源下载**：版本清单与 client jar、资产索引、资产对象
   均走 Mojang 官方 CDN；每文件按清单 SHA-1 校验，支持断点
   续传（Range）与失败重试；只下标题/进世界所需子集可分阶段
   （先 gui/font/lang/panorama，后全量资产与声音）。
3. **自写组装**：把 jar 内 `assets/` 与资产库按上表形态铺到
   沙盒资源根；数据表仍需 pack-facts 表包或自写导出器
   （见 DATA_TABLES.md），下载本身不解决 21 张表。
4. **账号安全**：令牌存 Keychain，不进仓库/日志；登录页用系统
   浏览器授权，不在 App 内收集密码。

风险与未决：Microsoft 应用注册与 Minecraft API 审批可能成为
门槛（第三方启动器长期痛点）；EULA 对第三方客户端的边界需
单独确认；下载体积（资产+声音数百 MB）与蜂窝流量提示；
官方接口变更。以上未验证前，在线下载只做方案，不进构建；
当前真标题走自备资源导入。

## 顺序

1. 本轮：资源路径接通 + 校验文案 + 占位让位真标题（0011）。
2. 用户导入自备资源目录，重启看真标题（字体/全景/按钮）。
3. 进世界：数据表路线拍板（电脑准备表包 / 导出器）后组装。
4. 在线下载：正版验证链路单独评估与原型，不挡 2/3。

## 启动器壳（完整产品页）

启动页已扩为五页壳（竖屏、深黑/酒红/金，自写）：主页（状态总览
+ 进入游戏）、账号、版本、世界、设置（日志导出与关于在设置页）。

- **离线账号**：本地角色卡（名字 3-16 位校验、本地 UUID、经典/纤细
  体型、占位皮肤），存 `Documents/home/offline-profile.json`，
  免登录游玩。名字与体型已接通引擎（改名换离线 UUID，页面明示）；自定义皮肤文件/cape 尚未接通。
  正版账号状态（未开通/未登录/已登录）也在账号页，可清令牌退出；下载仍必须正版验证所有权，边界不变。
- **数据表导入**：版本页导入用户自备表包（pack-facts 的 zip 或同
  布局文件夹），白名单路径才落 `Documents/game/data-tables/`，
  校验 21 张必需表 + `worldgen/block_flags.json`、JSON 可解析、
  索引含 SHA-256 时逐张核对，缺表整包拒绝且不破坏旧导入。
  世界生成目录表一并导入并计数，表包与索引保留作组装输入。
- **世界**：扫描沙盒 `game/worlds`、`home/worlds` 中含 `level.dat`
  的存档，显示大小/日期，可导入世界文件夹与删除；点进世界游玩
  尚未接通，页面明示。
- **设置**：画质、渲染距离、帧率上限、触控灵敏度/不透明度/显隐、
  内存上限，存 `Documents/home/lec-settings.json`；画质/渲染距离/帧率/触控已翻译给引擎，内存上限无引擎旋钮、只做建议，页面明示。日志页内可看/复制/导出 `lec-boot.log`。

## 完整初版（2026-12-17 整合）

- **完整启动**：自备完整资源根（manifest schema=7 + 22 张计算表 +
  字体 + `data/`）或设备端组装出的 `prepared-resources/` 齐全时
  完整启动进世界路径，缺项回退 title-only 并在 boot log 列缺什么，
  不黑屏（失败落主页红字 + `lec-last-error.txt`）。详见
  `docs/ENGINE_FULL_START.md`。
- **组装输入两条路**：正版验证下载保留的 jar/索引/对象，或版本页
  导入自备 client jar + 自备资产索引（无账号路径，只用用户自己
  准备的文件）；表包钉死的 jar SHA-256 对不上拒绝组装。
- **触控层**：摇杆/视角/按钮 overlay 经 bridge 语义注入引擎
  （补丁 0012），见 `docs/TOUCH.md`；暂停/聊天/快捷栏钮未做。
- **CI**：engine-app 直产未签名 IPA + 缓存分拆 + 产物门，见
  `docs/CI_IPA_AND_CACHE.md`（workflow 需网站上传）。
