<p align="center">
  <img src="icon.svg" width="96" height="96" alt="dsh-selection-assistant-plus icon">
</p>

# dsh-selection-assistant-plus（划词助手 +Plus）

macOS 专属的 DeepSeek Harness 划词助手增强版。它在原版 **0.2.6** 的基础上保留选区动作、DSH 0.4 插件页设置入口、macOS 27.3 权限拆分与零权限服务菜单，并把结果窗升级为统一对话面板：同一窗口多轮追问、长对话自动摘要、截图与贴图提问、LaTeX 公式渲染，以及由模型自行判断的联网检索（回答带参考链接）。

> **出处与署名**：原项目 [evanliu3594/dsh-selection-assistant](https://github.com/evanliu3594/dsh-selection-assistant)（MIT）由 **evanliu3594** 创建。本仓库是它的衍生 **+Plus** 版，由 [zerotoeverything](https://github.com/zerotoeverything) 维护，**不是原作者的官方版本**。原版继续支持 Windows 与 macOS；Plus 版目前仅支持 macOS，Windows 用户请安装原版。原版与 Plus 的详细差异见下表，版权与许可说明见 [NOTICE.md](NOTICE.md)。

[![GitHub](https://img.shields.io/badge/GitHub-zerotoeverything-181717?logo=github)](https://github.com/zerotoeverything/dsh-selection-assistant-plus) ![平台](https://img.shields.io/badge/platform-macOS-blue) ![许可](https://img.shields.io/badge/license-MIT-green) ![类型](https://img.shields.io/badge/type-DSH%20bundle-green)

![划词助手 +Plus Markdown 标题与表格渲染（本地自测截图）](docs/preview-markdown.png)

![划词助手 +Plus 提问对话框（本地自测截图）](docs/preview-ask.png)

## Plus 版与原版的区别

以下对比以本仓库合并时的上游 **0.2.6** 为基准。

| 方面 | 原版 0.2.6 | 划词助手 +Plus |
|---|---|---|
| 平台 | Windows 10/11 + macOS 13.1+ | **仅 macOS 13.1+**，Windows 请用原版 |
| 工具栏“复制” | 复制选中文字 | 改为 **“提问”**：无需选区即可打开空白对话框；有选区时作为可选上下文；原复制快捷键仍在结果窗可用 |
| 结果窗 | 流式结果窗，可复制/重生成 | **单一对话窗**：原回答与多轮追问在同一份 transcript，输入框常驻；写入图片也只发在当前会话 |
| 追问上下文 | 无多轮追问 | 多轮历史 + 滚动摘要；上下文超过约 18,000 字符时自动压缩旧轮次，压缩失败则只保留最近轮次 |
| 联网查询 | 搜索动作打开浏览器 | 提问时由模型自行判断是否检索；需要时按宿主内置 Web 工具的默认范围用 `ctx.web` 搜索并抓取**全部**返回来源页，回答用 `[n]` 引用并附参考链接；失败/无结果自动降级为普通回答，没有手动开关 |
| 截图与图片 | 仅文本 | **截图提问**（只读最近一张系统截图）与 **对话框 `Cmd+V` 贴图/图片文件**；单条消息最多 4 张、总大小 10 MB；无文字时默认“请描述并分析这张图片。” |
| Markdown 排版 | 按纯文本/Markdown 源码显示 | 渲染标题层级（`#`–`######`）、GitHub 管道表格（真实单元格、表头底色、边框、对齐）、嵌套/有序/勾选列表、粗体、行内代码、代码块、分隔线和 LaTeX 公式（`$...$`、`$$...$$`、`\(...\)`、`\[...\]`，支持分式、根号、上下标、矩阵、cases 等） |
| 无选区触发 | 取不到文本时不弹工具栏 | 单独长按 Control 也能弹出工具栏，可直接用“提问”“截图提问”；误点需要文本的动作时弹出“未检测到选取内容，请重试”提示 |
| 快捷键 | 基础按键 | 输入框聚焦时 `Enter` 发送、`Shift+Enter` 换行；未聚焦时 `C` 复制、`R` 重新生成、`Q` 聚焦输入、`Esc` 关闭；补齐 Edit 主菜单，修复 `Cmd+C` |
| 资源 | 启动时按源码 mtime 重编译 helper | 仅缺失二进制时自动编译（可用 `DSH_SELECTION_ASSISTANT_REBUILD_HELPER=1` 强制）；自适应泵空闲 1 秒/活跃 40 毫秒；helper 单实例锁；上次实测空闲 Physical footprint 约 10.6 MB、8 秒 CPU 约 +0.02 s |
| 隐私 | 结果不落盘 | 对话、追问历史、滚动摘要、截图与贴图只保存在当前窗口的进程内存，**关闭窗口立即清空**；不写入设置、日志或缓存文件 |

Plus 版保留的上游 0.2.6 能力：DSH 0.4.0+ 插件页设置标签页、macOS 27.3 按 App 授权与“系统与 App 保护覆盖”、零权限系统服务菜单、ad-hoc 签名变化后的授权恢复，以及翻译语言本地分流。上游的 Windows 助手（PowerShell/WPF）源码仍保留在仓库中供参考，Plus 没有为它移植“提问”、截图/贴图或公式渲染。

## 它做什么

- 在浏览器、Word、PDF 阅读器、聊天软件等任意应用里选中文字。
- 按住 Ctrl（macOS 为 Control）约 0.5 秒（可调 200–1500ms），鼠标旁弹出浮动工具栏；不需要先拖选文字，直接长按也能弹出，方便直接使用“截图提问”。同时按着 Cmd/Shift/Alt 时不会触发，避免和系统截图等组合键冲突。
- 工具栏上的每个动作都是一次模型调用：默认启用翻译、解释、总结、搜索、提问（原“复制”位置），润色默认关闭。
- 翻译动作按「目标语言 / 备选语言」自动分流：本地先判断选中文字的语言，非目标语言译成目标语言，已经是目标语言则译成备选语言；两者相同时，目标语言原文直接报错「目标语言与源语言重叠」，不调用模型。判断不了的语言交给模型处理。
- 结果窗流式显示 DeepSeek 输出，可复制、重新生成、调整大小、钉在最前；跟随工具栏、置顶、失焦可自动关闭。
- Markdown 输出不再以源码显示：标题按层级排版，管道表格渲染为带表头底色、边框和对齐的真实表格，列表支持嵌套/有序/勾选，公式走原生 LaTeX 渲染。
- 结果窗从首次弹出起就是对话框形式：原动作结果作为第一条助手回答，下方输入框自动聚焦；用户直接输入追问或新提示词即可在同一个对话框内继续，模型带着原选中文字、原回答和此前追问历史继续回答，不再新建窗口，也不覆盖已有内容。
- 长对话超出上下文预算时自动调用模型把较早的追问轮次压缩成滚动摘要，仅保留最近轮次原文继续追问；压缩失败时退回为只携带最近轮次。
- 工具栏提供“截图提问”：点击后在对话面板输入问题或提示词再发送，helper 才读取最近一张系统截图（剪贴板图片优先，否则回退到截图保存目录或桌面中按系统命名的最新截图），按提示词交给当前模型处理；只读读取，不修改剪贴板、不调用截图命令、不改系统设置。
- 工具栏“提问”随时打开空白对话面板（不要求选区；有选区时作为可选上下文），直接输入提示词即可问答；宿主会让模型根据提示词自行判断是否需要联网检索，需要时搜索、抓取网页并整理为带参考链接的回答，无需手动开关。
- 对话框输入框支持直接贴图：`Cmd+V` 粘贴剪贴板图片或图片文件，缩略图显示在输入区上方，可逐张移除或仅贴图不写文字直接发送；单条消息最多 4 张、总大小不超过 10 MB，发送时携带当前对话上下文（原选区、原回答、追问历史），后续追问会继续带上已贴图片。
- 所有对话（含追问、滚动摘要和截图预览）都只存在于当前窗口的进程内存中，关闭窗口立即清空，不写入插件设置、日志或缓存文件；重新打开是全新对话。
- 未选中文字时仍可长按 Control 打开工具栏；如果此时误点了翻译、解释、优化、搜索、总结等需要文本的动作，插件会再尝试取一次选区，仍为空则弹出“未检测到选取内容，请重试”的提示框。
- 快捷键策略统一：输入框聚焦时 `Enter` 发送、`Shift+Enter` 换行，字母键正常输入；输入框未聚焦时按 `C` 复制、`R` 重新生成、`Q` 聚焦输入框、`Esc` 关闭（`⌘W` 也可关闭）。
- 模型默认跟随 DSH 的默认模型（桌面版即 DeepSeek 账号模型），也可在设置里单独指定服务与模型。
- 设置页在 DSH 设置 → 划词助手 +Plus；DSH 0.4.0 及以上还在 插件（Plugins）→ 划词助手 +Plus → 设置标签页显示同一设置页。

## 依赖

| 依赖 | macOS |
|---|---|
| 系统 | macOS 13.1 及以上；Windows 不支持，请使用[原版](https://github.com/evanliu3594/dsh-selection-assistant) |
| 原生助手 | Swift + AppKit，打包为 `SelectionAssistant.app` |
| 构建工具 | Xcode Command Line Tools（`xcode-select --install`） |
| 系统权限 | macOS 27.3 起可零权限用服务菜单；长按 Control 需要「系统与 App 保护覆盖（选取 App）」+「输入监控」（27.2 及以前为「辅助功能」） |
| DSH | 0.2.x 桌面版，需要 `llm` 服务；自动联网检索还需要可用的 `web` 服务 |

不需要额外 API Key、不需要管理员权限

macOS 27.3 更新后请先看 [macOS 27.3 权限说明](#macos-273-权限说明)：最省权限的做法是服务菜单入口，不需要任何系统权限。

## 安装

在 DSH 里安装本 bundle（三选一）：

```text
# 方式一：让 Agent 用 plugin_manager install_bundle 安装本仓库
target: https://github.com/zerotoeverything/dsh-selection-assistant-plus

# 方式二：命令行（源码，首次加载自动编译 helper）
dsh plugin --profile desktop add https://github.com/zerotoeverything/dsh-selection-assistant-plus

# 方式三：预编译包（GitHub Release，内含 arm64 + x86_64 通用 helper，无需 Xcode）
dsh plugin --profile desktop add https://github.com/zerotoeverything/dsh-selection-assistant-plus/releases/download/v0.3.3/dsh-selection-assistant-plus-0.3.3.tgz
```

Plus 版当前通过 GitHub 仓库与 GitHub Release 分发，尚未发布到 npm。源码安装时 `helper/macos/bin` 不在 git 中，首次加载会自动编译 helper（需要 Xcode Command Line Tools）；预编译包已包含 universal helper，无需本地编译。本地开发时可以先克隆仓库，再把克隆目录交给 `install_bundle` 或 `dsh plugin add`，用 `link:` 安装便于改代码。本地卸载、重装与踩坑见 [references/install.md](references/install.md)。

插件管理器通常热应用安装和卸载，返回 `application: applied` 即生效。设置页没有「划词助手」入口时，完整重启 DeepSeek Harness；只刷新页面不够。DSH 0.4.0 及以上也可在 插件（Plugins）→ 划词助手 → 设置标签页确认入口。首次加载时插件会：

1. 在 `~/.dsh/selection-assistant/` 创建设置与日志；
2. 在 `127.0.0.1` 随机端口启动助手通信服务；
3. 检查 `helper/macos/bin/SelectionAssistant.app`；缺失时以低优先级运行 `sh scripts/build-macos-helper.sh` 编译，已有二进制时直接通过 LaunchServices 启动，不再因为源码 mtime 变化在启动阶段重编译。修改 Swift 源码后请手动运行构建脚本（或启动 DSH 时设置 `DSH_SELECTION_ASSISTANT_REBUILD_HELPER=1`）。

打开 设置 → 划词助手，确认状态卡显示「运行中」。

### macOS 27.2 及以前：辅助功能授权

macOS 27.2 及以前需要「辅助功能」权限才能监听全局事件并发送 ⌘C。helper 启动时做静默检查；只有首次安装、或 helper 重新编译后 cdhash 变化时，才自动清理旧授权记录并发一次系统授权请求（同一个 cdhash 只请求一次）。macOS 27.3 及以后请看下一节。

1. 首次安装或更新后，在系统弹窗里点「打开系统设置」；
2. 在 系统设置 → 隐私与安全性 → 辅助功能 中打开 `SelectionAssistant` 的开关（列表里可能显示为“划词助手”）；
3. 回到 DSH，状态卡在数秒内变为「运行中」。

没有弹窗或先关掉了：点状态卡的「重新授权」。它会清理旧记录并再次发起系统授权请求。也可以点「打开辅助功能设置」，用 `+` 选择 `helper/macos/bin/SelectionAssistant.app`；不要选 app 里的内层二进制。

## macOS 27.3 权限说明

macOS 27.3 把原来的「设备控制与数据访问」拆成两项设置：「系统与 App 保护覆盖」和「无障碍」。普通 App 不能再自己弹出授权框；「无障碍」只列出 Apple 指定的辅助技术。原来在「辅助功能」里添加 App 的授权，现在归到「系统与 App 保护覆盖」。

本项目在 macOS 27.3 上有三种用法。按需要选一种，不需要全部都开。

| 用法 | 需要的系统权限 | 适合 |
|---|---|---|
| 服务菜单（零权限） | 无 | 想用尽量少的权限，偶尔划词翻译 |
| 选取 App | 系统与 App 保护覆盖 → 选取 App；输入监控 | 想保留长按 Control，只在自己常用的 App 里用 |
| 覆盖系统保护 | 系统与 App 保护覆盖 → 覆盖系统保护 | 要在所有 App 里用长按 Control，权限范围最大 |

「系统与 App 保护覆盖」是 macOS 27.3 放置辅助功能 API 的位置，系统会把它描述为能控制其他 App、访问所有数据。helper 用这个权限读取当前选区，并在需要时向目标 App 发送 ⌘C；它不扫描文件，也不读屏幕内容。

### 零权限：服务菜单

1. 在任意 App 里选中文字，点右键 → 服务 → 「用划词助手处理所选文字…」。工具栏会出现。
2. 可以给它设一个快捷键：系统设置 → 键盘 → 键盘快捷键… → 服务 → 文本 → 找到「用划词助手处理所选文字…」，点右侧添加快捷键。以后选中文字后按这个快捷键。
3. 这条路径由系统把选中的文字交给助手。它不需要 TCC 授权，不模拟 ⌘C，也不安装事件 tap。

服务菜单的名称随系统语言变化。中文系统显示「用划词助手处理所选文字…」，英文系统显示「Process Selection with Selection Assistant…」。

### 按 App 授权：保留长按 Control

1. 打开 系统设置 → 隐私与安全性 → 系统与 App 保护覆盖（英文界面：System & App Protection Override），点 +，选 `SelectionAssistant`，再选「选取 App」（Choose Apps）。
2. 在「选取 App」里只勾选需要划词的应用，例如 Safari、Microsoft Edge、Word。每个 App 的权限选「始终」（At Any Time）；选「先请求许可」（Ask First）时，第一次读取选区的 App 会单独询问，允许后再划一次词。
3. 打开 系统设置 → 隐私与安全性 → 输入监控（Input Monitoring），点 +，选 `SelectionAssistant`，打开开关。
4. 回到 DSH → 设置 → 划词助手，点「重启助手」。状态卡应显示「运行中」和「已允许“选取 App”」。
5. 只在这个列表里的 App 中长按 Control 才会触发。助手用该 App 自己的辅助功能元素读取选区；读不到时用 `CGEvent.postToPid` 只向这个 App 发送 ⌘C。

### 覆盖系统保护：旧体验

只有在所有 App 里都需要长按 Control 时才选「覆盖系统保护」（Override System Protections）。系统会连续确认 5 项风险。27.2 及以前授予的权限在升级后仍然有效。若长按 Control 没有反应，再确认「输入监控」里已允许 `SelectionAssistant`。

### 更新或重新构建后

helper 使用 ad-hoc 签名。重新构建会改变它的 cdhash，旧授权在系统设置里可能仍显示为已勾选，实际已经失效。

0.2.6 起，macOS 27.3 下不再自动执行 `tccutil reset`，也不再主动弹授权框。系统不允许普通 App 自己弹这个框。请到「系统与 App 保护覆盖」里移除旧的 SelectionAssistant 项，再按上面的步骤重新添加。需要手动清理时，在终端运行：

```bash
tccutil reset Accessibility com.evanliu3594.dsh-selection-assistant.helper
tccutil reset ListenEvent com.evanliu3594.dsh-selection-assistant.helper
```

本项目不申请屏幕录制、完全磁盘访问或 Apple Events 权限。服务菜单路径不安装全局事件监听。

## 使用

1. 在任意应用里用鼠标选中一段文字。
2. 按住 Ctrl（macOS 为 Control）约 0.5 秒，直到工具栏出现（默认触发方式；不拖选文字直接长按也可以）。
3. 点动作按钮：翻译 / 解释 / 总结 / 搜索 / 提问（润色需在设置里启用）。
4. 结果窗出现在工具栏下方并自动聚焦底部输入框；回车发送、`Shift+Enter` 换行；Esc 关闭，R 重新生成，C 复制，Q 聚焦输入框。
5. 点结果窗标题栏的 pin 按钮可钉住窗口：钉住后窗口保持最前，点击其他应用不关闭；再点一次取消钉住，恢复设置里的置顶与失焦关闭行为。
6. 手动拖动或缩放结果窗后，几何会固定。下一次划词时，未 pin 的旧窗会被原位同尺寸替换；旧窗已 pin 时旧窗保留，新窗同尺寸并向左下偏移 24 像素（macOS 为 24 点），可继续堆叠。

触发方式可以改成「选中即出现」或「快捷键」，见设置页。

### 提问（自动联网查询）

点击工具栏的 **提问**，无需先选中文字即可打开空白对话框；有选区时选区会作为可选上下文。输入提示词发送后，宿主先判断是否需要联网：

- 提示词包含 URL，或明确要求联网/搜索/最新/近期/当前/新闻/价格等实时信息时，直接进入检索，不再依赖小模型分类；
- 其余问题由模型用极短判断决定是否检索：支持 `off` 档位的模型用 `reasoningEffort: off` 与 32 token 分类；模型不提供 `off` 时改用最低可用档位（如 `low`）并给 1024 token；分类超时（8 秒）、报错或输出不明确时按提示词关键词兜底；
- 检索范围与 DSH 内置 `web_search`/`web_fetch` 工具的默认值一致：搜索取最多 **10** 条结果，每条来源摘要上限 800 字符；并发抓取**全部返回来源页**，单页超时 **30 秒**，正文上限 **200,000 字符**；提供方返回的搜索摘要（`search.content`）完整保留，不再截成 5000 字；
- 追问式提示词（如“根据网络信息更新”）会把选区、滚动摘要和最近两轮对话并入搜索词，并为来源编号、以 `[n]` 引用、在末尾列出“参考链接”；
- 搜索失败、无结果或当前 profile 没有 `web` 服务时，给出一句说明并退回普通回答，不会卡住。

这里没有单独的“联网查询”开关，是否检索由模型根据提示词决定。每次提问的联网决策（服务是否可用、路由 `reasoning`/预算、路由输出、搜索来源数、抓取成功数）会写入 `plugin.log` 的 `ask web:` 行，不记录提示词正文。

### 截图提问与贴图

- 点击工具栏的 **截图提问**，在对话框里输入问题后发送；helper 只在首次发送时读取最近一张系统截图（剪贴板里的图片优先，否则扫描 `com.apple.screencapture` 的保存目录或桌面中系统命名的截图）。它不调用 `screencapture`、不修改剪贴板、不改系统设置。
- 任意对话框输入框获得焦点后按 `Cmd+V`，可粘贴剪贴板图片或图片文件。缩略图显示在输入区上方，可逐张移除；只贴图不写文字也能发送，默认提示词是“请描述并分析这张图片。”
- 每条消息最多 4 张图片、总大小不超过 10 MB；发送时携带当前对话上下文（选区、原回答、历史、摘要），后续追问继续带图。截图与贴图都只保留在内存里。

## 设置项

| 分区 | 内容 |
|---|---|
| 状态 | 启用开关、助手进程状态、macOS 权限状态（27.3 显示授权范围与输入监控）、重启 |
| 触发方式 | 选中文字 / 长按触发键 / 快捷键；长按时长；快捷键 |
| 翻译语言 | 目标语言（默认取本机显示语言）、备选语言（默认 English）；本地判断源语言后分流 |
| 工具栏 | 紧凑模式（只显示图标）、最多直显动作数、缩放 |
| 功能窗口 | 跟随工具栏、记住大小、失焦自动关闭、置顶、透明度；手动调整后固定位置/尺寸 |
| 功能 | 动作启用与排序、编辑提示词、自定义动作、每动作模型覆盖、搜索引擎；默认动作含“提问” |
| 模型 | 服务、模型、推理强度、温度（留空跟随 DSH 默认） |
| 高级 | 助手路径（macOS app 路径）、日志级别、预览工具栏、查看日志 |

设置保存到 `~/.dsh/selection-assistant/settings.json`，保存后只重启助手进程，不重启 DSH。

## 数据结构

```text
~/.dsh/selection-assistant/
  settings.json        设置（唯一真源）
  helper-config.json   每次启动助手时写入的运行配置
  helper-state.json    助手记住的结果窗位置/尺寸、工具栏位置等
  command.json         设置页「预览工具栏」的一次性命令
  helper.log           助手日志
  plugin.log           宿主插件日志
```

对话内容、追问历史、滚动摘要、截图和贴图**不在**这个目录里：它们只存在于 helper 当前进程的内存，关闭对话框立即清空。

## 架构

```text
任意应用 ──选区 / 长按 / 服务菜单──▶ macOS 助手进程（Swift + AppKit）
                          │ 全局事件 tap / 选区读取 / 统一对话窗
                          ▼
                    本机回环 HTTP（随机端口 + 每次启动随机 token）
                          ▼
                    DSH Host 插件（Node：ctx.llm / ctx.web / ctx.attachments）
                          ▼
          DeepSeek（或配置的模型路由）；需要时调用 Web 搜索与抓取
```

- 宿主半体（`src/`，构建到 `lib/index.js`）：设置持久化、模型调用、联网决策与抓取、图片附件转发、上下文压缩、助手进程生命周期、两个 HTTP 面。Plus 在 Windows 上会拒绝启动 helper，并在状态页说明只支持 macOS。
- 助手进程（`helper/macos/`）：唯一碰操作系统的一层。Swift + AppKit 源码由 `swiftc` 编译成 `SelectionAssistant.app`，宿主用 LaunchServices 启动它，保证辅助功能授权算在助手自己头上。Windows 助手源码仍保留，但未移植 Plus 功能，也不在本版支持范围内。
- 设置页（`src/client/`，构建到 `lib/client.js`）：注册在 DSH 设置里的 React 页面；DSH 0.4.0 及以上额外注册插件页「设置」标签页，两处显示同一页面。

为什么不把悬浮窗做成 DSH 自己的窗口：DSH 插件宿主运行在独立 Node 子进程里，拿不到 Electron 的 `BrowserWindow`；跨应用置顶窗口只能由独立原生进程提供。

## 安全边界

- 回环服务只绑 `127.0.0.1`，每次启动生成新 token，请求必须带 `Authorization: Bearer`。
- 取词走「保存剪贴板 → 复制快捷键 → 读剪贴板 → 还原剪贴板」；macOS 复制失败时读取当前选区。服务菜单路径由系统直接传入所选文字。只读当前选取的文字，不截屏。
- 插件不落任何凭据；模型调用复用 DSH 自己的账号/密钥与模型路由。
- 设置页路由只挂在 DSH 自己的 web 服务上，同源、无 CORS 头。
- 助手进程从插件目录运行，日志不含剪贴板内容。
- macOS 不申请屏幕录制、全盘访问或 Apple Events。服务菜单入口不需要 TCC 权限；长按 Control 在 27.3 上使用「系统与 App 保护覆盖（选取 App）」和「输入监控」，27.2 及以前只使用「辅助功能」。
- 联网检索只在判断需要时发生；检索内容来自配置的 DSH Web 搜索服务与全部返回来源页（沿用宿主 Web 工具默认上限），不建立持久索引或缓存。回答里按 `[n]` 标注来源并附参考链接。
- 截图读取只访问系统截图目录、桌面中系统命名的截图文件或剪贴板图片；贴图只处理用户在输入框主动粘贴的图片。二者都不会写入磁盘或后台上传，发送时经回环服务交给宿主。
- 所有对话、摘要、缩略图和原图随窗口销毁；会话结束调用堆释放，历史里只保留缩略图而不是全分辨率解码图。

## 已知限制

- **仅支持 macOS 13.1+**。Windows 与 Linux 不支持；Windows 用户请安装[原版](https://github.com/evanliu3594/dsh-selection-assistant)。
- 取词优先使用剪贴板；macOS 在模拟 ⌘C 失败时会回退读取辅助功能选区。macOS 27.3 的「选取 App」授权下先读该 App 的 AX 选区，再用 `postToPid` 发送 ⌘C。远程控制软件注入的输入已按用户输入处理；剪贴板被占用或应用不暴露选区时可能取不到文本。
- 应用过滤按应用名、Bundle ID 或可执行文件名匹配。
- macOS 从 App Store 或部分沙箱应用取词时，系统可能忽略模拟的 ⌘C。
- macOS helper 是 ad-hoc 签名，每次重新编译会改变 cdhash 并让旧授权失效。0.2.6 起，macOS 27.3 不再自动 reset 或弹授权框：请在「系统与 App 保护覆盖」中移除旧项后重新添加。27.2 及以前仍沿用 0.2.6 的自动 reset 与授权请求。
- macOS 27.3 的「选取 App」只对列表中勾选的应用生效；未勾选的应用不会触发长按 Control。所有应用都可用时选「覆盖系统保护」，或改用零权限的服务菜单。
- 高级区「预览工具栏」需要助手进程正在运行。
- macOS 宿主退出后，助手通过 `/v1/health` 检测到宿主消失并在约 6 秒内退出。
- 不支持 Cherry Studio 的「Ask Agent / 引用到对话」动作；本插件的结果窗不回到 DSH 会话里。
- 自动联网依赖 DSH profile 提供 `web` 服务；未配置或不可用时只做普通回答。搜索结果质量由所选 Web 服务决定。
- “截图提问”读取的是最近一张系统截图，不负责实时截屏；如果剪贴板里没有图片、也没有系统截图文件，会提示未找到截图。
- 单条消息的图片上限为 4 张、总大小 10 MB；超过会拒绝发送，需要减少图片后再试。
- 为避免源码 mtime 变化导致启动时重编译和授权失效，Plus 只在 helper 二进制缺失时自动构建；改 Swift 代码后请手动构建，或设置 `DSH_SELECTION_ASSISTANT_REBUILD_HELPER=1`。
- 翻译语言的本地判断是启发式：拉丁语系短句、专有名词可能判断不出来，这类文本交给模型决定；纯汉字日文会按中文处理。
- macOS 需要 Xcode Command Line Tools；没有 `swiftc` 时状态卡会给出安装命令。

## 排错

| 现象 | 处理 |
|---|---|
| 设置里没有「划词助手 +Plus」入口 | 完整重启 DSH；设置页由启动时装配的浏览器产物提供，刷新页面不够。DSH 0.4.0 及以上可同时检查 插件（Plugins）→ 划词助手 +Plus → 设置标签页 |
| 停用组件行后再启用插件，设置页或接口返回 404 | 组件行停用会在 profile `cordis.patch.yml` 留下 `disabled: true`，重新启用 bundle 不会清除。打开插件详情页的组件行开关，或用 `plugin_manager action=set_plugin target=include:selection-assistant-plus enabled=true` |
| Windows 上安装后状态卡提示仅支持 macOS | 这是意料之中的：Plus 版只支持 macOS。Windows 请卸载本包并安装[原版](https://github.com/evanliu3594/dsh-selection-assistant) |
| 提问没有联网 | 先确认当前 profile 的 `web` 服务可用；模型判断不需要联网，或提示词本身不需要外部信息时不会搜索。提示词包含 `https://` 时会直接联网。搜索失败/无结果会降级为普通回答并显示提示 |
| 贴图没有反应 | 先聚焦输入框再按 `Cmd+V`；只接受 PNG/JPEG/WebP/GIF 图片或图片文件，单条最多 4 张、总大小 10 MB。超过上限会拒绝发送 |
| 截图提问提示找不到截图 | 它只读取最近一张系统截图，不会实时截屏。先按系统截图快捷键把截图放到剪贴板，或保存到系统截图目录/桌面后再试 |
| macOS 27.3 状态卡提示未授权 | 打开「系统与 App 保护覆盖」，添加 `SelectionAssistant` 并选「选取 App」，只勾选需要的 App；再到「输入监控」允许它，点「重启助手」。0.2.6 起不再自动弹授权框，Plus 0.3.3 相同 |
| macOS 27.3 长按 Control 没反应 | 在「系统与 App 保护覆盖 → 选取 App」里加入当前 App；再确认「输入监控」里已允许 `SelectionAssistant`，然后点「重启助手」。也可以改用服务菜单入口 |
| macOS 27.2 及以前提示「需要辅助功能权限」 | 点「重新授权」，按系统弹窗打开系统设置并打开 SelectionAssistant 开关；仍失败时点「打开辅助功能设置」手动添加 app，或重启助手 |
| 每次启动 DSH 都弹辅助功能提示（27.2 及以前） | 0.2.6 起每个新 cdhash 只自动请求一次（授权前）；授权后不应再弹。反复弹时确认 helper app 已是 0.3.3，并检查是否设置了 `DSH_SELECTION_ASSISTANT_REBUILD_HELPER=1` 导致重复重建 |
| macOS 状态卡提示无法构建助手 | 运行 `xcode-select --install`，装完点「重启助手」；或手动运行 `sh scripts/build-macos-helper.sh` 看编译错误 |
| 状态卡为「错误」，助手 15 秒未就绪 | 设置 → 高级 → 查看日志；读数据目录下的 `helper.log` |
| 长按没有反应 | 确认 DSH 正在运行、助手状态为「运行中」；macOS 27.3 确认当前 App 已加入「选取 App」并允许输入监控，27.2 及以前确认辅助功能已授权 |
| 远程控制下长按 Ctrl 没有反应 | 0.2.4 起支持 ToDesk 等工具注入的键鼠输入；先确认助手运行且日志没有「未取到文本」；仍失败时在远程工具里关闭剪贴板同步，或查看 `helper.log` |
| 工具栏出现但没取到词 | 该应用不支持复制快捷键（或剪贴板被占用）；换到浏览器/记事本验证 |
| 窗口无法拖动，或按住拖动总是选中文字 | 检查 ToDesk、远程桌面、屏幕控制类工具；关闭窗口不算退出，要在托盘菜单退出并结束远程会话。主程序退出后 `ToDesk_Service` 仍可能驻留，需停服务或卸载后重试；和划词助手无关 |
| 模型报错（凭据/模型不支持） | 到 DSH 设置 → 模型，确认默认模型可用；或在划词助手设置里单独指定模型 |

## 开发与验证

```bash
# 宿主与浏览器产物
node scripts/build.mjs                  # 构建宿主 + 浏览器半体
node scripts/probe.mjs                  # 宿主产物：裸导入 + 冷上下文 apply
node scripts/verify-host.mjs            # 宿主：设置、路由、回环 SSE、鉴权
node scripts/verify-client-bundle.mjs   # 浏览器产物：注册 id / 模块表 / 设置入口槽位
node scripts/verify-plus.mjs            # Plus：Ask 路由/自动联网/降级、图片上下文、压缩、动作迁移
node --experimental-strip-types scripts/verify-lang.mjs  # 翻译语言检测与目标分流

# macOS
sh scripts/build-macos-helper.sh        # 编译 Swift 助手 app（缺失时宿主首次启动会自动调用）
sh scripts/build-macos-helper.sh --universal  # arm64 + x86_64 通用包
node scripts/verify-macos-helper.mjs    # 编译 + 窗口自测截图 + mock 宿主 SSE + LaunchServices + 健康退出
node scripts/verify-host-macos.mjs      # 真实 HelperManager 启动 app + 预览 SSE + SIGTERM 回收
# 已授权机器加 --skip-build，避免重建 app 改变 ad-hoc 签名导致 TCC 授权失效
```

本机开发前需要 esbuild CLI：执行 `npm install --no-save esbuild`，或用 `ESBUILD_BINARY` 指向已有二进制。

macOS 自动验证覆盖编译、selftest（含零权限服务入口、统一追问、截图提问、贴图、空选区提示、提问对话框）、窗口渲染、SSE、LaunchServices 启动与健康退出；`verify-plus.mjs` 覆盖主机的 Ask/联网/图片/压缩逻辑。真实系统授权、长按 Control 取词与 ⌘C 仍需在已授权机器人工验收。

Swift 6.4 搭配 macOS 27.0 SDK 时，`-O` 优化器会在本代码库上崩溃（Trace/BPT trap），构建脚本因此使用 `-Osize`；编译器临时目录放在 `/tmp` 并用 `find -print0 | xargs -0` 传递源码列表，以兼容包含空格的检出路径。这两个处理在 macOS 27.3+ 上同样可用。

`references/` 目录沿用上游 0.2.6 的契约、安装与验证记录，其中的 Windows 说明、`0.2.6` 版本号和自动重编译描述对 Plus 版不适用；Plus 的差异以本 README 和 [CHANGELOG.md](CHANGELOG.md) 为准。上游文件仍可用于理解权限、服务菜单与结果窗几何。

## 许可

MIT。原版 `dsh-selection-assistant` 由 evanliu3594 及贡献者创建，Plus 修改由 zerotoeverything 维护；两者均按 MIT 许可发布，详见 [LICENSE](LICENSE) 与 [NOTICE.md](NOTICE.md)。
