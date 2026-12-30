import Cocoa

/// Native LaTeX math renderer for the result window.
///
/// The helper is a standalone AppKit process with no WebKit/KaTeX runtime, so
/// formulas are converted into attributed text (Unicode math symbols, italic
/// variables, baseline-shifted scripts) plus small AppKit image attachments for
/// layouts that plain text cannot express (fractions, roots, matrices, boxed
/// expressions). It covers the math that LLM explanations commonly produce:
/// inline/display delimiters, scripts, fractions, roots, accents, Greek letters,
/// common operators/arrows/relations, \text/\mathrm/\mathbf/\mathbb, and the
/// matrix/aligned/cases environments.
enum MathRenderer {
    /// Render one LaTeX fragment as an attributed string.
    static func attributed(
        _ latex: String,
        fontSize: CGFloat,
        palette: Palette,
        display: Bool = false,
        color: NSColor? = nil,
        bold: Bool = false,
        upright: Bool = false,
        baseline: CGFloat = 0
    ) -> NSAttributedString {
        let builder = Builder(
            source: latex,
            fontSize: max(8, fontSize),
            palette: palette,
            color: color ?? palette.text,
            bold: bold,
            upright: upright,
            baseline: baseline
        )
        let result = builder.render()
        if result.length == 0 {
            return NSAttributedString(string: "", attributes: [
                .font: Theme.font(fontSize),
                .foregroundColor: color ?? palette.text,
            ])
        }
        return result
    }
}

// MARK: - Symbols

private let mathSymbols: [String: String] = [
    // Greek lowercase
    "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε",
    "varepsilon": "ε", "zeta": "ζ", "eta": "η", "theta": "θ", "vartheta": "ϑ",
    "iota": "ι", "kappa": "κ", "varkappa": "ϰ", "lambda": "λ", "mu": "μ",
    "nu": "ν", "xi": "ξ", "omicron": "ο", "pi": "π", "varpi": "ϖ",
    "rho": "ρ", "varrho": "ϱ", "sigma": "σ", "varsigma": "ς", "tau": "τ",
    "upsilon": "υ", "phi": "φ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
    // Greek uppercase
    "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ",
    "Pi": "Π", "Sigma": "Σ", "Upsilon": "Υ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
    // Binary operators and relations
    "pm": "±", "mp": "∓", "times": "×", "div": "÷", "cdot": "⋅", "ast": "∗",
    "star": "⋆", "circ": "∘", "bullet": "•", "oplus": "⊕", "ominus": "⊖",
    "otimes": "⊗", "odot": "⊙", "oslash": "⊘", "wedge": "∧", "land": "∧",
    "vee": "∨", "lor": "∨", "neg": "¬", "lnot": "¬",
    "le": "≤", "leq": "≤", "ge": "≥", "geq": "≥", "ne": "≠", "neq": "≠",
    "equiv": "≡", "approx": "≈", "sim": "∼", "simeq": "≃", "cong": "≅",
    "propto": "∝", "ll": "≪", "gg": "≫", "prec": "≺", "succ": "≻",
    "preceq": "≼", "succeq": "≽", "parallel": "∥", "perp": "⊥", "mid": "∣",
    // Sets and logic
    "in": "∈", "notin": "∉", "ni": "∋", "subset": "⊂", "subseteq": "⊆",
    "supset": "⊃", "supseteq": "⊇", "subsetneq": "⊊", "supsetneq": "⊋",
    "cup": "∪", "cap": "∩", "setminus": "∖", "emptyset": "∅", "varnothing": "∅",
    "forall": "∀", "exists": "∃", "nexists": "∄", "because": "∵", "therefore": "∴",
    // Arrows
    "to": "→", "rightarrow": "→", "leftarrow": "←", "gets": "←",
    "Rightarrow": "⇒", "Leftarrow": "⇐", "Leftrightarrow": "⇔",
    "leftrightarrow": "↔", "implies": "⟹", "impliedby": "⟸", "iff": "⟺",
    "mapsto": "↦", "longmapsto": "⟼", "longrightarrow": "⟶", "longleftarrow": "⟵",
    "Longrightarrow": "⟹", "Longleftarrow": "⟸", "uparrow": "↑", "downarrow": "↓",
    "Uparrow": "⇑", "Downarrow": "⇓", "nearrow": "↗", "searrow": "↘",
    "swarrow": "↙", "nwarrow": "↖",
    // Big operators and misc
    "sum": "∑", "prod": "∏", "coprod": "∐", "int": "∫", "iint": "∬",
    "iiint": "∭", "oint": "∮", "bigcup": "⋃", "bigcap": "⋂", "bigvee": "⋁",
    "bigwedge": "⋀", "bigoplus": "⨁", "bigotimes": "⨂", "bigodot": "⨀",
    "infty": "∞", "partial": "∂", "nabla": "∇", "hbar": "ℏ", "ell": "ℓ",
    "Re": "ℜ", "Im": "ℑ", "aleph": "ℵ", "wp": "℘", "imath": "ı", "jmath": "ȷ",
    "angle": "∠", "measuredangle": "∡", "triangle": "△", "square": "□",
    "diamond": "◇", "lozenge": "◊", "degree": "°", "prime": "′",
    "ldots": "…", "dots": "…", "cdots": "⋯", "vdots": "⋮", "ddots": "⋱",
    "dotsb": "⋯", "dotsc": "…", "dotsm": "⋯", "dotsi": "⋯",
    "langle": "⟨", "rangle": "⟩", "lceil": "⌈", "rceil": "⌉",
    "lfloor": "⌊", "rfloor": "⌋", "lbrace": "{", "rbrace": "}",
    "vert": "|", "Vert": "‖", "lvert": "|", "rvert": "|", "lVert": "‖", "rVert": "‖",
    "backslash": "∖", "smallsetminus": "∖", "clubsuit": "♣", "diamondsuit": "♢",
    "heartsuit": "♡", "spadesuit": "♠", "flat": "♭", "natural": "♮", "sharp": "♯",
    "checkmark": "✓", "top": "⊤", "bot": "⊥", "vdash": "⊢", "dashv": "⊣",
    "models": "⊨", "nmid": "∤", "nparallel": "∦", "smile": "⌣", "frown": "⌢",
    "colon": ":", "S": "§", "P": "¶", "copyright": "©", "pounds": "£",
]

