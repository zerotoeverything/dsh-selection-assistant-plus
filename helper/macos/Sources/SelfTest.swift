import Cocoa

/// UI-only self test. Never installs the event tap, never contacts the host:
/// shows the toolbar, screenshots it, clicks a real action button, verifies the
/// result window opened, toggles pin twice, renders the local Markdown sample,
/// screenshots the result window and writes selftest-result.json.
final class SelfTestRunner {
    private weak var controller: AppController?
    private let screenshotDir: String
    private let startedAt: TimeInterval
    private var step = 0
    private var stepAt: TimeInterval
    private var doneAt: TimeInterval?
    private var finished = false
    private var clicked = false
    private var serviceOk = false
    private var pinToggled = false
    private var resizeOk = false
    private var stackOk = false
    private var followUpOk = false
    private var followUpSecondTurn = false
    private var commandCopyOk = false
    private var contextCompressionOk = false
    private var screenshotDialogOk = false
    private var noticeOk = false
    private var pastedImageOk = false
    private var askDialogOk = false
    private var screenshotDialog: ResultWindow?
    private var resultContentBeforeFollowUp = ""
    private var error = ""
    private var toolbarShot = ""
    private var resultShot = ""
    private var followUpShot = ""
    private var screenshotDialogShot = ""
    private var noticeShot = ""
    private var pastedImageShot = ""
    private var askDialogShot = ""
    private var toolbarRect: [Int] = []
    private var resultRect: [Int] = []
    private var toolbarSize = (width: 0, height: 0)
    private var resultSize = (width: 0, height: 0)
    private var followUpSize = (width: 0, height: 0)
    private var screenshotDialogSize = (width: 0, height: 0)
    private var noticeSize = (width: 0, height: 0)
    private var pastedImageSize = (width: 0, height: 0)
    private var askDialogSize = (width: 0, height: 0)

    init(controller: AppController) {
        self.controller = controller
        let directory = controller.options.screenshotDir ?? controller.config.dataDir
        self.screenshotDir = directory
        Screenshot.ensureDirectory(directory)
        let start = Date().timeIntervalSince1970
        self.startedAt = start
        self.stepAt = start
    }

    func start() {
        step = 0
        stepAt = Date().timeIntervalSince1970
        controller?.logger.info("自测模式启动，不安装事件 tap、不连接宿主")
    }

