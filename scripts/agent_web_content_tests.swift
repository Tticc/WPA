
let page = """
<html><head><title>skip</title></head><body>
<nav>skip</nav><article><h1>标题</h1>
<script>skip</script><p>原文 &amp; <strong>内容</strong></p>
<aside>skip</aside><div hidden>skip</div><span aria-hidden="true">skip</span>
<ul><li>第一项</li></ul></article></body></html>
"""
let article = AgentWebContent.extract(Data(page.utf8), mime: "text/html")
precondition(article == "# 标题\n原文 & 内容\n- 第一项", article ?? "missing text")
precondition(AgentWebContent.extract(Data("<script>empty</script>".utf8), mime: "text/html") == nil)
precondition(AgentWebContent.extract(Data([0xff]), mime: "text/plain") == nil)
precondition(AgentWebContent.extract(Data(page.utf8), mime: "image/png") == nil)
precondition(AgentWebContent.extract(Data(" # 文档 ".utf8), mime: "text/markdown") == "# 文档")
let longText = Data(repeating: 65, count: 10_001)
precondition(AgentWebContent.extract(longText, mime: "text/plain")?.hasSuffix("[正文已截断]") == true)
let oversized = Data(repeating: 65, count: AgentWebFetchTool.maxBytes + 1)
precondition(AgentWebContent.extract(oversized, mime: "text/html") == nil)
print("PASS static HTML, no script content, UTF-8, MIME and size limits")