private let blackboardMap: [Character: Character] = [
    "A": "𝔸", "B": "𝔹", "C": "ℂ", "D": "𝔻", "E": "𝔼", "F": "𝔽", "G": "𝔾",
    "H": "ℍ", "I": "𝕀", "J": "𝕁", "K": "𝕂", "L": "𝕃", "M": "𝕄", "N": "ℕ",
    "O": "𝕆", "P": "ℙ", "Q": "ℚ", "R": "ℝ", "S": "𝕊", "T": "𝕋", "U": "𝕌",
    "V": "𝕍", "W": "𝕎", "X": "𝕏", "Y": "𝕐", "Z": "ℤ",
]

private let scriptMap: [Character: Character] = [
    "A": "𝒜", "B": "ℬ", "C": "𝒞", "D": "𝒟", "E": "ℰ", "F": "ℱ", "G": "𝒢",
    "H": "ℋ", "I": "ℐ", "J": "𝒥", "K": "𝒦", "L": "ℒ", "M": "ℳ", "N": "𝒩",
    "O": "𝒪", "P": "𝒫", "Q": "𝒬", "R": "ℛ", "S": "𝒮", "T": "𝒯", "U": "𝒰",
    "V": "𝒱", "W": "𝒲", "X": "𝒳", "Y": "𝒴", "Z": "𝒵",
]

private let uprightCommands: Set<String> = [
    "mathrm", "mathup", "mathsf", "mathtt", "operatorname", "operatorname*",
]

private let ignoredCommands: Set<String> = [
    "displaystyle", "textstyle", "scriptstyle", "scriptscriptstyle",
    "limits", "nolimits", "notag", "nonumber", "relax", "allowbreak",
    "mathstrut", "strut", "vphantom",
]

private let bigDelimiterCommands: Set<String> = [
    "left", "right", "middle", "big", "Big", "bigg", "Bigg",
    "bigl", "bigr", "Bigl", "Bigr", "biggl", "biggr", "Biggl", "Biggr",
    "bigm", "Bigm", "biggm", "Biggm",
]

// MARK: - Builder

private final class Builder {
    private let chars: [Character]
    private var pos = 0
    private let palette: Palette
    private let baseBold: Bool
    private let baseUpright: Bool
    private let baseStyle: Style

