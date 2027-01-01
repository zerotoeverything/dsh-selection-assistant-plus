import Cocoa
import Darwin
import Foundation
import ApplicationServices

struct LaunchOptions {
    var configPath: String?
    var selftest = false
    var screenshotDir: String?
    var noPermissionPrompt = false
}

struct LocalPreviewStream {
    var characters: [Character]
    var position: Int
    var nextTick: TimeInterval
}

/// In-flight compression of older follow-up turns into a rolling summary.
struct FollowUpCompressionState {
    var question: String
    var cutoff: Int
    var buffer = ""
}

/// One result window plus its own stream state. Pinned windows stay alive while
/// newer result windows open; each session is closed and regenerated separately.
final class ResultSession {
    let window: ResultWindow
    let action: ActionConfig
    let text: String
    let app: String
    let isScreenshot: Bool
    let isAsk: Bool
    var sse: SSEStream?
    var localStream: LocalPreviewStream?
    var followUpSSE: SSEStream?
    var followUpLocalStream: LocalPreviewStream?
    var compression: FollowUpCompressionState?
    var screenshot: ScreenshotImage?
    var screenshotShown = false
    var screenshotChecked = false
    var pastedImages: [ScreenshotImage] = []

    init(
        window: ResultWindow,
        action: ActionConfig,
        text: String,
        app: String,
        isScreenshot: Bool = false,
        isAsk: Bool = false
    ) {
        self.window = window
        self.action = action
        self.text = text
        self.app = app
        self.isScreenshot = isScreenshot
        self.isAsk = isAsk
    }

    var isPinned: Bool { window.isPinned }
}

/// Receives selections delivered through the system Services menu. macOS
/// passes the selected text in the pasteboard, so this path needs no TCC
/// permission and no synthetic keyboard events.
final class SelectionServicesProvider: NSObject {
    weak var controller: AppController?

    @objc func handleSelectionService(
        _ pboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        guard let controller else {
            error.pointee = "划词助手未就绪" as NSString
            return
        }
        if let message = controller.handleServicePasteboard(pboard) {
            error.pointee = message as NSString
        }
    }
}

final class AppController {
    // MARK: Configuration and shared services

    let config: HelperConfig
    let options: LaunchOptions
    let state: StateStore
    let strings: AppStrings
    let isSelftest: Bool
    let logger = Logger.shared
    let clipboard = ClipboardManager()
    let monitor = SelectionMonitor.shared
    let serviceProvider = SelectionServicesProvider()

    static let sampleSelectionText = "DeepSeek Harness 是一个本地 AI 智能体运行环境。选中这段文字并长按 Control，就能看到划词助手。"

    static let localPreviewMarkdown: String = {
        let fence = String(repeating: "\u{60}", count: 3)
        return """
        **翻译**（本地预览）

        ## 主要差异

        | 维度 | CLI | 桌面版（App） |
        |---|---|---|
        | 形态 | 终端 TUI，键盘驱动 | 独立 GUI 应用 |
        | 可脚本化 | **强**：codex exec 非交互模式 | 弱，主要是人机交互 |
        | 公式 | $E = mc^2$ | $\\frac{a}{b}$ |

        划词助手：选中任意文字后长按 Control，即可调用 DSH 当前配置的模型。

        - 支持流式输出
          - 嵌套项：\u{60}行内代码\u{60} 与 **粗体**
        - 支持代码块：

        1. 有序列表一
        2. 有序列表二

        \(fence)
        const answer = 42
        \(fence)

        当前为本地预览，不调用模型。
        """
    }()

    // MARK: UI and sessions

    var toolbar: ToolbarWindow?
    var noticeWindow: NoticeWindow?
    var toast: Toast?
    var sessions: [ResultSession] = []
    private(set) var activeSession: ResultSession?
    var selftestRunner: SelfTestRunner?

    var result: ResultWindow? { activeSession?.window }

    // MARK: Trigger state

    struct SelectionCandidate {
        let point: CGPoint
        let at: TimeInterval
    }

    var selectionText = ""
    var selectionApp = ""
    private var selectionCandidate: SelectionCandidate?
    private var ctrlDown = false
    private var ctrlDownAt: TimeInterval = 0
    private var ctrlCancelled = true
    private var pendingSelectionTriggerAt: TimeInterval = 0
    private var capturing = false
    private var shortcutSpec: ShortcutSpec

    // MARK: Runtime state

    private var pumpTimer: Timer?
    private var scheduledPumpDelay: TimeInterval = 0
    private var signalSources: [DispatchSourceSignal] = []
    private var shuttingDown = false
    private var tapInstalled = false
    private var permissionDeniedReported = false
    private var tapErrorReported = false
    private var lastModernPermission: Permissions.Snapshot?
    private var servicesInstalled = false
    private var nextPermissionCheck: TimeInterval = 0
    private var readyReported = false
    private var nextHealthCheck: TimeInterval = 0
    private var healthFailures = 0
    private var healthInFlight = false
    private var nextCommandPoll: TimeInterval = 0
    private var lastCommandId = ""
    private var previewToolbarShotAt: TimeInterval?
    private var previewResultShotAt: TimeInterval?

    init(config: HelperConfig, options: LaunchOptions) {
        self.config = config
        self.options = options
        self.strings = config.strings
        self.isSelftest = options.selftest
        self.state = StateStore(dataDir: config.dataDir)
        self.shortcutSpec = ShortcutSpec.parse(config.trigger.shortcut)
    }

    // MARK: Lifecycle

    func start() {
        let endpoint = config.endpoint.isEmpty ? "(none)" : config.endpoint
        logger.info("助手启动 pid=\(getpid()) endpoint=\(endpoint) mode=\(config.trigger.mode.rawValue) selftest=\(isSelftest) noPermissionPrompt=\(options.noPermissionPrompt)")
        installSignalHandlers()
        monitor.onEventsAvailable = { [weak self] in
            self?.wakePump()
        }
        startPump()
        installServices()

        if isSelftest {
            if config.trigger.mode == .shortcut && !shortcutSpec.isUsable {
                logger.warn("无法解析快捷键: \(config.trigger.shortcut)")
            }
            selftestRunner = SelfTestRunner(controller: self)
            selftestRunner?.start()
            return
        }

        guard !config.endpoint.isEmpty, !config.token.isEmpty else {
            logger.error("helper-config 缺少 endpoint 或 token")
            shutdown(reason: "缺少 endpoint 或 token", code: 2)
            return
        }
        if config.trigger.mode == .shortcut && !shortcutSpec.isUsable {
            logger.warn("无法解析快捷键: \(config.trigger.shortcut)")
        }
        readCommandBaseline()
        checkPermission(initial: true)
        maybePromptAccessibilityForNewBuild()
        nextHealthCheck = now() + 2.0
    }

    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                guard let self else { return }
                self.logger.info("收到终止信号")
                self.shutdown(reason: "signal \(sig)", code: 0)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private func startPump() {
        schedulePump(after: 0.04)
    }

