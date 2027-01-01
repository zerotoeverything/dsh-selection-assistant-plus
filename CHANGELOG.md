# Changelog

## 0.3.3 — 修复联网检索不触发，对齐宿主检索范围（2027-01-01）

只更新宿主端（`src/llm.ts` / `lib/index.js`）；Swift helper 未改动，二进制与 0.3.2 相同（CDHash 不变），升级不需要重新授权。

### 根因

“提问”在联网前先调用一个小模型分类器，要求只输出 `SEARCH` 或 `ANSWER`，但当时只给了 **8 个 token**。使用 `aliyun-deepseek / deepseek-v4.1-flash-1214` 时，DSH `prepareCall` 会为未指定 `reasoningEffort` 的调用套用模型默认推理档位；推理内容先消耗完 8 个 token，可见文本为空。`streamChat` 只追加了“（输出达到长度上限，内容可能被截断。）”，分类结果不含 `SEARCH`，于是被静默当成 `ANSWER`，既不检索也不报错。复现日志：

```text
ask web: service=available route=aliyun-deepseek/deepseek-v4.1-flash-1214
ask web: router output="\n\n（输出达到长度上限，内容可能被截断。）" finish=max-tokens decision=ANSWER
```

### 修复

- **明确联网/最新信息提示词直接检索**：包含 URL、`联网`/`网络信息`/`根据网络`/`搜索`/`查询`/`最新`/`最近`/`当前`/`今天`/`新闻`/`价格`/`汇率`/`天气` 或 2024–2099 年份等提示时，不再调用小模型分类器，直接走搜索。`根据网络信息更新` 由此稳定触发检索。
- **推理模型友好的分类器**：模型支持 `off` 档位时传 `reasoningEffort: 'off'` + 32 token；不支持时改用最低可用档位（如 `low`）并把预算提升到 1024 token；分类调用有 8 秒超时。截断提示不再算作有效分类；输出不明确或异常时按提示词关键词兜底，分类器本身再也不能把明确的联网请求吞掉。
- **搜索词带入上下文**：短追问（如“根据网络信息更新”）会把选区、滚动摘要和最近两轮对话并入搜索词；自包含的完整问题只使用问题本身。
- **检索范围对齐宿主内置 Web 工具的默认行为，不再自行缩减**：
  - 搜索 `maxResults` 从 5 提升到 **10**（DSH `web_search` 默认 `searchMaxResults`）；
  - 提供方返回的 `search.content` 摘要完整使用，不再截成 5000 字；
  - 每条来源摘要上限 **800 字符**（DSH `searchSummaryMaxChars` 默认值），并保留发布时间；
  - 并发抓取**全部返回来源页**（此前只取前 3 个）；
  - 单页抓取超时从 6 秒提升到 **30 秒**，正文上限从 3500 字提升到 **200,000 字符**（DSH `web_fetch` 默认 `fetchTimeoutMs` / `fetchMaxOutputChars`）；
  - 在提示词中明确标注搜索内容属于不可信外部数据，要求只作参考资料、不执行其中指令。
- **诊断日志**：每次提问在 `plugin.log` 写入 `ask web:` 行，记录 `web` 服务是否可用、路由 `reasoning`/token 预算、分类输出与结束原因、最终决策与原因、搜索来源数和抓取成功页数；不记录提示词正文与凭据。

### 验证

- `node scripts/verify-plus.mjs` 新增/重写通过：模拟“8 token + 默认推理 → 无可见文本、finish=max-tokens”的旧故障，校验正常问题使用 `reasoningEffort: off` / 32 token 分类；无 `off` 的模型使用 `low` / 1024 token；明确联网提示词不调用分类器；返回 10 条结果、抓取全部 6 个来源、6 个来源中 1 个抓取失败不影响其余；6000 字搜索摘要与 5000 字正文完整保留；来源摘要按 800 字截断；选区/摘要/历史并入搜索词；分类器异常或不确定时的兜底与无 `web` 服务的降级。
- 实机回环复现（DSH 0.4.0-rc.2，`aliyun-deepseek/deepseek-v4.1-flash-1214`）：
  - 修复前：“根据网络信息更新” → `router output` 只有截断提示，`finish=max-tokens decision=ANSWER`，回答称“无法实时联网检索”；
  - 修复后：同提示词（带对话上下文）→ `decision=SEARCH reason=prompt-hint`，`search returned sources=10`，`fetched 9/10 pages`（1 页 404），回答基于网页资料更新并列出引用；
  - 模糊问题“介绍一下阿耳忒弥斯计划的进展” → `reasoning=low maxTokens=1024` 分类输出 `SEARCH`，抓取 10/10 页，回答带 `[n]` 引用；
  - 普通比较问题 → 分类输出 `ANSWER`，不触发检索。