    init(
        source: String,
        fontSize: CGFloat,
        palette: Palette,
        color: NSColor,
        bold: Bool,
        upright: Bool,
        baseline: CGFloat
    ) {
        self.chars = Array(source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        self.palette = palette
        self.baseBold = bold
        self.baseUpright = upright
        self.baseStyle = Style(size: fontSize, baseline: baseline, bold: bold, upright: upright, color: color)
    }

    private struct Style {
        var size: CGFloat
        var baseline: CGFloat = 0
        var bold: Bool = false
        var upright: Bool = false
        var color: NSColor
    }

    private var current: Character? { pos < chars.count ? chars[pos] : nil }
    private func peek(_ offset: Int) -> Character? {
        let i = pos + offset
        return i < chars.count ? chars[i] : nil
    }

    private func skipSpaces() {
        while let c = current, c.isWhitespace { pos += 1 }
    }

    func render() -> NSAttributedString {
        let output = parseSequence(style: baseStyle, stop: nil)
        // Trim leading/trailing spaces produced by formatting in the source.
        while output.length > 0, output.string.hasPrefix(" ") {
            output.deleteCharacters(in: NSRange(location: 0, length: 1))
        }
        while output.length > 0, output.string.hasSuffix(" ") {
            output.deleteCharacters(in: NSRange(location: output.length - 1, length: 1))
        }
        return output
    }

    // MARK: Sequence parsing

    private func parseSequence(style: Style, stop: Character?) -> NSMutableAttributedString {
        let output = NSMutableAttributedString()
        var lastWasSpace = true
        while pos < chars.count {
            let c = chars[pos]
            if let stop, c == stop { break }
            if c.isWhitespace {
                while let w = current, w.isWhitespace { pos += 1 }
                if !lastWasSpace, pos < chars.count, current != stop {
                    appendText(" ", style: style, italic: false, to: output)
                    lastWasSpace = true
                }
                continue
            }
            if c == "{" {
                pos += 1
                let inner = parseSequence(style: style, stop: "}")
                if current == "}" { pos += 1 }
                output.append(inner)
                lastWasSpace = false
                continue
            }
            if c == "}" {
                pos += 1
                continue
            }
            if c == "\\" {
                let before = output.length
                parseCommand(style: style, into: output)
                if output.length != before { lastWasSpace = false }
                continue
            }
            if c == "^" || c == "_" {
                parseScript(style: style, into: output)
                lastWasSpace = false
                continue
            }
            appendChar(c, style: style, into: output)
            pos += 1
            lastWasSpace = false
        }
        return output
    }

    // MARK: Text output

    private static func font(size: CGFloat, bold: Bool, italic: Bool) -> NSFont {
        let font = Theme.font(size, weight: bold ? .semibold : .regular)
        if italic {
            let traits = font.fontDescriptor.symbolicTraits.union(.italic)
            let descriptor = font.fontDescriptor.withSymbolicTraits(traits)
            if let italicFont = NSFont(descriptor: descriptor, size: size) {
                return italicFont
            }
        }
        return font
    }

    private func appendText(_ text: String, style: Style, italic: Bool, to output: NSMutableAttributedString) {
        guard !text.isEmpty else { return }
        let font = Builder.font(size: style.size, bold: style.bold, italic: italic && !style.upright)
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: style.color,
        ]
        if style.baseline != 0 { attributes[.baselineOffset] = style.baseline }
        output.append(NSAttributedString(string: text, attributes: attributes))
    }

    private func appendSymbol(_ symbol: String, style: Style, to output: NSMutableAttributedString) {
        // Lowercase Greek letters are italic in TeX math; operators and uppercase
        // Greek stay upright.
        let italic = symbol.unicodeScalars.contains { scalar in
            (scalar.value >= 0x03B1 && scalar.value <= 0x03C9) || scalar.value == 0x03D1 || scalar.value == 0x03D5 || scalar.value == 0x03F0 || scalar.value == 0x03F1
        }
        appendText(symbol, style: style, italic: italic, to: output)
    }

    private func appendChar(_ c: Character, style: Style, into output: NSMutableAttributedString) {
        // Two-character ASCII math shorthands that models sometimes emit.
        if c == "<", peek(1) == "=" { appendText("≤", style: style, italic: false, to: output); pos += 2; return }
        if c == ">", peek(1) == "=" { appendText("≥", style: style, italic: false, to: output); pos += 2; return }
        if c == "!", peek(1) == "=" { appendText("≠", style: style, italic: false, to: output); pos += 2; return }
        if c == "-", peek(1) == ">" { appendText("→", style: style, italic: false, to: output); pos += 2; return }
        if c == "<", peek(1) == "-" { appendText("←", style: style, italic: false, to: output); pos += 2; return }
        switch c {
        case "-": appendText("−", style: style, italic: false, to: output)
        case "*": appendText("∗", style: style, italic: false, to: output)
        case "'": appendText("′", style: style, italic: false, to: output)
        case "~": appendText(" ", style: style, italic: false, to: output)
        default:
            let italic = c.isLetter
            appendText(String(c), style: style, italic: italic, to: output)
        }
    }

    // MARK: Commands

    private func readCommandName() -> String {
        var name = ""
        while let c = current, c.isLetter {
            name.append(c)
            pos += 1
        }
        if name.isEmpty, let c = current {
            name.append(c)
            pos += 1
        }
        if current == "*" { pos += 1; name += "*" }
        return name
    }

