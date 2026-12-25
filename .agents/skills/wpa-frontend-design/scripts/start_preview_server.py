#!/usr/bin/env python3
"""Start an isolated, temporary WPA preview server seeded with representative UI fixtures.

Used by `.agents/skills/wpa-frontend-design` so agents can render, inspect, and
screenshot all Web/PWA pages and the Safari Userscript UI via `ego-browser`
without touching any real user database.
"""

from __future__ import annotations

import argparse
import html
import json
import os
import sys
import tempfile
import threading
import time
import urllib.parse
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[4]
SERVER_DIR = REPO_ROOT / "server"
if str(SERVER_DIR) not in sys.path:
    sys.path.insert(0, str(SERVER_DIR))

import wpa_server  # noqa: E402


SAMPLE_PARAGRAPHS = [
    "清晨的海雾沿着礁石缓缓散开，远处的灯塔在淡青色的天幕下收回最后一束暖光。港口边的旧书店刚刚推开木门，风铃轻轻晃动了两下。",
    "林深把昨晚整理好的笔记塞进帆布包里，低头核对了一遍怀表的时间。距离早班渡轮靠岸还有二十五分钟，足够他在街角买一杯热豆浆，再顺手翻完这一卷的最后几页。",
    "真正耐看的排版从来不是堆砌装饰，而是在恰当的行宽、克制的字阶与呼吸感十足的留白之间找到平衡，让视线能够毫不费力地顺着文字一路滑行。",
    "当阳光彻底穿过薄云落在纸面上时，汽笛声恰好从海湾那头传来。他合上书页，沿着石板路向码头走去。",
]

SAMPLE_VOCAB_ITEMS = [
    {
        "word": "concentric",
        "level": "CET6",
        "phonetic": "kənˈsentrɪk",
        "usphone": "kənˈsentrɪk",
        "ukphone": "kənˈsentrɪk",
        "meanings": [
            {"pos": "adj.", "cn": "同心的；共轴的（嵌套圆角保持几何和谐）"},
        ],
        "summary": "adj. 同心的；共轴的",
        "example_en": "Nested rounded containers should share concentric corner radii proportional to their padding.",
        "example_zh": "嵌套的圆角容器应当保持与内边距成比例的同心圆角半径。",
    },
    {
        "word": "hierarchy",
        "level": "CET6",
        "phonetic": "ˈhaɪərɑːrki",
        "usphone": "ˈhaɪərɑːrki",
        "ukphone": "ˈhaɪərɑːki",
        "meanings": [
            {"pos": "n.", "cn": "层级体系；视觉层次；等级制度"},
        ],
        "summary": "n. 层级体系；视觉层次",
        "example_en": "Clear visual hierarchy helps readers scan key actions at a single glance.",
        "example_zh": "清晰的视觉层级有助于读者一眼扫过便锁定核心操作。",
    },
    {
        "word": "resilient",
        "level": "CET6",
        "phonetic": "rɪˈzɪliənt",
        "usphone": "rɪˈzɪliənt",
        "ukphone": "rɪˈzɪliənt",
        "meanings": [
            {"pos": "adj.", "cn": "有弹性的；适应力强的；能迅速恢复的"},
        ],
        "summary": "adj. 有弹性的；适应力强的",
        "example_en": "An adaptive layout remains resilient across compact phones and regular tablet windows.",
        "example_zh": "自适应布局在紧凑手机屏幕与常规平板窗口之间都能保持稳健。",
    },
    {
        "word": "margin",
        "level": "CET4",
        "phonetic": "ˈmɑːrdʒɪn",
        "usphone": "ˈmɑːrdʒɪn",
        "ukphone": "ˈmɑːdʒɪn",
        "meanings": [
            {"pos": "n.", "cn": "页边留白；边距；余地"},
        ],
        "summary": "n. 页边留白；边距；余地",
        "example_en": "Generous margins and safe-area insets prevent controls from colliding with screen edges.",
        "example_zh": "充裕的页边距与安全区内缩可以防止控件与屏幕边缘发生碰撞。",
    },
]


def render_userscript_preview_html() -> str:
    paras = "".join(f"<p>{html.escape(p)}</p>" for p in SAMPLE_PARAGRAPHS * 2)
    return f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
  <meta property="og:novel:book_name" content="海盐与灯塔手记">
  <title>第一章 晨雾与海湾 - 海盐与灯塔手记</title>
</head>
<body>
  <div class="bread"><a href="/book/1001/">海盐与灯塔手记</a></div>
  <article id="content" class="chapter-body">
    <h1>第一章 晨雾与海湾</h1>
    {paras}
  </article>
  <div class="page1">
    <a href="#prev" rel="prev">上一章</a>
    <a href="/book/1001/" rel="contents">目录</a>
    <a href="#next" rel="next">下一章</a>
  </div>
  <script src="/__design_preview__/userscript.js"></script>
