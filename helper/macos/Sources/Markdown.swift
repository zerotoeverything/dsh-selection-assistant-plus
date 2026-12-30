import Cocoa

/// Lightweight Markdown subset used by the result window:
/// **bold**, inline code, fenced code blocks, "- " lists and LaTeX math
/// (`$...$`, `$$...$$`, `\(...\)`, `\[...\]`).
enum MarkdownRenderer {
    private static let codeFence = String(repeating: "\u{60}", count: 3)
    private static let tick = Character("\u{60}")

    static func render(_ text: String, palette: Palette) -> NSAttributedString {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        let output = NSMutableAttributedString()
        var inCode = false
        var codeLines: [String] = []
        var inDisplayMath = false
        var displayLines: [String] = []

        for line in lines {
            if inCode {
                if isFence(line) {
                    appendBlock(output, codeBlock(codeLines, palette: palette))
                    codeLines.removeAll()
                    inCode = false
                } else {
                    codeLines.append(line)
                }
                continue
            }

            if inDisplayMath {
                if let (range, _) = firstRange(in: line, of: "$$", or: "\\]") {
                    displayLines.append(String(line[..<range.lowerBound]))
                    appendBlock(output, displayMath(displayLines.joined(separator: "\n"), palette: palette))
                    let tail = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if !tail.isEmpty {
                        appendBlock(output, paragraph(tail, palette: palette))
                    }
                    displayLines.removeAll()
                    inDisplayMath = false
                } else {
                    displayLines.append(line)
                }
                continue
            }

            if isFence(line) {
                inCode = true
                continue
            }

            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("$$") || trimmed.hasPrefix("\\[") {
                let markerLength = trimmed.hasPrefix("$$") ? 2 : 2
                let rest = String(trimmed.dropFirst(markerLength))
                if let (range, _) = firstRange(in: rest, of: "$$", or: "\\]") {
                    let formula = String(rest[..<range.lowerBound])
                    appendBlock(output, displayMath(formula, palette: palette))
                    let tail = String(rest[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if !tail.isEmpty {
                        appendBlock(output, paragraph(tail, palette: palette))
                    }
                } else {
                    inDisplayMath = true
                    displayLines = []
                    let first = rest.trimmingCharacters(in: .whitespaces)
                    if !first.isEmpty { displayLines.append(first) }
                }
                continue
            }

            if let item = listItem(line) {
                appendBlock(output, listParagraph(item, palette: palette))
                continue
            }
            if trimmed.isEmpty {
                continue
            }
            appendBlock(output, paragraph(line, palette: palette))
        }
        if inCode && !codeLines.isEmpty {
            appendBlock(output, codeBlock(codeLines, palette: palette))
        }
        if inDisplayMath && !displayLines.isEmpty {
            appendBlock(output, displayMath(displayLines.joined(separator: "\n"), palette: palette))
        }
        return output
    }

    static func error(_ message: String, palette: Palette) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 21
        style.paragraphSpacing = 8
        let attrs: [NSAttributedString.Key: Any] = [
            .font: Theme.font(13),
            .foregroundColor: palette.error,
            .paragraphStyle: style,
        ]
        return NSAttributedString(string: message, attributes: attrs)
    }

    private static func isFence(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix(codeFence)
    }

    private static func listItem(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        for marker in ["- ", "* "] {
            if trimmed.hasPrefix(marker) {
                return String(trimmed.dropFirst(marker.count))
            }
        }
        return nil
    }

    private static func firstRange(in line: String, of a: String, or b: String) -> (Range<String.Index>, Int)? {
        let ra = line.range(of: a)
        let rb = line.range(of: b)
        switch (ra, rb) {
        case let (x?, y?):
            return x.lowerBound <= y.lowerBound ? (x, a.count) : (y, b.count)
        case let (x?, nil):
            return (x, a.count)
        case let (nil, y?):
            return (y, b.count)
        default:
            return nil
        }
    }

    private static func appendBlock(_ output: NSMutableAttributedString, _ block: NSAttributedString) {
        if output.length > 0 {
            let newlineStyle = NSMutableParagraphStyle()
            newlineStyle.minimumLineHeight = 1
            newlineStyle.maximumLineHeight = 1
            output.append(NSAttributedString(string: "\n", attributes: [.font: Theme.font(1), .paragraphStyle: newlineStyle]))
        }
        output.append(block)
    }

    private static func paragraph(_ text: String, palette: Palette) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 21
        style.paragraphSpacing = 8
        style.lineBreakMode = .byWordWrapping
        let result = NSMutableAttributedString()
        appendInline(result, text, palette: palette)
        if result.length > 0 {
            result.addAttributes([.paragraphStyle: style], range: NSRange(location: 0, length: result.length))
        }
        return result
    }

