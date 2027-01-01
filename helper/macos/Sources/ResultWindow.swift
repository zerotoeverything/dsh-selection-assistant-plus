import Cocoa

/// One user or assistant turn in a follow-up conversation.
struct ImagePreviewItem {
    let image: NSImage
    let caption: String
}

struct FollowUpTurn {
    var role: String
    var text: String
    var streaming = false
    var error = ""
    var images: [ImagePreviewItem] = []
}

/// One image waiting in the input box before the user sends the message.
struct PendingImage {
    let payload: ScreenshotImage
    let thumbnail: NSImage
    let caption: String
}

/// Input NSTextView that intercepts image paste before the standard text paste.
final class DialogInputTextView: NSTextView {
    var onPasteImage: (() -> Bool)?

    override func paste(_ sender: Any?) {
        if onPasteImage?() == true { return }
        super.paste(sender)
    }

    override func pasteAsPlainText(_ sender: Any?) {
        if onPasteImage?() == true { return }
        super.pasteAsPlainText(sender)
    }
}

/// Older turns that need to be folded into a rolling summary before the next
/// follow-up is sent, plus the recent turns that stay verbatim.
struct FollowUpCompressionPlan {
    var question: String
    var previousSummary: String
    var history: [[String: String]]
    var cutoff: Int
}

/// Everything the controller needs to send one follow-up after compression has
/// been resolved.
struct FollowUpContextPlan {
    var question: String
    var summary: String
    var history: [[String: String]]
    var compression: FollowUpCompressionPlan?
    var images: [ScreenshotImage] = []
}

final class ResultTitleBarView: NSView {
    var borderColor: NSColor = .clear
    var onDragEnd: ((NSPoint) -> Void)?
    private var startMouse: NSPoint = .zero
    private var startOrigin: NSPoint = .zero
    private var dragging = false

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        borderColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        startMouse = NSEvent.mouseLocation
        startOrigin = window.frame.origin
        dragging = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging, let window else { return }
        let mouse = NSEvent.mouseLocation
        window.setFrameOrigin(NSPoint(
            x: startOrigin.x + (mouse.x - startMouse.x),
            y: startOrigin.y + (mouse.y - startMouse.y)
        ))
    }

    override func mouseUp(with event: NSEvent) {
        dragging = false
        onDragEnd?(window?.frame.origin ?? .zero)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class ResultBottomBarView: NSView {
    var borderColor: NSColor = .clear

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        borderColor.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }
}

/// One output/dialog window. It is always a conversation dialog: the original
/// action result is the first assistant turn, and follow-up questions/answers
/// are appended in the same transcript without opening another window.
final class ResultWindow: NSObject, NSWindowDelegate, NSTextViewDelegate {
    let panel: OverlayPanel
    let actionId: String
    let actionLabel: String
    let config: ResultConfig
    let palette: Palette
    let strings: AppStrings
    let screenshotMode: Bool
    let askMode: Bool

    var onClose: (() -> Void)?
    var onCopy: (() -> Void)?
    var onRegenerate: (() -> Void)?
    var onResizeEnd: ((NSSize) -> Void)?
    var onMoved: ((NSPoint) -> Void)?
    var onActivate: (() -> Void)?
    var onFollowUpPlan: ((FollowUpContextPlan) -> Void)?

    private let card: CardView
    private let titleBar: ResultTitleBarView
    private let titleLabel: NSTextField
    private let modelLabel: NSTextField
    private let pinIconView: NSView
    private let pinButton: HoverButton
    private let closeButton: HoverButton
    private let contentArea: NSView
    private let scrollView: NSScrollView
    private let textView: NSTextView
    private let loadingView: NSView
    private let loadingLabel: NSTextField
    private let progress: NSProgressIndicator
    private let statusLabel: NSTextField
    private let copyButton: HoverButton
    private let regenerateButton: HoverButton
    private let bottomCloseButton: HoverButton
    private let bottomBar: ResultBottomBarView
    private let inputContainer: NSView
    private let inputScroll: NSScrollView
    private let inputView: DialogInputTextView
    private let attachmentBar: NSView
    private let placeholderLabel: NSTextField
    private let sendButton: HoverButton
    private let grip: ResizeGripView
    private var keyMonitor: Any?

    private(set) var contentText = ""
    private(set) var isPinned = false
    private(set) var isDone = false
    private(set) var errorText = ""
    private(set) var hasDelta = false
    private(set) var defaultTopmost: Bool
    private var loadingOn = true
    private var dirty = true
    private var loadingPhase = 0
    private var closing = false
    private var resized = false
    private var provider = ""
    private var model = ""
    var suppressAutoClose = false

    private var turns: [FollowUpTurn] = []
    private var followUpStreaming = false
    private var lastRenderAt: TimeInterval = 0
    private(set) var lastFollowUpHistory: [[String: String]] = []
    private var contextSummary = ""
    private var compactedTurnCount = 0
    private let followUpTriggerChars = 18_000
    private let followUpRecentKeepChars = 8_000
    private let followUpSummaryMaxChars = 6_000
    private let maxPendingImages = 4
    private let maxPendingImageBytes = 10 * 1024 * 1024
    private let inputHeight: CGFloat = 66
    private var pendingImages: [PendingImage] = []
    private var pendingImageViews: [(image: NSImageView, remove: HoverButton)] = []
    private var attachmentBarHeight: CGFloat { pendingImages.isEmpty ? 0 : 58 }
    private var bottomHeight: CGFloat { 112 + attachmentBarHeight }

    var isVisible: Bool { panel.isVisible }
    var frame: NSRect { panel.frame }
    var contentSize: NSSize {
        NSSize(width: max(300, panel.frame.width - 24), height: max(200, panel.frame.height - 24))
    }
    var isFollowUpBusy: Bool { followUpStreaming }
    var needsPumpTick: Bool { loadingOn || followUpStreaming || dirty }
    var followUpContextSummary: String { contextSummary }
    var hasScreenshotPreview: Bool {
        textView.string.contains(strings.locale == "en" ? "Latest screenshot" : "最近截图")
    }
    var lastFollowUpText: String {
        turns.last(where: { $0.role == "assistant" })?.text ?? ""
    }
    var lastFollowUpError: String {
        turns.last(where: { $0.role == "assistant" })?.error ?? ""
    }