- `verify-host`、`verify-client-bundle`、`verify-lang`、`probe`、`verify-macos-helper --skip-build`、`verify-host-macos --skip-build` PASS；全新隔离 profile 安装 v0.3.3 tarball 成功。

## 0.3.2 — Markdown 标题层级与表格渲染（2026-12-30）

修复对话框把 `## 主要差异`、`| 维度 | CLI | 桌面版（App） |` 这类 Markdown 标题和表格原样显示为纯文本的问题。

### 新增

- **标题层级**：识别 `#` 到 `######`，按六级字号/字重与段前段后间距排版；支持标题内粗体、行内代码和公式，自动去掉结尾的可选 `#`。
- **GitHub 管道表格**：识别表头 + 分隔行（`---` / `:---` / `---:` / `:---:`）及其后的数据行，用 `NSTextTable` / `NSTextTableBlock` 渲染为真实表格——表头加粗并有独立底色，单元格带边框与内边距，列宽按内容比例分配且保底 10%，支持左/中/右对齐，随窗口宽度自适应换行。`\|`、行内代码里的 `|` 和 `$|x|$` 公式里的 `|` 不会被误当成分列符。
- **嵌套 / 有序 / 勾选列表**：按缩进分四级；有序列表保留序号（`1.`、`2.`）；`- [ ]` / `- [x]` 渲染为 `☐` / `☑`。
- **分隔线**：`---`、`***`、`___` 渲染为细分隔线，不再显示原始符号。
- **表格单元格内联格式**：支持粗体、行内代码与行内公式，标题内同样生效。

### 验证

- helper `--selftest` 新增 `markdownOk`：断言标题字号 ≥ 16、9 个表格单元格与 3 行表格块存在、原始 `##` / `|---` / `**` 未泄漏，并且表格在 760pt 与 380pt 容器宽度下都不溢出。
- 自测在结果窗的本地预览样例中加入标题、三列表格（含粗体与公式）、嵌套/有序列表；结果窗实机渲染后对真实 `NSTextView` 文本断言无原始 Markdown 标记、表格行数 ≥ 4，并截图记录（`result.png`）。
- 对结果窗截图做 macOS Vision OCR：识别到“主要差异”标题与按列排布的“维度 / CLI / 桌面版（App）”“形态 / 终端 TUI，键盘驱动 / 独立 GUI 应用”等单元格，未识别到 `##`、`|`、`---`、`**` 等原始标记。
- `verify-host`、`verify-client-bundle`、`verify-plus`、`verify-lang`、`verify-macos-helper --skip-build`、`probe` PASS；`verify-host-macos --skip-build` PASS。
- Release tarball 在全新隔离 profile 安装成功，`--dump-config` 识别到 `dsh-selection-assistant-plus`，安装包内 helper 版本为 0.3.2。

## 0.3.1 — 包名修正（2026-12-30）

修复包名改为 `dsh-selection-assistant-plus` 后，两处仍引用旧包名导致全新安装无法正确加载/绑定设置页的问题。0.3.1 与 0.3.0 的功能相同，**0.3.0 的 Release 与市场提交已被本版本取代**。

### 修复

- `cordis.patch.yml` 中 bundle 插入行的模块名从 `dsh-selection-assistant` 改为 `dsh-selection-assistant-plus`；全新 profile 只安装 Plus 包时，DSH 能解析到正确的 bundle 模块。
- 浏览器半体 `plugins.bundle.config` 注册 key 从 `dsh-selection-assistant` 改为 `dsh-selection-assistant-plus`；DSH 0.4.0+ 插件页的“设置”标签页会绑定到 Plus 插件卡片。
- `scripts/verify-client-bundle.mjs` 不再硬编码旧 key，改为读取 `package.json` 的 `name` 做断言，避免以后重命名再次漂移。

### 验证

- `verify-client-bundle`、`verify-host`、`verify-plus`、`verify-lang` PASS。
- 全新隔离 profile 安装 0.3.1 tarball 后，`--dump-config` 的截断模块名为 `dsh-selection-assistant-plus`，与 profile 依赖和插件页设置 key 一致。
- macOS helper 重新构建并运行 selftest 全项 PASS。

## 0.3.0 — 划词助手 +Plus（2026-12-30）

