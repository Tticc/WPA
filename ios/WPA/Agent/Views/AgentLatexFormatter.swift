import Foundation

enum AgentLatexFormatter {
    static func format(_ rawLatex: String) -> AgentMarkdownFormattedMath {
        let trimmed = rawLatex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return AgentMarkdownFormattedMath(text: "", isBoxed: false)
        }

        let chars = Array(trimmed)
        if trimmed.hasPrefix("\\boxed") {
            let idx = skipHorizontalSpace(chars, from: 6)
            if idx < chars.count, chars[idx] == "{",
               let group = readBracedGroup(chars, openBraceIndex: idx),
               group.nextIndex == chars.count {
                let formattedInner = normalizeMathWhitespace(formatFragment(group.content))
                return AgentMarkdownFormattedMath(text: formattedInner, isBoxed: true)
            }
        }

        let formatted = normalizeMathWhitespace(formatFragment(trimmed))
        return AgentMarkdownFormattedMath(text: formatted, isBoxed: false)
    }

    private static func formatFragment(_ input: String) -> String {
        let chars = Array(input)
        var out = ""
        var i = 0

        while i < chars.count {
            let ch = chars[i]

            if ch == "\\" && i + 1 < chars.count {
                let next = chars[i + 1]

                if next == "\\" {
                    i += 2
                    if i < chars.count && chars[i] == "[",
                       let closeBracket = chars[i...].firstIndex(of: "]") {
                        i = closeBracket + 1
                    }
                    out.append("\n")
                    continue
                }

                if let escaped = escapedSymbolMap[next] {
                    out.append(escaped)
                    i += 2
                    continue
                }

                if next.isASCII && next.isLetter {
                    var cmdEnd = i + 1
                    while cmdEnd < chars.count && chars[cmdEnd].isASCII && chars[cmdEnd].isLetter {
                        cmdEnd += 1
                    }
                    let cmd = String(chars[(i + 1)..<cmdEnd])
                    var afterCmd = skipHorizontalSpace(chars, from: cmdEnd)

                    if cmd == "begin" || cmd == "end" {
                        if afterCmd < chars.count, chars[afterCmd] == "{",
                           let envGroup = readBracedGroup(chars, openBraceIndex: afterCmd),
                           strippedEnvironments.contains(envGroup.content) {
                            afterCmd = envGroup.nextIndex
                            if cmd == "begin" && envGroup.content == "array" {
                                let opt = skipHorizontalSpace(chars, from: afterCmd)
                                if opt < chars.count, chars[opt] == "{",
                                   let colSpec = readBracedGroup(chars, openBraceIndex: opt) {
                                    afterCmd = colSpec.nextIndex
                                }
                            }
                            i = afterCmd
                            continue
                        }
                    }

                    if cmd == "boxed", afterCmd < chars.count, chars[afterCmd] == "{",
                       let group = readBracedGroup(chars, openBraceIndex: afterCmd) {
                        out.append("「")
                        out.append(formatFragment(group.content))
                        out.append("」")
                        i = group.nextIndex
                        continue
                    }

                    if textPassThroughCommands.contains(cmd),
                       afterCmd < chars.count, chars[afterCmd] == "{",
                       let group = readBracedGroup(chars, openBraceIndex: afterCmd) {
                        out.append(unescapeTextLiteral(group.content))
                        i = group.nextIndex
                        continue
                    }

                    if mathStyleUnwrapCommands.contains(cmd),
                       afterCmd < chars.count, chars[afterCmd] == "{",
                       let group = readBracedGroup(chars, openBraceIndex: afterCmd) {
                        out.append(formatFragment(group.content))
                        i = group.nextIndex
                        continue
                    }

                    if cmd == "mathbb", afterCmd < chars.count, chars[afterCmd] == "{",
                       let group = readBracedGroup(chars, openBraceIndex: afterCmd) {
                        for c in group.content {
                            out.append(blackboardMap[c] ?? String(c))
                        }
                        i = group.nextIndex
                        continue
                    }

                    if fractionCommands.contains(cmd),
                       afterCmd < chars.count, chars[afterCmd] == "{",
                       let numGroup = readBracedGroup(chars, openBraceIndex: afterCmd) {
                        let denStart = skipHorizontalSpace(chars, from: numGroup.nextIndex)
                        if denStart < chars.count, chars[denStart] == "{",
                           let denGroup = readBracedGroup(chars, openBraceIndex: denStart) {
                            let num = wrapCompoundForSlash(normalizeMathWhitespace(formatFragment(numGroup.content)))
                            let den = wrapCompoundForSlash(normalizeMathWhitespace(formatFragment(denGroup.content)))
                            out.append("\(num)/\(den)")
                            i = denGroup.nextIndex
                            continue
                        }
                    }

                    if binomCommands.contains(cmd),
                       afterCmd < chars.count, chars[afterCmd] == "{",
                       let nGroup = readBracedGroup(chars, openBraceIndex: afterCmd) {
                        let kStart = skipHorizontalSpace(chars, from: nGroup.nextIndex)
                        if kStart < chars.count, chars[kStart] == "{",
                           let kGroup = readBracedGroup(chars, openBraceIndex: kStart) {
                            let n = normalizeMathWhitespace(formatFragment(nGroup.content))
                            let k = normalizeMathWhitespace(formatFragment(kGroup.content))
                            out.append("C(\(n), \(k))")
                            i = kGroup.nextIndex
                            continue
                        }
                    }

                    if cmd == "sqrt" {
                        var degreeText = ""
                        if afterCmd < chars.count && chars[afterCmd] == "[",
                           let closeIdx = chars[afterCmd...].firstIndex(of: "]") {
                            let deg = normalizeMathWhitespace(formatFragment(String(chars[(afterCmd + 1)..<closeIdx])))
                            if let supDeg = toUnicodeSuperscript(deg) {
                                degreeText = supDeg
                            }
                            afterCmd = skipHorizontalSpace(chars, from: closeIdx + 1)
                        }
                        if afterCmd < chars.count, chars[afterCmd] == "{",
                           let radGroup = readBracedGroup(chars, openBraceIndex: afterCmd) {
                            let rad = normalizeMathWhitespace(formatFragment(radGroup.content))
                            let needsParens = rad.count > 3 || rad.contains(where: { [" ", "+", "-", "/"].contains($0) })
                            let wrapped = needsParens && !(rad.hasPrefix("(") && rad.hasSuffix(")")) ? "(\(rad))" : rad
                            out.append("\(degreeText)√\(wrapped)")
                            i = radGroup.nextIndex
                            continue
                        }
                    }

                    if let accentMark = combiningAccentCommands[cmd],
                       afterCmd < chars.count, chars[afterCmd] == "{",
                       let group = readBracedGroup(chars, openBraceIndex: afterCmd) {
                        let inner = normalizeMathWhitespace(formatFragment(group.content))
                        if inner.count == 1 {
                            out.append(inner)
                            out.append(accentMark)
                        } else {
                            out.append(inner)
                        }
                        i = group.nextIndex
                        continue
                    }

                    if delimiterModifierCommands.contains(cmd) {
                        if (cmd == "left" || cmd == "right"), afterCmd < chars.count, chars[afterCmd] == "." {
                            i = afterCmd + 1
                        } else {
                            i = cmdEnd
                        }
                        continue
                    }

                    if let spacedSym = spacedMathCommands[cmd] {
                        out.append(" \(spacedSym) ")
                        i = cmdEnd
                        continue
                    }

                    if let sym = inlineMathCommands[cmd] {
                        out.append(sym)
                        i = cmdEnd
                        continue
                    }

                    if standardFunctionCommands.contains(cmd) {
                        out.append(cmd == "bmod" ? " mod " : cmd)
                        i = cmdEnd
                        continue
                    }

                    // Preserve unknown command verbatim
                    out.append("\\")
                    out.append(cmd)
                    i = cmdEnd
                    continue
                }
            }

            if ch == "^" {
                let (token, nextIdx) = readScriptToken(chars, from: i + 1)
                if let token {
                    if token == "\\circ" {
                        out.append("°")
                    } else if token == "\\prime" {
                        out.append("′")
                    } else {
                        let formatted = normalizeMathWhitespace(formatFragment(token))
                        if let sup = toUnicodeSuperscript(formatted) {
                            out.append(sup)
                        } else if formatted.count == 1 {
                            out.append("^\(formatted)")
                        } else {
                            out.append("^(\(formatted))")
                        }
                    }
                    i = nextIdx
                    continue
                }
            }

            if ch == "_" {
                let (token, nextIdx) = readScriptToken(chars, from: i + 1)
                if let token {
                    let formatted = normalizeMathWhitespace(formatFragment(token))
                    if let sub = toUnicodeSubscript(formatted) {
                        out.append(sub)
                    } else if formatted.count == 1 {
                        out.append("_\(formatted)")
                    } else {
                        out.append("_(\(formatted))")
                    }
                    i = nextIdx
                    continue
                }
            }

            if ch == "{" || ch == "}" {
                i += 1
                continue
            }

            if ch == "&" {
                out.append(" ")
                i += 1
                continue
            }

            out.append(ch)
            i += 1
        }

        return out
    }

    private static func readBracedGroup(_ chars: [Character], openBraceIndex: Int) -> (content: String, nextIndex: Int)? {
        guard openBraceIndex < chars.count, chars[openBraceIndex] == "{" else { return nil }
        var depth = 1
        var j = openBraceIndex + 1
        while j < chars.count {
            if chars[j] == "\\" && j + 1 < chars.count {
                j += 2
                continue
            }
            if chars[j] == "{" {
                depth += 1
            } else if chars[j] == "}" {
                depth -= 1
                if depth == 0 {
                    return (String(chars[(openBraceIndex + 1)..<j]), j + 1)
                }
            }
            j += 1
        }
        return nil
    }

    private static func readScriptToken(_ chars: [Character], from start: Int) -> (token: String?, nextIndex: Int) {
        let idx = skipHorizontalSpace(chars, from: start)
        guard idx < chars.count else { return (nil, start) }
        if chars[idx] == "{", let group = readBracedGroup(chars, openBraceIndex: idx) {
            return (group.content, group.nextIndex)
        }
        if chars[idx] == "\\", idx + 1 < chars.count, chars[idx + 1].isASCII, chars[idx + 1].isLetter {
            var end = idx + 1
            while end < chars.count && chars[end].isASCII && chars[end].isLetter {
                end += 1
            }
            return (String(chars[idx..<end]), end)
        }
        return (String(chars[idx]), idx + 1)
    }

    private static func skipHorizontalSpace(_ chars: [Character], from start: Int) -> Int {
        var idx = start
        while idx < chars.count && (chars[idx] == " " || chars[idx] == "\t") {
            idx += 1
        }
        return idx
    }

    private static func wrapCompoundForSlash(_ text: String) -> String {
        let compoundChars: Set<Character> = [" ", "+", "-", "/", "=", "≤", "≥", "≠"]
        if text.contains(where: { compoundChars.contains($0) }) && !(text.hasPrefix("(") && text.hasSuffix(")")) {
            return "(\(text))"
        }
        return text
    }

    private static func unescapeTextLiteral(_ text: String) -> String {
        let chars = Array(text)
        var out = ""
        var i = 0
        while i < chars.count {
            if chars[i] == "\\", i + 1 < chars.count, let esc = escapedSymbolMap[chars[i + 1]] {
                out.append(esc)
                i += 2
            } else {
                out.append(chars[i])
                i += 1
            }
        }
        return out
    }

    private static func toUnicodeSuperscript(_ text: String) -> String? {
        guard !text.isEmpty else { return nil }
        var out = ""
        for ch in text {
            guard let mapped = superscriptMap[ch] else { return nil }
            out.append(mapped)
        }
        return out
    }

    private static func toUnicodeSubscript(_ text: String) -> String? {
        guard !text.isEmpty else { return nil }
        var out = ""
        for ch in text {
            guard let mapped = subscriptMap[ch] else { return nil }
            out.append(mapped)
        }
        return out
    }

    private static func normalizeMathWhitespace(_ text: String) -> String {
        text
            .components(separatedBy: "\n")
            .map { line in
                var compact = ""
                var prevWasSpace = false
                for ch in line.trimmingCharacters(in: .whitespaces) {
                    if ch == " " || ch == "\t" {
                        if !prevWasSpace {
                            compact.append(" ")
                            prevWasSpace = true
                        }
                    } else {
                        compact.append(ch)
                        prevWasSpace = false
                    }
                }
                return compact
            }
            .joined(separator: "\n")
            .trimmingCharacters(in: .newlines)
    }

    // MARK: - Math Symbol Tables

    private static let escapedSymbolMap: [Character: String] = [
        "{": "{", "}": "}", "%": "%", "$": "$", "&": "&", "_": "_", "#": "#",
        ",": " ", ";": " ", ":": " ", " ": " ", "!": "", "|": "‖"
    ]

    private static let strippedEnvironments: Set<String> = [
        "aligned", "align", "align*", "equation", "equation*",
        "gather", "gather*", "cases", "split", "array"
    ]

    private static let textPassThroughCommands: Set<String> = [
        "text", "textrm", "textbf", "textit", "textsf", "texttt", "mbox"
    ]

    private static let mathStyleUnwrapCommands: Set<String> = [
        "mathrm", "mathbf", "mathit", "mathsf", "mathtt", "mathcal", "operatorname"
    ]

    private static let fractionCommands: Set<String> = ["frac", "dfrac", "tfrac", "cfrac"]
    private static let binomCommands: Set<String> = ["binom", "dbinom", "tbinom"]

    private static let combiningAccentCommands: [String: String] = [
        "overline": "\u{0304}", "bar": "\u{0304}",
        "hat": "\u{0302}", "vec": "\u{20D7}", "tilde": "\u{0303}"
    ]

    private static let delimiterModifierCommands: Set<String> = [
        "left", "right", "big", "Big", "bigg", "Bigg",
        "bigl", "bigr", "Bigl", "Bigr", "biggl", "biggr", "Biggl", "Biggr"
    ]

    private static let blackboardMap: [Character: String] = [
        "R": "ℝ", "N": "ℕ", "Z": "ℤ", "Q": "ℚ", "C": "ℂ"
    ]

    private static let superscriptMap: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
        "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "+": "⁺", "-": "⁻", "=": "⁼", "(": "⁽", ")": "⁾", "n": "ⁿ"
    ]

    private static let subscriptMap: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄",
        "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "+": "₊", "-": "₋", "=": "₌", "(": "₍", ")": "₎"
    ]

    private static let spacedMathCommands: [String: String] = [
        "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥", "neq": "≠", "ne": "≠",
        "approx": "≈", "equiv": "≡", "sim": "∼", "simeq": "≃", "cong": "≅", "propto": "∝",
        "times": "×", "div": "÷", "pm": "±", "mp": "∓", "cdot": "·",
        "in": "∈", "notin": "∉", "ni": "∋",
        "subset": "⊂", "subseteq": "⊆", "supset": "⊃", "supseteq": "⊇",
        "cup": "∪", "cap": "∩", "setminus": "∖",
        "to": "→", "rightarrow": "→", "leftarrow": "←", "leftrightarrow": "↔",
        "Rightarrow": "⇒", "implies": "⇒", "Leftarrow": "⇐",
        "Leftrightarrow": "⇔", "iff": "⇔", "mapsto": "↦",
        "land": "∧", "lor": "∨", "models": "⊨", "vdash": "⊢"
    ]

    private static let inlineMathCommands: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ϵ", "varepsilon": "ε",
        "zeta": "ζ", "eta": "η", "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ",
        "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π", "varpi": "ϖ",
        "rho": "ρ", "varrho": "ϱ", "sigma": "σ", "varsigma": "ς", "tau": "τ",
        "upsilon": "υ", "phi": "ϕ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π",
        "Sigma": "Σ", "Upsilon": "Υ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        "infty": "∞", "partial": "∂", "nabla": "∇",
        "sum": "∑", "prod": "∏", "coprod": "∐",
        "int": "∫", "iint": "∬", "iiint": "∭", "oint": "∮",
        "forall": "∀", "exists": "∃", "nexists": "∄", "neg": "¬", "lnot": "¬",
        "therefore": "∴", "because": "∵", "emptyset": "∅", "varnothing": "∅",
        "cdots": "⋯", "ldots": "…", "dots": "…", "vdots": "⋮", "ddots": "⋱",
        "lfloor": "⌊", "rfloor": "⌋", "lceil": "⌈", "rceil": "⌉",
        "langle": "⟨", "rangle": "⟩",
        "degree": "°", "circ": "∘", "perp": "⊥", "parallel": "∥", "angle": "∠",
        "triangle": "△", "star": "★", "bullet": "•", "prime": "′",
        "quad": "  ", "qquad": "    "
    ]

    private static let standardFunctionCommands: Set<String> = [
        "sin", "cos", "tan", "cot", "sec", "csc",
        "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh",
        "log", "ln", "lg", "exp", "lim", "limsup", "liminf",
        "sup", "inf", "max", "min", "arg", "det", "dim",
        "gcd", "lcm", "deg", "ker", "hom", "Pr", "mod", "bmod", "pmod"
    ]
}