    private func parseCommand(style: Style, into output: NSMutableAttributedString) {
        guard current == "\\" else { return }
        pos += 1
        guard let first = current else { return }
        if !first.isLetter {
            pos += 1
            switch first {
            case "\\":
                appendText("\n", style: style, italic: false, to: output)
            case "{": appendText("{", style: style, italic: false, to: output)
            case "}": appendText("}", style: style, italic: false, to: output)
            case "$": appendText("$", style: style, italic: false, to: output)
            case "%": appendText("%", style: style, italic: false, to: output)
            case "&": appendText("&", style: style, italic: false, to: output)
            case "_": appendText("_", style: style, italic: false, to: output)
            case "#": appendText("#", style: style, italic: false, to: output)
            case "|": appendText("‖", style: style, italic: false, to: output)
            case ",": appendText("\u{2009}", style: style, italic: false, to: output); skipSpaces()
            case ":": appendText("\u{2005}", style: style, italic: false, to: output); skipSpaces()
            case ";": appendText("\u{2004}", style: style, italic: false, to: output); skipSpaces()
            case "!": skipSpaces()
            case " ": appendText(" ", style: style, italic: false, to: output); skipSpaces()
            case "~": appendText("\u{00A0}", style: style, italic: false, to: output)
            default: appendText(String(first), style: style, italic: false, to: output)
            }
            return
        }

        let name = readCommandName()

        if let symbol = mathSymbols[name] {
            appendSymbol(symbol, style: style, to: output)
            return
        }

        if uprightCommands.contains(name) {
            var s = style
            s.upright = true
            if let arg = parseArgument(style: s) { output.append(arg) }
            return
        }

        if ignoredCommands.contains(name) { return }

        if bigDelimiterCommands.contains(name) {
            let saved = pos
            skipSpaces()
            if current == "." { pos += 1 } else { pos = saved }
            return
        }

        switch name {
        case "frac", "dfrac", "tfrac", "cfrac":
            var child = style
            child.size = style.size * (name == "dfrac" ? 0.82 : 0.74)
            child.baseline = 0
            let numerator = parseArgument(style: child) ?? NSMutableAttributedString()
            let denominator = parseArgument(style: child) ?? NSMutableAttributedString()
            let attachment = fractionAttachment(numerator: numerator, denominator: denominator, style: style)
            output.append(NSAttributedString(attachment: attachment))

        case "sqrt":
            parseRoot(style: style, into: output)

        case "text", "textrm", "textnormal", "mbox", "textup", "textsf", "textmd", "textsl":
            if let raw = readRawGroup() {
                var s = style
                s.upright = true
                appendText(cleanTextArgument(raw), style: s, italic: false, to: output)
            }

        case "textbf", "mathbf", "boldsymbol", "bm", "pmb":
            var s = style
            s.bold = true
            if name == "textbf" {
                s.upright = true
                if let raw = readRawGroup() {
                    appendText(cleanTextArgument(raw), style: s, italic: false, to: output)
                }
            } else if let arg = parseArgument(style: s) {
                output.append(arg)
            }

        case "textit", "emph":
            var s = style
            s.upright = false
            if let raw = readRawGroup() {
                appendText(cleanTextArgument(raw), style: s, italic: true, to: output)
            }

        case "mathit":
            var s = style
            s.upright = false
            if let arg = parseArgument(style: s) { output.append(arg) }

        case "mathbb", "Bbb":
            if let raw = readRawGroup() {
                var s = style
                s.upright = true
                let mapped = String(raw.map { blackboardMap[$0] ?? $0 })
                appendText(mapped, style: s, italic: false, to: output)
            }

        case "mathcal", "mathscr":
            if let raw = readRawGroup() {
                var s = style
                s.upright = true
                let mapped = String(raw.map { scriptMap[$0] ?? $0 })
                appendText(mapped, style: s, italic: false, to: output)
            }

        case "bar", "hat", "widehat", "tilde", "widetilde", "vec", "dot", "ddot",
             "check", "breve", "acute", "grave", "overline", "underline":
            applyAccent(name: name, style: style, into: output)

        case "overset", "stackrel":
            var script = style
            script.size = style.size * 0.68
            script.baseline = style.baseline + style.size * 0.38
            let top = parseArgument(style: script) ?? NSMutableAttributedString()
            if let base = parseArgument(style: style) {
                output.append(base)
                output.append(top)
            }

        case "underset":
            var script = style
            script.size = style.size * 0.68
            script.baseline = style.baseline - style.size * 0.20
            let bottom = parseArgument(style: script) ?? NSMutableAttributedString()
            if let base = parseArgument(style: style) {
                output.append(base)
                output.append(bottom)
            }

        case "overbrace", "underbrace":
            if let arg = parseArgument(style: style) { output.append(arg) }

        case "boxed", "fbox":
            if let arg = parseArgument(style: styleWithResetBaseline(style)) {
                output.append(NSAttributedString(attachment: boxedAttachment(content: arg, style: style)))
            }

        case "begin":
            parseEnvironment(style: style, into: output)

        case "quad":
            appendText("\u{2003}", style: style, italic: false, to: output)
            skipSpaces()

        case "qquad":
            appendText("\u{2003}\u{2003}", style: style, italic: false, to: output)
            skipSpaces()

        case "hspace", "hskip", "kern", "mkern", "mskip":
            _ = readRawGroup()
            appendText(" ", style: style, italic: false, to: output)
            skipSpaces()

        case "vspace", "vskip":
            _ = readRawGroup()

        case "label", "eqref":
            _ = readRawGroup()

        case "tag":
            if let raw = readRawGroup(), !raw.isEmpty { appendText("  (\(raw))", style: style, italic: false, to: output) }

        case "color":
            _ = readRawGroup()

        case "textcolor", "colorbox":
            _ = readRawGroup()
            if let arg = parseArgument(style: style) { output.append(arg) }

        case "phantom", "hphantom":
            if let arg = parseArgument(style: style) {
                // Invisible placeholder: same width, clear foreground.
                let hidden = NSMutableAttributedString(attributedString: arg)
                hidden.addAttribute(.foregroundColor, value: NSColor.clear, range: NSRange(location: 0, length: hidden.length))
                output.append(hidden)
            }

        case "pmod":
            if let raw = readRawGroup() {
                appendText(" (mod ", style: style, italic: false, to: output)
                output.append(MathRenderer.attributed(raw, fontSize: style.size, palette: palette, color: style.color, bold: style.bold, upright: style.upright))
                appendText(")", style: style, italic: false, to: output)
            }

        case "bmod":
            appendText(" mod ", style: style, italic: false, to: output)

        case "not":
            if let next = current {
                pos += 1
                let negated: String?
                switch next {
                case "=": negated = "≠"
                case "<": negated = "≮"
                case ">": negated = "≯"
                default: negated = nil
                }
                if let negated { appendText(negated, style: style, italic: false, to: output) }
                else { appendText(String(next), style: style, italic: true, to: output) }
            }

        case "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix", "matrix",
             "cases", "aligned", "align", "align*", "alignedat", "gathered", "split", "array":
            // Bare environment name without \begin: render the following group as a plain group.
            if let arg = parseArgument(style: style) { output.append(arg) }

        default:
            // Unknown control sequence: render its name as plain text so the rest
            // of the formula (and any braced arguments) still remains readable.
            appendText(name, style: style, italic: false, to: output)
        }
    }

