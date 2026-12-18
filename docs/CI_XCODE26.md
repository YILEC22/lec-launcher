# CI 升 Xcode 26 / 真液态玻璃

用户 2026-12-18 要求最新 SwiftUI。此前 CI 在 `macos-15-intel`，
默认 Xcode 16.4（Swift < 6.2），`glassEffect` 代码被
`#if compiler(>=6.2)` 挡掉，装机只有手写仿玻璃回退。

## 查证（2026-12-18，GitHub 官方 runner 文档 / runner-images）
- `macos-26-intel` 存在：Intel 4 核 / 14 GB，公开仓库免费，
  与现用 `macos-15-intel` 同规格同架构，缓存与 Rust host 产物可衔接。
- macOS 26 镜像默认 Xcode 26.6（另装 26.0.1–26.5），
  iOS 26 SDK，Swift 6.2+，`glassEffect` 真编译。
- arm64 的 `macos-26` 只有 7 GB 且历史上排队/容量出过问题，不用。

## 改动
- `.github/workflows/engine-app.yml`：`runs-on: macos-26-intel`；
  缓存 key 前缀改 `macos26intel`，restore-keys 保留旧
  `macos15intel` 前缀作回退，避免首轮全冷；工具链步骤加
  Xcode 主版本 < 26 直接失败，防止静默退回仿玻璃。
- `.github/workflows/skeleton.yml`：仅 ios-shell job 升
  `macos-26-intel` + 同样版本门；bridge job 不动。
- 代码（已推送）：`lecGlass` 的真 `glassEffect` 路径不变；
  新增 iOS 26 门控的 `tabBarMinimizeBehavior(.onScrollDown)`
  与 `scrollEdgeEffectStyle(.soft)`，旧 SDK/旧系统行为不变。
  部署目标仍 iOS 17.0。

## 上传方式
官方连接无 Workflows 权限：两个 workflow 文件须经 GitHub 网站
覆盖上传到 `.github/workflows/` 后才生效；在此之前 CI 仍是
旧 Xcode。上传后下一次 Engine build 即真液态玻璃；
首轮缓存为回退命中，引擎 crate 可能部分重编，时长或接近冷构建。
未构建验证（按用户要求本轮不构建）：Xcode 26 编译、真机玻璃观感待下一轮。
