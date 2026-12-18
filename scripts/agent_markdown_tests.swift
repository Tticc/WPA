// Unit assertions for AgentMarkdownParser and AgentLatexFormatter. Run via test_agent_runner.py.

// 1. Screenshot 1 & 2 math examples
let candySample = """
**情况一：\\(x\\leq 8\\)**

设取出 \\(x\\) 个圆形糖果，则取出 \\(20-x\\) 个五角星形糖果。

\\[
5\\leq 20-x\\leq 11
\\]

因此，最少需要取出 \\(\\boxed{21\\text{个}}\\) 糖果。
"""

let candyBlocks = AgentMarkdownParser.parse(candySample)
precondition(candyBlocks.count == 4, "Expected 4 blocks, got \(candyBlocks.count)")
if case .paragraph(let p0) = candyBlocks[0] {
    let inline = AgentMarkdownParser.prepareInline(p0.joined(separator: "\n"))
    precondition(inline.orderedPlaceholders.count == 1)
    let ph = inline.orderedPlaceholders[0]
    precondition(inline.markdownWithPlaceholders == "**情况一：\(ph)**", inline.markdownWithPlaceholders)
    precondition(inline.mathSubstitutions[ph]?.text == "x ≤ 8", inline.mathSubstitutions[ph]?.text ?? "nil")
    precondition(inline.mathSubstitutions[ph]?.isBoxed == false)
} else {
    preconditionFailure("Expected paragraph 0")
}

if case .paragraph(let p1) = candyBlocks[1] {
    let inline = AgentMarkdownParser.prepareInline(p1.joined(separator: "\n"))
    precondition(inline.orderedPlaceholders.count == 2)
    precondition(inline.mathSubstitutions[inline.orderedPlaceholders[0]]?.text == "x")
    precondition(inline.mathSubstitutions[inline.orderedPlaceholders[1]]?.text == "20-x")
} else {
    preconditionFailure("Expected paragraph 1")
}

precondition(candyBlocks[2] == .mathBlock(latex: "5\\leq 20-x\\leq 11"), "Unexpected block 2: \(candyBlocks[2])")
precondition(AgentMarkdownParser.formatMath("5\\leq 20-x\\leq 11").text == "5 ≤ 20-x ≤ 11")

if case .paragraph(let p3) = candyBlocks[3] {
    let inline = AgentMarkdownParser.prepareInline(p3.joined(separator: "\n"))
    precondition(inline.orderedPlaceholders.count == 1)
    let boxed = inline.mathSubstitutions[inline.orderedPlaceholders[0]]
    precondition(boxed == AgentMarkdownFormattedMath(text: "21个", isBoxed: true), "Unexpected boxed: \(String(describing: boxed))")
} else {
    preconditionFailure("Expected paragraph 3")
}

// 2. Screenshot 3 GFM table + alignments + edge cases
let monorepoTable = """
### 3. Monorepo 和 Multi-repo 对比
| 对比项 | Monorepo | Multi-repo |
|---|---|---|
| Git 仓库 | 单个 | 多个 |
| 跨项目修改 | 一个 PR 即可完成 | 通常需要多个 PR |
"""
let tableBlocks = AgentMarkdownParser.parse(monorepoTable)
precondition(tableBlocks.count == 2)
precondition(tableBlocks[0] == .heading(level: 3, text: "3. Monorepo 和 Multi-repo 对比"))
precondition(
    tableBlocks[1] == .table(
        headers: ["对比项", "Monorepo", "Multi-repo"],
        alignments: [.leading, .leading, .leading],
        rows: [
            ["Git 仓库", "单个", "多个"],
            ["跨项目修改", "一个 PR 即可完成", "通常需要多个 PR"]
        ]
    )
)

let edgeTable = """
| 左对齐 | 居中 | 右对齐 |
| :--- | :---: | ---: |
| `a | b` | | 右侧 \\| 管道 |
| 缺列 |
| 1 | 2 | 3 | 4 |
"""
let edgeBlocks = AgentMarkdownParser.parse(edgeTable)
precondition(edgeBlocks.count == 1)
precondition(
    edgeBlocks[0] == .table(
        headers: ["左对齐", "居中", "右对齐"],
        alignments: [.leading, .center, .trailing],
        rows: [
            ["`a | b`", "", "右侧 | 管道"],
            ["缺列", "", ""],
            ["1", "2", "3"]
        ]
    ),
    "Unexpected edge table: \(edgeBlocks[0])"
)