    private func styleWithResetBaseline(_ style: Style) -> Style {
        var s = style
        s.baseline = 0
        return s
    }

    private func cleanTextArgument(_ raw: String) -> String {
        var result = raw
        let replacements: [(String, String)] = [
            ("\\{", "{"), ("\\}", "}"), ("\\$", "$"), ("\\%", "%"),
            ("\\&", "&"), ("\\_", "_"), ("\\#", "#"), ("~", " "),
            ("\\textbackslash", "\\"), ("\\,", " "), ("\\;", " "),
            ("\\:", " "), ("\\quad", " "), ("\\qquad", " "),
        ]
        for (needle, value) in replacements {
            result = result.replacingOccurrences(of: needle, with: value)
        }
        return result
    }

    // MARK: Arguments and scripts

    private func parseArgument(style: Style) -> NSAttributedString? {
        skipSpaces()
        guard let c = current else { return nil }
        if c == "{" {
            pos += 1
            let out = parseSequence(style: style, stop: "}")
            if current == "}" { pos += 1 }
            return out
        }
        let out = NSMutableAttributedString()
        if c == "\\" {
            parseCommand(style: style, into: out)
        } else if c == "^" || c == "_" {
            parseScript(style: style, into: out)
        } else {
            appendChar(c, style: style, into: out)
            pos += 1
        }
        return out
    }

    private func parseScript(style: Style, into output: NSMutableAttributedString) {
        guard let marker = current else { return }
        pos += 1
        var s = style
        s.size = max(6, style.size * 0.68)
        s.baseline = style.baseline + (marker == "^" ? style.size * 0.38 : -style.size * 0.20)
        if let arg = parseArgument(style: s) {
            output.append(arg)
        }
    }

    private func readRawGroup() -> String? {
        skipSpaces()
        guard current == "{" else { return nil }
        pos += 1
        var depth = 1
        var result = ""
        while pos < chars.count {
            let c = chars[pos]
            if c == "\\", let next = peek(1) {
                result.append(c)
                result.append(next)
                pos += 2
                continue
            }
            if c == "{" {
                depth += 1
                result.append(c)
                pos += 1
                continue
            }
            if c == "}" {
                depth -= 1
                pos += 1
                if depth == 0 { break }
                result.append(c)
                continue
            }
            result.append(c)
            pos += 1
        }
        return result
    }

    // MARK: Accents / overlines

    private func applyAccent(name: String, style: Style, into output: NSMutableAttributedString) {
        guard let arg = parseArgument(style: style) else { return }
        if name == "underline" {
            let underlined = NSMutableAttributedString(attributedString: arg)
            underlined.addAttributes([
                .underlineStyle: NSUnderlineStyle.single.rawValue,
                .underlineColor: style.color,
            ], range: NSRange(location: 0, length: underlined.length))
            output.append(underlined)
            return
        }
        let combining: String
        switch name {
        case "bar", "overline": combining = "\u{0305}"
        case "hat", "widehat": combining = "\u{0302}"
        case "tilde", "widetilde": combining = "\u{0303}"
        case "vec": combining = "\u{20D7}"
        case "dot": combining = "\u{0307}"
        case "ddot": combining = "\u{0308}"
        case "check": combining = "\u{030C}"
        case "breve": combining = "\u{0306}"
        case "acute": combining = "\u{0301}"
        case "grave": combining = "\u{0300}"
        default: combining = ""
        }
        let result = NSMutableAttributedString(attributedString: arg)
        if !combining.isEmpty {
            let attrs: [NSAttributedString.Key: Any]
            if result.length > 0 {
                attrs = result.attributes(at: result.length - 1, effectiveRange: nil)
            } else {
                attrs = [.font: Builder.font(size: style.size, bold: style.bold, italic: false), .foregroundColor: style.color]
            }
            result.append(NSAttributedString(string: combining, attributes: attrs))
        }
        output.append(result)
    }

