import Cocoa
import ApplicationServices

// MARK: - Colors

extension NSColor {
    /// Accepts #RGB, #RRGGBB, #AARRGGBB (alpha first, like the Windows helper's palette).
    convenience init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 {
            var expanded = ""
            for ch in s { expanded.append(ch); expanded.append(ch) }
            s = expanded
        }
        var value: UInt64 = 0
        Scanner(string: s).scanHexInt64(&value)
        let r, g, b, a: CGFloat
        if s.count == 8 {
            a = CGFloat((value >> 24) & 0xFF) / 255.0
            r = CGFloat((value >> 16) & 0xFF) / 255.0
            g = CGFloat((value >> 8) & 0xFF) / 255.0
            b = CGFloat(value & 0xFF) / 255.0
        } else {
            a = 1.0
            r = CGFloat((value >> 16) & 0xFF) / 255.0
            g = CGFloat((value >> 8) & 0xFF) / 255.0
            b = CGFloat(value & 0xFF) / 255.0
        }
        self.init(srgbRed: r, green: g, blue: b, alpha: a)
    }
}

struct Palette {
    let bg: NSColor
    let border: NSColor
    let text: NSColor
    let muted: NSColor
    let hover: NSColor
    let accent: NSColor
    let codeBg: NSColor
    let error: NSColor

    static let light = Palette(
        bg: NSColor(hex: "#FFFFFF"),
        border: NSColor(hex: "#E6E6EC"),
        text: NSColor(hex: "#1F2329"),
        muted: NSColor(hex: "#6B7280"),
        hover: NSColor(hex: "#F2F3F5"),
        accent: NSColor(hex: "#4D6BFE"),
        codeBg: NSColor(hex: "#F5F6F8"),
        error: NSColor(hex: "#D9363E")
    )

    static let dark = Palette(
        bg: NSColor(hex: "#2B2D31"),
        border: NSColor(hex: "#3F4147"),
        text: NSColor(hex: "#E8E8EA"),
        muted: NSColor(hex: "#9CA3AF"),
        hover: NSColor(hex: "#37393F"),
        accent: NSColor(hex: "#4D6BFE"),
        codeBg: NSColor(hex: "#1F2023"),
        error: NSColor(hex: "#F87171")
    )
}

enum Theme {
    static var isDark: Bool {
        let appearance = NSApp.effectiveAppearance
        return appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    static var current: Palette {
        isDark ? .dark : .light
    }

    static func font(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: weight)
    }

    static func monoFont(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: weight)
    }
}

// MARK: - Screen geometry

enum ScreenGeometry {
    /// Main display height in points. CGEvent locations use a top-left origin on the
    /// main display, AppKit uses a bottom-left origin.
    static var mainDisplayHeight: CGFloat {
        if let screen = NSScreen.screens.first { return screen.frame.height }
        return CGDisplayBounds(CGMainDisplayID()).height
    }

    static func appKitPoint(fromCG point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: mainDisplayHeight - point.y)
    }

    static func screen(containing point: CGPoint) -> NSScreen {
        for screen in NSScreen.screens {
            if screen.frame.contains(point) { return screen }
        }
        return NSScreen.main ?? NSScreen.screens.first ?? NSScreen.screens[0]
    }

    static func workArea(containing point: CGPoint) -> NSRect {
        screen(containing: point).visibleFrame
    }

    static func clamp(rect: NSRect, into work: NSRect, margin: CGFloat = 8) -> NSRect {
        var r = rect
        if r.maxX > work.maxX - margin { r.origin.x = work.maxX - margin - r.width }
        if r.minX < work.minX + margin { r.origin.x = work.minX + margin }
        if r.maxY > work.maxY - margin { r.origin.y = work.maxY - margin - r.height }
        if r.minY < work.minY + margin { r.origin.y = work.minY + margin }
        return r
    }

    static var cursorAppKit: CGPoint {
        NSEvent.mouseLocation
    }
}

// MARK: - Localized strings