    func tick(_ current: TimeInterval) {
        guard !finished, let controller else { return }
        switch step {
        case 0:
            if current - stepAt >= 0.5 {
                // Exercise the zero-permission Services path: macOS supplies
                // the selected text in a pasteboard instead of an event tap.
                let pasteboard = NSPasteboard(name: NSPasteboard.Name("dsh.selection-assistant.selftest.\(getpid())"))
                pasteboard.clearContents()
                let wrote = pasteboard.setString(AppController.sampleSelectionText, forType: .string)
                let serviceError = controller.handleServicePasteboard(pasteboard)
                serviceOk = wrote && serviceError == nil
                    && controller.selectionText == AppController.sampleSelectionText
                    && controller.toolbar?.visible == true
                if !serviceOk {
                    fail("服务入口未显示工具栏: \(serviceError ?? "no error")", controller: controller)
                    return
                }
                controller.selectionApp = "selftest"
                toolbarRect = Self.rectArray(controller.toolbar?.frame)
                step = 1
                stepAt = current
            }

        case 1:
            if current - stepAt >= 0.6 {
                if let toolbar = controller.toolbar, let view = toolbar.panel.contentView {
                    let path = (screenshotDir as NSString).appendingPathComponent("toolbar.png")
                    let capture = Screenshot.capture(view: view, to: path)
                    if capture.ok {
                        toolbarShot = path
                        toolbarSize = (capture.width, capture.height)
                        toolbarRect = Self.rectArray(toolbar.frame)
                    } else {
                        fail("toolbar 截图失败: \(capture.message)", controller: controller)
                        return
                    }
                } else {
                    fail("工具栏未显示，无法截图", controller: controller)
                    return
                }
                controller.logger.info("自测截图 toolbar: \(toolbarShot) \(toolbarSize.width)x\(toolbarSize.height)")
                step = 2
                stepAt = current
            }

        case 2:
            if current - stepAt >= 0.15 {
                guard let toolbar = controller.toolbar else {
                    fail("工具栏未创建", controller: controller)
                    return
                }
                let actionId: String
                if controller.config.action(id: "translate") != nil {
                    actionId = "translate"
                } else if let first = controller.config.enabledActions.first {
                    actionId = first.id
                } else {
                    actionId = "translate"
                }
                if !toolbar.performActionClick(actionId) {
                    fail("工具栏中找不到动作按钮 \(actionId)", controller: controller)
                    return
                }
                guard let result = controller.result, result.isVisible else {
                    fail("工具栏按钮点击未触发动作", controller: controller)
                    return
                }
                clicked = true
                let first = result.performPinClick()
                if !first {
                    fail("pin 按钮首次点击后未进入钉住状态", controller: controller)
                    return
                }
                if result.panel.level != .statusBar {
                    fail("钉住后窗口层级不是 statusBar", controller: controller)
                    return
                }
                let second = result.performPinClick()
                if second {
                    fail("pin 按钮第二次点击后仍处于钉住状态", controller: controller)
                    return
                }
                let expected: NSWindow.Level = result.defaultTopmost ? .floating : .normal
                if result.panel.level != expected {
                    fail("取消钉住后窗口层级与 defaultTopmost 不一致", controller: controller)
                    return
                }
                pinToggled = true
                let originalFrame = result.frame
                let testSize = NSSize(
                    width: min(924, originalFrame.width + 80),
                    height: min(924, originalFrame.height + 60)
                )
                resizeOk = result.selfTestResize(to: testSize)
                _ = result.selfTestResize(to: originalFrame.size)
                if !resizeOk {
                    fail("结果窗改尺寸后内容区未重排", controller: controller)
                    return
                }

                // Stacking: keep the first window pinned, open a second result
                // window and verify the old one stays, same size, offset (-24,-24).
                let firstWindow = result
                let firstFrame = firstWindow.frame
                let firstSize = firstWindow.contentSize
                if !firstWindow.performPinClick() {
                    fail("再次 pin 第一窗失败", controller: controller)
                    return
                }
                controller.performAction(actionId)
                guard controller.sessions.count >= 2,
                      let secondWindow = controller.result,
                      secondWindow !== firstWindow else {
                    fail("第二次动作未创建独立结果窗", controller: controller)
                    return
                }
                let oldVisible = firstWindow.isVisible
                let sameSize = abs(secondWindow.contentSize.width - firstSize.width) < 1
                    && abs(secondWindow.contentSize.height - firstSize.height) < 1
                let deltaX = secondWindow.frame.origin.x - firstFrame.origin.x
                let deltaY = secondWindow.frame.origin.y - firstFrame.origin.y
                stackOk = oldVisible && sameSize && abs(deltaX + 24) < 1 && abs(deltaY + 24) < 1
                if !stackOk {
                    fail("多窗口堆叠不符合预期 oldVisible=(oldVisible) sameSize=(sameSize) dx=(deltaX) dy=(deltaY)", controller: controller)
                    return
                }
                controller.logger.info("自测点击动作按钮、pin 两次、缩放重排与多窗口堆叠校验通过")
                step = 3
                stepAt = current
            }

        case 3:
            guard let result = controller.result else {
                fail("结果窗已关闭，无法截图", controller: controller)
                return
            }
            if result.isDone {
                if doneAt == nil {
                    doneAt = current
                    controller.logger.info("自测本地样例流完成")
                    resultContentBeforeFollowUp = result.contentText
                    let renderedText = result.selfTestRenderedText
                    if renderedText.contains("## ") || renderedText.contains("|---") || renderedText.contains("**") {
                        error = "Markdown 标题/表格未渲染，仍残留原始标记"
                        controller.logger.error(error)
                    } else if result.selfTestTableRowCount < 4 {
                        error = "Markdown 表格未在结果窗中渲染（行数 \(result.selfTestTableRowCount)）"
                        controller.logger.error(error)
                    }
                    result.selfTestScrollToTop()
                    captureResult(controller)
                    result.selfTestSubmitFollowUp("这个公式里的 $c$ 表示什么？")
                    step = 4
                    stepAt = current
                }
            } else if current - stepAt > 20 {
                result.setDone()
                result.renderIfNeeded()
                error = "自测超时：未在 20 秒内完成本地样例流"
                controller.logger.error(error)
                captureResult(controller)
                _ = writeResult(controller)
                finished = true
                controller.shutdown(reason: "selftest 超时", code: 1)
            }

        case 4:
            guard let result = controller.result, result.isVisible else {
                fail("追问后结果对话框不可见", controller: controller)
                return
            }
            if result.isFollowUpBusy {
                if current - stepAt > 20 {
                    fail("自测超时：追问回答未在 20 秒内完成", controller: controller)
                }
                return
            }
            if result.lastFollowUpError.isEmpty == false {
                fail("追问回答失败: \(result.lastFollowUpError)", controller: controller)
                return
            }
            if result.lastFollowUpText.isEmpty {
                if current - stepAt > 20 {
                    fail("自测超时：追问回答为空", controller: controller)
                }
                return
            }
            let preserved = result.contentText == resultContentBeforeFollowUp
            if !preserved {
                fail("追问后原输出窗内容被修改或被关闭", controller: controller)
                return
            }
            if controller.sessions.count != 2 {
                fail("追问不应新增窗口 sessionCount=\(controller.sessions.count)", controller: controller)
                return
            }
            if followUpSecondTurn {
                let history = result.lastFollowUpHistory
                let hasFirstQuestion = history.contains { $0["role"] == "user" && $0["content"] == "这个公式里的 $c$ 表示什么？" }
                let hasFirstAnswer = history.contains { $0["role"] == "assistant" && !($0["content"] ?? "").isEmpty }
                if !hasFirstQuestion || !hasFirstAnswer {
                    fail("第二轮追问没有携带第一轮上下文 history=\(history)", controller: controller)
                    return
                }
            }
            if !followUpSecondTurn {
                followUpSecondTurn = true
                result.selfTestSubmitFollowUp("再用一句话总结。")
                stepAt = current
                controller.logger.info("自测追问首轮完成（原输出保持不变），发起同一对话框内的第二轮")
                return
            }
            guard let view = result.panel.contentView else {
                fail("追问对话框没有内容视图", controller: controller)
                return
            }
            let path = (screenshotDir as NSString).appendingPathComponent("followup.png")
            let capture = Screenshot.capture(view: view, to: path)
            guard capture.ok else {
                fail("followup 截图失败: \(capture.message)", controller: controller)
                return
            }
            followUpShot = path
            followUpSize = (capture.width, capture.height)
            controller.logger.info("自测截图 followup: \(path) \(capture.width)x\(capture.height)")
            followUpOk = true
            controller.logger.info("自测两轮追问与同一对话框校验通过，原输出窗保持不变")
            let clipboard = ClipboardManager()
            let snapshot = clipboard.save()
            let copyResult = result.selfTestCommandCCopy()
            clipboard.restore(snapshot)
            guard copyResult.0 else {
                fail("Cmd+C 复制失败: \(copyResult.1)", controller: controller)
                return
            }
            commandCopyOk = true
            controller.logger.info("自测 Cmd+C 菜单复制校验通过")
            guard result.selfTestContextCompression() else {
                fail("追问上下文自动压缩规划校验失败", controller: controller)
                return
            }
            contextCompressionOk = true
            controller.logger.info("自测追问上下文自动压缩规划校验通过")
            controller.openScreenshotQuestion()
            guard let shotWindow = controller.result,
                  let shotSession = controller.sessions.first(where: { $0.window === shotWindow && $0.isScreenshot }),
                  let testShot = makeTestScreenshot() else {
                fail("截图提问对话框或测试截图创建失败", controller: controller)
                return
            }
            shotSession.screenshot = testShot
            screenshotDialog = shotWindow
            shotWindow.selfTestSubmitFollowUp("这张截图里主要是什么？")
            step = 5
            stepAt = current

        case 5:
            guard let shotWindow = screenshotDialog, shotWindow.isVisible, controller.result === shotWindow else {
                fail("截图提问对话框不可见", controller: controller)
                return
            }
            if shotWindow.isFollowUpBusy {
                if current - stepAt > 20 {
                    fail("自测超时：截图提问回答未在 20 秒内完成", controller: controller)
                }
                return
            }
            if !shotWindow.lastFollowUpError.isEmpty {
                fail("截图提问回答失败: \(shotWindow.lastFollowUpError)", controller: controller)
                return
            }
            if shotWindow.lastFollowUpText.isEmpty {
                if current - stepAt > 20 {
                    fail("自测超时：截图提问回答为空", controller: controller)
                }
                return
            }
            if !shotWindow.hasScreenshotPreview {
                fail("截图提问对话框没有显示截图预览", controller: controller)
                return
            }
            if controller.sessions.count != 2 {
                fail("截图提问后 sessionCount=\(controller.sessions.count)", controller: controller)
                return
            }
            guard let shotView = shotWindow.panel.contentView else {
                fail("截图提问对话框没有内容视图", controller: controller)
                return
            }
            let shotPath = (screenshotDir as NSString).appendingPathComponent("screenshot-dialog.png")
            let shotCapture = Screenshot.capture(view: shotView, to: shotPath)
            guard shotCapture.ok else {
                fail("screenshot-dialog 截图失败: \(shotCapture.message)", controller: controller)
                return
            }
            screenshotDialogShot = shotPath
            screenshotDialogSize = (shotCapture.width, shotCapture.height)
            controller.logger.info("自测截图 screenshot-dialog: \(shotPath) \(shotCapture.width)x\(shotCapture.height)")
            screenshotDialogOk = true
            controller.logger.info("自测截图提问对话框校验通过")
            guard let pastedShot = makeTestScreenshot(),
                  shotWindow.selfTestAttachPastedImage(pastedShot) else {
                fail("贴图输入附件添加失败", controller: controller)
                return
            }
            shotWindow.selfTestSubmitFollowUp("再看这张图")
            step = 6
            stepAt = current

        case 6:
            guard let shotWindow = screenshotDialog, shotWindow.isVisible, controller.result === shotWindow else {
                fail("贴图输入对话框不可见", controller: controller)
                return
            }
            if shotWindow.isFollowUpBusy {
                if current - stepAt > 20 {
                    fail("自测超时：贴图输入回答未在 20 秒内完成", controller: controller)
                }
                return
            }
            if !shotWindow.lastFollowUpError.isEmpty {
                fail("贴图输入回答失败: \(shotWindow.lastFollowUpError)", controller: controller)
                return
            }
            if shotWindow.lastFollowUpText.isEmpty {
                if current - stepAt > 20 {
                    fail("自测超时：贴图输入回答为空", controller: controller)
                }
                return
            }
            let pastedReply = shotWindow.lastFollowUpText
            if !pastedReply.contains("2") {
                fail("贴图未随请求发送: \(pastedReply)", controller: controller)
                return
            }
            guard let pastedView = shotWindow.panel.contentView else {
                fail("贴图输入对话框没有内容视图", controller: controller)
                return
            }
            let pastedPath = (screenshotDir as NSString).appendingPathComponent("pasted-image-dialog.png")
            let pastedCapture = Screenshot.capture(view: pastedView, to: pastedPath)
            guard pastedCapture.ok else {
                fail("pasted-image-dialog 截图失败: \(pastedCapture.message)", controller: controller)
                return
            }
            pastedImageShot = pastedPath
            pastedImageSize = (pastedCapture.width, pastedCapture.height)
            controller.logger.info("自测截图 pasted-image-dialog: \(pastedPath) \(pastedCapture.width)x\(pastedCapture.height)")
            pastedImageOk = true
            controller.logger.info("自测贴图输入校验通过")
            controller.selectionText = ""
            controller.performAction("translate")
            guard let notice = controller.noticeWindow, let noticeView = notice.panel.contentView else {
                fail("空选取动作没有弹出提示对话框", controller: controller)
                return
            }
            let noticePath = (screenshotDir as NSString).appendingPathComponent("no-selection-notice.png")
            let noticeCapture = Screenshot.capture(view: noticeView, to: noticePath)
            guard noticeCapture.ok else {
                fail("no-selection-notice 截图失败: \(noticeCapture.message)", controller: controller)
                return
            }
            noticeShot = noticePath
            noticeSize = (noticeCapture.width, noticeCapture.height)
            controller.logger.info("自测截图 no-selection-notice: \(noticePath) \(noticeCapture.width)x\(noticeCapture.height)")
            noticeOk = true
            controller.logger.info("自测空选取提示对话框校验通过")
            notice.requestClose()
            let askAction = ActionConfig(
                id: "ask",
                kind: .llm,
                label: "提问",
                icon: "ask",
                enabled: true,
                order: 50,
                searchUrl: ""
            )
            controller.selectionText = ""
            controller.openAskDialog(action: askAction)
            guard let askWindow = controller.result, askWindow.askMode else {
                fail("提问对话框未创建", controller: controller)
                return
            }
            askWindow.selfTestSubmitFollowUp("测试提问")
            step = 7
            stepAt = current

        case 7:
            guard let askWindow = controller.result, askWindow.askMode, askWindow.isVisible else {
                fail("提问对话框不可见", controller: controller)
                return
            }
            if askWindow.isFollowUpBusy {
                if current - stepAt > 20 {
                    fail("自测超时：提问回答未在 20 秒内完成", controller: controller)
                }
                return
            }
            if !askWindow.lastFollowUpError.isEmpty {
                fail("提问回答失败: \(askWindow.lastFollowUpError)", controller: controller)
                return
            }
            if askWindow.lastFollowUpText.isEmpty {
                if current - stepAt > 20 {
                    fail("自测超时：提问回答为空", controller: controller)
                }
                return
            }
            if !askWindow.lastFollowUpText.contains("提问") {
                fail("提问回答内容异常: \(askWindow.lastFollowUpText)", controller: controller)
                return
            }
            guard let askView = askWindow.panel.contentView else {
                fail("提问对话框没有内容视图", controller: controller)
                return
            }
            let askPath = (screenshotDir as NSString).appendingPathComponent("ask-dialog.png")
            let askCapture = Screenshot.capture(view: askView, to: askPath)
            guard askCapture.ok else {
                fail("ask-dialog 截图失败: \(askCapture.message)", controller: controller)
                return
            }
            askDialogShot = askPath
            askDialogSize = (askCapture.width, askCapture.height)
            controller.logger.info("自测截图 ask-dialog: \(askPath) \(askCapture.width)x\(askCapture.height)")
            askDialogOk = true
            controller.logger.info("自测提问对话框校验通过")
            let ok = writeResult(controller)
            finished = true
            controller.shutdown(reason: "selftest 完成", code: ok ? 0 : 1)

        default:
            break
        }
    }

