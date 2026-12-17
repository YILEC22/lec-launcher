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
微软设备码登录 → Xbox/XSTS → Minecraft 令牌 → entitlements
所有权验证（无所有权不下载）→ BMCLAPI 国内镜像取版本清单、
client jar、资产索引与标题子集（lang/font 对象），官方 CDN
URL 一律改写到镜像；逐文件 SHA-1 校验、Range 断点续传、
重试；自写 zip 读取把 jar 内 `assets/` 解到沙盒
`Documents/game/title-resources`，资产对象按路径铺好；
下次启动引擎自动读该根（选过自备文件夹时以自备为准）。
刷新令牌只存 Keychain。未内置任何游戏文件。

前置：LEC 自己的微软应用注册 client ID（Info.plist
`LECMicrosoftClientID`，或启动页首次点下载时填一次）。
未配置时下载入口会明示并索要，不会绕过验证。
真机下载/登录尚未验证；数据表仍不在下载范围内。

## 在线下载评估（历史）

其他 iOS 启动器证明了「设备端下载 + 组装」在 iOS 可行（断点续传、
校验、server.jar 内层 jar 等经验）。LEC 只借思路，自写实现，
且守边界：**先验证正版所有权，再下载（用户拍板国内镜像源）**。

可行链路（自写）：

1. **正版验证**：Microsoft 账号 OAuth（设备码流程适合手机）→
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