    // MARK: Roots

    private func parseRoot(style: Style, into output: NSMutableAttributedString) {
        skipSpaces()
        var index: NSAttributedString?
        var indexSize = CGSize.zero
        if current == "[" {
            pos += 1
            let start = pos
            var depth = 0
            while pos < chars.count {
                let c = chars[pos]
                if c == "{" { depth += 1 } else if c == "}" { depth -= 1 }
                if c == "]", depth == 0 { break }
                pos += 1
            }
            let raw = String(chars[start..<pos])
            if current == "]" { pos += 1 }
            let rendered = MathRenderer.attributed(
                raw,
                fontSize: max(6, style.size * 0.55),
                palette: palette,
                color: style.color,
                bold: style.bold,
                upright: style.upright
            )
            if rendered.length > 0 {
                index = rendered
                indexSize = measure(rendered)
            }
        }
        var child = style
        child.baseline = 0
        guard let content = parseArgument(style: child) else { return }
        let contentSize = measure(content)
        let lineWidth = max(1, style.size * 0.075)
        let radicalWidth = max(6, style.size * 0.55)
        let contentX = index != nil ? max(radicalWidth, indexSize.width + 1) : radicalWidth
        let width = ceil(contentX + contentSize.width + 3)
        let height = ceil(max(contentSize.height + 4, style.size * 1.2))
        let topY = height - 2

        let image = drawImage(size: CGSize(width: width, height: height)) { _ in
            let path = NSBezierPath()
            path.lineWidth = lineWidth
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: CGPoint(x: 0.5, y: height * 0.48))
            path.line(to: CGPoint(x: radicalWidth * 0.28, y: height * 0.52))
            path.line(to: CGPoint(x: radicalWidth * 0.48, y: height * 0.10))
            path.line(to: CGPoint(x: radicalWidth * 0.78, y: topY - 0.5))
            path.line(to: CGPoint(x: width - 0.5, y: topY - 0.5))
            style.color.setStroke()
            path.stroke()
            drawText(content, at: CGPoint(x: contentX, y: 2.4), width: contentSize.width + 2)
            if let index {
                drawText(index, at: CGPoint(x: 0, y: height - indexSize.height), width: indexSize.width + 2)
            }
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: style.baseline - 2.4, width: width, height: height)
        output.append(NSAttributedString(attachment: attachment))
    }

    // MARK: Fractions

    private func fractionAttachment(
        numerator: NSAttributedString,
        denominator: NSAttributedString,
        style: Style
    ) -> NSTextAttachment {
        let numSize = measure(numerator)
        let denSize = measure(denominator)
        let padding: CGFloat = 2
        let gap: CGFloat = 2.2
        let barHeight = max(0.8, style.size * 0.06)
        let width = ceil(max(numSize.width, denSize.width) + padding * 2)
        let height = ceil(numSize.height + denSize.height + gap * 2 + barHeight)
        let barY = denSize.height + gap * 1.5

        let image = drawImage(size: CGSize(width: width, height: height)) { _ in
            drawText(numerator, at: CGPoint(x: (width - numSize.width) / 2, y: height - numSize.height), width: numSize.width + 2)
            style.color.setFill()
            NSRect(x: 0.5, y: barY, width: width - 1, height: barHeight).fill()
            drawText(denominator, at: CGPoint(x: (width - denSize.width) / 2, y: 0), width: denSize.width + 2)
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        let axis = style.size * 0.29
        attachment.bounds = CGRect(
            x: 0,
            y: style.baseline + axis - (barY + barHeight / 2),
            width: width,
            height: height
        )
        return attachment
    }

    // MARK: Boxed

    private func boxedAttachment(content: NSAttributedString, style: Style) -> NSTextAttachment {
        let contentSize = measure(content)
        let padX: CGFloat = 4
        let padY: CGFloat = 3
        let width = ceil(contentSize.width + padX * 2)
        let height = ceil(contentSize.height + padY * 2)
        let image = drawImage(size: CGSize(width: width, height: height)) { _ in
            let rect = NSRect(x: 0.75, y: 0.75, width: width - 1.5, height: height - 1.5)
            let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
            path.lineWidth = 1
            palette.muted.withAlphaComponent(0.65).setStroke()
            path.stroke()
            drawText(content, at: CGPoint(x: padX, y: padY), width: contentSize.width + 2)
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(
            x: 0,
            y: style.baseline - padY + 0.5,
            width: width,
            height: height
        )
        return attachment
    }

    // MARK: Environments

    private func parseEnvironment(style: Style, into output: NSMutableAttributedString) {
        guard let rawName = readRawGroup() else { return }
        let name = rawName.trimmingCharacters(in: .whitespaces)
        if name == "array" { _ = readRawGroup() } // column specification
        guard let body = readEnvironmentBody(name) else { return }
        let rows = splitEnvironment(body)
        guard !rows.isEmpty else { return }

        let isMatrix = ["matrix", "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix", "smallmatrix"].contains(name)
        let cellFont = max(7, style.size * (isMatrix ? 0.90 : 0.97))
        var rendered: [[(NSAttributedString, NSSize)]] = []
        for row in rows {
            var cells: [(NSAttributedString, NSSize)] = []
            for cell in row {
                let trimmed = cell.trimmingCharacters(in: .whitespacesAndNewlines)
                let attr = MathRenderer.attributed(
                    trimmed,
                    fontSize: cellFont,
                    palette: palette,
                    color: style.color,
                    bold: style.bold,
                    upright: style.upright
                )
                cells.append((attr, measure(attr)))
            }
            if !cells.isEmpty { rendered.append(cells) }
        }
        guard !rendered.isEmpty else { return }

        let columnCount = rendered.map { $0.count }.max() ?? 1
        var columnWidths = [CGFloat](repeating: 0, count: columnCount)
        var rowHeights = [CGFloat](repeating: 0, count: rendered.count)
        for (r, row) in rendered.enumerated() {
            for (c, cell) in row.enumerated() {
                columnWidths[c] = max(columnWidths[c], cell.1.width)
                rowHeights[r] = max(rowHeights[r], cell.1.height)
            }
        }
        let columnGap: CGFloat = 10
        let rowGap: CGFloat = 5
        let gridWidth = columnWidths.reduce(0, +) + columnGap * CGFloat(max(0, columnCount - 1))
        let gridHeight = rowHeights.reduce(0, +) + rowGap * CGFloat(max(0, rendered.count - 1))

        let hasLeftDelimiter = ["pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix", "cases"].contains(name)
        let hasRightDelimiter = ["pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix"].contains(name)
        let height = ceil(gridHeight + 6)
        let delimiterFont = NSFont.systemFont(ofSize: max(12, height * 0.86), weight: .light)
        let delimiterSample = NSAttributedString(string: "(", attributes: [.font: delimiterFont])
        let delimiterGlyphWidth = ceil(measure(delimiterSample).width)
        let delimiterWidth: CGFloat = max(style.size * 0.62, delimiterGlyphWidth + 1)
        let padding: CGFloat = 2
        let width = ceil(gridWidth + (hasLeftDelimiter ? delimiterWidth : 0) + (hasRightDelimiter ? delimiterWidth : 0) + padding * 2)

        let rightAlignFirst = ["aligned", "align", "align*", "split", "alignedat", "eqnarray"].contains(name)
        let centerCells = isMatrix

        let image = drawImage(size: CGSize(width: width, height: height)) { _ in
            let gridX = padding + (hasLeftDelimiter ? delimiterWidth : 0)
            let topY = height - 3
            var rowTop = topY
            var columnX: [CGFloat] = []
            var x = gridX
            for cw in columnWidths {
                columnX.append(x)
                x += cw + columnGap
            }
            for (r, row) in rendered.enumerated() {
                let rowHeight = rowHeights[r]
                let cellTop = rowTop - rowHeight
                for (c, cell) in row.enumerated() {
                    let offsetX: CGFloat
                    if centerCells {
                        offsetX = (columnWidths[c] - cell.1.width) / 2
                    } else if rightAlignFirst && c == 0 {
                        offsetX = columnWidths[c] - cell.1.width
                    } else {
                        offsetX = 0
                    }
                    let offsetY = (rowHeight - cell.1.height) / 2
                    drawText(cell.0, at: CGPoint(x: columnX[c] + offsetX, y: cellTop + offsetY), width: cell.1.width + 2)
                }
                rowTop -= rowHeight + rowGap
            }

            let leftSymbol: String?
            let rightSymbol: String?
            switch name {
            case "pmatrix": leftSymbol = "("; rightSymbol = ")"
            case "bmatrix": leftSymbol = "["; rightSymbol = "]"
            case "Bmatrix": leftSymbol = "{"; rightSymbol = "}"
            case "cases": leftSymbol = "{"; rightSymbol = nil
            case "vmatrix", "Vmatrix": leftSymbol = nil; rightSymbol = nil
            default: leftSymbol = nil; rightSymbol = nil
            }
            if let leftSymbol {
                drawDelimiter(leftSymbol, font: delimiterFont, color: style.color, x: padding, centerY: height / 2, height: height)
            }
            if let rightSymbol {
                let glyph = NSAttributedString(string: rightSymbol, attributes: [.font: delimiterFont])
                let glyphWidth = ceil(measure(glyph).width)
                drawDelimiter(rightSymbol, font: delimiterFont, color: style.color, x: width - padding - glyphWidth, centerY: height / 2, height: height)
            }
            if name == "vmatrix" || name == "Vmatrix" {
                style.color.setFill()
                let lineWidth: CGFloat = 1.1
                NSRect(x: padding + 1, y: 2, width: lineWidth, height: height - 4).fill()
                NSRect(x: width - padding - 1 - lineWidth, y: 2, width: lineWidth, height: height - 4).fill()
            }
        }

        let attachment = NSTextAttachment()
        attachment.image = image
        let axis = style.size * 0.30
        attachment.bounds = CGRect(
            x: 0,
            y: style.baseline + axis - height / 2,
            width: width,
            height: height
        )
        output.append(NSAttributedString(attachment: attachment))
    }

    private func readEnvironmentBody(_ name: String) -> String? {
        let start = pos
        var depth = 1
        var i = pos
        while i < chars.count {
            if chars[i] == "\\" {
                var j = i + 1
                var word = ""
                while j < chars.count, chars[j].isLetter {
                    word.append(chars[j])
                    j += 1
                }
                if word == "begin" {
                    depth += 1
                    i = j
                    continue
                }
                if word == "end" {
                    depth -= 1
                    if depth == 0 {
                        let body = String(chars[start..<i])
                        pos = j
                        skipSpaces()
                        if current == "{" { _ = readRawGroup() }
                        return body
                    }
                    i = j
                    continue
                }
                i += 1
                continue
            }
            i += 1
        }
        pos = chars.count
        return String(chars[start..<min(i, chars.count)])
    }

    private func splitEnvironment(_ body: String) -> [[String]] {
        let cs = Array(body)
        var rows: [[String]] = []
        var cells: [String] = []
        var current = ""
        var i = 0
        var braceDepth = 0
        var envDepth = 0
        while i < cs.count {
            let c = cs[i]
            if c == "\\" {
                if i + 1 < cs.count, cs[i + 1] == "\\" {
                    if braceDepth == 0 && envDepth == 0 {
                        cells.append(current)
                        current = ""
                        rows.append(cells)
                        cells = []
                        i += 2
                        if i < cs.count, cs[i] == "[" {
                            while i < cs.count, cs[i] != "]" { i += 1 }
                            if i < cs.count { i += 1 }
                        }
                        continue
                    }
                    current.append("\\\\")
                    i += 2
                    continue
                }
                var j = i + 1
                var word = ""
                while j < cs.count, cs[j].isLetter {
                    word.append(cs[j])
                    j += 1
                }
                if word == "begin" { envDepth += 1 }
                if word == "end" { envDepth -= 1 }
                current.append(String(cs[i..<j]))
                i = j
                continue
            }
            if c == "&", braceDepth == 0, envDepth == 0 {
                cells.append(current)
                current = ""
                i += 1
                continue
            }
            if c == "{" { braceDepth += 1 }
            if c == "}" { braceDepth = max(0, braceDepth - 1) }
            if c == "\n" { current.append(" "); i += 1; continue }
            current.append(c)
            i += 1
        }
        cells.append(current)
        rows.append(cells)
        return rows.filter { row in
            !(row.count == 1 && row[0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    // MARK: AppKit drawing helpers

    private func measure(_ attr: NSAttributedString) -> NSSize {
        guard attr.length > 0 else { return .zero }
        let rect = attr.boundingRect(
            with: NSSize(width: 10000, height: 10000),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        return NSSize(width: ceil(rect.width), height: ceil(rect.height))
    }

    private func drawText(_ attr: NSAttributedString, at origin: CGPoint, width: CGFloat) {
        guard attr.length > 0 else { return }
        // Image contexts here are non-flipped (origin bottom-left). draw(at:)
        // places the line fragment's lower-left corner at the point, which
        // keeps formulas inside their attachment bounds. (draw(with:) lays text
        // out from the top of the rect and clipped numerators/cells.)
        attr.draw(at: origin)
    }

    private func drawDelimiter(_ symbol: String, font: NSFont, color: NSColor, x: CGFloat, centerY: CGFloat, height: CGFloat) {
        let attr = NSAttributedString(string: symbol, attributes: [
            .font: font,
            .foregroundColor: color,
        ])
        let size = measure(attr)
        attr.draw(at: CGPoint(x: x, y: centerY - size.height / 2))
    }

    private func drawImage(size: CGSize, draw: (CGContext) -> Void) -> NSImage {
        let scale: CGFloat = 2
        let pixelsWide = max(1, Int(ceil(size.width * scale)))
        let pixelsHigh = max(1, Int(ceil(size.height * scale)))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelsWide,
            pixelsHigh: pixelsHigh,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return NSImage(size: size)
        }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        if let context = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = context
            context.imageInterpolation = .high
            // rep.size already maps user space (points) onto the 2x pixel
            // bitmap, so the AppKit context is scaled automatically here.
            // Scaling again would draw every fragment at 2x and clip it.
            context.cgContext.setShouldAntialias(true)
            context.cgContext.setAllowsAntialiasing(true)
            draw(context.cgContext)
            context.flushGraphics()
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }
}
