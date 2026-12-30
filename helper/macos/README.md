# helper/macos — macOS 划词助手进程

Swift + AppKit 实现的独立助手进程，功能对齐 Windows 版 `helper/SelectionAssistant.ps1`。源码在 `helper/macos/Sources/`，构建产物是 `helper/macos/bin/SelectionAssistant.app`（gitignored）。

接口以 `references/contracts.md` 为准；本目录只实现，不定义接口。

## 构建

```bash
sh scripts/build-macos-helper.sh              # 当前架构
sh scripts/build-macos-helper.sh --universal  # arm64 + x86_64
```

要求 Xcode Command Line Tools（`xcode-select --install`）。脚本调用 `xcrun --find swiftc`，并导出 `xcrun --show-sdk-path` 的 `SDKROOT`。swiftc 的 module cache 与 `TMPDIR` 放在每次构建独立的 `.build/build.XXXXXX` 目录，避免并发构建互相破坏。

宿主只在 `SelectionAssistant.app` 或内部二进制缺失时自动构建（使用 `nice -n 19` 降低优先级）；源码 mtime 更新不再触发启动期重编译，避免单核满载约一分钟以及 ad-hoc 签名变化导致的辅助功能授权失效。开发时修改 Swift 源码后手动运行 `sh scripts/build-macos-helper.sh`，或设置 `DSH_SELECTION_ASSISTANT_REBUILD_HELPER=1` 启动 DSH 强制重建。

产物结构：

```text
SelectionAssistant.app/
  Contents/
    Info.plist                     LSUIElement=true, bundle id com.evanliu3594.dsh-selection-assistant.helper, minimum macOS 13.1
    MacOS/SelectionAssistant      ad-hoc signed binary
```

## 宿主启动约定

宿主用 LaunchServices 启动 app，使辅助功能授权归属于助手自己：

```bash
/usr/bin/defaults write com.evanliu3594.dsh-selection-assistant.helper HelperConfigPath -string <helper-config.json>
/usr/bin/open -n -a <helper/macos/bin/SelectionAssistant.app>
```

macOS 27 的 `open --args` 不传参数，因此配置路径走 UserDefaults。helper 取配置的顺序：

1. 命令行 `--config`
2. UserDefaults `HelperConfigPath`
3. `~/.dsh/selection-assistant/helper-config.json`

## 命令行与 UserDefaults

直跑内层二进制时可用：

```
--config <path>              指定 helper-config.json
--selftest                   不装事件 tap、不连宿主，渲染窗口 + 截图 + pin/缩放断言
--screenshot-dir <dir>       自测或预览截图目录
--no-permission-prompt       兼容保留；启动检查已始终静默，不弹系统授权框
```

通过 `open` 启动时改用 UserDefaults：

| 键 | 类型 | 含义 |
|---|---|---|
| `HelperConfigPath` | String | 配置文件绝对路径 |
| `SuppressPermissionPrompt` | Bool | 兼容保留；启动检查已始终静默 |
| `ScreenshotDir` | String | 等价 `--screenshot-dir` |

## 生命周期

- 宿主写 `command.json {id,type:"preview",text}`，helper 每 400ms 轮询；新 id 触发预览。
- helper 启动后尽早把 `pid` 写入 `helper-state.json`。宿主停止时按 pid 发 SIGTERM；helper 保存状态、关闭窗口、退出 0。
- helper 每 2 秒 `GET /v1/health`（不带 token）；连续 3 次失败后退出 0。宿主退出或崩溃后约 6 秒清理。
- 同一 dataDir 只允许一个实例；新实例读到存活 pid 后直接退出 0。
- 辅助功能未授权时：启动只做静默 `AXIsProcessTrusted`，不弹系统授权框；上报 `error + permissions.accessibility=false`，进程保持运行；每 1.5 秒复查，授权后安装 CGEventTap 并上报 `ready + true`。权限由设置页「打开辅助功能设置」引导用户主动添加。
- 事件 tap 使用 `CGEventTap`（listenOnly），运行在独立线程；只忽略助手自己合成的、带 magic user-data 的事件，外部注入的键鼠事件按用户输入处理。
- 泵循环按需调度：空闲且没有对话框/流/提示时 1 秒一跳；按住 Control、流式输出、加载动画、Toast 或自测时切到 40ms；事件 tap 在队列由空变有事件时立刻唤醒主泵，因此空闲降频不影响 Control 长按触发延迟。命令文件轮询活跃时 0.4s、空闲时 1s，宿主健康检查保持 2s。
- 远程工具只发 Control `keyDown/keyUp` 而不发 `flagsChanged` 时，助手将前者归一化为状态事件；鼠标事件带 Control 标志时也能启动长按。
- `ctrl` 模式下单独按住 Control 超过阈值即弹出工具栏，不再要求存在拖选候选；同时按着 Cmd/Shift/Alt 时不触发。工具栏弹出时可能没有选中文字：点击需要文本的动作会再尝试一次 ⌘C/AX 取词，仍为空则弹出 `NoticeWindow` 提示“未检测到选取内容，请重试”；截图提问不依赖选区。
- 取词发送 ⌘C，若 Control 物理按下会先释放再恢复；剪贴板取不到文字时回退读取前台元素的 `kAXSelectedTextAttribute`。