    private static func listParagraph(_ text: String, palette: Palette) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 21
        style.paragraphSpacing = 2
        style.headIndent = 18
        style.firstLineHeadIndent = 0
        style.lineBreakMode = .byWordWrapping
        let result = NSMutableAttributedString()
        let bulletAttrs: [NSAttributedString.Key: Any] = [
            .font: Theme.font(13),
            .foregroundColor: palette.text,
        ]
        result.append(NSAttributedString(string: "•  ", attributes: bulletAttrs))
        appendInline(result, text, palette: palette)
        result.addAttributes([.paragraphStyle: style], range: NSRange(location: 0, length: result.length))
        return result
    }

    private static func displayMath(_ latex: String, palette: Palette) -> NSAttributedString {
        let trimmed = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return NSAttributedString(string: "", attributes: [.font: Theme.font(13), .foregroundColor: palette.text])
        }
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.minimumLineHeight = 21
        style.paragraphSpacing = 2
        style.lineBreakMode = .byWordWrapping
        let result = NSMutableAttributedString(attributedString: MathRenderer.attributed(trimmed, fontSize: 14, palette: palette, display: true))
        if result.length > 0 {
            result.addAttributes([.paragraphStyle: style], range: NSRange(location: 0, length: result.length))
        }
        return result
    }

    private static func codeBlock(_ lines: [String], palette: Palette) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 18
        style.maximumLineHeight = 18
        style.paragraphSpacing = 8
        style.headIndent = 8
        style.firstLineHeadIndent = 8
        style.tailIndent = -8
        style.lineBreakMode = .byWordWrapping
        let code = lines.joined(separator: "\n")
        let attrs: [NSAttributedString.Key: Any] = [
            .font: Theme.monoFont(12),
            .foregroundColor: palette.text,
            .backgroundColor: palette.codeBg,
            .paragraphStyle: style,
        ]
        return NSAttributedString(string: code, attributes: attrs)
    }

    private static func appendInline(_ target: NSMutableAttributedString, _ text: String, palette: Palette, bold: Bool = false) {
        let characters = Array(text)
        var index = 0
        var plainStart = 0

        while index < characters.count {
            let character = characters[index]

            // Escaped characters (\$, \\) stay literal and are not math delimiters.
            if character == "\\", index + 1 < characters.count,
               characters[index + 1] == "$" || characters[index + 1] == "\\" {
                appendPlain(target, characters, plainStart, index, palette: palette, bold: bold)
                target.append(NSAttributedString(string: String(characters[index + 1]), attributes: [
                    .font: bold ? Theme.font(13, weight: .semibold) : Theme.font(13),
                    .foregroundColor: palette.text,
                ]))
                index += 2
                plainStart = index
                continue
            }

            // Inline code wins over math so `$x$` inside backticks stays literal.
            if character == tick {
                var closing = index + 1
                var found = -1
                while closing < characters.count {
                    if characters[closing] == tick {
                        found = closing
                        break
                    }
                    closing += 1
                }
                if found > index + 1 {
                    appendPlain(target, characters, plainStart, index, palette: palette, bold: bold)
                    let codeText = String(characters[(index + 1)..<found])
                    target.append(NSAttributedString(string: codeText, attributes: [
                        .font: Theme.monoFont(12),
                        .foregroundColor: palette.accent,
                        .backgroundColor: palette.codeBg,
                    ]))
                    index = found + 1
                    plainStart = index
                    continue
                }
            }

            // LaTeX inline math written as \( ... \).
            if character == "\\", index + 1 < characters.count, characters[index + 1] == "(" {
                var closing = index + 2
                var found = -1
                while closing + 1 < characters.count {
                    if characters[closing] == "\\", characters[closing + 1] == ")" {
                        found = closing
                        break
                    }
                    closing += 1
                }
                if found > index + 2 {
                    appendPlain(target, characters, plainStart, index, palette: palette, bold: bold)
                    let formula = String(characters[(index + 2)..<found]).trimmingCharacters(in: .whitespacesAndNewlines)
                    target.append(MathRenderer.attributed(formula, fontSize: 13, palette: palette, bold: bold))
                    index = found + 2
                    plainStart = index
                    continue
                }
            }

            // Math delimiters: $$ ... $$ (display) and $ ... $ (inline).
            if character == "$" {
                var match: (start: Int, end: Int, next: Int)?
                if index + 1 < characters.count, characters[index + 1] == "$" {
                    var closing = index + 2
                    while closing + 1 < characters.count {
                        if characters[closing] == "$", characters[closing + 1] == "$" {
                            match = (index + 2, closing, closing + 2)
                            break
                        }
                        closing += 1
                    }
                } else if index + 1 < characters.count, !characters[index + 1].isWhitespace {
                    var closing = index + 1
                    while closing < characters.count {
                        if characters[closing] == "$", characters[closing - 1] != "\\" {
                            let precededBySpace = characters[closing - 1].isWhitespace
                            let followedByDigit = closing + 1 < characters.count && characters[closing + 1].isNumber
                            if closing > index + 1, !precededBySpace, !followedByDigit {
                                match = (index + 1, closing, closing + 1)
                                break
                            }
                        }
                        closing += 1
                    }
                }
                if let match, match.end > match.start {
                    appendPlain(target, characters, plainStart, index, palette: palette, bold: bold)
                    let formula = String(characters[match.start..<match.end]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let isDisplay = match.next - match.end == 2
                    target.append(MathRenderer.attributed(formula, fontSize: isDisplay ? 14 : 13, palette: palette, display: isDisplay, bold: bold))
                    index = match.next
                    plainStart = index
                    continue
                }
            }

            if character == "*", index + 1 < characters.count, characters[index + 1] == "*" {
                var closing = index + 2
                var found = -1
                while closing + 1 < characters.count {
                    if characters[closing] == "*", characters[closing + 1] == "*" {
                        found = closing
                        break
                    }
                    closing += 1
                }
                if found > index + 2 {
                    appendPlain(target, characters, plainStart, index, palette: palette, bold: bold)
                    let boldText = String(characters[(index + 2)..<found])
                    appendInline(target, boldText, palette: palette, bold: true)
                    index = found + 2
                    plainStart = index
                    continue
                }
            }
            index += 1
        }
        appendPlain(target, characters, plainStart, characters.count, palette: palette, bold: bold)
    }

    private static func appendPlain(_ target: NSMutableAttributedString, _ characters: [Character], _ start: Int, _ end: Int, palette: Palette, bold: Bool = false) {
        guard start < end else { return }
        let text = String(characters[start..<end])
        target.append(NSAttributedString(string: text, attributes: [
            .font: bold ? Theme.font(13, weight: .semibold) : Theme.font(13),
            .foregroundColor: palette.text,
        ]))
    }
}