struct AppStrings {
    let locale: String

    static func forLocale(_ locale: String) -> AppStrings {
        AppStrings(locale: locale == "en" ? "en" : "zh")
    }

    private var en: Bool { locale == "en" }

    var dragToolbar: String { en ? "Drag toolbar" : "拖动工具栏" }
    var moreActions: String { en ? "More actions" : "更多动作" }
    var close: String { en ? "Close" : "关闭" }
    var closeEsc: String { en ? "Close (Esc)" : "关闭 (Esc)" }
    var ok: String { en ? "OK" : "好" }
    var noSelectionTitle: String { en ? "Notice" : "提示" }
    var noSelectionDetected: String { en ? "No selected text detected. Please try again." : "未检测到选取内容，请重试" }
    var copy: String { en ? "Copy" : "复制" }
    var copyShortcut: String { en ? "Copy (C)" : "复制 (C)" }
    var regenerate: String { en ? "Regenerate" : "重新生成" }
    var regenerateShortcut: String { en ? "Regenerate (R)" : "重新生成 (R)" }
    var copied: String { en ? "Copied" : "已复制" }
    var copyFailed: String { en ? "Copy failed" : "复制失败" }
    var generating: String { en ? "Generating" : "正在生成" }
    var generatingStatus: String { en ? "Generating…" : "生成中…" }
    var followUp: String { en ? "Follow up" : "追问" }
    var followUpShortcut: String { en ? "Follow up (Q)" : "追问 (Q)" }
    var followUpTitle: String { en ? "Follow up" : "追问" }
    var followUpPlaceholder: String { en ? "Ask a follow-up or enter a new prompt…" : "输入追问或新的提示词…" }
    var followUpHint: String { en ? "Enter to send · Shift+Enter for a new line" : "Enter 发送 · Shift+Enter 换行" }
    var followUpSend: String { en ? "Send" : "发送" }
    var followUpYou: String { en ? "You" : "你" }
    var followUpAssistant: String { en ? "Assistant" : "助手" }
    var followUpGenerating: String { en ? "Answering…" : "正在回答…" }
    var followUpCompressing: String { en ? "Compressing earlier context…" : "正在压缩较早上下文…" }
    var screenshotQuestion: String { en ? "Ask screenshot" : "截图提问" }
    var screenshotQuestionTitle: String { en ? "Screenshot Q&A" : "截图提问" }
    var screenshotPlaceholder: String { en ? "Ask about the latest screenshot…" : "输入针对最近截图的问题或提示词…" }
    var screenshotHint: String { en ? "Sending reads the latest system screenshot" : "发送后将读取最近一张系统截图" }
    var screenshotReading: String { en ? "Reading latest screenshot…" : "正在读取最近截图…" }
    var screenshotNotFound: String {
        en
            ? "No recent screenshot found. Take a system screenshot to the clipboard or a file first."
            : "没有找到最近截图，请先用系统截图（保存到剪贴板或文件）后再试。"
    }
    var screenshotUnreadable: String {
        en ? "Could not read the latest screenshot." : "无法读取最近一张截图。"
    }
    var screenshotTooLarge: String {
        en ? "The latest screenshot is too large to send." : "最近一张截图过大，无法发送。"
    }
    var imageOnlyPrompt: String { en ? "Describe and analyze this image." : "请描述并分析这张图片。" }
    var imagePasteLimit: String {
        en ? "Up to 4 images and 10 MB total per message." : "单条消息最多 4 张图片，总大小不超过 10 MB。"
    }
    func imageAttached(count: Int) -> String {
        en ? "\(count) image(s) attached" : "已添加 \(count) 张图片"
    }
    var removeImage: String { en ? "Remove image" : "移除图片" }
    var pastedImageSource: String { en ? "Pasted image" : "粘贴图片" }
    func pastedImageCaption(width: Int, height: Int) -> String {
        en ? "Pasted image · \(width)×\(height)" : "粘贴图片 · \(width)×\(height)"
    }
    var askPlaceholder: String { en ? "Ask a question or enter a prompt…" : "输入问题或提示词…" }
    var askHint: String { en ? "Enter to send · Shift+Enter for a new line" : "Enter 发送 · Shift+Enter 换行" }
    func screenshotCaption(width: Int, height: Int, source: String) -> String {
        en ? "Latest screenshot · \(width)×\(height) · \(source)" : "最近截图 · \(width)×\(height) · \(source)"
    }
    var followUpDone: String { en ? "Done" : "完成" }
    var followUpErrorStatus: String { en ? "Error" : "出错" }
    var followUpContext: String { en ? "Based on the selected text" : "基于选中的文字" }
    var followUpThinking: String { en ? "Thinking…" : "正在回答…" }
    func followUpContextWithAnswer(_ label: String) -> String {
        en ? "Based on the selected text and the “\(label)” answer" : "基于选中的文字与“\(label)”的回答"
    }
    var connectingHost: String { en ? "Connecting to host…" : "连接宿主…" }
    var done: String { en ? "Done" : "完成" }
    var errorStatus: String { en ? "Error" : "出错" }
    var pinOnTop: String { en ? "Pin on top" : "钉在最前" }
    var unpin: String { en ? "Unpin" : "取消钉住" }
    var previewTranslate: String { en ? "Translate (preview)" : "翻译（预览）" }
    var accessibilityRequired: String {
        en
            ? "Accessibility permission is required. Open System Settings → Privacy & Security → Accessibility and allow SelectionAssistant (it may appear as 划词助手)."
            : "需要辅助功能权限：请在“系统设置 → 隐私与安全性 → 辅助功能”中允许 SelectionAssistant（可能显示为“划词助手”）。"
    }
    var permission273Required: String {
        en
            ? "macOS 27.3: open System Settings → Privacy & Security → System & App Protection Override, add SelectionAssistant, choose Choose Apps, and select the apps you translate in. Then allow it under Input Monitoring."
            : "macOS 27.3：请在“系统设置 → 隐私与安全性 → 系统与 App 保护覆盖”中添加 SelectionAssistant，选“选取 App”并只勾选需要划词的应用；再到“输入监控”中允许它。"
    }
    var inputMonitoringRequired: String {
        en
            ? "Input Monitoring is required for the global Control trigger: allow SelectionAssistant in System Settings → Privacy & Security → Input Monitoring, then restart the helper."
            : "还需要输入监控权限：请在“系统设置 → 隐私与安全性 → 输入监控”中允许 SelectionAssistant，然后重启助手。"
    }
}

