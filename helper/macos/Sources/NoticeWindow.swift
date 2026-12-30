import Cocoa

/// Small one-shot feedback window (for example when an action is clicked
/// without any selected text). It holds no conversation state.
final class NoticeWindow: NSObject, NSWindowDelegate {
    let panel: OverlayPanel
    private let card: CardView
    private let titleLabel: NSTextField
    private let messageLabel: NSTextField
    private let okButton: HoverButton
    private let palette: Palette
    private let strings: AppStrings
    private var keyMonitor: Any?
    private var closing = false
    var onClose: (() -> Void)?

    private let cardWidth: CGFloat = 360
    private let cardHeight: CGFloat = 132

    init(config: HelperConfig, palette: Palette, title: String, message: String) {
        self.palette = palette
        self.strings = config.strings
        self.panel = OverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: 384, height: 156),
            keyable: true,
            level: config.result.alwaysOnTop ? .floating : .normal
        )
        self.card = CardView(palette: palette, radius: 10)
        self.titleLabel = makeTextLabel(title, size: 13, color: palette.text, weight: .semibold)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.minimumLineHeight = 19
        paragraph.maximumLineHeight = 19
        let messageText = NSAttributedString(string: message, attributes: [
            .font: Theme.font(13),
            .foregroundColor: palette.text,
            .paragraphStyle: paragraph,
        ])
        self.messageLabel = NSTextField(wrappingLabelWithString: message)
        self.messageLabel.attributedStringValue = messageText
        self.messageLabel.backgroundColor = .clear
        self.messageLabel.isBordered = false
        self.messageLabel.isEditable = false
        self.messageLabel.isSelectable = true
        self.messageLabel.drawsBackground = false
        self.messageLabel.maximumNumberOfLines = 3

        let okContent = makeIconLabelContent(icon: nil, label: config.strings.ok, iconSize: 12, textSize: 12, color: palette.accent, spacing: 0)
        self.okButton = HoverButton(
            content: okContent.view,
            contentSize: okContent.size,
            padding: NSSize(width: 12, height: 4),
            radius: 6,
            hoverColor: palette.hover,
            tooltip: config.strings.closeEsc
        )
        super.init()

        panel.delegate = self
        panel.alphaValue = CGFloat(config.result.opacity)
        titleLabel.frame = NSRect(x: 16, y: cardHeight - 34, width: cardWidth - 32, height: 18)
        messageLabel.frame = NSRect(x: 16, y: 46, width: cardWidth - 32, height: 42)
        let okSize = okButton.intrinsicContentSize
        okButton.frame = NSRect(x: cardWidth - 14 - okSize.width, y: 10, width: okSize.width, height: okSize.height)
        okButton.onClick = { [weak self] in self?.requestClose() }
        card.addSubview(titleLabel)
        card.addSubview(messageLabel)
        card.addSubview(okButton)
        card.frame = NSRect(x: 12, y: 12, width: cardWidth, height: cardHeight)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 384, height: 156))
        container.addSubview(card)
        panel.contentView = container
    }

    deinit {
        removeKeyMonitor()
    }

    func show(near point: CGPoint) {
        installKeyMonitor()
        let screen = ScreenGeometry.screen(containing: point)
        let work = screen.visibleFrame
        let size = panel.frame.size
        var x = point.x - size.width / 2
        var y = point.y - size.height - 18
        if y < work.minY + 8 { y = point.y + 18 }
        x = min(max(x, work.minX + 8), max(work.minX + 8, work.maxX - size.width - 8))
        y = min(max(y, work.minY + 8), max(work.minY + 8, work.maxY - size.height - 8))
        panel.setFrameOrigin(NSPoint(x: x, y: y))
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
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
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.panel.isVisible, event.window === self.panel else { return event }
            if event.keyCode == 53 || event.keyCode == 36 {
                self.requestClose()
                return nil
            }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // no-op
    }
}