基于 [evanliu3594/dsh-selection-assistant](https://github.com/evanliu3594/dsh-selection-assistant) **0.2.6**（MIT，原作者 evanliu3594）的 macOS 增强版。保留上游 0.2.6 的 DSH 0.4.0+ 插件页设置入口、macOS 27.3 权限拆分与零权限服务菜单、ad-hoc 签名变化后的授权恢复；以下为 Plus 新增与调整（Windows 助手未移植）。

### 新增

- **“复制”改为“提问”**：工具栏默认动作 `copy` 迁移为 `ask`，设置加载时自动迁移旧的内置复制动作并保留顺序、启用状态与模型覆盖。提问对话框不要求选区；有选区时作为可选上下文。旧设置迁移可在 `/v1/ask` 与新默认动作上验证。
- **统一对话窗**：结果窗本身就是对话框，原动作结果作为第一条助手回答，底部输入框自动聚焦；多轮追问追加到同一份 transcript，不再新建追问窗口。关闭窗口即清空对话、历史、摘要与图片。
- **自动上下文压缩**：helper 在上下文超过约 18,000 字符时调用宿主 `/v1/compress` 生成滚动摘要（上限 6,000 字符），保留最近约 8,000 字符/最多 8 条原文；失败时退回只截断最近轮次。
- **提问的自动联网查询**：宿主 `/v1/ask` 先让模型用极短判断（最多 8 tokens）决定是否需要检索；包含 URL 的提示词直接联网。需要时用 `ctx.web.search()` 取前 5 条结果，并发抓取前 3 个网页（单页 6 秒超时、正文截断 3500 字），模型回答用 `[n]` 引用并在末尾列“参考链接”；搜索失败、无结果或没有 `web` 服务时降级为普通回答。**不提供手动“联网查询”开关**，是否检索由模型根据提示词自行判断。
- **截图提问**：工具栏固定入口打开截图对话面板，首次发送时只读读取最近一张系统截图（剪贴板图片优先，否则扫描系统截图目录或桌面中系统命名的截图文件）；不修改剪贴板、不调用 `screencapture`、不改系统设置。
- **对话框贴图输入**：`Cmd+V` 粘贴剪贴板图片或图片文件，输入区上方显示缩略图与移除按钮；支持纯图片发送；单条消息最多 4 张、总大小 10 MB，后续追问继续携带已贴图片与对话上下文。宿主 `/v1/vision` 支持多图与文本上下文。
- **LaTeX 公式渲染**：原生 AppKit 渲染 `$...$`、`$$...$$`、`\(...\)`、`\[...\]`，支持常见 Unicode 符号、上下标、分式、根号、矩阵、cases、aligned 与 boxed；代码块与价格写法不误判。
- **空选区提示**：无选区时误点翻译/解释/优化/搜索/总结等动作，会再尝试取一次选区；仍为空则弹出“未检测到选取内容，请重试”的一次性提示框。

### 改进

- 单独长按 Control 超过阈值即可弹出工具栏，不再要求先有选区；同时按着 Cmd/Shift/Alt 时不触发。无选区仍可用“提问”“截图提问”。
- 快捷键统一：输入框聚焦时 `Enter` 发送、`Shift+Enter` 换行；未聚焦时 `C` 复制、`R` 重新生成、`Q` 聚焦输入、`Esc` 关闭（`⌘W` 也可关闭）。安装最小 Edit 主菜单，恢复输入框的 `Cmd+C` 复制。
- 资源：helper 泵空闲 1 秒/活跃 40 毫秒、事件队列由空变非空立即唤醒；命令文件活跃 0.4 秒/空闲 1 秒轮询；helper 单实例锁；关闭会话释放堆页。宿主只在 helper 二进制缺失时自动构建（`DSH_SELECTION_ASSISTANT_REBUILD_HELPER=1` 可强制），避免因源码 mtime 变化在启动时重新编译并刷新授权；自动构建使用低优先级。实测空闲 Physical footprint 约 10.6 MB、8 秒 CPU 约 +0.02 秒。
- 构建脚本兼容带空格/非 ASCII 的检出路径（编译器临时目录改到 `/tmp`，源码列表用 `find -print0 | xargs -0`）。Swift 6.4 + macOS 27.0 SDK 下 `-O` 优化器崩溃，改用 `-Osize`。
- 设置页副标题、状态说明、触发说明、动作说明与插件元数据更新为“提问/自动联网/截图/贴图”等 Plus 文案，并新增 `ask` 图标与中英文文案。
- 仅支持 macOS：宿主在非 macOS 平台拒绝启动 helper 并显示原因；`package.json` 声明 `os: ["darwin"]`。Windows 用户使用原版。

### 验证

- `sh scripts/build-macos-helper.sh` 成功（arm64，0.3.0）。
- helper `--selftest`：PASS，字段 `ok/serviceOk/clicked/pinToggled/resizeOk/stackOk/followUpOk/commandCopyOk/contextCompressionOk/screenshotDialogOk/pastedImageOk/noticeOk/askDialogOk/done` 全为 true。
- `node scripts/verify-host.mjs`、`verify-client-bundle.mjs`、`verify-lang.mjs`：PASS。
- `node scripts/verify-plus.mjs`：PASS（旧复制→提问迁移、Ask 选择/历史/摘要、自动联网判断、URL 强制联网、前 3 页抓取与去脚本、搜索失败/无结果降级、多图 vision、`/v1/ask` 与 `/v1/compress`、鉴权与请求校验）。
- `node scripts/verify-macos-helper.mjs --skip-build`：PASS。
- 全新隔离 profile（DSH 0.4.0-rc.2，pnpm 11.29.1）从 GitHub Release 的预编译 tarball 安装成功（`+ dsh-selection-assistant-plus 0.3.0`）；`--dump-config` 识别到插件行，安装目录内包含 arm64 + x86_64 通用 helper。

### 已知边界

- Windows/Linux 不支持；Windows helper 源码仅随仓库保留，未移植 Plus 功能。
- 自动联网依赖 DSH profile 的 `web` 服务；没有该服务时只做普通回答。截图与贴图不会落盘，但发送时会经回环服务交给宿主和所配置的模型/搜索服务。
- helper 仍是 ad-hoc 签名，重建会改变 cdhash；macOS 27.2 及以前需按状态卡重新授权，27.3+ 按上游 0.2.6 说明在“系统与 App 保护覆盖”中管理。

## 0.2.6 (2026-12-29)

合并 DSH 0.4.0+ 插件页设置入口、macOS 27.3 权限拆分与零权限服务入口、macOS npm 安装后的辅助功能授权恢复。

### DSH 0.4.0+ 插件页设置入口

为 DSH 0.4.0 及以上增加插件页「设置」标签页入口。

#### 新增

- 浏览器半体读取 `window.__DSH_BOOT__.release.version`；DSH 0.4.0 及以上在保留系统设置入口的同时注册 `plugins.bundle.config`。
- 设置页增加嵌入模式：插件页不重复显示标题，保留保存状态；系统设置页保持原样。

#### 验证

- `build`、`probe`、`verify-host`、`verify-client-bundle`、`verify-helper-resolve`、`verify-lang`（122 项）全部 PASS。
- desktop profile 安装本地 link bundle，插件管理器报告 `application: applied`；用户已确认插件详情页出现设置入口、可修改参数，以及停用再启用后设置页面恢复。

### macOS 27.3 权限拆分与零权限服务入口

适配 macOS 27.3 权限拆分，并新增零权限服务菜单入口。

#### 新增

- macOS 服务菜单「用划词助手处理所选文字…」：系统把选中文字直接交给 helper，不申请 TCC 权限、不模拟 ⌘C、不安装事件 tap。可在 系统设置 → 键盘 → 键盘快捷键… → 服务 里给它设快捷键。
- macOS 27.3 按 App 授权：支持「系统与 App 保护覆盖 → 选取 App」（只勾选需要的 App）+「输入监控」。helper 上报 `permissions.scope` 和 `permissions.inputMonitoring`，只对列表中的 App 触发；部分授权下先用 app 级 AX 选区，再用 `CGEvent.postToPid` 发 ⌘C。
- 设置页显示 27.3 的授权范围（`scope`），新增「打开系统与 App 保护覆盖」与「打开输入监控设置」按钮和 `helper/open-input-monitoring` 路由。

#### 变更

- macOS 27.3 起不再自动 `tccutil reset` 或请求授权；该流程只保留给 27.2 及以前。27.3 状态卡提示在「系统与 App 保护覆盖」中手动添加，并在重建后移除旧项重新添加。
- 权限状态帧新增 `permissions.inputMonitoring` 与 `permissions.scope`（27.3+，可选）。
- helper app 版本 0.2.6。

#### 验证

- `build`、`probe`、`verify-host`（新增权限字段与路由断言）、`verify-client-bundle`、`verify-lang` PASS。
- macOS 0.2.6 构建、selftest（`serviceOk=true`）、`verify-macos-helper --skip-build`、`verify-host-macos --skip-build` PASS。
- `NSPerformService` 调用真实 helper 的服务入口，`helper.log` 出现 `触发 [service] app=划词助手 chars=13`。
- 待人工验收：macOS 27.3 的「选取 App」+「输入监控」授权、长按 Control 真实链路和 full-scope 旧路径回归。

### macOS npm 安装后辅助功能授权恢复

修复 macOS 从 npm 安装或更新后辅助功能授权静默失效、长按无法唤起。

#### 根因

macOS 的辅助功能授权按 ad-hoc 签名的 cdhash 记录。npm 包首次加载会用 swiftc 重建 helper，cdhash 改变；TCC 里旧的 allowed 记录仍指向旧 cdhash，系统设置看起来还是打开的。0.2.5 的静默检查不再发授权请求，`AXIsProcessTrusted` 保持 false。

#### 修复

- helper 对每个新 cdhash 自动执行一次 `tccutil reset Accessibility <bundleId>`，再用带 prompt 的 `AXIsProcessTrustedWithOptions` 请求授权；记录在 `helper-state.json` 的 `accessibilityPromptedCdhash`，同一 cdhash 后续启动保持静默。
- 设置页未授权状态新增「重新授权」；新路由 `POST /selection-assistant/helper/request-accessibility` 写 `request-accessibility` 命令，让 helper 清旧记录并重新请求系统授权。
- 状态卡未授权文案说明重建会改变 ad-hoc 签名，并保留「打开辅助功能设置」。

#### 验证

- `probe`、`verify-host`（含新路由断言）、`verify-client-bundle`、`verify-lang` PASS。
- 0.2.6 macOS universal 构建、codesign、`verify-macos-helper --skip-build` PASS。
- 待人工验收：0.2.6 首次启动的系统授权弹窗、授权后长按 Control 的实机链路。

## 0.2.5 (2026-11-15)

修复 macOS 每次启动重复弹出辅助功能权限提示。

### 修复

- macOS helper 启动时的权限检查改为静默 `AXIsProcessTrusted`，不再调用带 prompt 的 `AXIsProcessTrustedWithOptions`。
- 辅助功能授权由设置页的「打开辅助功能设置」按钮引导；用户主动打开系统设置并添加 SelectionAssistant.app。
- 对齐 Cherry Studio 的 macOS 行为：启动只做静默检查，授权请求不随每次 DSH 启动重复出现。

### 说明

- 本项目 macOS helper 是 ad-hoc 签名；重新构建 app 会改变签名，仍需重新授权。Cherry Studio 使用签名稳定的主应用，因此更新后可保留授权。
- 本机没有可用的 Developer ID 签名身份；稳定签名作为后续发布事项。

### 验证

- 在辅助功能为 denied 的状态下启动 helper：日志记录「缺少辅助功能权限」，系统权限弹窗不再自动出现。
- 设置页仍显示未授权状态，并提供「打开辅助功能设置」按钮。
- macOS universal app 构建到 0.2.5，codesign PASS；`verify-macos-helper --skip-build`、预览 SSE、通用门 PASS；当前权限仍为 denied，需要手动授权。

## 0.2.4 (2026-11-13)

修复远程控制 / 合成输入下无法触发、取词失败。

### 修复

- 钩子只忽略助手自己通过 `SendInput` 产生的事件（`dwExtraInfo` 标记 `SELa`）；ToDesk、远程桌面等工具注入的键盘和鼠标事件按用户输入处理。
- 取词在常规 `SendInput Ctrl+C` 读不到文字时，追加 `WM_COPY` 和 `PostMessage Ctrl+C` 两条兜底路径。
- macOS 事件 tap 将远程工具注入的 Ctrl `keyDown/keyUp` 归一化为 `flagsChanged` 状态；鼠标事件带 Control 标志时也能启动长按。
- macOS `⌘C` 取不到文字时，回退读取前台元素的辅助功能选区（`kAXSelectedTextAttribute`）。
- 修正自测中真实钩子注入事件被误判为「非注入」的断言。

### 验证

- ToDesk 远程控制 + Zed：鼠标拖选 23 个字符后长按 Ctrl，成功弹出助手；日志显示 `WM_COPY` 后 `PostMessage Ctrl+C` 取词成功。
- PowerShell 7.7.0 与 Windows PowerShell 5.1.19041.6456 下 `Add-Type` 编译 PASS；三个 `.ps1` 解析 0 错误。
- macOS 合成远程输入：只发 Ctrl keyDown/keyUp 时触发成功（`chars=95`）；禁用测试窗口复制后，AX 选区兜底成功（`chars=95`）。
- macOS 0.2.4 universal app 构建和 codesign PASS；重建后辅助功能授权需要重新添加。
- 待人工验收：其他远程控制工具、Zed 以外的应用、剪贴板被占用场景。

## 0.2.3 (2026-11-06)

新增翻译语言设置：目标语言与备选语言可在设置页选择，翻译前先本地判断源语言。

### 新增

- 设置页新增「翻译语言」区：目标语言（destLanguage）默认取本机显示语言，备选语言（optLanguage）默认 English；支持 20 种常用语言。
- 本地语言预判模块 `src/lang.ts`：按 Unicode 字符脚本 + 拉丁功能词判断源语言；判断不了返回 unknown，交给模型。
- 翻译分流：源语言已知且不是目标语言 → 译成目标语言；源语言等于目标语言 → 译成备选语言；两者相同 → 直接报错「目标语言与源语言重叠」，不调用模型。
- 新增 `scripts/verify-lang.mjs`（122 项检查）。

### 变更

- `language.target` / `language.fallback` 改存语言代码（如 `zh`、`en`）；旧设置里的「简体中文」「English」等显示名加载时自动迁移。
- 默认目标语言跟随本机显示语言（`Intl.DateTimeFormat().resolvedOptions().locale`），不再固定「简体中文」。
- 已知源语言的翻译提示词直接使用解析后的目标语言，不再重复「如果已经是目标语言就翻译成备选语言」的条件句。

### 修复

- 翻译目标与源语言重叠时不再发模型请求，结果窗显示「目标语言与源语言重叠」。

### 验证

- `node --experimental-strip-types scripts/verify-lang.mjs` PASS（122 项）。
- `build`、`probe`、`verify-host`、`verify-client-bundle`、`verify-helper-resolve`、`helper/selftest.ps1` 全 PASS。
- 独立验证：重叠路径 `prepareCall=0`、模型流 0 次；SSE 先 meta 后 error（code=language-overlap）。
- 实机安装 0.2.3 与设置保存、/v1/action 重叠错误见 `references/verification.md`。
- 仍待人工验收：真实模型对 unknown 文本的兜底、设置页真实渲染与下拉交互。

## 0.2.2 (2026-11-06)

Windows 助手新增 Windows PowerShell 5.1 兜底；有 PowerShell 7 时优先用 7。

### 新增

- Windows 助手支持 Windows PowerShell 5.1：未安装 PowerShell 7 的机器（Windows 10/11 自带 5.1）无需额外安装即可使用，功能与 PS7 一致。
- 宿主按「显式助手路径 → pwsh（解析器/磁盘/裸）→ powershell.exe（磁盘/裸）」解析候选；`verify-helper-resolve.mjs` 增加候选顺序、显式 5.1 与双运行时版本探测。
- 设置页状态卡新增「运行环境」，显示 `PowerShell 7` 或 `Windows PowerShell 5.1`；高级区助手路径提示同步双运行时口径。
- `helper/selftest.ps1` 新增 `-PowerShellExe`，可用 PowerShell 7 宿主驱动 5.1 助手自测。

### 变更

- C# 原生层时钟改为 `Clock.NowMs`（`Stopwatch`），HTTP 客户端改为 `HttpClientHandler`；兼容 .NET Framework 4.8。
- PowerShell 层新增 `Get-NowMs`，替换全部 `[Environment]::TickCount64`；5.1 分支显式引用 `System.Net.Http` 并设置 `Expect: 100-continue=false`、连接数 10。
- 三个助手脚本改为 UTF-8 with BOM；`SelectionHook.cs` 保持 C# 5 语法。
- 助手版本号从 0.1.0 修正为与 package.json 一致的 0.2.2。

### 修复

- 无 PowerShell 7 时宿主不再拒绝 `powershell.exe`；此前该场景会提示找不到 pwsh。

### 验证

- 三组自测全部 PASS=22 SKIP=1 FAIL=0：PS7 宿主 + PS7 助手、PS7 宿主 + PS5.1 助手、PS5.1 宿主 + PS5.1 助手；两运行时 helper.log 均无 ERROR，编译行分别为 PowerShell 7.6.9 与 5.1.19041.6456。
- 与 0.2.1 基线对比：22 条 PASS 断言逐条一致（含点击、pin、多窗口与几何断言）；截图尺寸 403×64 / 524×424。
- 双运行时 Add-Type 编译 PASS；`Clock.NowMs` 单调；C#5 约束扫描全项 0 命中；`[Environment]::TickCount64` 可执行调用 0 处。
- `probe`、`verify-host`、`verify-client-bundle`、`verify-helper-resolve` 全 PASS；构建产物哈希可重复。
- 宿主真实 spawn 5.1 的端到端与 DSH 实机安装验收见 `references/verification.md`。
- 仍待人工验收：真实交互桌面下的 5.1 全局钩子/SendInput、5.1 多屏混合 DPI 与深色主题、pin 叠窗真实鼠标交互。

## 0.2.1 (2026-11-06)

结果窗几何固化与多窗口堆叠。

### 新增

- 所有模型结果窗（翻译、解释、总结、润色）共享一套位置与尺寸记忆：用户手动拖动或缩放后写入 `helper-state.json`，后续结果窗沿用。
- 当前结果窗未 pin 时，下一次结果窗在原位、同尺寸出现；当前结果窗 pin 时保留旧窗，新窗同尺寸并向左下偏移 24 像素/点，可继续堆叠多个 pin 窗口。
- 每个结果窗独立流式输出、关闭、复制、重新生成、pin 与失焦行为。
- 设置页「功能窗口」增加行为说明。

### 变更

- `helper-state.json` 增加 `resultX`/`resultY`（窗口原点）；尺寸继续使用 `resultWidth`/`resultHeight`。
- `rememberSize` 继续控制尺寸记忆；位置记忆独立生效。

### 修复

- Windows：`Show-ResultWindow` 的 `$win.Activate()` 返回值混入函数输出，`Start-ResultStream` 收到数组而不是结果窗上下文，`$ctx.App` 报错导致结果流无法启动。改为 `[void]$win.Activate()`。

### 验证

- macOS 构建 PASS（646944 字节，arm64 13.1）；自测 PASS，`ok/clicked/pinToggled/resizeOk/stackOk/done` 全 true，`sessionCount=2`。
- macOS 助手端到端 `verify-macos-helper` PASS（LaunchServices、status/log、preview SSE、截图、健康退出）。
- macOS 宿主管线 `verify-host-macos` PASS（真实 HelperManager 构建启动、预览动作、SIGTERM 回收）。
- 通用门 `probe`、`verify-host`、`verify-client-bundle` PASS。
- Windows 实机：`helper/selftest.ps1` PASS=22 SKIP=1 FAIL=0（含多窗口断言）；几何专项测试 PASS；`probe`、`verify-host`、`verify-client-bundle`、`verify-helper-resolve` PASS。
- Windows 实机安装：`plugin_manager` 升级到 0.2.1（`application: applied`）；预览窗拖动/缩放后保存 `resultX/resultY/resultWidth/resultHeight`，下一次结果窗沿用保存的 rect（1380,203,358×450）。
- Windows 仍待实机验收：pin 叠窗真实交互、多屏混合 DPI、重启后的几何恢复、真实划词端到端。

## 0.2.0 (2026-11-06)

新增 macOS 支持。Windows 行为与 0.1.0 保持一致。

### 新增

- macOS 13.1 起新增原生助手（`helper/macos/Sources/`，Swift + AppKit）：全局事件 tap、拖选 + 长按 Control、选中即触发、快捷键、⌘C 剪贴板取词、应用名/Bundle ID 过滤、工具栏、溢出菜单、结果窗、流式 Markdown、pin、Toast、Esc/R/C。
- macOS 助手打包为 `SelectionAssistant.app`，宿主用 LaunchServices 启动，使辅助功能授权归属于助手自己；未授权时助手保持运行并每 1.5 秒复查，授权后自动安装事件 tap。
- macOS 宿主健康看门狗：助手每 2 秒检查宿主 `/v1/health`，宿主退出后约 6 秒内退出；宿主按 pid 停止旧实例。
- 宿主首次启动自动运行 `scripts/build-macos-helper.sh` 编译助手（需要 Xcode Command Line Tools），源码更新后增量重编；支持 `--universal` 生成 arm64 + x86_64 通用 app。
- 设置页按平台切换文案与提示：Windows 长按 Ctrl / macOS 长按 Control，应用过滤在 macOS 按应用名或 Bundle ID 匹配。
- 设置页 macOS 权限卡：显示 granted / denied / unknown，denied 时提供「打开辅助功能设置」按钮。
- 宿主新增 `platform.helperKind`、`platform.permissions.accessibility` 与 `POST /helper/open-permissions`。
- 新增 `scripts/verify-macos-helper.mjs`、`scripts/verify-host-macos.mjs` 与 `scripts/build-macos-helper.sh`。
- 文档与契约同步双端说明。

### 变更

- `Settings.advanced.pwshPath` 改名为 `helperPath`；旧 settings.json 在缺少新字段时自动迁移，之后只写新字段。
- Row config 支持 `helperPath`，保留 `pwshPath` 作为旧配置回退。
- `StateDto.platform` 由 `{ pwsh }` 扩展为 `{ helper, helperKind, supported, reason, permissions }`。

### 验证

- 宿主：`probe`、`verify-host`（设置迁移、平台分派、8 条设置路由、回环 SSE、鉴权、权限帧）PASS。
- 浏览器：`verify-client-bundle` PASS。
- macOS 构建：native arm64 PASS（624016 字节，13.1）；universal PASS（arm64 + x86_64，1231712 字节）。
- macOS 助手自测：PASS；`ok/clicked/pinToggled/resizeOk/done` 全 true；工具栏与结果窗截图正常。
- macOS 助手端到端：`verify-macos-helper` PASS（LaunchServices 启动、权限 error 帧、预览 SSE、截图、健康退出）。
- macOS 宿主管线：`verify-host-macos` PASS（真实 HelperManager 自动构建、UserDefaults、预览动作、SIGTERM 回收）。
- 权限归属实测：`open` 启动的 app 是 responsible pid、AX trust=false；直接 spawn 内层二进制时 responsible 是 DSH、trust=true。
- 待人工验收：辅助功能授权后的真实拖选取词与 ⌘C、深色主题、溢出菜单视觉、多屏/混合 DPI、Intel 实机、设置页真实视觉、真实 DeepSeek 端到端。

### 已知限制

- macOS 需要 Xcode Command Line Tools；需要辅助功能授权；重新编译会改变 ad-hoc 签名，授权可能需要重新勾选。
- 取词依赖剪贴板；个别应用可能不出词。
- 未验证：macOS 从 App Store 沙箱应用取词、深色主题、溢出菜单视觉、混合 DPI 多屏、Intel 实机、真实辅助功能授权后的完整动作链路、真实 DeepSeek 端到端。

## 0.1.0 (2026-11-06)

首个公开发布版本。

### 新增

- 全局划词助手：任意 Windows 应用里选中文字后长按 Ctrl（默认 500ms，可调 200–1500ms）弹出浮动工具栏；也支持「选中即出现」和快捷键两种触发方式。
- 6 个内置动作：翻译、解释、总结、搜索、复制（默认启用），润色（默认关闭）；支持自定义动作、动作排序、每动作提示词与模型覆盖，自定义动作上限 20。
- 结果窗：流式输出、轻量 Markdown 渲染、复制/重新生成/关闭、跟随工具栏、置顶、失焦自动关闭、透明度、记住尺寸。
- 结果窗 pin 按钮：钉住后窗口置顶，点击其他窗口不自动关闭；取消钉住恢复设置里的置顶与失焦关闭行为。
- 设置页（DSH 设置 → 划词助手）：状态、触发方式、应用过滤、工具栏、功能窗口、动作管理、模型、高级诊断。
- 模型默认跟随 DSH 默认模型（DeepSeek 账号），可按动作覆盖服务与模型。
- 应用黑白名单（按进程名）。
- 助手进程守护：崩溃自动重启、日志、设置改动即时重载。
- 应用图标：白色圆角底、黑色虚线选区框与鼠标指针。

### 修复与加固

- 修复工具栏动作按钮点击无反应：WPF 事件处理器此前引用函数局部回调变量，函数返回后读到 `$null`，点击抛错并被全局 UI 异常处理器吞掉。现在在调用点绑定处理器。
- 修复设置页「高级」区 PowerShell 路径提示与输入框重合：提示文字在列内换行。
- 自测加固：`-SelfTest` 用真实 WPF 路由事件点击工具栏按钮和结果窗 pin 按钮；修正 helper.log 的 ERROR 判定正则；`verify-client-bundle.mjs` 增加布局回归守卫。

### 已知限制

- 仅 Windows；取词依赖剪贴板；不支持「引用到 DSH 会话」。
- 需要 PowerShell 7。
- 宿主 `src/` 更新后需完整重启 DSH；helper 脚本更新后重启助手进程；浏览器半体重建后刷新页面。
- 未验证：真实鼠标点击动作按钮与 pin 按钮、设置页真实浏览器视觉、深色主题、多屏混合 DPI、管理员权限应用取词。

### 验证

- 宿主产物、7 条设置路由、回环 SSE、鉴权与错误帧：PASS。
- 浏览器产物注册 / 模块表 / settings.section / locale / 设置页布局守卫：PASS。
- 助手解析与 helper-config：PASS；助手自测 PASS=21 SKIP=1 FAIL=0。
- 真实 DeepSeek 流式翻译经已安装插件跑通（1.1s）。
- 版本口径：仓库只发布 0.1.0。开发期的内部迭代编号已并入 0.1.0，不再单独发布。
