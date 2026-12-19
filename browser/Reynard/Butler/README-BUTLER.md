# 千川管家 · 组装说明（管家是 App，Reynard 是组件）

## 改了什么

| 文件 | 改动 |
|---|---|
| `Reynard/Butler/ButlerRoot.swift` | **新增**（单文件）：Gecko 会话 + 引擎封装 + 三个入口的 SwiftUI UI（对齐《千川_原型_按录屏》10 屏） |
| `Reynard/SceneDelegate.swift` | 启动窗口的 root 从 `BrowserWindowManager`（浏览器壳）换成 `UIHostingController(rootView: ButlerRoot())`；扩展装好后主动 reload 一次页面 |
| `Configuration/Reynard.xcconfig` | `APP_DISPLAY_NAME = 千川管家`（desktop 名、关于页、ipa 名都跟着变） |
| 其它 | **没删任何文件**。浏览器那套（TabManager / BrowserWindow / 地址栏）仍参与编译但不进入启动路径，随时可退回去 |

工程用的是 Xcode 16 同步文件夹（`PBXFileSystemSynchronizedRootGroup`），`Butler/` 下的文件会自动进 `Reynard` target，**不需要改 project.pbxproj**。

## 现在的运行形态

```
启动 → GeckoRuntime.main（Gecko 负责进程/沙箱/JIT 初始化）
     → SceneDelegate 建窗口 → ButlerRoot（原生 SwiftUI）
     → ButlerSession：一个 GeckoSession + 一个 GeckoView，加载 qianchuan.jinritemai.com
     → 该视图常驻在层级里，平时 1pt + opacity 0.01（持 Cookie），点「网页」放大到全屏登录
数据 → 内置扩展 qianchuan-helper@local 抓接口 → native port qianchuanNative → QianchuanController → ButlerEngine → UI
```

GeckoSession **没有 JS 求值接口**，所以 UI 层完全不碰网页 DOM，只消费 `QianchuanController` 的快照——这也是为什么这套 UI 能在 Gecko 上跑，而 WKWebView 那套不能。

## 还没接完的两处（代码里已标位置）

1. **余额 / 账户日预算**：`QianchuanSnapshot` 没有这两个字段，首页卡片暂时显示录屏里的 `491.20 / 不限预算`。要真值就在扩展侧加一条 `action: "api"` 打 `v1/account/finance/get-adv-balance`（返回是**分**）与 `v1/account/daily-budget/get-account-budget`，再把结果并进 snapshot。
2. **计划商品 / 计划素材**：现在详情页两个子 tab 只显示计划级指标。扩展已有 `detail` 动作，把商品数组与素材数组回填后即可铺缩略图。

## 本地怎么验

没有 Xcode 也能看：CI 里 `xcodebuild -scheme Reynard` 编的就是这份代码。装到机器上后，第一屏应当是「巨量千川 / 投放管理 / 千川账户」三入口，而不是浏览器标签页——看到地址栏就说明 SceneDelegate 没换成功。