    private func fail(_ message: String, controller: AppController) {
        error = message
        controller.logger.error("自测失败: \(message)")
        if controller.result != nil { captureResult(controller) }
        _ = writeResult(controller)
        finished = true
        controller.shutdown(reason: "selftest 失败", code: 1)
    }

    private func captureResult(_ controller: AppController) {
        guard let result = controller.result, result.isVisible, let view = result.panel.contentView else {
            if error.isEmpty { error = "结果窗不可见，无法截图" }
            return
        }
        let path = (screenshotDir as NSString).appendingPathComponent("result.png")
        let capture = Screenshot.capture(view: view, to: path)
        if capture.ok {
            resultShot = path
            resultSize = (capture.width, capture.height)
            controller.logger.info("自测截图 result: \(path) \(capture.width)x\(capture.height)")
        } else if error.isEmpty {
            error = "result 截图失败: \(capture.message)"
        }
        resultRect = Self.rectArray(result.frame)
    }

    /// Build a small in-memory screenshot preview for the selftest dialog.
    private func makeTestScreenshot() -> ScreenshotImage? {
        let size = NSSize(width: 480, height: 240)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor(hex: "#EEF4FF").setFill()
        NSRect(origin: .zero, size: size).fill()
        let text = NSAttributedString(
            string: "Screenshot Test\nE = mc²",
            attributes: [
                .font: NSFont.systemFont(ofSize: 30, weight: .semibold),
                .foregroundColor: NSColor(hex: "#1F2329"),
            ]
        )
        text.draw(at: NSPoint(x: 28, y: 88))
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return nil }
        return ScreenshotImage(
            data: png,
            mediaType: "image/png",
            name: "selftest-screenshot.png",
            width: rep.pixelsWide,
            height: rep.pixelsHigh,
            sourceLabel: "selftest"
        )
    }

    @discardableResult
    private func writeResult(_ controller: AppController) -> Bool {
        let fileManager = FileManager.default
        let markdownOk = SelfTestRunner.markdownRenderOk()
        let toolbarValid = !toolbarShot.isEmpty && fileManager.fileExists(atPath: toolbarShot) && toolbarSize.width >= 50 && toolbarSize.height >= 20
        let resultValid = !resultShot.isEmpty && fileManager.fileExists(atPath: resultShot) && resultSize.width >= 50 && resultSize.height >= 20
        let followUpValid = !followUpShot.isEmpty && fileManager.fileExists(atPath: followUpShot) && followUpSize.width >= 50 && followUpSize.height >= 20
        let screenshotDialogValid = !screenshotDialogShot.isEmpty && fileManager.fileExists(atPath: screenshotDialogShot) && screenshotDialogSize.width >= 50 && screenshotDialogSize.height >= 20
        let noticeValid = !noticeShot.isEmpty && fileManager.fileExists(atPath: noticeShot) && noticeSize.width >= 50 && noticeSize.height >= 20
        let pastedImageValid = !pastedImageShot.isEmpty && fileManager.fileExists(atPath: pastedImageShot) && pastedImageSize.width >= 50 && pastedImageSize.height >= 20
        let askDialogValid = !askDialogShot.isEmpty && fileManager.fileExists(atPath: askDialogShot) && askDialogSize.width >= 50 && askDialogSize.height >= 20
        let streamDone = controller.result?.isDone ?? false
        let ok = serviceOk && clicked && pinToggled && resizeOk && stackOk && followUpOk && commandCopyOk && contextCompressionOk && screenshotDialogOk && pastedImageOk && noticeOk && askDialogOk && markdownOk && streamDone && error.isEmpty && toolbarValid && resultValid && followUpValid && screenshotDialogValid && noticeValid && pastedImageValid && askDialogValid

        let payload: [String: Any] = [
            "ok": ok,
            "serviceOk": serviceOk,
            "markdownOk": markdownOk,
            "clicked": clicked,
            "pinToggled": pinToggled,
            "resizeOk": resizeOk,
            "stackOk": stackOk,
            "followUpOk": followUpOk,
            "commandCopyOk": commandCopyOk,
            "contextCompressionOk": contextCompressionOk,
            "screenshotDialogOk": screenshotDialogOk,
            "noticeOk": noticeOk,
            "pastedImageOk": pastedImageOk,
            "askDialogOk": askDialogOk,
            "sessionCount": controller.sessions.count,
            "done": streamDone,
            "toolbarShot": toolbarShot,
            "resultShot": resultShot,
            "followUpShot": followUpShot,
            "screenshotDialogShot": screenshotDialogShot,
            "noticeShot": noticeShot,
            "pastedImageShot": pastedImageShot,
            "askDialogShot": askDialogShot,
            "rect": resultRect,
            "toolbarRect": toolbarRect,
            "resultRect": resultRect,
            "toolbarSize": [toolbarSize.width, toolbarSize.height],
            "resultSize": [resultSize.width, resultSize.height],
            "followUpSize": [followUpSize.width, followUpSize.height],
            "screenshotDialogSize": [screenshotDialogSize.width, screenshotDialogSize.height],
            "noticeSize": [noticeSize.width, noticeSize.height],
            "pastedImageSize": [pastedImageSize.width, pastedImageSize.height],
            "askDialogSize": [askDialogSize.width, askDialogSize.height],
            "error": error,
            "durationMs": Int((Date().timeIntervalSince1970 - startedAt) * 1000),
            "pid": Int(ProcessInfo.processInfo.processIdentifier),
        ]

        var directories: [String] = []
        for directory in [controller.config.dataDir, screenshotDir] where !directory.isEmpty && !directories.contains(directory) {
            directories.append(directory)
        }
        var written: [String] = []
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
            for directory in directories {
                Screenshot.ensureDirectory(directory)
                let path = (directory as NSString).appendingPathComponent("selftest-result.json")
                do {
                    try data.write(to: URL(fileURLWithPath: path), options: .atomic)
                    written.append(path)
                } catch {
                    // Try the next directory.
                }
            }
        }

        print("SELFTEST toolbar-shot: \(toolbarShot) (\(toolbarSize.width)x\(toolbarSize.height))")
        print("SELFTEST result-shot: \(resultShot) (\(resultSize.width)x\(resultSize.height))")
        print("SELFTEST followup-shot: \(followUpShot) (\(followUpSize.width)x\(followUpSize.height))")
        print("SELFTEST screenshot-dialog-shot: \(screenshotDialogShot) (\(screenshotDialogSize.width)x\(screenshotDialogSize.height))")
        print("SELFTEST no-selection-notice-shot: \(noticeShot) (\(noticeSize.width)x\(noticeSize.height))")
        print("SELFTEST pasted-image-shot: \(pastedImageShot) (\(pastedImageSize.width)x\(pastedImageSize.height))")
        print("SELFTEST ask-dialog-shot: \(askDialogShot) (\(askDialogSize.width)x\(askDialogSize.height))")
        for path in written {
            print("SELFTEST result-json: \(path)")
        }
        print("SELFTEST: \(ok ? "PASS" : "FAIL")")
        if !ok {
            controller.logger.error("自测未通过 serviceOk=\(serviceOk) clicked=\(clicked) pinToggled=\(pinToggled) resizeOk=\(resizeOk) stackOk=\(stackOk) followUpOk=\(followUpOk) commandCopyOk=\(commandCopyOk) contextCompressionOk=\(contextCompressionOk) screenshotDialogOk=\(screenshotDialogOk) pastedImageOk=\(pastedImageOk) noticeOk=\(noticeOk) askDialogOk=\(askDialogOk) done=\(streamDone) error=\(error)")
        }
        return ok
    }

    private static func rectArray(_ rect: NSRect?) -> [Int] {
        guard let rect else { return [] }
        return [Int(rect.origin.x.rounded()), Int(rect.origin.y.rounded()), Int(rect.size.width.rounded()), Int(rect.size.height.rounded())]
    }

    /// Verify the Markdown renderer turns heading/table/list markup into real
    /// attributed blocks (no raw `##` / `|---` / `**` leaking into the text)
    /// and that tables fit narrow and wide containers.
    private static func markdownRenderOk() -> Bool {
        let sample = """
        ## 主要差异

        | 维度 | CLI | 桌面版（App） |
        |---|---|---|
        | 形态 | 终端 TUI，键盘驱动 | 独立 GUI 应用 |
        | 可脚本化 | **强**：codex exec | 弱 |

        - 一级
          - 二级

        1. 第一步
        """
        let rendered = MarkdownRenderer.render(sample, palette: .light)
        let plain = rendered.string
        guard !plain.contains("##"), !plain.contains("|---"), !plain.contains("**"), !plain.contains("- 一级") else {
            return false
        }
        guard plain.contains("终端 TUI") && plain.contains("独立 GUI 应用") && plain.contains("第一步") else {
            return false
        }
        let headingRange = (plain as NSString).range(of: "主要差异")
        guard headingRange.location != NSNotFound,
              let headingFont = rendered.attribute(.font, at: headingRange.location, effectiveRange: nil) as? NSFont,
              headingFont.pointSize >= 16 else {
            return false
        }
        var cells = Set<ObjectIdentifier>()
        var rows = Set<Int>()
        rendered.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: rendered.length)) { value, _, _ in
            guard let style = value as? NSParagraphStyle else { return }
            for textBlock in style.textBlocks {
                if let tableBlock = textBlock as? NSTextTableBlock {
                    cells.insert(ObjectIdentifier(tableBlock))
                    rows.insert(tableBlock.startingRow)
                }
            }
        }
        guard cells.count == 9, rows == Set([0, 1, 2]) else { return false }
        for width in [CGFloat(760), CGFloat(380)] {
            let storage = NSTextStorage(attributedString: rendered)
            let layout = NSLayoutManager()
            let container = NSTextContainer(size: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            layout.ensureLayout(for: container)
            let used = layout.usedRect(for: container)
            guard used.height > 0, used.maxX <= width + 1 else { return false }
        }
        return true
    }
}