## 结果窗几何与多窗口

- 所有模型结果窗共享一套几何。拖动标题栏结束写 `resultX/resultY`，缩放结束写 `resultWidth/resultHeight`。
- 新结果窗创建前先取当前窗口 frame 与 pin 状态，再关闭所有未 pin 结果窗。
- 当前窗未 pin：新窗在原位、同尺寸。
- 当前窗已 pin：旧窗保留，新窗同尺寸并向左下偏移 24 点（AppKit 原点 `x-24, y-24`），钳制到工作区。
- 每个结果窗是独立 `ResultSession`，拥有自己的 SSE/本地流、pin、关闭与重新生成；多个 pin 窗可同时存在。
- 详细口径见 [references/result-window-geometry.md](../../references/result-window-geometry.md)。

## 追问对话框

- `ResultWindow` 本身就是单一对话面板：首次弹出的翻译/解释/优化/总结结果作为第一条助手回答；下部始终是输入框与发送按钮，弹窗时自动聚焦输入框。
- 不再提供单独的“追问”按钮：用户直接在输入框键入追问或提示词并发送，问题与模型流式回答直接追加到同一对话记录，不会新建窗口，也不会清空原结果。
- 统一的键盘策略：输入框聚焦时 `Enter` 发送、`Shift+Enter` 换行，其他字母键正常输入；输入框未聚焦时 `C` 复制、`R` 重新生成、`Q` 聚焦输入框、`Esc` 关闭（`⌘W` 也可关闭）。所有判断都走 `ResultWindow.handleKey`，编辑输入时不会抢占字母键。
- 多轮追问共享上下文：helper 向宿主 `/v1/action` 发送 `followUp: { question, answer, label, history }`；宿主用追问专用 system prompt 把选中文字、原回答和此前追问历史拼进 user 消息，历史过长时按预算截断。
- 自动压缩上下文：未压缩上下文超过 18,000 字符时，helper 先调用 `/v1/compress` 把较早轮次合并成滚动摘要，只保留最近约 8,000 字符原文；之后 `/v1/action` 携带 `followUp.summary` 与最近轮次。压缩失败或本地预览模式下退化为仅保留最近轮次。
- 截图提问：工具栏固定入口打开截图对话面板（`ResultWindow(screenshotMode: true)`）；首次发送时才通过 `ScreenshotReader` 只读读取最近截图（`NSPasteboard` 图片优先，找不到时扫描 `com.apple.screencapture` 保存目录与桌面中按系统命名的最新截图），发送到宿主 `/v1/vision`；截图只保存在 `ResultSession` 内存中并附在用户回合预览，关闭窗口即清空。
- 贴图输入：`DialogInputTextView` 拦截 `paste:`/`pasteAsPlainText:`，从剪贴板图片或图片文件读取并归一化（单图像素最长边 2400、≤8 MB），输入区上方显示最多 4 张缩略图与移除按钮；发送后随当前会话上下文一起发到 `/v1/vision`（`images` 数组 + 原选区/原回答/历史/摘要）。会话最多保留 4 张图片、总字节 ≤10 MB，关闭窗口即清空。
- 提问对话框：工具栏 `ask` 动作打开空白 `ResultWindow(askMode: true)`（不要求选区，选区作为可选上下文），发送到宿主 `/v1/ask`；宿主先让模型判断是否需要联网检索，需要时用 `ctx.web` 搜索并抓取前 3 条网页，回答带 `[n]` 引用和参考链接，失败或无结果时降级为普通回答。可贴图，多轮追问沿用摘要压缩与阅后即焚。
- 阅后即焚：任何对话正文、摘要、截图数据都不写入插件数据目录；`ResultWindow.close()` 立即清空回合、摘要和文本存储，`ResultSession` 关闭/重建时释放截图与流状态。

