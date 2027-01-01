# AGENTS.md — dsh-selection-assistant-plus（划词助手 +Plus，macOS）

> 本文件只留目标、已拍板决策与铁律；会话进展写 `handoff/`，Plus 的说明见 `README.md` 与 `CHANGELOG.md`，构建与验证细节见 `references/development.md`，历史验证记录见 `references/verification.md`（`references/` 为上游 0.2.6 文档，Plus 变更以 README/CHANGELOG 为准）。

## 0. 目录结构

| 目录 / 文件 | 职责 | 明细 |
|---|---|---|
| `src/`、`src/client/` | 宿主半体与浏览器半体（0.4.0+ 插件页设置与系统设置） | `references/contracts.md` |
| `helper/macos/` | Plus 支持的 macOS 助手进程（Swift + AppKit） | `helper/macos/README.md` |
| `helper/*.ps1`、`helper/lib/` | 上游 Windows 助手源码，仅供对照，Plus 不移植、不保证可用 | `helper/README.md` |
| `scripts/`、`lib/` | 构建与验证脚本、生成产物 | `references/development.md` |
| `references/` | 接口契约、开发规范、验证记录与安装配方 | `contracts.md` 是接口唯一出处 |
| `diagnosis/`、`handoff/` | 一次性排查归档、会话交接 | gitignored；最新交接 = 当前状态入口 |
| `locale/`、`icon.svg`、`package.json`、`cordis.patch.yml` | 插件元数据与安装层 | — |

## 1. 目标

让 macOS 用户在任意应用里长按 Control（有选区与否均可）弹出划词工具栏，调用 DSH 当前配置的 DeepSeek 模型完成翻译、解释、优化、总结、搜索与“提问”（模型自行判断是否联网并附参考链接），同时支持统一对话窗多轮追问、自动上下文摘要、截图提问、贴图输入与 LaTeX 渲染。模型服务默认来自 DeepSeek（通过 DSH 的 `ctx.llm`，不另存 API Key）。本仓库是 evanliu3594/dsh-selection-assistant（MIT）0.2.6 的衍生 Plus 版，**仅支持 macOS 13.1+**。

## 2. 架构（已拍板）

| # | 决策 | 理由 |
|---|---|---|
| ① | 宿主半体运行在 DSH Host 的 Node 子进程，**不碰 Electron** | 实测 `dsh-desktop-host` 用 fork 启动运行时，插件拿不到 `BrowserWindow` |
| ② | 悬浮工具栏/结果窗由独立 helper 进程提供 | 只有独立进程能跨应用置顶；macOS 用 Swift + AppKit |
| ③ | 取词以剪贴板路径为主：保存 → 复制快捷键 → 读 → 还原；macOS 复制失败时用 AX 读选区；服务菜单入口由系统直接传文字 | 不截屏；macOS 为 ⌘C；27.3 部分授权下用 postToPid；长按无选区时也显示工具栏 |
| ④ | 模型调用走 `ctx.llm.prepareCall()/stream()`，默认跟随 `agentDefaultModel` | 复用 DSH 的 DeepSeek 账号与模型路由，零凭据 |
| ⑤ | 设置存 `<DSH_HOME>/selection-assistant/settings.json`，不走 plugin row config | 保存设置不应触发插件重启；row config 只留 dataDir/helperPath 两个引导项（旧 pwshPath 兼容） |
| ⑥ | helper ↔ 宿主用回环 HTTP + 每次启动随机 token；SSE 流式 | helper 不依赖 DSH 鉴权，宿主不依赖 helper 内部结构 |
| ⑦ | 动作与多轮追问都走模型；temperature 全局 | 结果窗即统一对话窗，历史随追问携带；上下文过大时自动摘要压缩 |
| ⑧ | 仅 macOS 13.1+ | Windows helper 保留仅作上游参考；宿主在非 macOS 平台拒绝启动 helper 并显示原因。macOS 27.3 起可零权限用服务菜单，或按 App 授权；27.2 及以前需要辅助功能授权 |
| ⑨ | 不做「引用到 DSH 会话」与「Ask Agent」 | 需要 DSH 会话写入通道，超出本次范围；README 已写明 |
| ⑩ | 系统设置入口保留；DSH 0.4.0+ 追加注册 `plugins.bundle.config`（key 为包名），在插件页「设置」标签页显示同一设置页 | 设置页暂时保留；插件页入口按启动图版本判断；实施计划见 `docs/superpowers/plans/2026-12-29-plugin-settings-tab.md` |

