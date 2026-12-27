import glob
import json
import os
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import wpa_server as bs  # noqa: E402
import ebook_importer  # noqa: E402


def _build_epub_bytes(
    path: str,
    *,
    title: str = "明朝那些事儿测试版",
    epub_version: str = "3",
    chapters: list[tuple[str, str, str]],
) -> None:
    """生成测试用 EPUB2(ncx) 或 EPUB3(nav) 文件。chapters: [(filename, toc_label, xhtml_body)]"""
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("mimetype", "application/epub+zip", compress_type=zipfile.ZIP_STORED)
        zf.writestr(
            "META-INF/container.xml",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
            "<rootfiles>"
            '<rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>'
            "</rootfiles></container>",
        )

        manifest_items = []
        spine_refs = []
        nav_links = []
        ncx_points = []

        for idx, (fname, toc_label, body_html) in enumerate(chapters, start=1):
            item_id = f"ch{idx}"
            manifest_items.append(
                f'<item id="{item_id}" href="Text/{fname}" media-type="application/xhtml+xml"/>'
            )
            spine_refs.append(f'<itemref idref="{item_id}"/>')
            nav_links.append(f'<li><a href="Text/{fname}">{toc_label}</a></li>')
            ncx_points.append(
                f'<navPoint id="np{idx}" playOrder="{idx}">'
                f"<navLabel><text>{toc_label}</text></navLabel>"
                f'<content src="Text/{fname}"/>'
                "</navPoint>"
            )
            zf.writestr(
                f"OEBPS/Text/{fname}",
                '<?xml version="1.0" encoding="UTF-8"?>'
                '<html xmlns="http://www.w3.org/1999/xhtml">'
                f"<head><title>{toc_label}</title><style>.x{{color:red}}</style></head>"
                f"<body>{body_html}<script>alert(1)</script></body></html>",
            )

        if epub_version == "3":
            manifest_items.append(
                '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>'
            )
            zf.writestr(
                "OEBPS/nav.xhtml",
                '<?xml version="1.0" encoding="UTF-8"?>'
                '<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">'
                "<body><nav epub:type=\"toc\"><ol>"
                + "".join(nav_links)
                + "</ol></nav></body></html>",
            )
            spine_attr = ""
        else:
            manifest_items.append(
                '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>'
            )
            zf.writestr(
                "OEBPS/toc.ncx",
                '<?xml version="1.0" encoding="UTF-8"?>'
                '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">'
                "<navMap>" + "".join(ncx_points) + "</navMap></ncx>",
            )
            spine_attr = ' toc="ncx"'

        opf_xml = (
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<package xmlns="http://www.idpf.org/2007/opf" version="3.0">'
            '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
            f"<dc:title>{title}</dc:title>"
            "</metadata>"
            f"<manifest>{''.join(manifest_items)}</manifest>"
            f"<spine{spine_attr}>{''.join(spine_refs)}</spine>"
            "</package>"
        )
        zf.writestr("OEBPS/content.opf", opf_xml)


