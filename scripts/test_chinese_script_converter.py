"""Unit tests for ios/WPA/Epub/ChineseScriptConverter.swift using the real OpenCC dictionaries."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


REPO_ROOT = Path(__file__).resolve().parents[1]
SOURCE = REPO_ROOT / "ios/WPA/Epub/ChineseScriptConverter.swift"
CHARS_DICT = REPO_ROOT / "ios/WPA/Resources/opencc_ts_characters.txt"
PHRASES_DICT = REPO_ROOT / "ios/WPA/Resources/opencc_ts_phrases.txt"


@unittest.skipUnless(shutil.which("swift"), "Swift interpreter unavailable")
class ChineseScriptConverterTests(unittest.TestCase):
    def _run_swift_harness(
        self, harness_code: str, extra_args: list[str] | None = None
    ) -> subprocess.CompletedProcess[str]:
        src = SOURCE.read_text(encoding="utf-8")
        full = src + "\n" + harness_code
        args = [str(CHARS_DICT), str(PHRASES_DICT), *(extra_args or [])]
        return subprocess.run(
            ["swift", "-swift-version", "5", "-", *args],
            input=full,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=60,
        )

    def test_opencc_t2s_conversion_and_html_safety(self):
        harness = r'''
import Foundation

func expectEq(_ actual: String, _ expected: String, _ label: String) {
    if actual != expected {
        fputs("FAIL [\(label)]:\n  actual:   \(actual)\n  expected: \(expected)\n", stderr)
        exit(1)
    }
}

let charsPath = CommandLine.arguments[1]
let phrasesPath = CommandLine.arguments[2]
let charsText = try String(contentsOfFile: charsPath, encoding: .utf8)
let phrasesText = try String(contentsOfFile: phrasesPath, encoding: .utf8)
let conv = ChineseScriptConverter(charactersText: charsText, phrasesText: phrasesText)
guard conv.isLoaded else {
    fputs("FAIL: converter dictionaries did not load\n", stderr)
    exit(1)
}

// 1. Basic & phrase-level OpenCC t2s checks
expectEq(conv.convert("繁體中文轉換"), "繁体中文转换", "basic-t2s")
expectEq(conv.convert("一目瞭然"), "一目了然", "phrase-yimu-liaoran")
expectEq(conv.convert("乾淨與乾燥"), "干净与干燥", "phrase-gan")
expectEq(conv.convert("大目乾連冥間救母變文"), "大目乾连冥间救母变文", "long-phrase")
expectEq(conv.convert("軟體與網路"), "软体与网路", "t2s-keeps-regional-vocab")
expectEq(conv.convert("「這是一個『測試』」"), "「这是一个『测试』」", "t2s-keeps-corner-quotes")
expectEq(conv.convert("Hello World 123!"), "Hello World 123!", "ascii-fast-path")
expectEq(conv.convert(""), "", "empty-string")

// 2. HTML safety: attributes, comments, CDATA, PI, script, style, entities
let rawHTML = """
<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html lang="zh-Hant">
<head>
  <title>繁體書名</title>
  <meta name="description" content="繁體屬性" />
  <style>/* 繁體樣式 */ .cls { content: "繁體"; }</style>
  <script type="text/javascript">var a = "繁體腳本"; // 註解</script>
  <script src="unused.js"/>
</head>
<body>
  <!-- 繁體註解 -->
  <![CDATA[ 繁體CDATA ]]>
  <h1 id="繁體錨點" title="a > b">第一章：繁體標題</h1>
  <p class="體">「這是&nbsp;<strong>繁體</strong>&amp;內容」&#x9AD4;&#39636;&lt;原樣&gt;</p>
  <a href="OEBPS/繁體章節.xhtml#繁體錨點">跳轉連結</a>
  <scripture>繁體經文</scripture>
  <svg><text id="圖表">繁體圖說</text></svg>
</body>
</html>
"""

let expectedHTML = """
<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html lang="zh-Hant">
<head>
  <title>繁体书名</title>
  <meta name="description" content="繁體屬性" />
  <style>/* 繁體樣式 */ .cls { content: "繁體"; }</style>
  <script type="text/javascript">var a = "繁體腳本"; // 註解</script>
  <script src="unused.js"/>
</head>
<body>
  <!-- 繁體註解 -->
  <![CDATA[ 繁體CDATA ]]>
  <h1 id="繁體錨點" title="a > b">第一章：繁体标题</h1>
  <p class="體">「这是&nbsp;<strong>繁体</strong>&amp;内容」体体&lt;原样&gt;</p>
  <a href="OEBPS/繁體章節.xhtml#繁體錨點">跳转连结</a>
  <scripture>繁体经文</scripture>
  <svg><text id="圖表">繁体图说</text></svg>
</body>
</html>
"""

expectEq(conv.convertHTML(rawHTML), expectedHTML, "html-convert-safe")

// 3. Malformed/unclosed HTML should not hang or drop content
expectEq(conv.convertHTML("<p>繁體<!-- unclosed 繁體"), "<p>繁体<!-- unclosed 繁體", "unclosed-comment")
expectEq(conv.convertHTML("<div title=\"繁體"), "<div title=\"繁體", "unclosed-tag")

// 4. Decoder: UTF-8 BOM & UTF-16 BOM
let utf8BOM = Data([0xEF, 0xBB, 0xBF]) + Data("繁體".utf8)
expectEq(EpubHTMLDecoder.decode(utf8BOM), "繁體", "decode-utf8-bom")

let utf16LE = Data([0xFF, 0xFE]) + "繁體".data(using: .utf16LittleEndian)!
expectEq(EpubHTMLDecoder.decode(utf16LE), "繁體", "decode-utf16-le")

let utf16BE = Data([0xFE, 0xFF]) + "繁體".data(using: .utf16BigEndian)!
expectEq(EpubHTMLDecoder.decode(utf16BE), "繁體", "decode-utf16-be")

// 5. Decoder: real Python-encoded Big5 & GB18030 files + end-to-end convertHTML
let big5Bytes = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[3]))
let big5Decoded = EpubHTMLDecoder.decode(big5Bytes)
expectEq(big5Decoded.contains("繁體中文測試") ? "yes" : big5Decoded, "yes", "decode-big5-declared")
expectEq(conv.convertHTML(big5Decoded).contains("繁体中文测试") ? "yes" : conv.convertHTML(big5Decoded), "yes", "big5-to-simplified")

let gbBytes = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[4]))
let gbDecoded = EpubHTMLDecoder.decode(gbBytes)
expectEq(gbDecoded.contains("简体中文测试") ? "yes" : gbDecoded, "yes", "decode-gb18030-declared")

print("CHINESE_SCRIPT_CONVERTER_TESTS_OK")
'''
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            big5_file = root / "big5.html"
            big5_file.write_bytes(
                '<html><head><meta charset="big5"></head><body>繁體中文測試</body></html>'.encode("big5")
            )
            gb_file = root / "gb18030.html"
            gb_file.write_bytes(
                '<html><head><meta charset="gb18030"></head><body>简体中文测试</body></html>'.encode("gb18030")
            )
            proc = self._run_swift_harness(harness, [str(big5_file), str(gb_file)])
        self.assertEqual(proc.returncode, 0, msg=proc.stderr + proc.stdout)
        self.assertIn("CHINESE_SCRIPT_CONVERTER_TESTS_OK", proc.stdout)


if __name__ == "__main__":
    unittest.main()