</body>
</html>"""


def seed_preview_data(store, vocab_store) -> dict[str, str]:
    book1_catalog = "https://example.com/book/1001/"
    ch1_url = "https://example.com/book/1001/1.html"
    ch2_url = "https://example.com/book/1001/2.html"
    ch3_url = "https://example.com/book/1001/3.html"
    text_body = "\n".join(SAMPLE_PARAGRAPHS * 3)

    res1 = store.upsert_progress(
        book_title="海盐与灯塔手记：长标题多行换行与视觉层级压力测试卷",
        chapter_title="第1章 晨雾与海湾",
        chapter_url=ch1_url,
        site_name="69书吧",
        catalog_url=book1_catalog,
        content_text=text_body,
        next_url=ch2_url,
    )
    book1_key = res1["book_key"]
    store.upsert_progress(
        book_title="海盐与灯塔手记：长标题多行换行与视觉层级压力测试卷",
        chapter_title="第2章 石板路与旧书店",
        chapter_url=ch2_url,
        site_name="69书吧",
        catalog_url=book1_catalog,
        book_key=book1_key,
        content_text=text_body,
        prev_url=ch1_url,
        next_url=ch3_url,
    )
    store.upsert_progress(
        book_title="海盐与灯塔手记：长标题多行换行与视觉层级压力测试卷",
        chapter_title="第3章 远航汽笛",
        chapter_url=ch3_url,
        site_name="69书吧",
        catalog_url=book1_catalog,
        book_key=book1_key,
        content_text=text_body,
        prev_url=ch2_url,
        cache_only=True,
    )
    store.toggle_pin(book1_key)

    # 第二本书：已囤完状态（末章无 next_url）
    b2_cat = "https://example.com/book/2002/"
    b2_u1 = "https://example.com/book/2002/1.html"
    b2_u2 = "https://example.com/book/2002/2.html"
    res2 = store.upsert_progress(
        book_title="极简排版笔记",
        chapter_title="第一章 栅格与留白",
        chapter_url=b2_u1,
        site_name="全本小说网",
        catalog_url=b2_cat,
        content_text=text_body,
        next_url=b2_u2,
    )
    store.upsert_progress(
        book_title="极简排版笔记",
        chapter_title="终章 同心几何",
        chapter_url=b2_u2,
        site_name="全本小说网",
        catalog_url=b2_cat,
        book_key=res2["book_key"],
        content_text=text_body,
        prev_url=b2_u1,
        next_url="",
        cache_only=True,
    )

    # 第三本书：仅书签未缓存章节
    store.upsert_progress(
        book_title="远山夜雨录",
        chapter_title="第十四章 渡口重逢",
        chapter_url="https://example.com/book/3003/14.html",
        site_name="笔趣阁",
        catalog_url="https://example.com/book/3003/",
    )

    # 注入四六级单词样本并标记部分已学/已掌握
    vocab_store.seed_items(SAMPLE_VOCAB_ITEMS)
    w1 = vocab_store.draw_new_word_only()
    w2 = vocab_store.draw_new_word_only()
    _ = vocab_store.draw_new_word_only()
    if w1:
        vocab_store.set_mastered(int(w1["id"]), True)
    _ = w2

    return {
        "book_key": book1_key,
        "chapter_url": ch2_url,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Start isolated WPA UI preview server.")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=0, help="0 picks an ephemeral free port.")
    parser.add_argument("--ready-file", default="", help="Optional JSON output path once listening.")
    parser.add_argument("--max-seconds", type=int, default=180, help="Auto-shutdown timeout.")
    args = parser.parse_args()

    with tempfile.TemporaryDirectory(prefix="wpa_design_preview_") as tmpdir:
        db_path = os.path.join(tmpdir, "preview_wpa.db")
        vocab_db_path = os.path.join(tmpdir, "preview_vocab.db")
        script_path = str(REPO_ROOT / "userscript" / "wpa-reader.user.js")

        server, store = wpa_server.create_server(
            args.host,
            args.port,
            db_path,
            script_path,
            vocab_db_path=vocab_db_path,
            vocab_seed_path="",
            start_scheduler=False,
        )

        # Extend handler with /__design_preview__/userscript for Shadow DOM userscript live QA
        orig_handler_cls = server.RequestHandlerClass

        class PreviewHandler(orig_handler_cls):
            def do_GET(self):
                parsed = urllib.parse.urlparse(self.path)
                if parsed.path == "/__design_preview__/userscript":
                    self._send_html(200, render_userscript_preview_html())
                    return
                if parsed.path == "/__design_preview__/userscript.js":
                    js_bytes = Path(script_path).read_bytes()
                    self._send_bytes(200, js_bytes, "application/javascript; charset=utf-8")
                    return
                super().do_GET()

            def log_message(self, fmt, *log_args):
                return

        server.RequestHandlerClass = PreviewHandler
        seeded = seed_preview_data(store, server.vocab_store)

        actual_port = server.server_address[1]
        base_url = f"http://{args.host}:{actual_port}"
        info = {
            "pid": os.getpid(),
            "port": actual_port,
            "base_url": base_url,
            "book_key": seeded["book_key"],
            "chapter_url": seeded["chapter_url"],
            "routes": {
                "bookshelf": f"{base_url}/",
                "toc": f"{base_url}/book?" + urllib.parse.urlencode({"key": seeded["book_key"]}),
                "reader": f"{base_url}/cache?" + urllib.parse.urlencode({"url": seeded["chapter_url"]}),
                "vocab": f"{base_url}/vocab",
                "not_found": f"{base_url}/book?key=nonexistent_preview_book",
                "userscript": f"{base_url}/__design_preview__/userscript",
            },
        }

        if args.ready_file:
            ready_path = Path(args.ready_file)
            ready_path.parent.mkdir(parents=True, exist_ok=True)
            ready_path.write_text(json.dumps(info, ensure_ascii=False, indent=2), encoding="utf-8")

        print(json.dumps(info, ensure_ascii=False), flush=True)

        timer = threading.Timer(max(5, args.max_seconds), server.shutdown)
        timer.daemon = True
        timer.start()

        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
        finally:
            timer.cancel()
            server.server_close()
            server.vocab_store.close()
            store.close()
            time.sleep(0.05)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