## 3. 接口与文件归属

- `src/contract.ts` 是共享类型（Settings、ActionSettings、HelperConfig、StateDto、路由前缀、默认动作与默认提示词），宿主与浏览器半体都从它导入；helper 只看 `references/contracts.md` 的 JSON 形态。
- `src/lang.ts` 是翻译语言模块：语言表、系统默认语言、本地检测、目标分流与 `LanguageOverlapError`。设置字段 `language.target` / `language.fallback` 存语言代码。
- 翻译规则：源语言已知且不是 target → target；等于 target → fallback；target == fallback 且源语言是 target → 报错「目标语言与源语言重叠」，不调用模型；unknown 交给模型。
- 新增/修改任何跨进程字段：先改 `references/contracts.md`，再改 `src/contract.ts`，最后改两端实现。
- 默认动作（6 个）：translate / explain / summarize / search / **ask** 启用，optimize 关闭；旧的内置 copy 在设置加载时迁移为 ask；自定义动作上限 20，工具栏直显上限 8。
- Helper 新增 `/v1/ask`（模型自行决定是否用 `ctx.web` 检索，失败降级）、`/v1/vision`（多图 + 上下文）、`/v1/compress`（允许空选区），旧 `/v1/action` 追问与 SSE 保持兼容。

## 4. 构建与验证

改完 `src/` 先运行 `node scripts/build.mjs`。门禁：`probe`、`verify-host`、`verify-client-bundle`、`verify-plus`、`verify-lang`；macOS 再跑 `verify-macos-helper`、`verify-host-macos`。Windows 相关脚本（`verify-helper-resolve`、`helper/selftest.ps1`）属于上游遗留，Plus 不支持 Windows。

完整命令、平台注意事项与人工验收边界见 `references/development.md`；安装后的验证记录见 `references/verification.md`。

## 5. 规则

