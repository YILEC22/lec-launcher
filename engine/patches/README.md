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