// 3. Single $ vs currency false positives & inline code protection
let currencyText = "花费 $100 和 $200，或者 $100-$200，以及 \\$50；公式 $x = 5$，代码 `\\(x\\)` 和 `$a$` 与转义 \\\\(y\\\\)。"
let currencyInline = AgentMarkdownParser.prepareInline(currencyText)
precondition(currencyInline.orderedPlaceholders.count == 1, "Expected 1 math span, got \(currencyInline.orderedPlaceholders.count)")
let phOnly = currencyInline.orderedPlaceholders[0]
precondition(currencyInline.mathSubstitutions[phOnly]?.text == "x = 5")
precondition(currencyInline.markdownWithPlaceholders.contains("$100 和 $200"))
precondition(currencyInline.markdownWithPlaceholders.contains("$100-$200"))
precondition(currencyInline.markdownWithPlaceholders.contains("\\$50"))
precondition(currencyInline.markdownWithPlaceholders.contains("`\\(x\\)`"))
precondition(currencyInline.markdownWithPlaceholders.contains("`$a$`"))
precondition(currencyInline.markdownWithPlaceholders.contains("\\\\(y\\\\)"))

// 4. LaTeX formatting coverage
precondition(AgentMarkdownParser.formatMath("\\frac{1}{2}").text == "1/2")
precondition(AgentMarkdownParser.formatMath("\\frac{a+b}{c+d}").text == "(a+b)/(c+d)")
precondition(AgentMarkdownParser.formatMath("\\binom{n}{k}").text == "C(n, k)")
precondition(AgentMarkdownParser.formatMath("\\sqrt{2}").text == "√2")
precondition(AgentMarkdownParser.formatMath("\\sqrt{x+1}").text == "√(x+1)")
precondition(AgentMarkdownParser.formatMath("\\sqrt{-1}").text == "√(-1)")
precondition(AgentMarkdownParser.formatMath("\\sqrt[3]{8}").text == "³√8")
precondition(AgentMarkdownParser.formatMath("x^2 + y^{2n+1} + a_{10} + 90^\\circ").text == "x² + y²ⁿ⁺¹ + a₁₀ + 90°")
precondition(AgentMarkdownParser.formatMath("\\alpha + \\beta = \\Omega").text == "α + β = Ω")
precondition(AgentMarkdownParser.formatMath("\\left(x \\in \\mathbb{R}\\right)").text == "(x ∈ ℝ)")
precondition(AgentMarkdownParser.formatMath("\\begin{aligned}x &= 1 \\\\ y &= 2\\end{aligned}").text == "x = 1\ny = 2")
precondition(AgentMarkdownParser.formatMath("\\begin{cases}x, & x \\geq 0 \\\\ -x, & x < 0\\end{cases}").text == "x, x ≥ 0\n-x, x < 0")
precondition(AgentMarkdownParser.formatMath("\\customcmd{a}").text == "\\customcmda")

// 5. Headings 1-4, thematic break, blockquote, lists, nested fence, streaming unclosed blocks
let mixedMarkdown = """
#### 四级标题

---

> 第一行引用
> 第二行引用

- 无序一项
  - 嵌套子项
- [ ] 待办
- [x] 已完成
1. 第一步
2. 第二步

````markdown
```swift
let a = 1
```
````

~~~python
print(1)
"""
let mixedBlocks = AgentMarkdownParser.parse(mixedMarkdown)
precondition(mixedBlocks[0] == .heading(level: 4, text: "四级标题"))
precondition(mixedBlocks[1] == .thematicBreak)
precondition(mixedBlocks[2] == .blockquote(lines: ["第一行引用", "第二行引用"]))
precondition(
    mixedBlocks[3] == .list(items: [
        AgentMarkdownListItem(marker: "•", indentLevel: 0, isTask: false, isChecked: false, text: "无序一项"),
        AgentMarkdownListItem(marker: "◦", indentLevel: 1, isTask: false, isChecked: false, text: "嵌套子项"),
        AgentMarkdownListItem(marker: "•", indentLevel: 0, isTask: true, isChecked: false, text: "待办"),
        AgentMarkdownListItem(marker: "•", indentLevel: 0, isTask: true, isChecked: true, text: "已完成"),
        AgentMarkdownListItem(marker: "1.", indentLevel: 0, isTask: false, isChecked: false, text: "第一步"),
        AgentMarkdownListItem(marker: "2.", indentLevel: 0, isTask: false, isChecked: false, text: "第二步")
    ])
)
precondition(mixedBlocks[4] == .code(language: "markdown", content: "```swift\nlet a = 1\n```"))
precondition(mixedBlocks[5] == .code(language: "python", content: "print(1)"))

// Streaming unclosed math block at EOF vs unclosed math before blank line + heading
let streamingMath = AgentMarkdownParser.parse("\\[\n20-x\\leq 4")
precondition(streamingMath == [.mathBlock(latex: "20-x\\leq 4")])

let unclosedBeforeHeading = AgentMarkdownParser.parse("\\[\nx + 1\n\n# 下文标题")
precondition(unclosedBeforeHeading == [.mathBlock(latex: "x + 1"), .heading(level: 1, text: "下文标题")])

print("PASS markdown tables, LaTeX math formatting, lists, fences, and streaming blocks")