- 代码 ESM、无 `@deepseek-ai/*` 运行时依赖（宿主与浏览器都不 import DSH 包）；需要 DSH 服务时用 `ctx.get(...)` 的结构化类型。
- 面向用户的文案中文（或按 UI locale 双语）；日志写文件，不写凭据与剪贴板内容。
- 不修改 DSH 本体的 profile `package.json` / `cordis.patch.yml`，安装走 `plugin_manager install_bundle` 或 `dsh plugin add`。
- helper 进程只由宿主拉起与回收；stdin 关闭 = 宿主退出，helper 必须退出。
- Windows 助手的 PowerShell/WPF 源码保留在 `helper/` 仅供对照；不要为 Plus 声称 Windows 支持，也不要在 Windows 上测试/发布 Plus。宿主入口与 `package.json` 的 `os` 已限制 macOS。
- macOS 助手打包为 `helper/macos/bin/SelectionAssistant.app`，宿主用 LaunchServices（`open`）启动；直接 spawn 内层二进制的授权会算到 DSH 头上，不要改成 spawn。**只在二进制缺失时**自动编译（`DSH_SELECTION_ASSISTANT_REBUILD_HELPER=1` 强制）；改 Swift 源码后手动运行 `sh scripts/build-macos-helper.sh`。产物不提交。重新编译会改变 ad-hoc 签名，授权可能需要重新添加。27.2 及以前沿用 0.2.6：新 cdhash 首次未授权时自动 `tccutil reset Accessibility <bundleId>` 并 `AXIsProcessTrustedWithOptions(prompt: true)` 一次，`accessibilityPromptedCdhash` 记录已请求的 cdhash。27.3 起不自动 reset 或弹框，用户在系统设置手动添加。
- 构建脚本使用 `-Osize`（Swift 6.4 + macOS 27.0 SDK 下 `-O` 会崩溃），编译器临时目录放在 `/tmp`，源码列表用 `find -print0 | xargs -0` 传递，以支持带空格/非 ASCII 的检出路径。
- macOS 27.3 的新权限常量通过运行时 `dlsym` 解析（`Permissions.trustConstant`），以兼容只装有 macOS 27.0 SDK 的构建机；不要在代码里直接链接 `kAXTrustedCheckOptionTargetBundleIdentifier` / `kAXTrustedCheckTargetAllApplications`。
- macOS 27.3 权限：helper 上报 `permissions.scope` 与 `permissions.inputMonitoring`；`scope=some` 需输入监控且只对选取 App 触发，先用 app 级 AX 选区再 `postToPid`；`scope=all` 保持旧路径。零权限入口是 `NSServices`（系统通过 pasteboard 传选中文字），不装事件 tap、不模拟 ⌘C。详见 `helper/macos/README.md` 与 `references/verification.md` §19。
- macOS 没有 stdin 管道：助手每 2 秒请求宿主 `/v1/health`，连续 3 次失败即退出；宿主按 `helper-state.json` 的 pid 发 SIGTERM 停止。
- 文档语言直白、先结论后证据；不出现「不是……而是……」句式。
- 未知字段、越界数值一律在宿主侧夹紧，不信任 settings.json 与请求体。
- 公开仓库包含源码、构建产物、验证脚本、用户文档、设计文档（`references/`）与 `AGENTS.md`；`handoff/`、`diagnosis/`、`helper/preview/` 由 `.gitignore` 排除，不进入 git tree。发布前在临时副本里 `git init` + `git add -A` 核对 tracked 集合与泄漏。

## 6. 当前状态

最新发布 0.3.3（2027-01-01，Plus，宿主端更新）：修复联网检索不触发——原 8-token 路由在推理模型上仅输出“达到长度上限”提示而被当成 ANSWER；现在明确联网/最新信息提示词直接检索，其余用 `off` 或最低推理档 + 32/1024 token 分类并在超时/异常/不确定时按关键词兜底。检索范围对齐宿主内置 Web 工具默认值：10 条结果、800 字摘要、抓取全部返回来源页、30 秒超时、200k 字符，提供方搜索摘要不截断；追问会把选区/摘要/最近两轮历史并入搜索词，决策写入 `plugin.log` 的 `ask web:`。0.3.3 未重建 helper（二进制与 0.3.2 相同，CDHash 不变）。验证：`verify-plus`、`verify-host`、`verify-client-bundle`、`verify-lang`、`probe`、`verify-macos-helper --skip-build`、`verify-host-macos --skip-build` PASS，真实接口复现由 ANSWER 变为 SEARCH 并抓取网页带引用作答。

## 7. 参考

- 接口契约：`references/contracts.md`
- Plus 功能与差异：`README.md`、`CHANGELOG.md`、`NOTICE.md`
- 构建与验证规范：`references/development.md`
- 验证记录：`references/verification.md`
- 结果窗几何规则：`references/result-window-geometry.md`
- 本地安装、卸载与重装：`references/install.md`
- Windows 助手：`helper/README.md`
- macOS 助手：`helper/macos/README.md`
- Cherry Studio 对照研究：`references/cherry-studio-selection-assistant.md`
- 设置页迁移设计与计划：`docs/superpowers/specs/2026-12-29-plugin-settings-tab-design.md`、`docs/superpowers/plans/2026-12-29-plugin-settings-tab.md`
- DSH 插件开发：skill `cordis-plugin-development`。