## 文件职责

| 文件 | 职责 |
|---|---|
| `Sources/main.swift` | 入口、参数/UserDefaults、单实例、AppDelegate |
| `Sources/AppController.swift` | 触发状态机、取词、动作分发、SSE、command.json、权限/健康检查、SIGTERM |
| `Sources/ScreenshotSource.swift` | 最近截图只读读取（剪贴板/文件回退）、尺寸与编码归一化 |
| `Sources/Config.swift` | helper-config 解析与夹紧、默认动作、快捷键解析 |
| `Sources/Log.swift` | 本地日志 + `/v1/log` |
| `Sources/Http.swift` | POST/GET、SSE 客户端 |
| `Sources/Clipboard.swift` | 剪贴板保存/清空/读取/还原 |
| `Sources/SelectionMonitor.swift` | CGEventTap、事件队列、⌘C 注入 |
| `Sources/Theme.swift` | 深浅色板、字体、图标、屏幕坐标、双语文案 |
| `Sources/OverlayViews.swift` | NSPanel、卡片、悬停按钮、拖动柄、缩放柄、Tooltip、截图 |
| `Sources/ToolbarWindow.swift` | 工具栏、紧凑模式、溢出弹层 |
| `Sources/ResultWindow.swift` | 统一对话面板（原结果 + 多轮追问）、流式 Markdown/公式、输入框发送、pin、Esc/R/C/Q、缩放重排 |
| `Sources/NoticeWindow.swift` | 空选区等一次性提示对话框（不持有对话状态） |
| `Sources/Markdown.swift` | 粗体、行内代码、代码块、列表、LaTeX 公式识别（`$...$`、`$$...$$`、`\(...\)`、`\[...\]`） |
| `Sources/MathRenderer.swift` | 原生 LaTeX 公式渲染（Unicode 符号、上下标、分式、根号、矩阵/分段函数/对齐环境） |
| `Sources/Toast.swift` | 复制 Toast |
| `Sources/State.swift` | helper-state.json |
| `Sources/SelfTest.swift` | 离屏截图自测 |

## 自测

```bash
sh scripts/build-macos-helper.sh
helper/macos/bin/SelectionAssistant.app/Contents/MacOS/SelectionAssistant \
  --config <config.json> --selftest --screenshot-dir <dir>
```

通过时最后一行是 `SELFTEST: PASS`，退出码 0。`selftest-result.json` 字段：`ok`、`clicked`、`pinToggled`、`resizeOk`、`stackOk`、`sessionCount`、`done`、`error`、`toolbarShot`、`resultShot`、`toolbarSize`、`resultSize`、`durationMs`、`pid`。

宿主级自动验证：

```bash
node scripts/verify-macos-helper.mjs   # 构建 + 自测 + mock 宿主 SSE + LaunchServices + 健康退出
node scripts/verify-host-macos.mjs     # 真实 HelperManager 启动 app + 预览 SSE + SIGTERM 回收
```

已授予辅助功能权限的机器上，给两条命令加 `--skip-build`，验证不会重建 app、不会改变 ad-hoc 签名，TCC 授权保持有效：

```bash
node scripts/verify-macos-helper.mjs --skip-build
node scripts/verify-host-macos.mjs --skip-build
```

## 已知限制

- 辅助功能授权无法由脚本代授予；授权后的真实拖选、长按 Control、⌘C 取词需人工验收。System Settings 列表里可能显示为“划词助手”。
- 重新编译会改变 ad-hoc 签名，System Settings 里的授权可能需要重新添加。
- 自动化验证的 config/data 目录放在系统临时目录。LaunchServices 启动的 app 读取仓库/桌面下的配置会触发 macOS「桌面文件夹」TCC，自动验证不要使用 Desktop 路径。
- 深色主题、溢出菜单视觉、多屏混合 DPI 尚未逐项截图验收。
- 取词优先使用剪贴板；部分沙箱应用可能忽略模拟的 ⌘C，此时尝试辅助功能选区，若应用不暴露选区则仍取不到文字。
- `advanced.helperPath` 指向自定义路径时，应填 `.app`；填内层二进制会绕过 LaunchServices，权限归属会算到 DSH。