// MARK: - Action icons (SF Symbols with ASCII fallback)

enum ActionIcons {
    static func symbolName(for icon: String) -> String {
        switch icon {
        case "translate": return "character.bubble"
        case "explain": return "lightbulb"
        case "summarize": return "text.alignleft"
        case "search": return "magnifyingglass"
        case "copy": return "doc.on.doc"
        case "optimize": return "wand.and.stars"
        case "sparkle": return "sparkles"
        case "followup": return "text.bubble"
        case "screenshot": return "camera.viewfinder"
        case "ask": return "text.bubble"
        default: return icon
        }
    }

    static func fallbackGlyph(for icon: String) -> String {
        switch icon {
        case "translate": return "文"
        case "explain": return "?"
        case "summarize": return "≡"
        case "search": return "⌕"
        case "copy": return "⧉"
        case "optimize": return "✦"
        case "sparkle": return "✦"
        case "followup": return "问"
        case "screenshot": return "◉"
        case "ask": return "问"
        case "ellipsis": return "…"
        case "xmark": return "✕"
        case "pin", "pin.fill": return "⚲"
        case "arrow.clockwise": return "↻"
        case "doc.on.doc": return "⧉"
        default: return "✦"
        }
    }

    static func image(named name: String, size: CGFloat) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        let configured = image.withSymbolConfiguration(config) ?? image
        configured.isTemplate = true
        return configured
    }
}