class EbookImportTest(unittest.TestCase):
    def setUp(self):
        self.tmpdir = tempfile.TemporaryDirectory()
        self.db_path = os.path.join(self.tmpdir.name, "test.db")
        self.script_path = os.path.join(self.tmpdir.name, "wpa-reader.user.js")
        with open(self.script_path, "w", encoding="utf-8") as f:
            f.write("// ==UserScript==\n// test\n")
        self.server, self.store = bs.create_server("127.0.0.1", 0, self.db_path, self.script_path)
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        if getattr(self.server, "vocab_store", None):
            self.server.vocab_store.close()
        self.store.close()
        self.tmpdir.cleanup()

    def _url(self, path):
        return f"http://127.0.0.1:{self.port}{path}"

    def test_epub3_with_images_long_chapter_and_existing_sync_coexistence(self):
        # 先写入一本现有 user.js 抓取的网文，确保不冲突
        sync_payload = json.dumps(
            {
                "book_title": "现有网文",
                "chapter_title": "第1章 起点",
                "chapter_url": "https://www.69shuba.com/txt/99/1",
                "catalog_url": "https://www.69shuba.com/book/99/",
                "site_name": "69书吧",
                "content_text": "这是现有抓源流程保存的章节。",
            }
        ).encode("utf-8")
        req_sync = urllib.request.Request(
            self._url("/api/sync"),
            data=sync_payload,
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        with urllib.request.urlopen(req_sync) as resp:
            self.assertEqual(resp.status, 200)

        # 生成测试 EPUB3：包含封面纯图页、带 alt 图片、无 alt 图片、以及超过 30000 字的超长章
        epub_path = os.path.join(self.tmpdir.name, "ming.epub")
        long_para_a = "朱元璋起兵于濠州，" + ("洪武新政叙事内容。" * 1800)  # ~16200 chars
        long_para_b = "永乐靖难之役始末，" + ("北伐与迁都北京详情。" * 1800)  # ~18000 chars
        _build_epub_bytes(
            epub_path,
            title="明朝那些事儿（图文增补版）",
            epub_version="3",
            chapters=[
                ("cover.xhtml", "封面", '<div><img src="cover.jpg" alt="cover"/></div>'),
                (
                    "ch1.xhtml",
                    "第一章 童年",
                    "<h1>第一章 童年</h1>"
                    "<p>他叫朱重八。</p>"
                    '<img src="../Images/map1.jpg" alt="明军北伐路线图"/>'
                    "<p>后来改名朱元璋。</p>"
                    '<img src="../Images/img_02.jpg" alt="img_02.jpg"/>',
                ),
                (
                    "ch2.xhtml",
                    "第二章 漫长征程",
                    f"<h2>第二章 漫长征程</h2><p>{long_para_a}</p><p>{long_para_b}</p>",
                ),
            ],
        )

        with open(epub_path, "rb") as fp:
            epub_bytes = fp.read()

        qs = urllib.parse.urlencode(
            {
                "filename": "明朝那些事儿.epub",
                "book_title": "明朝那些事儿（图文增补版）",
                "book_id": "8jmrydQGvZ",
                "author": "当年明月",
                "site_name": "Z-Library",
                "catalog_url": "https://zh.z-library.sk/book/8jmrydQGvZ/ming.html",
                "mode": "text",
            }
        )
        req = urllib.request.Request(
            self._url(f"/api/import/ebook?{qs}"),
            data=epub_bytes,
            headers={"Content-Type": "application/octet-stream"},
            method="POST",
        )
        with urllib.request.urlopen(req) as resp:
            self.assertEqual(resp.status, 200)
            res = json.loads(resp.read().decode("utf-8"))

        self.assertTrue(res["ok"])
        self.assertEqual(res["book_key"], "zlib::8jmrydQGvZ")
        self.assertEqual(res["site_name"], "Z-Library")
        self.assertEqual(res["is_complete"], 1)
        # 封面纯图页应被跳过，ch1 (1节) + ch2 (拆为2节) = 3 章
        self.assertEqual(res["cache_count"], 3)

        # 验证 /api/books 两本书共存且排序正常
        with urllib.request.urlopen(self._url("/api/books")) as resp:
            books = json.loads(resp.read().decode("utf-8"))["books"]
        self.assertEqual(len(books), 2)
        zlib_book = next(b for b in books if b["book_key"] == "zlib::8jmrydQGvZ")
        self.assertEqual(zlib_book["is_complete"], 1)
        self.assertEqual(zlib_book["cache_count"], 3)

        # 验证 /api/book 与 /api/cache 正文图片占位和超长章切分
        with urllib.request.urlopen(
            self._url("/api/book?" + urllib.parse.urlencode({"key": "zlib::8jmrydQGvZ"}))
        ) as resp:
            detail = json.loads(resp.read().decode("utf-8"))
        self.assertEqual(len(detail["chapters"]), 3)
        ch1_url = detail["chapters"][0]["chapter_url"]
        self.assertTrue(ch1_url.startswith("https://"))
        self.assertEqual(detail["chapters"][1]["chapter_title"], "第二章 漫长征程 (1)")
        self.assertEqual(detail["chapters"][2]["chapter_title"], "第二章 漫长征程 (2)")

        with urllib.request.urlopen(
            self._url("/api/cache?" + urllib.parse.urlencode({"url": ch1_url}))
        ) as resp:
            ch1 = json.loads(resp.read().decode("utf-8"))
        self.assertEqual(
            ch1["paragraphs"],
            [
                "他叫朱重八。",
                "[插图：明军北伐路线图]",
                "后来改名朱元璋。",
                "[插图]",
            ],
        )
        self.assertNotIn("alert(1)", "\n".join(ch1["paragraphs"]))

        # 验证 /api/cache/batch 与 /api/progress 进度同步
        with urllib.request.urlopen(
            self._url("/api/cache/batch?" + urllib.parse.urlencode({"url": ch1_url, "count": "10"}))
        ) as resp:
            batch = json.loads(resp.read().decode("utf-8"))
        self.assertEqual(len(batch["chapters"]), 3)

        ch2_url = detail["chapters"][1]["chapter_url"]
        prog_req = urllib.request.Request(
            self._url("/api/progress"),
            data=json.dumps(
                {
                    "book_key": "zlib::8jmrydQGvZ",
                    "chapter_title": "第二章 漫长征程 (1)",
                    "chapter_url": ch2_url,
                }
            ).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        with urllib.request.urlopen(prog_req) as resp:
            self.assertEqual(resp.status, 200)

    def test_epub2_ncx_and_txt_gb18030_and_headings(self):
        # EPUB2 NCX 测试
        epub2_path = os.path.join(self.tmpdir.name, "v2.epub")
        _build_epub_bytes(
            epub2_path,
            title="史记选读",
            epub_version="2",
            chapters=[
                ("01.xhtml", "项羽本纪", "<p>秦始皇帝游会稽，渡浙江。</p>"),
                ("02.xhtml", "高祖本纪", "<p>高祖，沛丰邑中阳里人。</p>"),
            ],
        )
        parsed_title, chaps = ebook_importer.parse_epub_file(epub2_path)
        self.assertEqual(parsed_title, "史记选读")
        self.assertEqual([c[0] for c in chaps], ["项羽本纪", "高祖本纪"])

        # TXT 带章节标题（UTF-8）
        txt_path = os.path.join(self.tmpdir.name, "novel.txt")
        with open(txt_path, "w", encoding="utf-8") as f:
            f.write(
                "前言说明文字\n"
                "第一章 初入京师\n这是第一章的内容。\n第二段内容。\n"
                "第二章 风云突变\n这是第二章的内容。\n"
            )
        _, txt_chaps = ebook_importer.parse_txt_file(txt_path, fallback_title="测试小说")
        self.assertEqual(
            [c[0] for c in txt_chaps],
            ["序 / 前言", "第一章 初入京师", "第二章 风云突变"],
        )

        # TXT 无章节标题（GB18030）
        gb_path = os.path.join(self.tmpdir.name, "gb.txt")
        with open(gb_path, "wb") as f:
            f.write("第一段中文正文。\n第二段中文正文。".encode("gb18030"))
        _, gb_chaps = ebook_importer.parse_txt_file(gb_path, fallback_title="古籍")
        self.assertEqual(len(gb_chaps), 1)
        self.assertEqual(gb_chaps[0][0], "第 1 部分")
        self.assertIn("第一段中文正文。", gb_chaps[0][1])

    def test_epub_raw_import_meta_range_progress_and_delete(self):
        # 1. 先同步一本原有网文书，确保双轨共存互不影响
        sync_req = urllib.request.Request(
            self._url("/api/sync"),
            data=json.dumps(
                {
                    "book_title": "诡秘之主",
                    "chapter_title": "第一章 绯红",
                    "chapter_url": "https://example.com/guimi/1.html",
                    "content_text": "痛！好痛！",
                    "site_name": "测试网文站",
                }
            ).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        with urllib.request.urlopen(sync_req) as resp:
            self.assertEqual(resp.status, 200)

        # 2. 上传原版 EPUB（不传 mode，默认走原版直存）
        epub_path = os.path.join(self.tmpdir.name, "raw.epub")
        _build_epub_bytes(
            epub_path,
            title="深入理解计算机系统",
            epub_version="3",
            chapters=[
                ("cover.xhtml", "封面", '<img src="cover.jpg" alt="cover"/>'),
                ("ch1.xhtml", "第1章 漫游", "<h1>漫游</h1><p>Hello EPUB</p>"),
                ("ch2.xhtml", "第2章 信息", "<h1>信息</h1><p>Binary bits</p>"),
            ],
        )
        with open(epub_path, "rb") as fp:
            epub_bytes = fp.read()

        qs = urllib.parse.urlencode(
            {
                "filename": "csapp.epub",
                "book_title": "深入理解计算机系统",
                "book_id": "csapp123",
                "author": "Randal E. Bryant",
                "site_name": "Z-Library",
            }
        )
        req = urllib.request.Request(
            self._url(f"/api/import/ebook?{qs}"),
            data=epub_bytes,
            headers={"Content-Type": "application/octet-stream"},
            method="POST",
        )
        with urllib.request.urlopen(req) as resp:
            self.assertEqual(resp.status, 200)
            res = json.loads(resp.read().decode("utf-8"))

        self.assertTrue(res["ok"])
        self.assertEqual(res["book_key"], "zlib::csapp123")
        self.assertEqual(res["book_format"], "epub")
        self.assertEqual(res["epub_size"], len(epub_bytes))
        self.assertEqual(res["epub_chapter_count"], 3)

        # 3. 校验 /api/books 两本书各自 format 正确
        with urllib.request.urlopen(self._url("/api/books")) as resp:
            books = json.loads(resp.read().decode("utf-8"))["books"]
        by_key = {b["book_key"]: b for b in books}
        self.assertEqual(by_key["zlib::csapp123"]["book_format"], "epub")
        self.assertEqual(by_key["zlib::csapp123"]["is_complete"], 1)
        text_book = next(b for k, b in by_key.items() if k != "zlib::csapp123")
        self.assertEqual(text_book["book_format"], "text")
        self.assertEqual(text_book["cache_count"], 1)

        # 4. 校验 /api/epub/meta
        with urllib.request.urlopen(
            self._url("/api/epub/meta?" + urllib.parse.urlencode({"key": "zlib::csapp123"}))
        ) as resp:
            meta_res = json.loads(resp.read().decode("utf-8"))
        self.assertTrue(meta_res["ok"])
        self.assertEqual(len(meta_res["meta"]["spine"]), 3)
        self.assertEqual(len(meta_res["meta"]["toc"]), 3)
        self.assertEqual(meta_res["meta"]["toc"][1]["title"], "第1章 漫游")

        # 5. 校验 /api/epub/file 全量与 Range 下载
        with urllib.request.urlopen(
            self._url("/api/epub/file?" + urllib.parse.urlencode({"key": "zlib::csapp123"}))
        ) as resp:
            self.assertEqual(resp.status, 200)
            self.assertEqual(resp.read(), epub_bytes)

        range_req = urllib.request.Request(
            self._url("/api/epub/file?" + urllib.parse.urlencode({"key": "zlib::csapp123"})),
            headers={"Range": "bytes=0-15"},
        )
        with urllib.request.urlopen(range_req) as resp:
            self.assertEqual(resp.status, 206)
            self.assertEqual(resp.read(), epub_bytes[:16])

        # 6. 校验 /api/epub/progress 读写
        prog_req = urllib.request.Request(
            self._url("/api/epub/progress"),
            data=json.dumps(
                {
                    "book_key": "zlib::csapp123",
                    "spine_index": 2,
                    "chapter_href": "OEBPS/ch2.xhtml",
                    "chapter_title": "第2章 信息",
                    "scroll_ratio": 0.42,
                }
            ).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        with urllib.request.urlopen(prog_req) as resp:
            self.assertEqual(resp.status, 200)

        with urllib.request.urlopen(
            self._url("/api/epub/progress?" + urllib.parse.urlencode({"key": "zlib::csapp123"}))
        ) as resp:
            prog_res = json.loads(resp.read().decode("utf-8"))
        self.assertEqual(prog_res["progress"]["spine_index"], 2)
        self.assertAlmostEqual(prog_res["progress"]["scroll_ratio"], 0.42, places=3)

        # 7. PWA /read 提示请在 iOS App 打开原版 EPUB
        with urllib.request.urlopen(
            self._url("/read?" + urllib.parse.urlencode({"key": "zlib::csapp123"}))
        ) as resp:
            html_body = resp.read().decode("utf-8")
        self.assertIn("原版 EPUB", html_body)

        # 8. 删除后磁盘文件一并清理
        saved_path = self.store.get_epub_file_path("zlib::csapp123")
        self.assertIsNotNone(saved_path)
        self.assertTrue(os.path.isfile(saved_path))
        self.store.delete_book("zlib::csapp123")
        self.assertFalse(os.path.exists(saved_path))

    def test_error_responses_and_temp_cleanup(self):
        before_tmps = set(glob.glob(os.path.join(tempfile.gettempdir(), "ncr_ebook_*")))

        # 1. 不支持的 PDF 格式 -> 400
        req_pdf = urllib.request.Request(
            self._url("/api/import/ebook?" + urllib.parse.urlencode({"filename": "book.pdf"})),
            data=b"%PDF-1.4 dummy",
            headers={"Content-Type": "application/octet-stream"},
            method="POST",
        )
        with self.assertRaises(urllib.error.HTTPError) as ctx_pdf:
            urllib.request.urlopen(req_pdf)
        self.assertEqual(ctx_pdf.exception.code, 400)
        err_pdf = json.loads(ctx_pdf.exception.read().decode("utf-8"))
        self.assertIn("PDF", err_pdf["error"])

        # 2. 空请求体 -> 400
        req_empty = urllib.request.Request(
            self._url("/api/import/ebook?filename=empty.epub"),
            data=b"",
            headers={"Content-Type": "application/octet-stream"},
            method="POST",
        )
        with self.assertRaises(urllib.error.HTTPError) as ctx_empty:
            urllib.request.urlopen(req_empty)
        self.assertEqual(ctx_empty.exception.code, 400)

        # 3. 损坏的 ZIP -> 400
        req_bad = urllib.request.Request(
            self._url("/api/import/ebook?filename=broken.epub"),
            data=b"not a zip archive at all",
            headers={"Content-Type": "application/octet-stream"},
            method="POST",
        )
        with self.assertRaises(urllib.error.HTTPError) as ctx_bad:
            urllib.request.urlopen(req_bad)
        self.assertEqual(ctx_bad.exception.code, 400)

        # 4. 超大 Content-Length -> 413
        req_big = urllib.request.Request(
            self._url("/api/import/ebook?filename=huge.epub"),
            data=b"abc",
            headers={
                "Content-Type": "application/octet-stream",
                "Content-Length": str(ebook_importer.MAX_EBOOK_UPLOAD_BYTES + 1),
            },
            method="POST",
        )
        # 手动验证 413：使用 http.client 避免 urllib 自动覆盖 Content-Length
        import http.client

        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        conn.putrequest("POST", "/api/import/ebook?filename=huge.epub")
        conn.putheader("Content-Length", str(ebook_importer.MAX_EBOOK_UPLOAD_BYTES + 1))
        conn.endheaders()
        resp_big = conn.getresponse()
        resp_big.read()
        conn.close()
        self.assertEqual(resp_big.status, 413)

        after_tmps = set(glob.glob(os.path.join(tempfile.gettempdir(), "ncr_ebook_*")))
        self.assertEqual(before_tmps, after_tmps)

    def test_epub_metadata_cover_and_manual_overrides(self):
        # 1. 分类归一化与噪音过滤（含 description 兜底）
        self.assertEqual(ebook_importer.normalize_epub_category(["Calibre", "2024", "Science Fiction"]), "科幻奇幻")
        self.assertEqual(ebook_importer.normalize_epub_category(["计算机", "编程"]), "计算机")
        self.assertEqual(ebook_importer.normalize_epub_category(["General", "Unknown", "ebook"]), "")
        self.assertEqual(
            ebook_importer.normalize_epub_category([], description="本书是一部系统讲解心理学与认知行为的经典著作。"),
            "心理",
        )

        # 2. 构造带 cover、dc:subject、dc:date 与中英文正文的 EPUB
        with tempfile.TemporaryDirectory() as td:
            epub_path = os.path.join(td, "rich.epub")
            cover_jpg = b"\xff\xd8\xff\xe0" + b"JFIF_COVER_BYTES" * 10
            container_xml = (
                '<?xml version="1.0" encoding="utf-8"?>'
                '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
                '<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>'
                "</container>"
            )
            opf_xml = (
                '<?xml version="1.0" encoding="utf-8"?>'
                '<package xmlns="http://www.idpf.org/2007/opf" version="3.0">'
                '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
                "<dc:title>明朝那些事儿</dc:title>"
                "<dc:creator>当年明月</dc:creator>"
                "<dc:date>2006-09-01</dc:date>"
                "<dc:subject>Calibre</dc:subject>"
                "<dc:subject>中国历史</dc:subject>"
                "<dc:description>&lt;p&gt;讲述明朝三百年兴衰的通俗历史读物&lt;/p&gt;</dc:description>"
                "</metadata>"
                "<manifest>"
                '<item id="cov" href="Images/cover.jpg" media-type="image/jpeg" properties="cover-image"/>'
                '<item id="c1" href="Text/ch1.xhtml" media-type="application/xhtml+xml"/>'
                "</manifest>"
                '<spine><itemref idref="c1"/></spine>'
                "</package>"
            )
            ch1 = "<html><body><h1>第一章</h1><p>朱元璋起兵于凤阳，hello world 2026。</p></body></html>"
            with zipfile.ZipFile(epub_path, "w") as zf:
                zf.writestr("META-INF/container.xml", container_xml)
                zf.writestr("OEBPS/content.opf", opf_xml)
                zf.writestr("OEBPS/Images/cover.jpg", cover_jpg)
                zf.writestr("OEBPS/Text/ch1.xhtml", ch1)

            with open(epub_path, "rb") as fp:
                epub_bytes = fp.read()

        qs = urllib.parse.urlencode(
            {
                "filename": "rich.epub",
                "book_id": "ming001",
                "site_name": "Z-Library",
            }
        )
        req = urllib.request.Request(
            self._url(f"/api/import/ebook?{qs}"),
            data=epub_bytes,
            headers={"Content-Type": "application/octet-stream"},
            method="POST",
        )
        with urllib.request.urlopen(req) as resp:
            res = json.loads(resp.read().decode("utf-8"))
        self.assertTrue(res["ok"])
        book = res["book"]
        self.assertEqual(book["author"], "当年明月")
        self.assertEqual(book["published_year"], "2006")
        self.assertEqual(book["category"], "历史")
        self.assertEqual(book["category_source"], "epub")
        self.assertGreater(book["word_count"], 10)
        created_at_orig = book["created_at"]
        self.assertGreater(created_at_orig, 0)

        # 3. 校验封面接口
        with urllib.request.urlopen(
            self._url("/api/epub/cover?" + urllib.parse.urlencode({"key": "zlib::ming001"}))
        ) as resp:
            self.assertEqual(resp.status, 200)
            self.assertEqual(resp.headers.get("Content-Type"), "image/jpeg")
            self.assertEqual(resp.read(), cover_jpg)

        # 4. 手动修改分类 + 标记已读完，并写入阅读进度
        meta_req = urllib.request.Request(
            self._url("/api/book/meta"),
            data=json.dumps(
                {"book_key": "zlib::ming001", "category": "社会文化", "read_finished": True}
            ).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        with urllib.request.urlopen(meta_req) as resp:
            meta_res = json.loads(resp.read().decode("utf-8"))
        self.assertEqual(meta_res["book"]["category"], "社会文化")
        self.assertEqual(meta_res["book"]["category_source"], "manual")
        self.assertEqual(meta_res["book"]["read_finished"], 1)

        prog_req = urllib.request.Request(
            self._url("/api/epub/progress"),
            data=json.dumps(
                {
                    "book_key": "zlib::ming001",
                    "spine_index": 0,
                    "chapter_href": "OEBPS/Text/ch1.xhtml",
                    "chapter_title": "第一章",
                    "scroll_ratio": 0.55,
                }
            ).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        urllib.request.urlopen(prog_req).read()

        # 5. list_books 返回 epub_progress
        with urllib.request.urlopen(self._url("/api/books")) as resp:
            books = json.loads(resp.read().decode("utf-8"))["books"]
        hit = next(b for b in books if b["book_key"] == "zlib::ming001")
        self.assertEqual(hit["epub_progress"]["scroll_ratio"], 0.55)
        self.assertEqual(hit["category"], "社会文化")
        self.assertEqual(hit["read_finished"], 1)

        # 6. 重新导入绝不覆盖 manual 分类与 created_at
        req2 = urllib.request.Request(
            self._url(f"/api/import/ebook?{qs}"),
            data=epub_bytes,
            headers={"Content-Type": "application/octet-stream"},
            method="POST",
        )
        with urllib.request.urlopen(req2) as resp:
            re_res = json.loads(resp.read().decode("utf-8"))
        self.assertEqual(re_res["book"]["category"], "社会文化")
        self.assertEqual(re_res["book"]["category_source"], "manual")
        self.assertEqual(re_res["book"]["created_at"], created_at_orig)
        self.assertIn("明朝三百年", re_res["book"]["description"])

        # 7. AI 分类绝不能覆盖 manual 分类
        ai_blocked_req = urllib.request.Request(
            self._url("/api/book/meta"),
            data=json.dumps(
                {"book_key": "zlib::ming001", "category": "文学", "category_source": "ai"}
            ).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        with urllib.request.urlopen(ai_blocked_req) as resp:
            blocked_res = json.loads(resp.read().decode("utf-8"))
        self.assertEqual(blocked_res["book"]["category"], "社会文化")
        self.assertEqual(blocked_res["book"]["category_source"], "manual")

        # 8. AI 分类可更新未分类/清除后的书籍，且重新导入不覆盖 ai 分类
        clear_req = urllib.request.Request(
            self._url("/api/book/meta"),
            data=json.dumps({"book_key": "zlib::ming001", "category": ""}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        urllib.request.urlopen(clear_req).read()
        ai_ok_req = urllib.request.Request(
            self._url("/api/book/meta"),
            data=json.dumps(
                {"book_key": "zlib::ming001", "category": "历史", "category_source": "ai"}
            ).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        with urllib.request.urlopen(ai_ok_req) as resp:
            ai_ok_res = json.loads(resp.read().decode("utf-8"))
        self.assertEqual(ai_ok_res["book"]["category"], "历史")
        self.assertEqual(ai_ok_res["book"]["category_source"], "ai")

        req3 = urllib.request.Request(
            self._url(f"/api/import/ebook?{qs}"),
            data=epub_bytes,
            headers={"Content-Type": "application/octet-stream"},
            method="POST",
        )
        with urllib.request.urlopen(req3) as resp:
            re_ai_res = json.loads(resp.read().decode("utf-8"))
        self.assertEqual(re_ai_res["book"]["category"], "历史")
        self.assertEqual(re_ai_res["book"]["category_source"], "ai")
