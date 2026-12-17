# LEC 触控层设计

自写，不参考其他启动器的触控代码与界面；只借「摇杆 + 视角滑动 +
按钮」这一品类常识。本层是 LEC 产品层的一部分。

与上游触控层的关系（2026-12-17 核基线 654c3bc）：上游
`horizon-client-render/src/touch/` 有一整套触控状态机+绘制+布局
（`TouchControls`：摇杆/D-pad/视角手势/14 控件/自定义按钮，
`horizon-touch.json` 存 sensitivity/每控件 opacity/
button_visibility，与 options.txt 同目录，Game 启动时加载为
`touch_settings`），但**没有接进 Game**：没人实例化
`TouchControls`、没人喂它 `WindowEvent::Touch`、没人调它的
`draw`（上游注释自称「Part 11a」待做；补丁 0007 的标题单指转
鼠标是目前唯一生效的引擎触控）。LEC 不等 11a、也不与它双画：
走上游已生效的 `InputSource` 抽象 + 自写 overlay（下节）。
因此 `horizon-touch.json` 目前对 LEC 触控**不起作用**（只影响
mod 触控按钮的合并读数）；设置单源是外壳的
`lec-settings.json`（`LECSettings`）。若引擎线把设置翻译写进
`horizon-touch.json`，须知它现在是惰性的，且将来若改走上游
11a，必须与 lec-settings 同值同步、且 overlay 停画，避免
灵敏度双重生效与两层按钮叠画。

## 注入点：语义输入，不合成键鼠

上游已留好设备抽象 `horizon_client::input_source::InputSource`
（手柄走的同一条）：游戏每帧问它 `move_vector`（模拟移动向量
`[left, forward]`）、`holds(mapping)`（原版映射名，如 `key.jump` /
`key.use`）、`look`（本帧视角转动，`Entity.turn` 单位即鼠标像素）。
LEC 在 lec-bridge 注册自己的工厂（`src/touch.rs`，engine feature），
源只读一块共享状态；Swift overlay 只写状态（C ABI `lec_touch_*`）。
不合成桌面键鼠事件：摇杆是真模拟量，视角不依赖光标抓取，按钮是
映射级按住语义，与键位重绑不冲突。

一个上游缺口：游戏 tick 的移动只问内部手柄适配器
（`input_move_for_tick` → `pad_move_for_tick`），注册源能转视角、
能按按钮，唯独走不了路。补丁 0012 让 tick 在有注册源时改问源，
形状与手柄一致（八方向键、外部服务器走 heading）。

## 控件（横屏 overlay，`TouchControls.swift`）

- 左下浮动摇杆：拇指落点为底座，半径 56pt 内跟随，松手回中；
  推右 = 右移（left=-1），推上 = 前进（forward=+1）。引擎侧
  0.12 死区 + 重缩放，轻推慢走、满推全速。
- 右半屏视角滑动：非按钮区域拖动，增量点数累积，引擎每帧排空；
  1pt ≈ 0.3°（缩放 2.0 单位/pt × 0.15°/单位），再乘设置页灵敏度。
  积压封顶 600pt，卡顿恢复不甩头。
- 按钮：跳跃（右下大钮）、攻击（按住=左键，挖/打）、放置
  （按住=右键，`key.use`）、潜行（点按锁定/解锁，不用一直按）、
  疾跑（按住，或摇杆推满前进缘 forward≥0.92 自动疾跑、收回
  即停；两路取或）、背包/丢弃/换手（右上小钮）。滑出按钮即
  释放、滑回重按（touchDragExit/Enter，去重边沿；潜行锁定钮
  忽略滑入滑出防二次翻转），取消/松手释放，不粘键。
- 左上「触控」开关：隐藏整层（菜单需要点按时），隐藏即清全部
  按住状态（含潜行锁定钮熄灯、疾跑两路复位）。切后台/失活
  （willResignActive，如控制中心）同样清状态；引擎侧每帧发现
  菜单打开/失焦/无玩家也清状态，双保险防粘键。
- 设置页已有三项接通：显示开关、不透明度、灵敏度，安装 overlay
  时读 `LECSettings`（灵敏度钳到滑杆范围 0.3–2.5，防手改
  json 甩头）。`TouchControlsOverlay.refreshSettings()` 可重读
  不透明度/灵敏度（不动显隐，不覆盖玩家手动开关），供整合者
  在启动页再次呈现时调用；不调用则改设置需重进游戏生效。

## 呈现时机

启动页点「进入游戏」dismiss 后，ShellCallbacks 把 overlay 装到
key window 上（引擎横屏窗口之上）。标题画面阶段 overlay 已在，
但引擎侧 `menu_open` 时源不移动/不转视角/清按钮，标题点按仍走
0007 的触控转鼠标；overlay 空白区 hitTest 穿透，但摇杆区
（左下 38%×72%）与视角区（右 58% 全高）会吃掉落在区内的菜单
点按——标题/背包等菜单若按钮落在这两区，需先点左上开关隐藏
整层（隐藏后全穿透）。这是已知限制，根治要引擎把 `menu_open`
经桥接推给外壳自动显隐。背包等游戏内菜单打开时 overlay 不会自动
隐藏（引擎菜单状态未暴露给外壳），用左上开关手动关——这是已知
限制，后续可经桥接回调把 `menu_open` 推给外壳自动显隐。

## 未做 / 未验证

- 未真机验证：overlay 与 winit 窗口的层级、多点触控
  （摇杆+视角+跳跃同时）、旋转后布局、按钮手感与尺寸。
- 背包/丢弃/换手是按住语义注入，引擎对这些映射的边沿触发
  （点按开背包）是否认 `holds` 未验证；跳跃/潜行/疾跑/攻击/放置
  的按住语义与手柄同路，置信度较高。
- 快捷栏选格（点按物品栏）、聊天、视角切换、暂停菜单按钮未做。
  补法已核：聊天/视角/快捷栏都有现成映射名（`key.chat` /
  `key.togglePerspective` / `key.hotbar.1`–`9`，上游 actions.rs），
  桥接 `lec_touch_button` 追加枚举值（8 起）+ overlay 小钮即可，
  边沿语义同背包一样未验证；**暂停没有映射名**（原版是 Escape
  屏幕处理），`holds` 注入不了，需桥接源在 `frame()` 里对暂停
  边沿做专门处理或引擎补丁，不能假装加个按钮就行。
- 震动反馈（`Feedback`）忽略未接；自定义布局/按钮大小未做。
- 本机验证口径：lec-bridge host 测试（死区/缩放/视角排空/映射/
  ABI 往返）、补丁 0012 对上游副本 apply + reverse-check、
  占位 C 口径 iOS target check（见合并报告）。Swift 无 Xcode
  编译验证。