    init(
        config: HelperConfig,
        palette: Palette,
        actionLabel: String,
        actionId: String,
        contentSize: NSSize,
        screenshotMode: Bool = false,
        askMode: Bool = false
    ) {
        self.actionId = actionId
        self.actionLabel = actionLabel
        self.config = config.result
        self.palette = palette
        self.strings = config.strings
        self.screenshotMode = screenshotMode
        self.askMode = askMode
        self.defaultTopmost = config.result.alwaysOnTop

        var width = contentSize.width
        var height = contentSize.height
        width = min(max(width, 300), 900)
        height = min(max(height, 200), 900)
        let cardWidth = width
        let cardHeight = height
        let windowWidth = cardWidth + 24
        let windowHeight = cardHeight + 24

        self.panel = OverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: windowWidth, height: windowHeight),
            keyable: true,
            level: config.result.alwaysOnTop ? .floating : .normal
        )
        self.card = CardView(palette: palette, radius: 10)
        self.titleBar = ResultTitleBarView(frame: NSRect(x: 0, y: cardHeight - 38, width: cardWidth, height: 38))
        self.titleBar.borderColor = palette.border
        self.titleBar.wantsLayer = true
        self.titleBar.layer?.backgroundColor = NSColor.clear.cgColor

        self.titleLabel = makeTextLabel(actionLabel, size: 13, color: palette.text, weight: .semibold)
        self.modelLabel = makeTextLabel("", size: 11, color: palette.muted)
        self.modelLabel.isHidden = true

        let pinContent = makeIconLabelContent(icon: "pin", label: nil, iconSize: 12, textSize: 12, color: palette.muted, spacing: 0)
        self.pinIconView = pinContent.view
        self.pinButton = HoverButton(
            content: pinContent.view,
            contentSize: pinContent.size,
            padding: NSSize(width: 8, height: 4),
            radius: 6,
            hoverColor: palette.hover,
            tooltip: config.strings.pinOnTop
        )

        let closeContent = makeIconLabelContent(icon: "xmark", label: nil, iconSize: 12, textSize: 12, color: palette.muted, spacing: 0)
        self.closeButton = HoverButton(
            content: closeContent.view,
            contentSize: closeContent.size,
            padding: NSSize(width: 8, height: 4),
            radius: 6,
            hoverColor: palette.hover,
            tooltip: config.strings.closeEsc
        )

        let contentHeight = max(80, cardHeight - 38 - 112)
        self.contentArea = NSView(frame: NSRect(x: 0, y: 112, width: cardWidth, height: contentHeight))
        self.scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: cardWidth, height: contentHeight))
        self.textView = NSTextView(frame: NSRect(x: 0, y: 0, width: cardWidth, height: contentHeight))
        self.loadingView = NSView(frame: NSRect(x: 0, y: 0, width: cardWidth, height: contentHeight))
        self.loadingLabel = makeTextLabel(config.strings.generating, size: 13, color: palette.muted)
        self.progress = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 160, height: 4))
        self.statusLabel = makeTextLabel("", size: 11, color: palette.muted)

        let copyContent = makeIconLabelContent(icon: "doc.on.doc", label: config.strings.copy, iconSize: 12, textSize: 12, color: palette.text, spacing: 4)
        self.copyButton = HoverButton(
            content: copyContent.view,
            contentSize: copyContent.size,
            padding: NSSize(width: 10, height: 4),
            radius: 6,
            hoverColor: palette.hover,
            tooltip: config.strings.copyShortcut
        )
        let regenContent = makeIconLabelContent(icon: "arrow.clockwise", label: config.strings.regenerate, iconSize: 12, textSize: 12, color: palette.text, spacing: 4)
        self.regenerateButton = HoverButton(
            content: regenContent.view,
            contentSize: regenContent.size,
            padding: NSSize(width: 10, height: 4),
            radius: 6,
            hoverColor: palette.hover,
            tooltip: config.strings.regenerateShortcut
        )
        let bottomCloseContent = makeIconLabelContent(icon: "xmark", label: config.strings.close, iconSize: 12, textSize: 12, color: palette.text, spacing: 4)
        self.bottomCloseButton = HoverButton(
            content: bottomCloseContent.view,
            contentSize: bottomCloseContent.size,
            padding: NSSize(width: 10, height: 4),
            radius: 6,
            hoverColor: palette.hover,
            tooltip: config.strings.closeEsc
        )
        self.bottomBar = ResultBottomBarView(frame: .zero)

        self.inputContainer = NSView(frame: .zero)
        self.inputScroll = NSScrollView(frame: .zero)
        self.inputView = DialogInputTextView(frame: .zero)
        self.attachmentBar = NSView(frame: .zero)
        self.placeholderLabel = makeTextLabel(
            askMode
                ? config.strings.askPlaceholder
                : screenshotMode
                    ? config.strings.screenshotPlaceholder
                    : config.strings.followUpPlaceholder,
            size: 12,
            color: palette.muted
        )
        let sendContent = makeIconLabelContent(icon: nil, label: config.strings.followUpSend, iconSize: 12, textSize: 12, color: palette.accent, spacing: 4)
        self.sendButton = HoverButton(
            content: sendContent.view,
            contentSize: sendContent.size,
            padding: NSSize(width: 12, height: 8),
            radius: 8,
            hoverColor: palette.hover,
            tooltip: config.strings.followUpHint
        )
        self.grip = ResizeGripView(color: palette.muted)

        self.loadingOn = !(screenshotMode || askMode)
        self.isDone = screenshotMode || askMode

        super.init()

        panel.delegate = self
        panel.alphaValue = CGFloat(config.result.opacity)
        panel.isMovableByWindowBackground = false

        titleBar.onDragEnd = { [weak self] origin in self?.onMoved?(origin) }
        titleBar.addSubview(titleLabel)
        titleBar.addSubview(modelLabel)
        titleBar.addSubview(pinButton)
        titleBar.addSubview(closeButton)

        pinButton.onClick = { [weak self] in self?.performPinClick() }
        closeButton.onClick = { [weak self] in self?.requestClose() }

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = textView

        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.textColor = palette.text
        textView.font = Theme.font(13)
        textView.textContainerInset = NSSize(width: 14, height: 8)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.allowsUndo = false
        textView.usesFindBar = false

        contentArea.addSubview(scrollView)
        loadingView.wantsLayer = true
        loadingView.layer?.backgroundColor = palette.bg.cgColor
        loadingView.addSubview(loadingLabel)
        progress.style = .bar
        progress.isIndeterminate = true
        progress.controlSize = .small
        progress.minValue = 0
        progress.maxValue = 100
        loadingView.addSubview(progress)
        contentArea.addSubview(loadingView)

        bottomBar.borderColor = palette.border
        bottomBar.wantsLayer = true
        bottomBar.layer?.backgroundColor = NSColor.clear.cgColor

        copyButton.onClick = { [weak self] in self?.onCopy?() }
        regenerateButton.onClick = { [weak self] in self?.onRegenerate?() }
        bottomCloseButton.onClick = { [weak self] in self?.requestClose() }
        bottomBar.addSubview(statusLabel)
        bottomBar.addSubview(copyButton)
        bottomBar.addSubview(regenerateButton)
        bottomBar.addSubview(bottomCloseButton)
        regenerateButton.isHidden = askMode

        inputContainer.wantsLayer = true
        inputContainer.layer?.cornerRadius = 8
        inputContainer.layer?.borderWidth = 1
        inputContainer.layer?.borderColor = palette.border.cgColor
        inputContainer.layer?.backgroundColor = palette.codeBg.cgColor

        inputScroll.drawsBackground = false
        inputScroll.borderType = .noBorder
        inputScroll.hasVerticalScroller = true
        inputScroll.autohidesScrollers = true
        inputScroll.scrollerStyle = .overlay
        inputScroll.documentView = inputView

        inputView.isEditable = true
        inputView.isSelectable = true
        inputView.isRichText = false
        inputView.drawsBackground = false
        inputView.backgroundColor = .clear
        inputView.textColor = palette.text
        inputView.insertionPointColor = palette.accent
        inputView.font = Theme.font(13)
        inputView.textContainerInset = NSSize(width: 8, height: 8)
        inputView.textContainer?.lineFragmentPadding = 0
        inputView.textContainer?.widthTracksTextView = true
        inputView.isVerticallyResizable = true
        inputView.isHorizontallyResizable = false
        inputView.autoresizingMask = [.width]
        inputView.minSize = NSSize(width: 0, height: 0)
        inputView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        inputView.allowsUndo = true
        inputView.usesFindBar = false
        inputView.delegate = self
        inputView.onPasteImage = { [weak self] in
            self?.handlePasteImage() ?? false
        }

        inputContainer.addSubview(inputScroll)
        inputContainer.addSubview(placeholderLabel)
        sendButton.onClick = { [weak self] in self?.submitFollowUpInput() }
        attachmentBar.isHidden = true

        grip.onResizeEnd = { [weak self] size in
            guard let self else { return }
            self.resized = true
            if self.config.rememberSize {
                self.onResizeEnd?(NSSize(width: max(300, size.width - 24), height: max(200, size.height - 24)))
            }
        }

        card.addSubview(titleBar)
        card.addSubview(contentArea)
        card.addSubview(bottomBar)
        card.addSubview(attachmentBar)
        card.addSubview(inputContainer)
        card.addSubview(sendButton)
        card.addSubview(grip)

        let container = NSView(frame: NSRect(x: 0, y: 0, width: windowWidth, height: windowHeight))
        container.addSubview(card)
        panel.contentView = container

        layoutContent()
        updatePlaceholder()
        if screenshotMode {
            setLoading(false)
            setStatus(strings.screenshotHint, color: palette.muted)
            renderNow()
        } else if askMode {
            setLoading(false)
            setStatus(strings.askHint, color: palette.muted)
            renderNow()
        } else {
            setLoading(true)
            setStatus(strings.connectingHost)
        }
    }

    deinit {
        removeKeyMonitor()
    }

    // MARK: Layout

    private func layoutContent() {
        let windowSize = panel.contentView?.bounds.size ?? panel.frame.size
        let cardWidth = max(300, windowSize.width - 24)
        let cardHeight = max(200, windowSize.height - 24)
        card.frame = NSRect(x: 12, y: 12, width: cardWidth, height: cardHeight)
        titleBar.frame = NSRect(x: 0, y: cardHeight - 38, width: cardWidth, height: 38)
        let contentHeight = max(80, cardHeight - 38 - bottomHeight)
        contentArea.frame = NSRect(x: 0, y: bottomHeight, width: cardWidth, height: contentHeight)
        scrollView.frame = NSRect(x: 0, y: 0, width: cardWidth, height: contentHeight)
        textView.frame = NSRect(x: 0, y: 0, width: cardWidth, height: contentHeight)
        loadingView.frame = NSRect(x: 0, y: 0, width: cardWidth, height: contentHeight)
        loadingLabel.frame.origin = NSPoint(x: max(0, (cardWidth - loadingLabel.frame.width) / 2), y: contentHeight / 2 + 12)
        progress.frame = NSRect(x: max(0, (cardWidth - 160) / 2), y: max(0, contentHeight / 2 - 12), width: 160, height: 4)

        // The bottom bar owns the status row and draws its top border; the input
        // row sits in the same region as a sibling above it.
        bottomBar.frame = NSRect(x: 0, y: 0, width: cardWidth, height: bottomHeight)
        attachmentBar.frame = NSRect(x: 0, y: 82, width: cardWidth, height: 58)
        layoutPendingImages()

        var buttonX = cardWidth - 10
        let statusButtons: [HoverButton] = askMode
            ? [bottomCloseButton, copyButton]
            : [bottomCloseButton, regenerateButton, copyButton]
        for button in statusButtons {
            let size = button.intrinsicContentSize
            buttonX -= size.width
            button.frame = NSRect(x: buttonX, y: bottomHeight - 10 - size.height, width: size.width, height: size.height)
            buttonX -= 2
        }
        statusLabel.frame = NSRect(
            x: 14,
            y: bottomHeight - 27,
            width: max(60, buttonX - 14 - 6),
            height: 15
        )

        let sendSize = sendButton.intrinsicContentSize
        let sendX = cardWidth - 12 - sendSize.width
        sendButton.frame = NSRect(x: sendX, y: 10 + (inputHeight - sendSize.height) / 2, width: sendSize.width, height: sendSize.height)
        let inputWidth = max(120, sendX - 10 - 12)
        inputContainer.frame = NSRect(x: 12, y: 10, width: inputWidth, height: inputHeight)
        inputScroll.frame = inputContainer.bounds
        inputView.frame = NSRect(x: 0, y: 0, width: inputWidth, height: inputHeight)
        placeholderLabel.frame = NSRect(x: 12, y: inputHeight - 26, width: inputWidth - 24, height: 16)
        grip.frame = NSRect(x: cardWidth - 19, y: 3, width: 16, height: 16)
        layoutTitle()
    }

    private func layoutPendingImages() {
        for (index, pair) in pendingImageViews.enumerated() {
            let x = 14 + CGFloat(index) * 54
            pair.image.frame = NSRect(x: x, y: 7, width: 44, height: 44)
            let removeSize = pair.remove.intrinsicContentSize
            pair.remove.frame = NSRect(x: x + 44 - removeSize.width + 3, y: 7 + 44 - removeSize.height + 3, width: removeSize.width, height: removeSize.height)
        }
    }

    private func layoutTitle() {
        let titleY = (38 - titleLabel.frame.height) / 2
        titleLabel.frame.origin = NSPoint(x: 14, y: titleY)
        let closeSize = closeButton.intrinsicContentSize
        let pinSize = pinButton.intrinsicContentSize
        closeButton.frame = NSRect(x: titleBar.frame.width - 6 - closeSize.width, y: (38 - closeSize.height) / 2, width: closeSize.width, height: closeSize.height)
        pinButton.frame = NSRect(x: closeButton.frame.minX - 2 - pinSize.width, y: (38 - pinSize.height) / 2, width: pinSize.width, height: pinSize.height)
        if !modelLabel.isHidden {
            modelLabel.frame.origin = NSPoint(x: titleLabel.frame.maxX + 10, y: (38 - modelLabel.frame.height) / 2)
        }
    }

    /// Self-test hook: resize the window and confirm every region reflowed.
    func selfTestResize(to windowSize: NSSize) -> Bool {
        let current = panel.frame
        let newFrame = NSRect(x: current.origin.x, y: current.origin.y, width: windowSize.width, height: windowSize.height)
        panel.setFrame(newFrame, display: true)
        layoutContent()
        let expectedWidth = windowSize.width - 24
        let expectedHeight = windowSize.height - 24
        let contentHeight = expectedHeight - 38 - bottomHeight
        return abs(card.frame.width - expectedWidth) < 1
            && abs(card.frame.height - expectedHeight) < 1
            && abs(titleBar.frame.width - expectedWidth) < 1
            && abs(scrollView.frame.width - expectedWidth) < 1
            && abs(scrollView.frame.height - contentHeight) < 1
            && abs(contentArea.frame.height - contentHeight) < 1
            && abs(bottomBar.frame.width - expectedWidth) < 1
            && abs(grip.frame.maxX - (expectedWidth - 3)) < 1
    }

    // MARK: Show / close

    func show(relativeToToolbar toolbarFrame: NSRect?, cursorPoint: CGPoint?, preferredOrigin: NSPoint? = nil) {
        installKeyMonitor()
        let size = panel.frame.size
        var origin: NSPoint
        if let preferredOrigin {
            let screen = ScreenGeometry.screen(containing: preferredOrigin)
            origin = ScreenGeometry.clamp(
                rect: NSRect(origin: preferredOrigin, size: size),
                into: screen.visibleFrame
            ).origin
        } else if config.followToolbar, let toolbarFrame {
            let work = ScreenGeometry.workArea(containing: NSPoint(x: toolbarFrame.midX, y: toolbarFrame.midY))
            var x = toolbarFrame.minX
            var y = toolbarFrame.minY - 6 - size.height
            if y < work.minY + 8 {
                y = toolbarFrame.maxY + 6
            }
            if y + size.height > work.maxY - 8 { y = work.maxY - size.height - 8 }
            if y < work.minY + 8 { y = work.minY + 8 }
            if x + size.width > work.maxX - 8 { x = work.maxX - size.width - 8 }
            if x < work.minX + 8 { x = work.minX + 8 }
            origin = NSPoint(x: x, y: y)
        } else {
            let point = cursorPoint ?? NSPoint(x: NSScreen.main?.frame.midX ?? 0, y: NSScreen.main?.frame.midY ?? 0)
            let work = ScreenGeometry.workArea(containing: point)
            let centered = NSRect(x: work.midX - size.width / 2, y: work.midY - size.height / 2, width: size.width, height: size.height)
            origin = ScreenGeometry.clamp(rect: centered, into: work).origin
        }
        panel.setFrameOrigin(origin)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(inputView)
    }

    func requestClose() {
        onClose?()
    }

    func close() {
        guard !closing else { return }
        closing = true
        removeKeyMonitor()
        panel.delegate = nil
        TooltipPresenter.shared.hide()
        panel.orderOut(nil)
        // Burn-after-reading: closing the window discards the whole conversation
        // and any attached screenshot preview from memory right away.
        turns.removeAll()
        contentText = ""
        errorText = ""
        contextSummary = ""
        compactedTurnCount = 0
        lastFollowUpHistory = []
        pendingImages.removeAll()
        for pair in pendingImageViews {
            pair.image.removeFromSuperview()
            pair.remove.removeFromSuperview()
        }
        pendingImageViews.removeAll()
        textView.textStorage?.setAttributedString(NSAttributedString())
    }

    func contains(screenPoint: CGPoint) -> Bool {
        panel.frame.contains(screenPoint)
    }

    // MARK: Initial action streaming state

    func setLoading(_ on: Bool) {
        loadingOn = on
        loadingView.isHidden = !on
        if on {
            loadingPhase = 0
            loadingLabel.stringValue = strings.generating
            progress.startAnimation(nil)
        } else {
            progress.stopAnimation(nil)
        }
    }

    func animateLoading() {
        guard loadingOn else { return }
        loadingPhase = (loadingPhase + 1) % 4
        loadingLabel.stringValue = strings.generating + String(repeating: ".", count: loadingPhase)
    }

    func setStatus(_ text: String, color: NSColor? = nil) {
        statusLabel.stringValue = text
        if let color { statusLabel.textColor = color }
    }

    func appendDelta(_ text: String) {
        if loadingOn { setLoading(false) }
        hasDelta = true
        contentText += text
        dirty = true
    }

    func setDone() {
        isDone = true
        setLoading(false)
        setStatus(strings.done)
        dirty = true
        renderNow()
    }

    func setError(_ message: String) {
        errorText = message
        isDone = true
        setLoading(false)
        dirty = true
        setStatus(strings.errorStatus, color: palette.error)
        renderNow()
    }

    func applyMeta(provider: String, model: String, label: String) {
        if !label.isEmpty {
            titleLabel.stringValue = label
            titleLabel.sizeToFit()
        }
        if !provider.isEmpty { self.provider = provider }
        if !model.isEmpty { self.model = model }
        let tag = self.model.isEmpty ? self.provider : self.model
        if !tag.isEmpty {
            modelLabel.stringValue = tag
            modelLabel.sizeToFit()
            modelLabel.isHidden = false
            layoutTitle()
        }
        setStatus(strings.generatingStatus)
    }

    // MARK: Conversation input

    func focusInput() {
        panel.makeFirstResponder(inputView)
    }

    func textDidChange(_ notification: Notification) {
        updatePlaceholder()
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        let newlineSelectors = [
            #selector(NSResponder.insertNewline(_:)),
            #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
            #selector(NSResponder.insertLineBreak(_:)),
        ]
        if newlineSelectors.contains(commandSelector) {
            let modifiers = NSEvent.modifierFlags.intersection([.shift, .option])
            if !modifiers.isEmpty {
                inputView.insertText("\n", replacementRange: inputView.selectedRange())
            } else {
                submitFollowUpInput()
            }
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            requestClose()
            return true
        }
        return false
    }

    private func updatePlaceholder() {
        placeholderLabel.isHidden = !inputView.string.isEmpty
    }

    private func handlePasteImage() -> Bool {
        guard isDone, !followUpStreaming else { return false }
        let images = ScreenshotReader.pasteboardImages()
        guard !images.isEmpty else { return false }
        addPendingImages(images)
        return true
    }

    private func addPendingImages(_ images: [ScreenshotImage]) {
        var added = 0
        for image in images {
            guard pendingImages.count < maxPendingImages else { break }
            let totalBytes = pendingImages.reduce(0) { $0 + $1.payload.data.count } + image.data.count
            guard totalBytes <= maxPendingImageBytes else { continue }
            guard let thumbnail = autoreleasepool(invoking: { image.previewThumbnail(maxPixelSize: 144) }) else {
                continue
            }
            let caption = strings.pastedImageCaption(width: image.width, height: image.height)
            pendingImages.append(PendingImage(payload: image, thumbnail: thumbnail, caption: caption))
            added += 1
        }
        updatePendingImagesUI()
        layoutContent()
        if added == 0 {
            setStatus(strings.imagePasteLimit, color: palette.error)
        } else {
            setStatus(strings.imageAttached(count: pendingImages.count), color: palette.muted)
        }
    }

    private func updatePendingImagesUI() {
        for pair in pendingImageViews {
            pair.image.removeFromSuperview()
            pair.remove.removeFromSuperview()
        }
        pendingImageViews.removeAll()
        attachmentBar.isHidden = pendingImages.isEmpty
        for (index, item) in pendingImages.enumerated() {
            let imageView = NSImageView(frame: .zero)
            imageView.image = item.thumbnail
            imageView.imageScaling = .scaleProportionallyUpOrDown
            imageView.wantsLayer = true
            imageView.layer?.cornerRadius = 6
            imageView.layer?.masksToBounds = true
            imageView.layer?.borderWidth = 1
            imageView.layer?.borderColor = palette.border.cgColor
            let removeContent = makeIconLabelContent(
                icon: "xmark",
                label: nil,
                iconSize: 8,
                textSize: 8,
                color: palette.text,
                spacing: 0
            )
            let removeButton = HoverButton(
                content: removeContent.view,
                contentSize: removeContent.size,
                padding: NSSize(width: 4, height: 4),
                radius: 8,
                hoverColor: palette.hover,
                tooltip: strings.removeImage
            )
            removeButton.onClick = { [weak self] in self?.removePendingImage(at: index) }
            attachmentBar.addSubview(imageView)
            attachmentBar.addSubview(removeButton)
            pendingImageViews.append((imageView, removeButton))
        }
        layoutPendingImages()
    }

    private func removePendingImage(at index: Int) {
        guard pendingImages.indices.contains(index) else { return }
        pendingImages.remove(at: index)
        updatePendingImagesUI()
        layoutContent()
        if pendingImages.isEmpty {
            setStatus(strings.followUpDone, color: palette.muted)
        }
    }

    /// Submit the text currently in the dialog input. While the initial answer
    /// or a previous follow-up is still streaming the text is kept in the box.
    func submitFollowUpInput() {
        let trimmed = inputView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let pending = pendingImages
        guard !trimmed.isEmpty || !pending.isEmpty else { return }
        guard isDone, !followUpStreaming else {
            setStatus(strings.generatingStatus, color: palette.muted)
            return
        }
        let question = trimmed.isEmpty ? strings.imageOnlyPrompt : trimmed
        let payloadImages = pending.map { $0.payload }
        let previews = pending.map { ImagePreviewItem(image: $0.thumbnail, caption: $0.caption) }
        pendingImages.removeAll()
        updatePendingImagesUI()
        layoutContent()
        let plan = beginFollowUpQuestion(question, images: payloadImages, previews: previews)
        onFollowUpPlan?(plan)
    }

    /// Self-test helper: inject a follow-up question without keyboard events.
    func selfTestSubmitFollowUp(_ question: String) {
        inputView.string = question
        updatePlaceholder()
        submitFollowUpInput()
    }

    /// Self-test helper: inject a pasted image into the pending attachment bar.
    func selfTestAttachPastedImage(_ image: ScreenshotImage) -> Bool {
        let before = pendingImages.count
        addPendingImages([image])
        return pendingImages.count > before
    }

    /// Append the user's question and an empty streaming assistant turn in this
    /// same dialog. Returns the context plan (possibly with a compression step).
    func beginFollowUpQuestion(
        _ question: String,
        images: [ScreenshotImage] = [],
        previews: [ImagePreviewItem] = []
    ) -> FollowUpContextPlan {
        var plan = buildFollowUpContextPlan(question)
        plan.images = images
        lastFollowUpHistory = plan.history
        turns.append(FollowUpTurn(role: "user", text: question))
        if !previews.isEmpty {
            turns[turns.count - 1].images = previews
        }
        turns.append(FollowUpTurn(role: "assistant", text: "", streaming: true))
        followUpStreaming = true
        dirty = true
        inputView.string = ""
        updatePlaceholder()
        setStatus(plan.compression == nil ? strings.followUpGenerating : strings.followUpCompressing, color: palette.muted)
        renderNow()
        return plan
    }

    /// Build the outgoing context for one follow-up. When earlier turns exceed
    /// the soft budget, everything except the most recent turns is replaced by
    /// a rolling summary (produced by the host before the question is sent).
    private func buildFollowUpContextPlan(_ question: String) -> FollowUpContextPlan {
        var entries: [(index: Int, role: String, content: String)] = []
        if compactedTurnCount < turns.count {
            for index in compactedTurnCount..<turns.count {
                let turn = turns[index]
                let content = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard (turn.role == "user" || turn.role == "assistant"),
                      !content.isEmpty,
                      turn.error.isEmpty else { continue }
                entries.append((index: index, role: turn.role, content: turn.text))
            }
        }
        var history = entries.map { ["role": $0.role, "content": $0.content] }
        var compression: FollowUpCompressionPlan?
        let totalChars = contextSummary.count + entries.reduce(0) { $0 + $1.content.count }
        if totalChars > followUpTriggerChars, !entries.isEmpty {
            var kept: [(index: Int, role: String, content: String)] = []
            var keptChars = 0
            for entry in entries.reversed() {
                if !kept.isEmpty, keptChars + entry.content.count > followUpRecentKeepChars { break }
                kept.append(entry)
                keptChars += entry.content.count
                if kept.count >= 8 { break }
            }
            kept.reverse()
            let olderCount = entries.count - kept.count
            if olderCount > 0, let firstKept = kept.first {
                history = kept.map { ["role": $0.role, "content": $0.content] }
                compression = FollowUpCompressionPlan(
                    question: question,
                    previousSummary: contextSummary,
                    history: Array(entries.prefix(olderCount)).map { ["role": $0.role, "content": $0.content] },
                    cutoff: firstKept.index
                )
            }
        }
        return FollowUpContextPlan(
            question: question,
            summary: contextSummary,
            history: history,
            compression: compression
        )
    }

    /// Apply a newly compressed summary (or advance the cutoff when compression
    /// failed) and return the recent history that should accompany the pending
    /// question. The pending question itself is excluded.
    @discardableResult
    func applyCompressedContext(summary: String?, cutoff: Int) -> [[String: String]] {
        if let summary {
            let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            contextSummary = String(trimmed.prefix(followUpSummaryMaxChars))
        }
        compactedTurnCount = max(compactedTurnCount, min(max(0, cutoff), turns.count))
        guard let userIndex = turns.lastIndex(where: { $0.role == "user" }) else { return [] }
        var history: [[String: String]] = []
        if compactedTurnCount < userIndex {
            for index in compactedTurnCount..<userIndex {
                let turn = turns[index]
                let content = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard (turn.role == "user" || turn.role == "assistant"),
                      !content.isEmpty,
                      turn.error.isEmpty else { continue }
                history.append(["role": turn.role, "content": turn.text])
            }
        }
        lastFollowUpHistory = history
        dirty = true
        return history
    }

    /// Attach the screenshot preview to the pending user turn. The image is
    /// only referenced by the in-memory transcript and disappears on close.
    func attachScreenshotPreview(image: NSImage, caption: String) {
        guard let index = turns.lastIndex(where: { $0.role == "user" }) else { return }
        turns[index].images.append(ImagePreviewItem(image: image, caption: caption))
        dirty = true
        renderNow()
    }

    /// Self-test hook: verify automatic compression planning/cutoff without a
    /// network round-trip, then restore the visible transcript.
    func selfTestContextCompression() -> Bool {
        let savedTurns = turns
        let savedCompacted = compactedTurnCount
        let savedSummary = contextSummary
        let savedHistory = lastFollowUpHistory
        let savedStreaming = followUpStreaming
        let savedDirty = dirty
        defer {
            turns = savedTurns
            compactedTurnCount = savedCompacted
            contextSummary = savedSummary
            lastFollowUpHistory = savedHistory
            followUpStreaming = savedStreaming
            dirty = savedDirty
            renderNow()
        }
        turns = []
        compactedTurnCount = 0
        contextSummary = ""
        followUpStreaming = false
        for index in 0..<4 {
            turns.append(FollowUpTurn(role: "user", text: "问题\(index) " + String(repeating: "问", count: 2400)))
            turns.append(FollowUpTurn(role: "assistant", text: "回答\(index) " + String(repeating: "答", count: 3000)))
        }
        let plan = buildFollowUpContextPlan("最后的问题")
        guard let compression = plan.compression,
              !compression.history.isEmpty,
              compression.cutoff > 0 else { return false }
        turns.append(FollowUpTurn(role: "user", text: "最后的问题"))
        let history = applyCompressedContext(summary: "压缩摘要", cutoff: compression.cutoff)
        guard contextSummary == "压缩摘要" else { return false }
        guard !history.contains(where: { $0["content"]?.hasPrefix("问题0") == true }) else { return false }
        guard history.contains(where: { $0["role"] == "assistant" && ($0["content"]?.contains("回答3") ?? false) }) else { return false }
        guard !history.contains(where: { $0["content"] == "最后的问题" }) else { return false }
        return true
    }

    func appendFollowUpDelta(_ text: String) {
        guard let index = turns.lastIndex(where: { $0.role == "assistant" }) else { return }
        turns[index].text += text
        dirty = true
    }

    func finishFollowUpStreaming() {
        guard let index = turns.lastIndex(where: { $0.role == "assistant" }) else { return }
        turns[index].streaming = false
        followUpStreaming = false
        dirty = true
        setStatus(strings.followUpDone, color: palette.muted)
        renderNow()
    }

    func failFollowUpStreaming(_ message: String) {
        guard let index = turns.lastIndex(where: { $0.role == "assistant" }) else { return }
        turns[index].streaming = false
        turns[index].error = message
        followUpStreaming = false
        dirty = true
        setStatus(strings.followUpErrorStatus, color: palette.error)
        renderNow()
    }

    // MARK: Transcript rendering

    func renderIfNeeded() {
        guard dirty else { return }
        let now = Date().timeIntervalSince1970
        let busy = !isDone || followUpStreaming
        if busy && now - lastRenderAt < 0.05 { return }
        renderNow()
    }

    private func renderNow() {
        dirty = false
        lastRenderAt = Date().timeIntervalSince1970
        let wasAtBottom = isNearBottom()
        let rendered = buildTranscript()
        textView.textStorage?.setAttributedString(rendered)
        if wasAtBottom || (!isDone || followUpStreaming) {
            scrollToBottom()
        }
    }

    // MARK: Self-test hooks

    /// The transcript as currently rendered (Markdown markers already consumed).
    var selfTestRenderedText: String { textView.string }

    /// Number of distinct table rows laid out in the live transcript.
    var selfTestTableRowCount: Int {
        guard let storage = textView.textStorage else { return 0 }
        var rows = Set<Int>()
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            guard let style = value as? NSParagraphStyle else { return }
            for textBlock in style.textBlocks {
                if let tableBlock = textBlock as? NSTextTableBlock {
                    rows.insert(tableBlock.startingRow)
                }
            }
        }
        return rows.count
    }

    /// Scroll the transcript to its first line so screenshots show the heading.
    func selfTestScrollToTop() {
        textView.scrollToBeginningOfDocument(nil)
    }

    private func buildTranscript() -> NSAttributedString {
        let output = NSMutableAttributedString()

        let labelStyle = NSMutableParagraphStyle()
        labelStyle.minimumLineHeight = 18
        labelStyle.maximumLineHeight = 18
        labelStyle.paragraphSpacing = 1
        labelStyle.lineBreakMode = .byWordWrapping

        let spacerStyle = NSMutableParagraphStyle()
        spacerStyle.minimumLineHeight = 10
        spacerStyle.maximumLineHeight = 10
        spacerStyle.paragraphSpacing = 4

        let errorStyle = NSMutableParagraphStyle()
        errorStyle.minimumLineHeight = 21
        errorStyle.paragraphSpacing = 4

        func appendLabel(_ text: String) {
            output.append(NSAttributedString(string: text + "\n", attributes: [
                .font: Theme.font(11, weight: .semibold),
                .foregroundColor: palette.accent,
                .paragraphStyle: labelStyle,
            ]))
        }

        func appendSpacer() {
            output.append(NSAttributedString(string: "\n", attributes: [
                .font: Theme.font(1),
                .paragraphStyle: spacerStyle,
            ]))
        }

        func appendImagePreview(_ image: NSImage, caption: String) {
            let maxWidth: CGFloat = 240
            let maxHeight: CGFloat = 160
            let sourceSize = image.size
            guard sourceSize.width > 0, sourceSize.height > 0 else { return }
            let scale = min(1, min(maxWidth / sourceSize.width, maxHeight / sourceSize.height))
            let size = NSSize(width: max(1, sourceSize.width * scale), height: max(1, sourceSize.height * scale))
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = CGRect(x: 0, y: -4, width: size.width, height: size.height)
            let imageStyle = NSMutableParagraphStyle()
            imageStyle.minimumLineHeight = size.height + 8
            imageStyle.maximumLineHeight = size.height + 8
            imageStyle.paragraphSpacing = 4
            let line = NSMutableAttributedString(attachment: attachment)
            line.append(NSAttributedString(string: "  " + caption, attributes: [
                .font: Theme.font(11),
                .foregroundColor: palette.muted,
                .paragraphStyle: imageStyle,
            ]))
            line.addAttributes([.paragraphStyle: imageStyle], range: NSRange(location: 0, length: line.length))
            output.append(line)
            output.append(NSAttributedString(string: "\n", attributes: [.font: Theme.font(1), .paragraphStyle: spacerStyle]))
        }

        if !errorText.isEmpty {
            appendLabel(strings.followUpAssistant)
            output.append(NSAttributedString(string: errorText, attributes: [
                .font: Theme.font(13),
                .foregroundColor: palette.error,
                .paragraphStyle: errorStyle,
            ]))
            appendSpacer()
        } else if !contentText.isEmpty || hasDelta {
            appendLabel(strings.followUpAssistant)
            output.append(MarkdownRenderer.render(contentText, palette: palette))
            if !isDone {
                output.append(NSAttributedString(string: " ▍", attributes: [
                    .font: Theme.font(13),
                    .foregroundColor: palette.accent,
                ]))
            }
            appendSpacer()
        }

        for turn in turns {
            let isUser = turn.role == "user"
            appendLabel(isUser ? strings.followUpYou : strings.followUpAssistant)
            if isUser {
                output.append(MarkdownRenderer.render(turn.text, palette: palette))
                for preview in turn.images {
                    output.append(NSAttributedString(string: "\n", attributes: [.font: Theme.font(4)]))
                    appendImagePreview(preview.image, caption: preview.caption)
                }
            } else if !turn.error.isEmpty {
                output.append(NSAttributedString(
                    string: strings.followUpErrorStatus + "：" + turn.error,
                    attributes: [
                        .font: Theme.font(13),
                        .foregroundColor: palette.error,
                        .paragraphStyle: errorStyle,
                    ]
                ))
            } else if turn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                output.append(NSAttributedString(string: strings.followUpThinking, attributes: [
                    .font: Theme.font(13),
                    .foregroundColor: palette.muted,
                    .paragraphStyle: errorStyle,
                ]))
            } else {
                output.append(MarkdownRenderer.render(turn.text, palette: palette))
                if turn.streaming {
                    output.append(NSAttributedString(string: " ▍", attributes: [
                        .font: Theme.font(13),
                        .foregroundColor: palette.accent,
                    ]))
                }
            }
            appendSpacer()
        }
        return output
    }

    private func isNearBottom() -> Bool {
        let visible = scrollView.contentView.bounds
        let documentHeight = textView.bounds.height
        return visible.maxY >= documentHeight - 48
    }

    private func scrollToBottom() {
        let length = (textView.string as NSString).length
        guard length > 0 else { return }
        textView.scrollRangeToVisible(NSRange(location: length - 1, length: 1))
    }

    private func conversationPlainText() -> String {
        var parts: [String] = []
        if !contentText.isEmpty {
            parts.append(contentText)
        } else if !errorText.isEmpty {
            parts.append(errorText)
        }
        for turn in turns {
            let label = turn.role == "user" ? strings.followUpYou : strings.followUpAssistant
            if !turn.text.isEmpty {
                parts.append("\(label)：\(turn.text)")
            } else if !turn.error.isEmpty {
                parts.append("\(label)：\(strings.followUpErrorStatus)：\(turn.error)")
            }
        }
        return parts.joined(separator: "\n\n")
    }

    func copyResultText() -> String {
        let text = conversationPlainText()
        guard !text.isEmpty else { return "" }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let ok = pasteboard.setString(text, forType: .string)
        setStatus(ok ? strings.copied : strings.copyFailed, color: ok ? nil : palette.error)
        return text
    }

    /// Self-test hook: select the start of the transcript and route a real
    /// Cmd+C key equivalent through the main menu.
    func selfTestCommandCCopy() -> (Bool, String) {
        let full = textView.string as NSString
        guard full.length > 0 else { return (false, "transcript empty") }
        let length = min(8, full.length)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: 0, length: length))
        let selected = full.substring(with: textView.selectedRange())
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: panel.windowNumber,
            context: nil,
            characters: "c",
            charactersIgnoringModifiers: "c",
            isARepeat: false,
            keyCode: 8
        ) else {
            return (false, "event creation failed")
        }
        let handled = NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
        let copied = NSPasteboard.general.string(forType: .string) ?? ""
        let ok = handled && copied == selected
        if ok { return (true, "") }
        return (false, "handled=\(handled) copied=\(copied.debugDescription) selected=\(selected.debugDescription)")
    }

    // MARK: Pin

    func setPinned(_ pinned: Bool) {
        isPinned = pinned
        panel.level = pinned ? .statusBar : (defaultTopmost ? .floating : .normal)
        let color = pinned ? palette.accent : palette.muted
        pinButton.tooltip = pinned ? strings.unpin : strings.pinOnTop
        applyTint(pinIconView, color)
    }

    @discardableResult
    func performPinClick() -> Bool {
        setPinned(!isPinned)
        return isPinned
    }

    private func applyTint(_ view: NSView, _ color: NSColor) {
        if let imageView = view as? NSImageView {
            imageView.contentTintColor = color
        }
        for subview in view.subviews { applyTint(subview, color) }
    }

    // MARK: Keyboard

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.panel.isVisible, event.window === self.panel else { return event }
            if self.handleKey(event) { return nil }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        if event.keyCode == 53 {
            requestClose()
            return true
        }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "w" {
            requestClose()
            return true
        }
        let editing = panel.firstResponder === inputView || (panel.firstResponder as? NSTextView) === inputView
        if editing { return false }
        if !modifiers.isEmpty { return false }
        if event.keyCode == 8 {
            onCopy?()
            return true
        }
        if event.keyCode == 15 {
            if askMode { return true }
            onRegenerate?()
            return true
        }
        if event.keyCode == 12 {
            focusInput()
            return true
        }
        return false
    }

    // MARK: NSWindowDelegate

    func windowDidResize(_ notification: Notification) {
        guard !closing else { return }
        layoutContent()
        if isNearBottom() { scrollToBottom() }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard !closing else { return }
        onActivate?()
    }

    func windowDidResignKey(_ notification: Notification) {
        guard !closing else { return }
        guard !suppressAutoClose else { return }
        guard !isPinned else { return }
        guard config.autoClose else { return }
        Logger.shared.debug("结果窗失焦自动关闭 action=\(actionId)")
        onClose?()
    }
}
