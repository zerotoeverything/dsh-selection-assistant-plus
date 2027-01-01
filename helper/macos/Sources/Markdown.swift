import Cocoa

/// Lightweight Markdown subset used by the result window:
/// headings (# to ######), **bold**, inline code, fenced code blocks,
/// unordered/ordered/nested lists, GitHub-style pipe tables and LaTeX math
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
        var index = 0

        while index < lines.count {
            let line = lines[index]
            if inCode {
                index += 1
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
                index += 1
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
                index += 1
                inCode = true
                continue
            }

            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("$$") || trimmed.hasPrefix("\\[") {
                index += 1
                let rest = String(trimmed.dropFirst(2))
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

            if let headingInfo = heading(line) {
                index += 1
                appendBlock(output, headingParagraph(headingInfo.text, level: headingInfo.level, palette: palette))
                continue
            }

            if let table = parseTable(lines, headerIndex: index) {
                appendBlock(output, tableBlock(table, palette: palette))
                index = table.nextIndex
                continue
            }

            if isHorizontalRule(trimmed) {
                index += 1
                appendBlock(output, horizontalRule(palette: palette))
                continue
            }

            if let item = listItem(line) {
                index += 1
                appendBlock(output, listParagraph(item, palette: palette))
                continue
            }

            index += 1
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

    // MARK: - Headings

    private static func heading(_ line: String) -> (level: Int, text: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        var hashes = 0
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex, trimmed[idx] == "#", hashes < 7 {
            hashes += 1
            idx = trimmed.index(after: idx)
        }
        guard hashes >= 1, hashes <= 6 else { return nil }
        guard idx == trimmed.endIndex || trimmed[idx] == " " || trimmed[idx] == "\t" else { return nil }
        var text = String(trimmed[idx...]).trimmingCharacters(in: .whitespaces)
        // Drop optional closing hashes ("## Title ##").
        while text.hasSuffix("#") {
            let without = text.dropLast()
            if without.isEmpty || without.last == " " || without.last == "\t" {
                text = String(without).trimmingCharacters(in: .whitespaces)
            } else {
                break
            }
        }
        return (hashes, text)
    }

    private static func headingParagraph(_ text: String, level: Int, palette: Palette) -> NSAttributedString {
        let sizes: [CGFloat] = [20, 17, 15, 14, 13, 12.5]
        let spacingBefore: [CGFloat] = [6, 14, 10, 8, 6, 4]
        let spacingAfter: [CGFloat] = [8, 6, 4, 3, 2, 2]
        let position = max(0, min(5, level - 1))
        let size = sizes[position]
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = size + 7
        style.paragraphSpacingBefore = spacingBefore[position]
        style.paragraphSpacing = spacingAfter[position]
        style.lineBreakMode = .byWordWrapping
        let result = NSMutableAttributedString()
        appendInline(result, text, palette: palette, bold: true, fontSize: size)
        if result.length > 0 {
            result.addAttributes([.paragraphStyle: style], range: NSRange(location: 0, length: result.length))
        }
        return result
    }

    // MARK: - Tables

    private struct ParsedTable {
        let header: [String]
        let alignments: [NSTextAlignment]
        let rows: [[String]]
        let nextIndex: Int
    }

    private static func parseTable(_ lines: [String], headerIndex: Int) -> ParsedTable? {
        guard headerIndex + 1 < lines.count else { return nil }
        let headerLine = lines[headerIndex]
        guard headerLine.contains("|") else { return nil }
        let header = splitTableRow(headerLine)
        guard !header.isEmpty, header.count <= 10 else { return nil }
        let delimiter = splitTableRow(lines[headerIndex + 1])
        guard delimiter.count == header.count, let alignments = parseTableDelimiter(delimiter) else { return nil }
        var rows: [[String]] = []
        var index = headerIndex + 2
        while index < lines.count {
            let raw = lines[index]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || isFence(raw) || heading(raw) != nil { break }
            // A new block (math, quote/list) ends the table even if it contains a pipe.
            if trimmed.hasPrefix("$$") || trimmed.hasPrefix("\\[") || trimmed.hasPrefix(">") { break }
            guard raw.contains("|") else { break }
            let cells = splitTableRow(raw)
            guard !cells.isEmpty else { break }
            var row = cells
            if row.count < header.count {
                row += Array(repeating: "", count: header.count - row.count)
            } else if row.count > header.count {
                row = Array(row.prefix(header.count))
            }
            rows.append(row)
            index += 1
        }
        return ParsedTable(header: header, alignments: alignments, rows: rows, nextIndex: index)
    }

    /// Split one pipe-table row, keeping `\|`, `|` inside inline code and
    /// `|` inside `$...$` math as cell content.
    private static func splitTableRow(_ line: String) -> [String] {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        var cells: [String] = []
        var current = ""
        var inCode = false
        var inMath = false
        let characters = Array(trimmed)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\\", index + 1 < characters.count, characters[index + 1] == "|" {
                current.append("|")
                index += 2
                continue
            }
            if character == tick, !inMath { inCode.toggle() }
            if character == "$", !inCode { inMath.toggle() }
            if character == "|", !inCode, !inMath {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                index += 1
                continue
            }
            current.append(character)
            index += 1
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        if trimmed.hasPrefix("|"), !cells.isEmpty { cells.removeFirst() }
        if trimmed.hasSuffix("|"), !cells.isEmpty { cells.removeLast() }
        return cells
    }

    private static func parseTableDelimiter(_ cells: [String]) -> [NSTextAlignment]? {
        var alignments: [NSTextAlignment] = []
        for cell in cells {
            let trimmed = cell.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            var core = trimmed
            var leading = false
            var trailing = false
            if core.hasPrefix(":") { leading = true; core.removeFirst() }
            if core.hasSuffix(":") { trailing = true; core.removeLast() }
            guard !core.isEmpty, core.allSatisfy({ $0 == "-" }) else { return nil }
            if leading && trailing { alignments.append(.center) }
            else if trailing { alignments.append(.right) }
            else { alignments.append(.left) }
        }
        return alignments
    }

    /// Rough display width in half-width character units (CJK counts as two).
    private static func displayUnits(_ text: String) -> CGFloat {
        var total: CGFloat = 0
        for scalar in text.unicodeScalars {
            let value = scalar.value
            let wide = value >= 0x1100 && (
                value <= 0x115F ||
                (value >= 0x2E80 && value <= 0xA4CF) ||
                (value >= 0xAC00 && value <= 0xD7A3) ||
                (value >= 0xF900 && value <= 0xFAFF) ||
                (value >= 0xFE30 && value <= 0xFE4F) ||
                (value >= 0xFF00 && value <= 0xFF60) ||
                (value >= 0xFFE0 && value <= 0xFFE6) ||
                (value >= 0x20000 && value <= 0x3FFFD)
            )
            total += wide ? 2 : 1
        }
        return total
    }

    /// Percentage widths: proportional to each column's peak content width,
    /// with a minimum share so short header columns stay readable.
    private static func columnPercentages(header: [String], rows: [[String]]) -> [CGFloat] {
        let count = header.count
        guard count > 0 else { return [] }
        var weights: [CGFloat] = []
        for column in 0..<count {
            var peak = displayUnits(header[column])
            for row in rows {
                peak = max(peak, displayUnits(row[column]))
            }
            weights.append(max(4, min(peak, 56)))
        }
        let minimum: CGFloat = count >= 8 ? 8 : 10
        var locked = [Bool](repeating: false, count: count)
        var result = [CGFloat](repeating: 0, count: count)
        var remainingPercent: CGFloat = 100
        while true {
            var unlocked: [Int] = []
            var weightSum: CGFloat = 0
            for column in 0..<count where !locked[column] {
                unlocked.append(column)
                weightSum += weights[column]
            }
            if unlocked.isEmpty { break }
            var newlyLocked = false
            for column in unlocked {
                let share = remainingPercent * weights[column] / weightSum
                if share < minimum {
                    result[column] = minimum
                    locked[column] = true
                    remainingPercent -= minimum
                    newlyLocked = true
                }
            }
            if !newlyLocked {
                for column in unlocked {
                    result[column] = remainingPercent * weights[column] / weightSum
                }
                break
            }
        }
        return result
    }

    private static func tableBlock(_ table: ParsedTable, palette: Palette) -> NSAttributedString {
        let columnCount = table.header.count
        let nsTable = NSTextTable()
        nsTable.numberOfColumns = columnCount
        nsTable.layoutAlgorithm = .fixed
        nsTable.collapsesBorders = true
        nsTable.hidesEmptyCells = false
        nsTable.setValue(100, type: .percentageValueType, for: .width)
        let widths = columnPercentages(header: table.header, rows: table.rows)
        let output = NSMutableAttributedString()
        let allRows = [table.header] + table.rows
        for (rowIndex, row) in allRows.enumerated() {
            let isHeader = rowIndex == 0
            for column in 0..<columnCount {
                let block = NSTextTableBlock(
                    table: nsTable,
                    startingRow: rowIndex,
                    rowSpan: 1,
                    startingColumn: column,
                    columnSpan: 1
                )
                block.setContentWidth(widths[column], type: .percentageValueType)
                block.setWidth(1, type: .absoluteValueType, for: .border)
                block.setWidth(6, type: .absoluteValueType, for: .padding)
                block.setBorderColor(palette.border)
                block.backgroundColor = isHeader ? palette.hover : palette.bg
                block.verticalAlignment = .top
                let style = NSMutableParagraphStyle()
                style.textBlocks = [block]
                style.alignment = table.alignments[column]
                style.minimumLineHeight = 20
                style.paragraphSpacing = 0
                style.paragraphSpacingBefore = 0
                style.lineBreakMode = .byWordWrapping
                let cellText = row[column]
                let cell = NSMutableAttributedString()
                if cellText.isEmpty {
                    cell.append(NSAttributedString(string: " ", attributes: [
                        .font: Theme.font(13),
                        .foregroundColor: palette.text,
                    ]))
                } else {
                    appendInline(cell, cellText, palette: palette, bold: isHeader, fontSize: 13)
                }
                cell.addAttributes([.paragraphStyle: style], range: NSRange(location: 0, length: cell.length))
                output.append(cell)
                output.append(NSAttributedString(string: "\n", attributes: [
                    .paragraphStyle: style,
                    .font: Theme.font(13),
                ]))
            }
        }
        return output
    }

    // MARK: - Lists

    private struct ListItem {
        let level: Int
        let marker: String
        let text: String
    }

    private static func listItem(_ line: String) -> ListItem? {
        var indent = 0
        var cursor = line.startIndex
        while cursor < line.endIndex, line[cursor] == " " || line[cursor] == "\t" {
            indent += line[cursor] == "\t" ? 4 : 1
            cursor = line.index(after: cursor)
        }
        let content = String(line[cursor...])
        let level = indent <= 1 ? 0 : (indent <= 4 ? 1 : (indent <= 8 ? 2 : 3))
        for marker in ["- ", "* ", "+ "] {
            if content.hasPrefix(marker) {
                var body = String(content.dropFirst(marker.count))
                var symbol = "•"
                for (prefix, checkbox) in [("[ ] ", "☐"), ("[x] ", "☑"), ("[X] ", "☑")] {
                    if body.hasPrefix(prefix) {
                        symbol = checkbox
                        body = String(body.dropFirst(prefix.count))
                        break
                    }
                }
                return ListItem(level: level, marker: symbol, text: body)
            }
        }
        // Ordered list: "1. " or "1) ".
        var digits = ""
        var scan = content.startIndex
        while scan < content.endIndex, content[scan].isNumber, digits.count < 4 {
            digits.append(content[scan])
            scan = content.index(after: scan)
        }
        if !digits.isEmpty, scan < content.endIndex, content[scan] == "." || content[scan] == ")" {
            let after = content.index(after: scan)
            if after < content.endIndex, content[after] == " " || content[after] == "\t" {
                let body = String(content[after...]).trimmingCharacters(in: .whitespaces)
                return ListItem(level: level, marker: digits + ".", text: body)
            }
        }
        return nil
    }

    private static func listParagraph(_ item: ListItem, palette: Palette) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        let indent = CGFloat(item.level) * 18
        style.minimumLineHeight = 21
        style.paragraphSpacing = 2
        style.firstLineHeadIndent = indent
        style.headIndent = indent + 24
        style.tabStops = [NSTextTab(textAlignment: .left, location: indent + 24)]
        style.lineBreakMode = .byWordWrapping
        let result = NSMutableAttributedString()
        result.append(NSAttributedString(string: item.marker + "\t", attributes: [
            .font: Theme.font(13),
            .foregroundColor: palette.muted,
        ]))
        appendInline(result, item.text, palette: palette)
        if result.length > 0 {
            result.addAttributes([.paragraphStyle: style], range: NSRange(location: 0, length: result.length))
        }
        return result
    }

    // MARK: - Horizontal rule

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let compact = trimmed.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\t", with: "")
        guard compact.count >= 3 else { return false }
        return compact.allSatisfy({ $0 == "-" }) || compact.allSatisfy({ $0 == "*" }) || compact.allSatisfy({ $0 == "_" })
    }

    private static func horizontalRule(palette: Palette) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 14
        style.maximumLineHeight = 14
        style.paragraphSpacing = 4
        style.lineBreakMode = .byClipping
        return NSAttributedString(string: String(repeating: "─", count: 36), attributes: [
            .font: Theme.font(11),
            .foregroundColor: palette.border,
            .paragraphStyle: style,
        ])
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

    private static func appendInline(
        _ target: NSMutableAttributedString,
        _ text: String,
        palette: Palette,
        bold: Bool = false,
        fontSize: CGFloat = 13
    ) {
        let characters = Array(text)
        var index = 0
        var plainStart = 0

        while index < characters.count {
            let character = characters[index]

            // Escaped characters (\$, \\) stay literal and are not math delimiters.
            if character == "\\", index + 1 < characters.count,
               characters[index + 1] == "$" || characters[index + 1] == "\\" {
                appendPlain(target, characters, plainStart, index, palette: palette, bold: bold, fontSize: fontSize)
                target.append(NSAttributedString(string: String(characters[index + 1]), attributes: [
                    .font: bold ? Theme.font(fontSize, weight: .semibold) : Theme.font(fontSize),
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
                    appendPlain(target, characters, plainStart, index, palette: palette, bold: bold, fontSize: fontSize)
                    let codeText = String(characters[(index + 1)..<found])
                    target.append(NSAttributedString(string: codeText, attributes: [
                        .font: Theme.monoFont(max(10, fontSize - 1)),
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
                    appendPlain(target, characters, plainStart, index, palette: palette, bold: bold, fontSize: fontSize)
                    let formula = String(characters[(index + 2)..<found]).trimmingCharacters(in: .whitespacesAndNewlines)
                    target.append(MathRenderer.attributed(formula, fontSize: fontSize, palette: palette, bold: bold))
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
                    appendPlain(target, characters, plainStart, index, palette: palette, bold: bold, fontSize: fontSize)
                    let formula = String(characters[match.start..<match.end]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let isDisplay = match.next - match.end == 2
                    target.append(MathRenderer.attributed(
                        formula,
                        fontSize: isDisplay ? 14 : fontSize,
                        palette: palette,
                        display: isDisplay,
                        bold: bold
                    ))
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
                    appendPlain(target, characters, plainStart, index, palette: palette, bold: bold, fontSize: fontSize)
                    let boldText = String(characters[(index + 2)..<found])
                    appendInline(target, boldText, palette: palette, bold: true, fontSize: fontSize)
                    index = found + 2
                    plainStart = index
                    continue
                }
            }
            index += 1
        }
        appendPlain(target, characters, plainStart, characters.count, palette: palette, bold: bold, fontSize: fontSize)
    }

    private static func appendPlain(
        _ target: NSMutableAttributedString,
        _ characters: [Character],
        _ start: Int,
        _ end: Int,
        palette: Palette,
        bold: Bool = false,
        fontSize: CGFloat = 13
    ) {
        guard start < end else { return }
        let text = String(characters[start..<end])
        target.append(NSAttributedString(string: text, attributes: [
            .font: bold ? Theme.font(fontSize, weight: .semibold) : Theme.font(fontSize),
            .foregroundColor: palette.text,
        ]))
    }
}
