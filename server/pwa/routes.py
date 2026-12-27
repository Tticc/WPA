"""PWA 网页路由分发（独立于核心 JSON API）。"""

import urllib.parse

from bookshelf_store import is_safe_http_url

from .assets_loader import (
    BASE_THEME_CSS,
    OFFLINE_IDB_SCRIPT,
    PWA_META_COMMON,
    PWA_STANDALONE_NAV_SCRIPT,
    PWA_THEME_COLOR_AUTO,
)
from .icons import build_manifest_dict, get_app_icon_png
from .pages import (
    render_book_toc_html,
    render_bookshelf_html,
    render_cached_chapter_html,
    render_not_found_html,
)


def handle_pwa_get(
    handler,
    parsed,
    qs: dict,
    *,
    store,
    vocab_store,
    vocab_module,
    service_worker_js: str,
    head_only: bool = False,
) -> bool:
    if parsed.path in ("/", "/index.html"):
        q = qs.get("q", [""])[0]
        notice = qs.get("notice", [""])[0]
        books = store.list_books(q)
        handler._send_html(200, render_bookshelf_html(books, q, notice), head_only=head_only)
        return True

    if parsed.path == "/manifest.json":
        handler._send_json(
            200,
            build_manifest_dict(),
            head_only=head_only,
            content_type="application/manifest+json; charset=utf-8",
            extra_headers={"Cache-Control": "no-cache"},
        )
        return True

    if parsed.path == "/sw.js":
        handler._send_bytes(
            200,
            service_worker_js.encode("utf-8"),
            "application/javascript; charset=utf-8",
            extra_headers={
                "Cache-Control": "no-cache",
                "Service-Worker-Allowed": "/",
            },
            head_only=head_only,
        )
        return True

    if parsed.path == "/cache-shell":
        handler._send_html(
            200,
            render_cached_chapter_html({}, is_shell=True),
            head_only=head_only,
        )
        return True

    if parsed.path in ("/apple-touch-icon.png", "/icon-192.png", "/icon-512.png"):
        size_map = {
            "/apple-touch-icon.png": 180,
            "/icon-192.png": 192,
            "/icon-512.png": 512,
        }
        png_data = get_app_icon_png(size_map[parsed.path])
        handler._send_bytes(
            200,
            png_data,
            "image/png",
            extra_headers={"Cache-Control": "public, max-age=86400"},
            head_only=head_only,
        )
        return True

    if parsed.path == "/read":
        book_key = qs.get("key", [""])[0]
        target = store.resolve_read_target(book_key)
        if not target:
            handler._send_html(404, render_not_found_html("未找到该书籍"), head_only=head_only)
            return True
        if (target.get("book") or {}).get("book_format") == "epub":
            handler._send_html(
                200,
                render_not_found_html("该书籍为原版 EPUB 格式，请在 iOS App 中打开阅读", clear_last_view=False),
                head_only=head_only,
            )
            return True
        if target["mode"] == "cache" and target.get("url"):
            loc = "/cache?" + urllib.parse.urlencode({"url": target["url"]})
            handler._send_redirect(302, loc)
            return True
        if target.get("url") and is_safe_http_url(target["url"]):
            handler._send_redirect(302, target["url"])
            return True
        handler._send_redirect(302, "/book?" + urllib.parse.urlencode({"key": book_key}))
        return True

    if parsed.path == "/book":
        book_key = qs.get("key", [""])[0]
        desc = qs.get("desc", ["0"])[0] == "1"
        q = qs.get("q", [""])[0]
        try:
            page = int(qs.get("page", ["1"])[0])
        except ValueError:
            page = 1
        try:
            page_size = int(qs.get("size", ["50"])[0])
        except ValueError:
            page_size = 50
        book = store.get_book(book_key)
        if not book:
            handler._send_html(404, render_not_found_html("未找到该书籍"), head_only=head_only)
            return True
        page_data = store.list_cached_chapters_page(
            book_key,
            page=page,
            page_size=page_size,
            desc=desc,
            query=q,
            current_url=book.get("chapter_url") or "",
        )
        handler._send_html(
            200,
            render_book_toc_html(book, page_data, desc=desc, query=q),
            head_only=head_only,
        )
        return True

    if parsed.path == "/cache":
        ch_url = qs.get("url", [""])[0]
        should_sync = qs.get("sync", ["1"])[0].lower() not in ("0", "false", "no")
        row, prev_cached, next_cached = store.get_cached_chapter_with_neighbors(ch_url)
        if not row:
            handler._send_html(404, render_not_found_html("未找到该章节的离线缓存"), head_only=head_only)
            return True
        if not head_only and should_sync:
            store.update_reading_progress(
                row["book_key"], row["chapter_title"], row["chapter_url"]
            )
        handler._send_html(
            200,
            render_cached_chapter_html(row, prev_cached, next_cached),
            head_only=head_only,
        )
        return True

    if parsed.path == "/vocab":
        seq_raw = qs.get("seq", [""])[0]
        mode_raw = qs.get("mode", [""])[0]
        try:
            seq_val = int(seq_raw) if seq_raw else None
        except ValueError:
            seq_val = None
        html_body = vocab_module.render_vocab_html(
            vocab_store=vocab_store,
            base_theme_css=BASE_THEME_CSS,
            pwa_meta_common=PWA_META_COMMON,
            pwa_theme_color_auto=PWA_THEME_COLOR_AUTO,
            offline_idb_script=OFFLINE_IDB_SCRIPT,
            pwa_standalone_nav_script=PWA_STANDALONE_NAV_SCRIPT,
            initial_seq=seq_val,
            initial_mode=mode_raw,
        )
        handler._send_html(200, html_body, head_only=head_only)
        return True

    return False


def handle_pwa_post(handler, parsed, params: dict, *, store) -> bool:
    if parsed.path == "/pin":
        book_key = str(params.get("book_key") or "")
        if book_key:
            store.toggle_pin(book_key)
        handler._send_redirect(303, "/")
        return True

    if parsed.path == "/delete":
        book_key = str(params.get("book_key") or "")
        if book_key:
            store.delete_book(book_key)
        handler._send_redirect(303, "/")
        return True

    if parsed.path == "/cache/delete":
        ch_url = str(params.get("chapter_url") or "")
        book_key = str(params.get("book_key") or "")
        if ch_url:
            book_key = store.delete_cached_chapter(ch_url) or book_key
        elif book_key:
            store.clear_book_cache(book_key)
        if book_key:
            handler._send_redirect(303, "/book?" + urllib.parse.urlencode({"key": book_key}))
        else:
            handler._send_redirect(303, "/")
        return True

    return False