    private func schedulePump(after delay: TimeInterval) {
        pumpTimer?.invalidate()
        let interval = max(0.01, delay)
        scheduledPumpDelay = interval
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            self?.pump()
        }
        RunLoop.main.add(timer, forMode: .common)
        pumpTimer = timer
    }

    /// The event tap wakes the idle one-second pump as soon as input arrives,
    /// keeping Control long-press latency low without a 25 Hz idle timer.
    private func wakePump() {
        guard !shuttingDown else { return }
        if scheduledPumpDelay > 0.05 {
            schedulePump(after: 0.01)
        }
    }

    private func hasActiveWork() -> Bool {
        if isSelftest || selftestRunner != nil { return true }
        if ctrlDown || toast?.isVisible == true { return true }
        for session in sessions {
            if session.localStream != nil || session.followUpLocalStream != nil || session.compression != nil {
                return true
            }
            if session.window.needsPumpTick { return true }
        }
        return false
    }

    private func pump() {
        guard !shuttingDown else { return }
        let current = now()
        let busy = hasActiveWork()

        if !isSelftest {
            for event in monitor.drain() {
                handle(event)
            }
            if tapInstalled && !monitor.installed {
                tapInstalled = false
                readyReported = false
                logger.warn("事件 tap 已失效，重新安装")
            }
            checkLongPress(current)
            checkPendingSelection(current)
            if !tapInstalled && current >= nextPermissionCheck {
                nextPermissionCheck = current + 1.5
                checkPermission(initial: false)
            }
            if current >= nextHealthCheck {
                nextHealthCheck = current + 2.0
                checkHealth()
            }
            if current >= nextCommandPoll {
                nextCommandPoll = current + (busy ? 0.4 : 1.0)
                pollCommandFile()
            }
        }

        for session in sessions {
            tickLocalPreview(for: session, now: current)
            tickFollowUpLocal(for: session, now: current)
        }
        for session in sessions {
            session.window.renderIfNeeded()
            session.window.animateLoading()
        }
        toast?.tick(current)
        tickPreviewScreenshots(current)
        selftestRunner?.tick(current)

        guard !shuttingDown else { return }
        var delay: TimeInterval = hasActiveWork() ? 0.04 : 1.0
        if !isSelftest {
            delay = min(delay, max(0.04, nextHealthCheck - current))
            delay = min(delay, max(0.04, nextCommandPoll - current))
            if !tapInstalled {
                delay = min(delay, max(0.04, nextPermissionCheck - current))
            }
        }
        schedulePump(after: max(0.04, delay))
    }

    private func now() -> TimeInterval {
        Date().timeIntervalSince1970
    }

    func shutdown(reason: String, code: Int32) {
        guard !shuttingDown else { return }
        shuttingDown = true
        logger.info("助手退出: \(reason)")
        pumpTimer?.invalidate()
        pumpTimer = nil
        closeAllUI()
        if !isSelftest {
            monitor.uninstall()
        }
        state.save()
        logger.flush()
        exit(code)
    }

    func closeAllUI() {
        closeToolbar()
        closeNotice()
        closeAllSessions()
        toast?.close()
        toast = nil
        TooltipPresenter.shared.hide()
    }

    // MARK: Sessions and geometry

    private func activate(_ session: ResultSession?) {
        guard let session,
              sessions.contains(where: { $0 === session }),
              session.window.isVisible else { return }
        activeSession = session
    }

    private func currentVisibleSession() -> ResultSession? {
        if let active = activeSession, active.window.isVisible {
            return active
        }
        return sessions.reversed().first { $0.window.isVisible && $0.window.isPinned }
    }

    private struct ResultPlacement {
        var contentSize: NSSize
        var preferredOrigin: NSPoint?
    }

    /// Computed before any window is closed: the geometry of the current window
    /// (or the saved geometry when none is visible) decides the next placement.
    private func computeResultPlacement() -> ResultPlacement {
        if let current = currentVisibleSession() {
            let frame = current.window.frame
            let size = current.window.contentSize
            if current.window.isPinned {
                let desired = NSPoint(x: frame.origin.x - 24, y: frame.origin.y - 24)
                let screen = ScreenGeometry.screen(containing: desired)
                let clamped = ScreenGeometry.clamp(
                    rect: NSRect(origin: desired, size: frame.size),
                    into: screen.visibleFrame
                )
                return ResultPlacement(contentSize: size, preferredOrigin: clamped.origin)
            }
            return ResultPlacement(contentSize: size, preferredOrigin: frame.origin)
        }

        let size = initialResultContentSize()
        if let saved = state.rememberedResultOrigin {
            let desired = NSPoint(x: saved.x, y: saved.y)
            let screen = ScreenGeometry.screen(containing: desired)
            let clamped = ScreenGeometry.clamp(
                rect: NSRect(origin: desired, size: NSSize(width: size.width + 24, height: size.height + 24)),
                into: screen.visibleFrame
            )
            return ResultPlacement(contentSize: size, preferredOrigin: clamped.origin)
        }
        return ResultPlacement(contentSize: size, preferredOrigin: nil)
    }

    private func closeUnpinnedSessions() {
        for session in Array(sessions) where !session.window.isPinned {
            closeSession(session)
        }
    }

    func closeSession(_ session: ResultSession) {
        guard let index = sessions.firstIndex(where: { $0 === session }) else { return }
        logger.debug("关闭结果窗 action=\(session.action.id) pinned=\(session.window.isPinned) remaining=\(sessions.count - 1)")
        session.sse?.cancel()
        session.sse = nil
        session.localStream = nil
        session.followUpSSE?.cancel()
        session.followUpSSE = nil
        session.followUpLocalStream = nil
        session.compression = nil
        session.screenshot = nil
        session.screenshotShown = false
        session.screenshotChecked = false
        session.pastedImages.removeAll()
        sessions.remove(at: index)
        session.window.suppressAutoClose = true
        session.window.close()
        malloc_zone_pressure_relief(nil, 0)
        if activeSession === session {
            activeSession = sessions.reversed().first { $0.window.isVisible }
            previewResultShotAt = nil
        }
    }

    func closeAllSessions() {
        let current = sessions
        sessions.removeAll()
        activeSession = nil
        previewResultShotAt = nil
        for session in current {
            session.sse?.cancel()
            session.sse = nil
            session.localStream = nil
            session.followUpSSE?.cancel()
            session.followUpSSE = nil
            session.followUpLocalStream = nil
            session.compression = nil
            session.screenshot = nil
            session.screenshotShown = false
            session.screenshotChecked = false
            session.pastedImages.removeAll()
            session.window.suppressAutoClose = true
            session.window.close()
        }
        if !current.isEmpty { malloc_zone_pressure_relief(nil, 0) }
    }

    // MARK: Follow-up dialog (same result window)

    private func openScreenshotQuestionFromToolbar() {
        if !isSelftest { closeToolbar() }
        openScreenshotQuestion()
    }

    /// Open the one-shot screenshot dialog. The screenshot itself is read only
    /// when the user sends the first question, and is kept in memory.
    func openScreenshotQuestion() {
        let placement = computeResultPlacement()
        closeUnpinnedSessions()
        let pseudo = ActionConfig(
            id: "__screenshot",
            kind: .llm,
            label: strings.screenshotQuestionTitle,
            icon: "screenshot",
            enabled: true,
            order: 0,
            searchUrl: ""
        )
        let window = ResultWindow(
            config: config,
            palette: Theme.current,
            actionLabel: strings.screenshotQuestionTitle,
            actionId: "",
            contentSize: placement.contentSize,
            screenshotMode: true
        )
        let session = ResultSession(
            window: window,
            action: pseudo,
            text: "",
            app: selectionApp,
            isScreenshot: true
        )
        configureCallbacks(for: session)
        window.suppressAutoClose = isSelftest
        sessions.append(session)
        activeSession = session
        let toolbarFrame = (toolbar?.visible == true) ? toolbar?.frame : nil
        window.show(
            relativeToToolbar: toolbarFrame,
            cursorPoint: NSEvent.mouseLocation,
            preferredOrigin: placement.preferredOrigin
        )
        window.focusInput()
        logger.debug("截图提问对话框已创建 origin=\(window.frame.origin) size=\(window.contentSize)")
    }

    /// Open the general Ask dialog. Selection text is optional context; the
    /// dialog starts empty and focuses the input immediately.
    func openAskDialog(action: ActionConfig) {
        let placement = computeResultPlacement()
        closeUnpinnedSessions()
        let window = ResultWindow(
            config: config,
            palette: Theme.current,
            actionLabel: action.label,
            actionId: action.id,
            contentSize: placement.contentSize,
            askMode: true
        )
        let session = ResultSession(
            window: window,
            action: action,
            text: selectionText,
            app: selectionApp,
            isAsk: true
        )
        configureCallbacks(for: session)
        window.suppressAutoClose = isSelftest
        sessions.append(session)
        activeSession = session
        let toolbarFrame = (toolbar?.visible == true) ? toolbar?.frame : nil
        window.show(
            relativeToToolbar: toolbarFrame,
            cursorPoint: NSEvent.mouseLocation,
            preferredOrigin: placement.preferredOrigin
        )
        window.focusInput()
        logger.debug("提问对话框已创建 origin=\(window.frame.origin) size=\(window.contentSize)")
    }

    private func handleFollowUpPlan(_ session: ResultSession, _ plan: FollowUpContextPlan) {
        if session.isScreenshot {
            handleScreenshotPlan(session, plan)
            return
        }
        if !plan.images.isEmpty || !session.pastedImages.isEmpty {
            let window = session.window
            appendPastedImages(plan.images, to: session)
            let history: [[String: String]]
            if let compression = plan.compression {
                history = window.applyCompressedContext(summary: nil, cutoff: compression.cutoff)
            } else {
                history = plan.history
            }
            sendVisionQuestion(session, question: plan.question, history: history, summary: plan.summary)
            return
        }
        let window = session.window
        guard let compression = plan.compression else {
            dispatchTextTurn(session, question: plan.question, history: plan.history, summary: plan.summary)
            return
        }
        if isSelftest || config.endpoint.isEmpty || config.token.isEmpty {
            // No host is available for a summary call: keep recent turns only.
            let history = window.applyCompressedContext(summary: nil, cutoff: compression.cutoff)
            dispatchTextTurn(session, question: plan.question, history: history, summary: window.followUpContextSummary)
            return
        }
        session.followUpSSE?.cancel()
        session.followUpSSE = nil
        var payload: [String: Any] = [
            "requestId": UUID().uuidString,
            "text": session.text,
            "summary": compression.previousSummary,
            "history": compression.history,
            "source": ["app": session.app],
            "locale": config.locale,
        ]
        if !window.actionId.isEmpty, window.actionId != "__followup" {
            payload["actionId"] = window.actionId
        }
        session.compression = FollowUpCompressionState(question: plan.question, cutoff: compression.cutoff)
        window.setStatus(strings.followUpCompressing, color: paletteMuted())
        let stream = SSEStream()
        session.followUpSSE = stream
        stream.onEvent = { [weak self, weak session, weak stream] kind, data in
            guard let self, let session, let stream, session.followUpSSE === stream else { return }
            self.handleCompressionEvent(kind: kind, data: data, session: session)
        }
        stream.start(urlString: config.endpoint + "/v1/compress", token: config.token, body: payload)
        logger.info("追问上下文压缩已发起请求 action=\(window.actionId.isEmpty ? "general" : window.actionId) olderTurns=\(compression.history.count)")
    }

    private func appendPastedImages(_ images: [ScreenshotImage], to session: ResultSession) {
        guard !images.isEmpty else { return }
        session.pastedImages.append(contentsOf: images)
        let maxPasted = session.isScreenshot ? 3 : 4
        while session.pastedImages.count > maxPasted {
            session.pastedImages.removeFirst()
        }
        let maxBytes = 10 * 1024 * 1024
        while session.pastedImages.count > 1,
              session.pastedImages.reduce(0, { $0 + $1.data.count }) > maxBytes {
            session.pastedImages.removeFirst()
        }
    }

    private func sessionVisionImages(_ session: ResultSession) -> [ScreenshotImage] {
        var images: [ScreenshotImage] = []
        if let screenshot = session.screenshot {
            images.append(screenshot)
        }
        images.append(contentsOf: session.pastedImages)
        return Array(images.prefix(4))
    }

    private func handleScreenshotPlan(_ session: ResultSession, _ plan: FollowUpContextPlan) {
        let window = session.window
        appendPastedImages(plan.images, to: session)
        if let existing = session.screenshot {
            session.screenshotChecked = true
            let history: [[String: String]]
            if let compression = plan.compression {
                history = window.applyCompressedContext(summary: nil, cutoff: compression.cutoff)
            } else {
                history = plan.history
            }
            showScreenshotPreview(session, existing)
            sendVisionQuestion(session, question: plan.question, history: history, summary: plan.summary)
            return
        }
        if session.screenshotChecked {
            let history: [[String: String]]
            if let compression = plan.compression {
                history = window.applyCompressedContext(summary: nil, cutoff: compression.cutoff)
            } else {
                history = plan.history
            }
            if sessionVisionImages(session).isEmpty {
                window.failFollowUpStreaming(strings.screenshotNotFound)
            } else {
                sendVisionQuestion(session, question: plan.question, history: history, summary: plan.summary)
            }
            return
        }
        window.setStatus(strings.screenshotReading, color: paletteMuted())
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak session] in
            let result = ScreenshotReader.latest()
            DispatchQueue.main.async {
                guard let self, let session, self.sessions.contains(where: { $0 === session }) else { return }
                switch result {
                case .success(let shot):
                    session.screenshot = shot
                    session.screenshotChecked = true
                    self.showScreenshotPreview(session, shot)
                    self.sendVisionQuestion(session, question: plan.question, history: plan.history, summary: plan.summary)
                case .failure(.notFound):
                    if !session.pastedImages.isEmpty {
                        session.screenshotChecked = true
                        self.sendVisionQuestion(session, question: plan.question, history: plan.history, summary: plan.summary)
                    } else {
                        session.window.failFollowUpStreaming(self.strings.screenshotNotFound)
                    }
                case .failure(.tooLarge):
                    if !session.pastedImages.isEmpty {
                        session.screenshotChecked = true
                        self.sendVisionQuestion(session, question: plan.question, history: plan.history, summary: plan.summary)
                    } else {
                        session.window.failFollowUpStreaming(self.strings.screenshotTooLarge)
                    }
                case .failure(.unreadable):
                    if !session.pastedImages.isEmpty {
                        session.screenshotChecked = true
                        self.sendVisionQuestion(session, question: plan.question, history: plan.history, summary: plan.summary)
                    } else {
                        session.window.failFollowUpStreaming(self.strings.screenshotUnreadable)
                    }
                }
            }
        }
    }

    private func showScreenshotPreview(_ session: ResultSession, _ shot: ScreenshotImage) {
        guard !session.screenshotShown else { return }
        session.screenshotShown = true
        let source: String
        if shot.sourceLabel == "clipboard" {
            source = config.locale == "en" ? "Clipboard" : "剪贴板"
        } else {
            source = shot.sourceLabel
        }
        let caption = strings.screenshotCaption(width: shot.width, height: shot.height, source: source)
        if let preview = autoreleasepool(invoking: { shot.previewThumbnail() }) {
            session.window.attachScreenshotPreview(image: preview, caption: caption)
        }
    }

    private func sendVisionQuestion(
        _ session: ResultSession,
        question: String,
        history: [[String: String]],
        summary: String
    ) {
        let window = session.window
        let images = sessionVisionImages(session)
        guard !images.isEmpty else {
            window.failFollowUpStreaming(strings.screenshotNotFound)
            return
        }
        session.followUpSSE?.cancel()
        session.followUpSSE = nil
        window.setStatus(strings.followUpGenerating, color: paletteMuted())
        let encodedImages: [[String: Any]] = images.map { image in
            [
                "data": image.data.base64EncodedString(),
                "mediaType": image.mediaType,
                "name": image.name,
            ]
        }
        let payload: [String: Any] = [
            "requestId": UUID().uuidString,
            "prompt": question,
            "images": encodedImages,
            "text": session.text,
            "answer": window.contentText,
            "label": window.actionLabel,
            "history": history,
            "summary": summary,
            "locale": config.locale,
        ]
        if isSelftest || config.endpoint.isEmpty || config.token.isEmpty {
            session.followUpLocalStream = LocalPreviewStream(
                characters: Array(localVisionReply(question: question, images: images)),
                position: 0,
                nextTick: 0
            )
            return
        }
        let stream = SSEStream()
        session.followUpSSE = stream
        stream.onEvent = { [weak self, weak session, weak stream] kind, data in
            guard let self, let session, let stream, session.followUpSSE === stream else { return }
            self.handleFollowUpEvent(kind: kind, data: data, session: session)
        }
        stream.start(urlString: config.endpoint + "/v1/vision", token: config.token, body: payload)
        let totalBytes = images.reduce(0) { $0 + $1.data.count }
        logger.info("图片提问已发起请求 chars=\(question.count) images=\(images.count) imageBytes=\(totalBytes)")
    }

    private func dispatchTextTurn(
        _ session: ResultSession,
        question: String,
        history: [[String: String]],
        summary: String
    ) {
        if session.isAsk {
            sendAskQuestion(session, question: question, history: history, summary: summary)
        } else {
            askFollowUp(session, question: question, history: history, summary: summary)
        }
    }

    private func sendAskQuestion(
        _ session: ResultSession,
        question: String,
        history: [[String: String]],
        summary: String
    ) {
        let window = session.window
        session.followUpSSE?.cancel()
        session.followUpSSE = nil
        window.setStatus(strings.followUpGenerating, color: paletteMuted())
        var payload: [String: Any] = [
            "requestId": UUID().uuidString,
            "prompt": question,
            "text": session.text,
            "history": history,
            "summary": summary,
            "label": window.actionLabel,
            "source": ["app": session.app],
            "locale": config.locale,
        ]
        if !window.actionId.isEmpty {
            payload["actionId"] = window.actionId
        }
        if isSelftest || config.endpoint.isEmpty || config.token.isEmpty {
            session.followUpLocalStream = LocalPreviewStream(
                characters: Array(localAskReply(question: question)),
                position: 0,
                nextTick: 0
            )
            return
        }
        let stream = SSEStream()
        session.followUpSSE = stream
        stream.onEvent = { [weak self, weak session, weak stream] kind, data in
            guard let self, let session, let stream, session.followUpSSE === stream else { return }
            self.handleFollowUpEvent(kind: kind, data: data, session: session)
        }
        stream.start(urlString: config.endpoint + "/v1/ask", token: config.token, body: payload)
        logger.info("提问已发起请求 chars=\(question.count)")
    }

    private func askFollowUp(_ session: ResultSession, question: String, history: [[String: String]], summary: String) {
        let window = session.window
        session.followUpSSE?.cancel()
        session.followUpSSE = nil
        window.setStatus(strings.followUpGenerating, color: paletteMuted())
        var payload: [String: Any] = [
            "requestId": UUID().uuidString,
            "text": session.text,
            "followUp": [
                "question": question,
                "answer": window.contentText,
                "label": window.actionLabel,
                "history": history,
                "summary": summary,
            ],
            "source": ["app": session.app],
            "locale": config.locale,
        ]
        if !window.actionId.isEmpty, window.actionId != "__followup" {
            payload["actionId"] = window.actionId
        }
        if isSelftest || config.endpoint.isEmpty || config.token.isEmpty {
            session.followUpLocalStream = LocalPreviewStream(
                characters: Array(localFollowUpReply(question: question)),
                position: 0,
                nextTick: 0
            )
            return
        }
        let stream = SSEStream()
        session.followUpSSE = stream
        stream.onEvent = { [weak self, weak session, weak stream] kind, data in
            guard let self, let session, let stream, session.followUpSSE === stream else { return }
            self.handleFollowUpEvent(kind: kind, data: data, session: session)
        }
        stream.start(urlString: config.endpoint + "/v1/action", token: config.token, body: payload)
        logger.info("追问已发起请求 action=\(window.actionId.isEmpty ? "general" : window.actionId) chars=\(question.count)")
    }

    private func handleCompressionEvent(kind: String, data: String, session: ResultSession) {
        guard sessions.contains(where: { $0 === session }), let state = session.compression else { return }
        let window = session.window
        let object = jsonObject(data)
        switch kind {
        case "meta":
            window.setStatus(strings.followUpCompressing, color: paletteMuted())
        case "delta":
            if let text = object?["text"] as? String {
                session.compression?.buffer += text
            }
        case "done":
            let summary = (session.compression?.buffer ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            session.compression = nil
            session.followUpSSE = nil
            if summary.isEmpty {
                logger.warn("追问上下文压缩结果为空，退回最近轮次")
                let history = window.applyCompressedContext(summary: nil, cutoff: state.cutoff)
                dispatchTextTurn(session, question: state.question, history: history, summary: window.followUpContextSummary)
            } else {
                logger.info("追问上下文已压缩摘要 chars=\(summary.count) cutoff=\(state.cutoff)")
                let history = window.applyCompressedContext(summary: summary, cutoff: state.cutoff)
                dispatchTextTurn(session, question: state.question, history: history, summary: window.followUpContextSummary)
            }
        case "error":
            let message = (object?["message"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "上下文压缩失败"
            fallbackAfterCompressionFailure(session: session, state: state, message: message)
        case "transport-error":
            fallbackAfterCompressionFailure(session: session, state: state, message: data.isEmpty ? "连接失败" : data)
        case "stream-end":
            fallbackAfterCompressionFailure(session: session, state: state, message: "连接已断开")
        default:
            break
        }
    }

    private func fallbackAfterCompressionFailure(session: ResultSession, state: FollowUpCompressionState, message: String) {
        logger.warn("追问上下文压缩失败，退回最近轮次: \(Http.trim(message, 200))")
        let window = session.window
        session.compression = nil
        session.followUpSSE = nil
        let history = window.applyCompressedContext(summary: nil, cutoff: state.cutoff)
        dispatchTextTurn(session, question: state.question, history: history, summary: window.followUpContextSummary)
    }

    private func handleFollowUpEvent(kind: String, data: String, session: ResultSession) {
        guard sessions.contains(where: { $0 === session }) else { return }
        let window = session.window
        let object = jsonObject(data)
        switch kind {
        case "meta":
            let provider = object?["provider"] as? String ?? ""
            let model = object?["model"] as? String ?? ""
            let label = object?["label"] as? String ?? ""
            window.applyMeta(provider: provider, model: model, label: label)
        case "delta":
            if let text = object?["text"] as? String {
                window.appendFollowUpDelta(text)
            }
            window.setStatus(strings.followUpGenerating, color: paletteMuted())
        case "done":
            window.finishFollowUpStreaming()
            logger.info("追问 SSE done action=\(window.actionId.isEmpty ? "general" : window.actionId)")
            if activeSession === session { previewStreamFinished() }
        case "error":
            let message = (object?["message"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "模型调用失败"
            window.failFollowUpStreaming(message)
            logger.warn("追问 SSE error message=\(Http.trim(message, 200))")
        case "transport-error":
            window.failFollowUpStreaming(data.isEmpty ? "连接失败" : data)
            logger.warn("追问 SSE transport error: \(Http.trim(data, 200))")
        case "stream-end":
            if window.isFollowUpBusy { window.failFollowUpStreaming("连接已断开，请重试") }
            logger.warn("追问 SSE stream ended without done")
        default:
            break
        }
    }

    private func paletteMuted() -> NSColor {
        Theme.current.muted
    }

    private func localFollowUpReply(question: String) -> String {
        if config.locale == "en" {
            return "**Follow-up (local preview)**\n\nYou asked: \(question)\n\n- The follow-up dialog stays in the same window as the original answer.\n- Earlier output and this conversation stay in one transcript.\n- Formula rendering: $E = mc^2$\n\nThis is a local preview; no model is called."
        }
        return "**追问（本地预览）**\n\n你问的是：\(question)\n\n- 追问对话与输入框都在原结果窗内\n- 原有输出和多轮追问共用同一份对话记录\n- 公式渲染：$E = mc^2$\n\n当前为本地预览，不调用模型。"
    }

    private func localAskReply(question: String) -> String {
        if config.locale == "en" {
            return "**Ask (local preview)**\n\nYou asked: \(question)\n\nThe real host lets the model decide whether to search the web and attach source links.\n\nThis is a local preview; no model is called."
        }
        return "**提问（本地预览）**\n\n你问的是：\(question)\n\n真实宿主会由模型判断是否需要联网查询，并在需要时抓取网页、在回答末尾附上参考链接。\n\n当前为本地预览，不调用模型。"
    }

    private func localVisionReply(question: String, images: [ScreenshotImage]) -> String {
        let first = images.first
        let dims = first.map { "\($0.width)×\($0.height)" } ?? "-"
        if config.locale == "en" {
            return "**Image Q&A (local preview)**\n\nYou asked: \(question)\n\nAttached images: \(images.count) (first: \(dims)).\n\nThis is a local preview; no model is called."
        }
        return "**图片提问（本地预览）**\n\n你问的是：\(question)\n\n已附带图片：\(images.count) 张（首张：\(dims)）。\n\n当前为本地预览，不调用模型。"
    }

    private func tickFollowUpLocal(for session: ResultSession, now current: TimeInterval) {
        guard var stream = session.followUpLocalStream else { return }
        let window = session.window
        if !window.isFollowUpBusy {
            session.followUpLocalStream = nil
            return
        }
        if current < stream.nextTick { return }
        stream.nextTick = current + 0.06
        let remaining = stream.characters.count - stream.position
        if remaining <= 0 {
            session.followUpLocalStream = nil
            window.finishFollowUpStreaming()
            return
        }
        let count = min(12, remaining)
        let text = String(stream.characters[stream.position..<(stream.position + count)])
        stream.position += count
        window.appendFollowUpDelta(text)
        if stream.position >= stream.characters.count {
            session.followUpLocalStream = nil
            window.finishFollowUpStreaming()
        } else {
            session.followUpLocalStream = stream
        }
    }

    func initialResultContentSize() -> NSSize {
        var width = config.result.width
        var height = config.result.height
        if config.result.rememberSize, let remembered = state.rememberedResultSize {
            width = remembered.width
            height = remembered.height
        }
        return NSSize(width: min(max(width, 300), 900), height: min(max(height, 200), 900))
    }

    // MARK: Event handling

    private func handle(_ event: HookEvent) {
        switch event.kind {
        case .mouseDown:
            ctrlCancelled = true
            pendingSelectionTriggerAt = 0
            selectionCandidate = nil
            let point = ScreenGeometry.appKitPoint(fromCG: event.point)
            if config.result.autoClose {
                for session in Array(sessions) where session.window.isVisible
                    && !session.window.isPinned
                    && !session.window.contains(screenPoint: point) {
                    closeSession(session)
                }
            }
            if let toolbarWindow = toolbar, toolbarWindow.visible {
                if toolbarWindow.isOverflowOpen {
                    if toolbarWindow.overflowContains(screenPoint: point) { return }
                    toolbarWindow.closeOverflow()
                }
                if !toolbarWindow.contains(screenPoint: point) {
                    closeToolbar()
                }
            }

        case .mouseUp:
            guard event.button == 0, event.dragDistance > 4 else { return }
            let point = ScreenGeometry.appKitPoint(fromCG: event.point)
            selectionCandidate = SelectionCandidate(point: point, at: event.timestamp)
            // Some remote-control clients set Control only on the mouse event
            // and omit the flagsChanged event. Treat that as the start of the
            // long press while the fresh selection is still available.
            let comboTargetFlags: CGEventFlags = [.maskCommand, .maskShift, .maskAlternate]
            if config.trigger.mode == .ctrl,
               event.flags.contains(.maskControl),
               event.flags.intersection(comboTargetFlags).isEmpty {
                if !ctrlDown {
                    ctrlDown = true
                    ctrlDownAt = event.timestamp
                }
                ctrlCancelled = false
            }
            if config.trigger.mode == .selection {
                pendingSelectionTriggerAt = event.timestamp + Double(config.trigger.captureDelayMs) / 1000.0 + 0.03
            }

        case .keyDown:
            if event.keyCode == 53 {
                if let toolbarWindow = toolbar, toolbarWindow.isOverflowOpen {
                    toolbarWindow.closeOverflow()
                }
                if let active = activeSession, active.window.isVisible {
                    closeSession(active)
                }
                if toolbar?.visible == true { closeToolbar() }
                ctrlCancelled = true
                return
            }
            if ctrlDown { ctrlCancelled = true }
            if config.trigger.mode == .shortcut,
               !event.isRepeat,
               let candidate = selectionCandidate,
               candidateFresh(candidate, at: event.timestamp),
               shortcutSpec.matches(keyCode: event.keyCode, flags: event.flags) {
                triggerSelection(point: candidate.point, reason: "shortcut")
            }

        case .flagsChanged:
            let ctrlNow = event.flags.contains(.maskControl)
            let isCtrlKey = event.keyCode == 59 || event.keyCode == 62
            if isCtrlKey {
                if ctrlNow && !ctrlDown {
                    ctrlDown = true
                    ctrlDownAt = event.timestamp
                    let comboTargetFlags: CGEventFlags = [.maskCommand, .maskShift, .maskAlternate]
                    if config.trigger.mode == .ctrl,
                       event.flags.intersection(comboTargetFlags).isEmpty {
                        ctrlCancelled = false
                    } else {
                        ctrlCancelled = true
                    }
                } else if !ctrlNow && ctrlDown {
                    ctrlDown = false
                    ctrlCancelled = true
                }
            } else if ctrlDown {
                ctrlCancelled = true
            }
        }
    }

    private func candidateFresh(_ candidate: SelectionCandidate, at time: TimeInterval) -> Bool {
        time - candidate.at <= 5.0
    }

    private func checkLongPress(_ current: TimeInterval) {
        guard config.trigger.mode == .ctrl else { return }
        guard ctrlDown, !ctrlCancelled else { return }
        let elapsed = (current - ctrlDownAt) * 1000.0
        guard elapsed >= Double(config.trigger.longPressMs) else { return }
        let candidate = selectionCandidate.flatMap { candidateFresh($0, at: current) ? $0 : nil }
        triggerSelection(point: candidate?.point, reason: "ctrl-longpress")
    }

    private func checkPendingSelection(_ current: TimeInterval) {
        guard pendingSelectionTriggerAt > 0, current >= pendingSelectionTriggerAt else { return }
        pendingSelectionTriggerAt = 0
        guard let candidate = selectionCandidate else { return }
        triggerSelection(point: candidate.point, reason: "selection")
    }

    private func resetTriggerState() {
        ctrlDown = false
        ctrlDownAt = 0
        ctrlCancelled = true
        pendingSelectionTriggerAt = 0
        selectionCandidate = nil
    }

    // MARK: macOS Services entry (zero permission)

    /// Register the Services menu item declared in Info.plist. macOS hands the
    /// selected text to us in a pasteboard; this path reads no other app and
    /// synthesizes no input, so it needs neither Accessibility nor Input
    /// Monitoring.
    private func installServices() {
        guard !servicesInstalled else { return }
        servicesInstalled = true
        serviceProvider.controller = self
        NSApp.servicesProvider = serviceProvider
        NSUpdateDynamicServices()
        logger.info("macOS 服务菜单入口已注册")
    }

    /// Handle a Services pasteboard. Returns an error message for the caller,
    /// or nil on success. Internal so the selftest can exercise the same path.
    func handleServicePasteboard(_ pboard: NSPasteboard) -> String? {
        guard let text = pboard.string(forType: .string),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            logger.warn("服务调用没有文字")
            return "没有收到选中的文字"
        }
        triggerServiceSelection(text: text)
        return nil
    }

    private func triggerServiceSelection(text: String) {
        guard !shuttingDown else { return }
        let app = AppInfo.frontmost()
        if let app, !appAllowed(app) {
            logger.debug("忽略服务触发：应用过滤命中 app=\(app.name)")
            return
        }
        resetTriggerState()
        selectionText = text
        if let app {
            selectionApp = app.name.isEmpty ? app.executable : app.name
        } else {
            selectionApp = "service"
        }
        logger.info("触发 [service] app=\(selectionApp) chars=\(text.count)")
        showToolbar(at: NSEvent.mouseLocation)
    }

    // MARK: Capture + trigger

    private func triggerSelection(point: CGPoint?, reason: String) {
        guard !capturing, !shuttingDown else { return }
        let candidate = selectionCandidate.flatMap { candidateFresh($0, at: now()) ? $0 : nil }
        resetTriggerState()
        guard let app = AppInfo.frontmost() else {
            logger.debug("忽略触发：无法获取前台应用")
            return
        }
        if app.pid == getpid() {
            logger.debug("忽略触发：前台是助手自己的窗口")
            return
        }
        guard appAllowed(app) else {
            logger.debug("忽略触发：应用过滤命中 app=\(app.name)")
            return
        }
        if #available(macOS 27.3, *) {
            if let snapshot = Permissions.modernSnapshot(), snapshot.scope == "some",
               !Permissions.targetTrusted(bundleId: app.bundleId) {
                logger.info("忽略触发：\(app.name) 不在“系统与 App 保护覆盖”的选取 App 列表")
                return
            }
        }

        // Plus: a long Control press may open the toolbar with no selection
        // (Ask / Screenshot Ask work without one); only read the selection when
        // the monitor actually saw a selection candidate.
        var text = ""
        if candidate != nil {
            capturing = true
            text = captureSelectedText(for: app)
            capturing = false
        }
        selectionText = text
        selectionApp = app.name.isEmpty ? app.executable : app.name
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            logger.info("触发 [\(reason)] app=\(selectionApp) 未取到文本（仍显示工具栏）")
        } else {
            logger.info("触发 [\(reason)] app=\(selectionApp) chars=\(text.count)")
        }
        showToolbar(at: point ?? ScreenGeometry.cursorAppKit)
    }

    private func captureSelectedText(for app: AppInfo) -> String {
        if #available(macOS 27.3, *) {
            if let snapshot = Permissions.modernSnapshot(), snapshot.scope == "some" {
                return captureSelectedTextModern(for: app)
            }
        }
        let snapshot = clipboard.save()
        if !snapshot.saved {
            logger.warn("剪贴板不可读，取消本次取词")
            return ""
        }
        clipboard.clear()
        monitor.sendCmdC()
        usleep(UInt32(config.trigger.captureDelayMs) * 1000)
        var text = ""
        for attempt in 0..<4 {
            text = clipboard.readText() ?? ""
            if !text.isEmpty { break }
            if attempt < 3 { usleep(50_000) }
        }
        if text.isEmpty {
            text = selectedTextFromAccessibility()
            if !text.isEmpty {
                logger.info("取词: 辅助功能选区兜底")
            }
        }
        clipboard.restore(snapshot)
        return text
    }

    /// macOS 27.3: read the selected text through the app's own AX element
    /// first. Under a Choose Apps grant the system-wide element is denied and
    /// the app-level element is the only permitted way in. CGEventPost is also
    /// dropped there, so the clipboard fallback targets the app's pid.
    @available(macOS 27.3, *)
    private func captureSelectedTextModern(for app: AppInfo) -> String {
        let axText = selectedTextFromAccessibility(pid: app.pid)
        if !axText.isEmpty {
            logger.info("取词: App 选区")
            return axText
        }
        let snapshot = clipboard.save()
        if !snapshot.saved {
            logger.warn("剪贴板不可读，取消本次取词")
            return ""
        }
        clipboard.clear()
        monitor.sendCmdC(toPid: app.pid)
        usleep(UInt32(config.trigger.captureDelayMs) * 1000)
        var text = ""
        for attempt in 0..<4 {
            text = clipboard.readText() ?? ""
            if !text.isEmpty { break }
            if attempt < 3 { usleep(50_000) }
        }
        clipboard.restore(snapshot)
        return text
    }

    private func selectedTextFromAccessibility(pid: pid_t? = nil) -> String {
        let root = pid.map { AXUIElementCreateApplication($0) } ?? AXUIElementCreateSystemWide()
        var focusedValue: CFTypeRef?
        let focusedError = AXUIElementCopyAttributeValue(root, kAXFocusedUIElementAttribute as CFString, &focusedValue)
        guard focusedError == .success, let focusedValue else {
            logger.debug("AX 焦点元素读取失败 code=\(focusedError.rawValue)")
            return ""
        }
        let element = unsafeBitCast(focusedValue, to: AXUIElement.self)
        var selectedValue: CFTypeRef?
        let selectedError = AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selectedValue)
        guard selectedError == .success, let selectedText = selectedValue as? String else {
            logger.debug("AX 选区读取失败 code=\(selectedError.rawValue)")
            return ""
        }
        return selectedText
    }

    private func appAllowed(_ app: AppInfo) -> Bool {
        switch config.appFilter.mode {
        case .off:
            return true
        case .blacklist:
            return !matchesFilter(app)
        case .whitelist:
            return matchesFilter(app)
        }
    }

    private func matchesFilter(_ app: AppInfo) -> Bool {
        let aliases = Set(app.aliases)
        return config.appFilter.processes.contains { aliases.contains($0.lowercased()) }
    }

    // MARK: Toolbar

    func showToolbar(at point: CGPoint) {
        closeToolbar()
        let toolbarWindow = ToolbarWindow(actions: config.enabledActions, config: config, palette: Theme.current)
        toolbarWindow.onAction = { [weak self] actionId in self?.performAction(actionId) }
        toolbarWindow.onScreenshotQuestion = { [weak self] in self?.openScreenshotQuestionFromToolbar() }
        toolbarWindow.onClose = { [weak self] in self?.closeToolbar() }
        toolbarWindow.onMoved = { [weak self] x, y in self?.state.setToolbarPosition(x: x, y: y) }
        toolbar = toolbarWindow
        toolbarWindow.show(at: point)
    }

    func closeToolbar() {
        toolbar?.close()
        toolbar = nil
    }

    // MARK: Actions

    func performAction(_ actionId: String) {
        guard let action = config.action(id: actionId) else {
            logger.warn("未知动作: \(actionId)")
            return
        }
        state.setLastActionId(actionId)
        if !isSelftest { closeToolbar() }
        if action.id == "ask" {
            openAskDialog(action: action)
            return
        }
        if selectionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // A plain Control long-press can open the toolbar without a
            // selection. When an action is clicked, try one more time to read
            // the copy selection, then show the feedback dialog when it is empty.
            var retried = ""
            if !isSelftest, let front = AppInfo.frontmost() {
                capturing = true
                retried = captureSelectedText(for: front)
                capturing = false
            }
            if !retried.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                selectionText = retried
            } else {
                logger.info("动作 \(actionId) 未检测到选取内容")
                showNoSelectionNotice()
                return
            }
        }

        switch action.kind {
        case .copy:
            let ok = clipboard.setText(selectionText)
            showToast(ok ? strings.copied : strings.copyFailed, at: NSEvent.mouseLocation)
            logger.info("动作 copy 完成 ok=\(ok)")
        case .search:
            if let url = searchURL(action: action, text: selectionText) {
                if NSWorkspace.shared.open(url) {
                    logger.info("动作 search 已打开浏览器")
                } else {
                    logger.warn("动作 search 打开浏览器失败")
                }
            } else {
                logger.warn("动作 search URL 无效")
            }
        case .llm:
            startResultStream(action: action, text: selectionText, useLocal: isSelftest)
        }
    }

    private func showNoSelectionNotice() {
        closeNotice()
        let notice = NoticeWindow(
            config: config,
            palette: Theme.current,
            title: strings.noSelectionTitle,
            message: strings.noSelectionDetected
        )
        notice.onClose = { [weak self] in
            self?.closeNotice()
        }
        noticeWindow = notice
        notice.show(near: NSEvent.mouseLocation)
    }

    private func closeNotice() {
        noticeWindow?.close()
        noticeWindow = nil
    }

    private func searchURL(action: ActionConfig, text: String) -> URL? {
        var template = action.searchUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if template.isEmpty { template = "https://www.google.com/search?q={{query}}" }
        let encoded = percentEncode(text)
        return URL(string: template.replacingOccurrences(of: "{{query}}", with: encoded))
    }

    private func percentEncode(_ text: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    private func showToast(_ text: String, at point: CGPoint) {
        if toast == nil { toast = Toast() }
        toast?.show(text: text, at: point)
    }

    // MARK: Result window and streaming

    private func configureCallbacks(for session: ResultSession) {
        session.window.onClose = { [weak self, weak session] in
            guard let self, let session else { return }
            self.closeSession(session)
        }
        session.window.onCopy = { [weak self, weak session] in
            guard let self, let session else { return }
            self.activeSession = session
            _ = session.window.copyResultText()
        }
        session.window.onRegenerate = { [weak self, weak session] in
            guard let self, let session else { return }
            self.regenerate(session)
        }
        session.window.onFollowUpPlan = { [weak self, weak session] plan in
            guard let self, let session else { return }
            self.handleFollowUpPlan(session, plan)
        }
        session.window.onResizeEnd = { [weak self] newSize in
            self?.state.setResultSize(width: Double(newSize.width), height: Double(newSize.height))
        }
        session.window.onMoved = { [weak self] origin in
            self?.state.setResultOrigin(x: Double(origin.x), y: Double(origin.y))
        }
        session.window.onActivate = { [weak self, weak session] in
            guard let self, let session else { return }
            self.activate(session)
        }
    }

    func startResultStream(action: ActionConfig, text: String, useLocal: Bool = false) {
        let placement = computeResultPlacement()
        closeUnpinnedSessions()

        let window = ResultWindow(
            config: config,
            palette: Theme.current,
            actionLabel: action.label,
            actionId: action.id,
            contentSize: placement.contentSize
        )
        let session = ResultSession(window: window, action: action, text: text, app: selectionApp)
        configureCallbacks(for: session)
        window.suppressAutoClose = isSelftest
        sessions.append(session)
        activeSession = session

        let toolbarFrame = (toolbar?.visible == true) ? toolbar?.frame : nil
        window.show(
            relativeToToolbar: toolbarFrame,
            cursorPoint: NSEvent.mouseLocation,
            preferredOrigin: placement.preferredOrigin
        )
        logger.debug("结果窗已创建 action=\(action.id) origin=\(window.frame.origin) size=\(window.contentSize)")
        window.setLoading(true)
        window.setStatus(strings.connectingHost)

        if useLocal || isSelftest || config.endpoint.isEmpty || config.token.isEmpty {
            startLocalPreviewStream(for: session)
        } else {
            startSSE(for: session)
            window.setStatus(strings.generatingStatus)
        }
    }

    private func regenerate(_ session: ResultSession) {
        guard let index = sessions.firstIndex(where: { $0 === session }) else { return }
        let action = session.action
        let text = session.text
        let app = session.app
        let oldWindow = session.window
        let frame = oldWindow.frame
        let contentSize = oldWindow.contentSize
        let pinned = oldWindow.isPinned

        session.sse?.cancel()
        session.sse = nil
        session.localStream = nil
        session.followUpSSE?.cancel()
        session.followUpSSE = nil
        session.followUpLocalStream = nil
        session.compression = nil
        session.screenshot = nil
        session.screenshotShown = false
        session.screenshotChecked = false
        session.pastedImages.removeAll()
        oldWindow.suppressAutoClose = true

        let window = ResultWindow(
            config: config,
            palette: Theme.current,
            actionLabel: action.label,
            actionId: action.id,
            contentSize: contentSize
        )
        let newSession = ResultSession(window: window, action: action, text: text, app: app)
        configureCallbacks(for: newSession)
        window.suppressAutoClose = isSelftest
        if pinned { window.setPinned(true) }

        sessions[index] = newSession
        activeSession = newSession
        oldWindow.close()

        window.show(relativeToToolbar: nil, cursorPoint: nil, preferredOrigin: frame.origin)
        window.setLoading(true)
        window.setStatus(strings.connectingHost)
        if isSelftest || config.endpoint.isEmpty || config.token.isEmpty {
            startLocalPreviewStream(for: newSession)
        } else {
            startSSE(for: newSession)
            window.setStatus(strings.generatingStatus)
        }
    }

    private func startLocalPreviewStream(for session: ResultSession) {
        session.localStream = LocalPreviewStream(
            characters: Array(AppController.localPreviewMarkdown),
            position: 0,
            nextTick: 0
        )
        session.window.setStatus(strings.generatingStatus)
    }

    private func tickLocalPreview(for session: ResultSession, now current: TimeInterval) {
        guard var stream = session.localStream else { return }
        if current < stream.nextTick { return }
        stream.nextTick = current + 0.09
        let remaining = stream.characters.count - stream.position
        if remaining <= 0 {
            session.localStream = nil
            session.window.setDone()
            if activeSession === session { previewStreamFinished() }
            return
        }
        let count = min(14, remaining)
        let text = String(stream.characters[stream.position..<(stream.position + count)])
        stream.position += count
        session.window.appendDelta(text)
        if stream.position >= stream.characters.count {
            session.localStream = nil
            session.window.setDone()
            if activeSession === session { previewStreamFinished() }
        } else {
            session.localStream = stream
        }
    }

    private func startSSE(for session: ResultSession) {
        let body: [String: Any] = [
            "requestId": UUID().uuidString,
            "actionId": session.action.id,
            "text": session.text,
            "source": ["app": session.app],
            "locale": config.locale,
        ]
        let stream = SSEStream()
        session.sse = stream
        stream.onEvent = { [weak self, weak session, weak stream] kind, data in
            guard let self, let session, let stream, session.sse === stream else { return }
            self.handleSSEEvent(kind: kind, data: data, session: session)
        }
        stream.start(urlString: config.endpoint + "/v1/action", token: config.token, body: body)
        logger.info("动作 \(session.action.id) 已发起请求 chars=\(session.text.count) app=\(session.app)")
    }

    private func handleSSEEvent(kind: String, data: String, session: ResultSession) {
        guard sessions.contains(where: { $0 === session }) else { return }
        let window = session.window
        let object = jsonObject(data)
        switch kind {
        case "meta":
            let provider = object?["provider"] as? String ?? ""
            let model = object?["model"] as? String ?? ""
            let label = object?["label"] as? String ?? ""
            window.applyMeta(provider: provider, model: model, label: label)
        case "delta":
            if let text = object?["text"] as? String {
                window.appendDelta(text)
            }
            window.setStatus(strings.generatingStatus)
        case "done":
            window.setDone()
            logger.info("SSE done action=\(session.action.id)")
            if activeSession === session { previewStreamFinished() }
        case "error":
            let message = (object?["message"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "模型调用失败"
            window.setError("出错：" + message)
            logger.warn("SSE error message=\(Http.trim(message, 200))")
        case "transport-error":
            let message = data.isEmpty ? "连接失败" : data
            window.setError("无法连接宿主：" + message)
            logger.warn("SSE transport error: \(Http.trim(message, 200))")
        case "stream-end":
            if !window.isDone, window.errorText.isEmpty {
                window.setError("连接已断开，请重试")
            }
            logger.warn("SSE stream ended without done")
        default:
            break
        }
    }

    private func jsonObject(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return object as? [String: Any]
    }

    private func previewStreamFinished() {
        guard !isSelftest, options.screenshotDir != nil else { return }
        previewResultShotAt = now() + 0.9
        logger.debug("预览结果截图已安排")
    }

    // MARK: command.json

    private func commandFilePath() -> String {
        (config.dataDir as NSString).appendingPathComponent("command.json")
    }

    private func readJSONDictionary(_ path: String) -> [String: Any]? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return object as? [String: Any]
    }

    private func readCommandBaseline() {
        if let object = readJSONDictionary(commandFilePath()),
           let id = object["id"] as? String,
           !id.isEmpty {
            lastCommandId = id
        }
        nextCommandPoll = 0
    }

    private func pollCommandFile() {
        guard let object = readJSONDictionary(commandFilePath()),
              let id = object["id"] as? String,
              !id.isEmpty,
              id != lastCommandId else { return }
        lastCommandId = id
        switch object["type"] as? String ?? "" {
        case "preview":
            let text = object["text"] as? String ?? ""
            invokePreview(text: text)
        case "request-accessibility":
            requestAccessibility()
        default:
            break
        }
    }

    private func invokePreview(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let content = trimmed.isEmpty ? AppController.sampleSelectionText : text
        closeAllSessions()
        closeToolbar()
        selectionText = content
        selectionApp = "preview"

        let screen = NSScreen.main ?? NSScreen.screens.first
        let point: CGPoint
        if let screen {
            point = NSPoint(x: screen.frame.midX - 80, y: screen.frame.midY - 60)
        } else {
            point = NSPoint(x: 400, y: 400)
        }
        showToolbar(at: point)
        if options.screenshotDir != nil, !isSelftest {
            previewToolbarShotAt = now() + 0.6
        }

        if let translate = config.action(id: "translate"), translate.kind == .llm {
            if config.endpoint.isEmpty || config.token.isEmpty {
                startResultStream(action: translate, text: content, useLocal: true)
            } else {
                startResultStream(action: translate, text: content)
            }
        } else {
            let previewAction = ActionConfig(
                id: "preview",
                kind: .llm,
                label: strings.previewTranslate,
                icon: "translate",
                enabled: true,
                order: 0,
                searchUrl: ""
            )
            startResultStream(action: previewAction, text: content, useLocal: true)
        }
        logger.info("预览命令已执行")
    }

    private func tickPreviewScreenshots(_ current: TimeInterval) {
        guard let directory = options.screenshotDir, !isSelftest else { return }
        if let shotAt = previewToolbarShotAt, current >= shotAt {
            previewToolbarShotAt = nil
            if let toolbarWindow = toolbar, toolbarWindow.visible, let view = toolbarWindow.panel.contentView {
                let path = (directory as NSString).appendingPathComponent("toolbar.png")
                let capture = Screenshot.capture(view: view, to: path)
                if capture.ok {
                    logger.info("预览截图 toolbar: \(path) \(capture.width)x\(capture.height)")
                } else {
                    logger.warn("预览截图 toolbar 失败: \(capture.message)")
                }
            }
        }
        if let shotAt = previewResultShotAt, current >= shotAt {
            previewResultShotAt = nil
            guard let window = result, window.isVisible else {
                logger.warn("预览截图 result 跳过：没有可见的当前结果窗 remaining=\(sessions.count)")
                return
            }
            if let view = window.panel.contentView {
                let path = (directory as NSString).appendingPathComponent("result.png")
                let capture = Screenshot.capture(view: view, to: path)
                if capture.ok {
                    logger.info("预览截图 result: \(path) \(capture.width)x\(capture.height)")
                } else {
                    logger.warn("预览截图 result 失败: \(capture.message)")
                }
            }
        }
    }

    // MARK: Accessibility permission and event tap

    private func checkPermission(initial: Bool) {
        guard !tapInstalled, !shuttingDown else { return }
        if #available(macOS 27.3, *) {
            if let snapshot = Permissions.modernSnapshot() {
                checkModernPermission(snapshot)
                return
            }
        }
        // Match Cherry Studio's macOS flow: startup checks stay silent. The user
        // grants permission from the settings card; prompting here made macOS
        // show the TCC dialog on every DSH launch while access was denied.
        let trusted = Permissions.accessibilityTrusted(prompt: false)
        if trusted {
            if monitor.installed {
                tapInstalled = true
                if !readyReported {
                    readyReported = true
                    postStatus(state: "ready", message: "", accessibility: true)
                }
                return
            }
            monitor.install { [weak self] ok, error in
                guard let self, !self.shuttingDown else { return }
                if ok {
                    self.tapInstalled = true
                    self.logger.info("全局事件 tap 安装成功")
                    if !self.readyReported {
                        self.readyReported = true
                        self.postStatus(state: "ready", message: "", accessibility: true)
                    }
                } else {
                    self.logger.error("事件 tap 安装失败: \(error ?? "unknown")")
                    if !self.tapErrorReported {
                        self.tapErrorReported = true
                        self.postStatus(state: "error", message: error ?? "事件 tap 安装失败", accessibility: true)
                    }
                }
            }
        } else if !permissionDeniedReported {
            permissionDeniedReported = true
            logger.warn("缺少辅助功能权限，等待用户授权")
            postStatus(state: "error", message: strings.accessibilityRequired, accessibility: false)
        }
    }

    /// macOS 27.3+: Accessibility was split into Accessibility (assistive
    /// apps only) and System & App Protection Override. The latter is either
    /// full (scope all) or app-scoped (scope some). An event tap also needs
    /// Input Monitoring unless the full override covers it. Never call
    /// tapCreate before this check: a denied attempt is recorded as Denied.
    @available(macOS 27.3, *)
    private func checkModernPermission(_ snapshot: Permissions.Snapshot) {
        let changed = snapshot != lastModernPermission
        lastModernPermission = snapshot
        let canListen = snapshot.scope == "all" || snapshot.inputMonitoring
        if snapshot.accessibility && canListen {
            if monitor.installed {
                tapInstalled = true
                if !readyReported {
                    readyReported = true
                    postStatus(state: "ready", message: "", accessibility: true, permission: snapshot)
                }
                return
            }
            monitor.install { [weak self] ok, error in
                guard let self, !self.shuttingDown else { return }
                if ok {
                    self.tapInstalled = true
                    self.logger.info("全局事件 tap 安装成功")
                    if !self.readyReported {
                        self.readyReported = true
                        self.postStatus(state: "ready", message: "", accessibility: true, permission: snapshot)
                    }
                } else {
                    self.logger.error("事件 tap 安装失败: \(error ?? "unknown")")
                    if !self.tapErrorReported {
                        self.tapErrorReported = true
                        self.postStatus(state: "error", message: error ?? "事件 tap 安装失败", accessibility: true, permission: snapshot)
                    }
                }
            }
            return
        }
        guard changed else { return }
        let message = snapshot.accessibility ? strings.inputMonitoringRequired : strings.permission273Required
        logger.warn(snapshot.accessibility ? "缺少输入监控权限，等待用户授权" : "缺少系统与 App 保护覆盖权限，等待用户授权")
        postStatus(state: "error", message: message, accessibility: snapshot.accessibility, permission: snapshot)
    }

    /// A rebuilt ad-hoc helper has a new cdhash. macOS keeps showing the old
    /// Accessibility row as enabled while the trust check is false. Once per
    /// new cdhash, clear that stale record and ask for the grant prompt again;
    /// this keeps ordinary launches silent after the first prompt.
    private func maybePromptAccessibilityForNewBuild() {
        guard !isSelftest, !options.noPermissionPrompt, !shuttingDown else { return }
        if #available(macOS 27.3, *) {
            // 27.3 does not prompt non-entitled apps, and the grant is now a
            // Choose Apps list the user maintains. Clearing it automatically
            // would erase that list, so the settings card does the guiding.
            return
        }
        guard !Permissions.accessibilityTrusted(prompt: false) else { return }
        guard let cdhash = Permissions.codeDirectoryHash(),
              cdhash != state.accessibilityPromptedCdhash else { return }
        state.setAccessibilityPromptedCdhash(cdhash)
        requestAccessibility()
    }

    /// `tccutil reset` removes the stale cdhash requirement before the prompt
    /// re-adds this build to System Settings, switched off and ready for a flip.
    private func requestAccessibility() {
        if #available(macOS 27.3, *) {
            logger.info("macOS 27.3 起需在系统设置中手动添加；未清除授权记录")
            return
        }
        guard !shuttingDown, !Permissions.accessibilityTrusted(prompt: false) else { return }
        if let bundleId = Bundle.main.bundleIdentifier, !bundleId.isEmpty {
            let reset = Process()
            reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            reset.arguments = ["reset", "Accessibility", bundleId]
            reset.standardOutput = FileHandle.nullDevice
            reset.standardError = FileHandle.nullDevice
            do {
                try reset.run()
                reset.waitUntilExit()
                logger.info("已清除旧的辅助功能授权记录（tccutil exit=\(reset.terminationStatus)）")
            } catch {
                logger.warn("清除旧的辅助功能授权记录失败: \(error.localizedDescription)")
            }
        }
        _ = Permissions.accessibilityTrusted(prompt: true)
        logger.info("已发起辅助功能授权请求")
    }

    private func postStatus(
        state: String,
        message: String,
        accessibility: Bool,
        permission: Permissions.Snapshot? = nil
    ) {
        guard !isSelftest, !config.endpoint.isEmpty else { return }
        var permissions: [String: Any] = ["accessibility": accessibility]
        if let permission {
            permissions["inputMonitoring"] = permission.inputMonitoring
            permissions["scope"] = permission.scope
        }
        let body: [String: Any] = [
            "state": state,
            "message": message,
            "permissions": permissions,
        ]
        let endpoint = config.endpoint
        let token = config.token
        let stateName = state
        DispatchQueue.global(qos: .utility).async {
            if let (status, text) = Http.postJSONSync(urlString: endpoint + "/v1/status", token: token, body: body, timeout: 2.5) {
                Logger.shared.debug("POST /v1/status \(stateName) -> \(status) \(Http.trim(text, 120))")
            } else {
                Logger.shared.warn("POST /v1/status \(stateName) 未返回响应（宿主可能未启动）")
            }
        }
    }

    // MARK: Host health

    private func checkHealth() {
        guard !isSelftest, !healthInFlight, !config.endpoint.isEmpty else { return }
        healthInFlight = true
        Http.getAsync(urlString: config.endpoint + "/v1/health", timeout: 2.0) { [weak self] status in
            DispatchQueue.main.async {
                guard let self, !self.shuttingDown else { return }
                self.healthInFlight = false
                if status == 200 {
                    if self.healthFailures > 0 {
                        self.logger.info("宿主健康检查恢复")
                    }
                    self.healthFailures = 0
                } else {
                    self.healthFailures += 1
                    self.logger.warn("宿主健康检查失败 \(self.healthFailures)/3 status=\(status)")
                    if self.healthFailures >= 3 {
                        self.shutdown(reason: "宿主连续 3 次健康检查失败", code: 0)
                    }
                }
            }
        }
    }
}
