#!/usr/bin/env python3
"""
WPA (Wenc's Personal Agent) - 个人工作台服务端（书架、词库、VPS 监控与多章离线缓存）
仅依赖 Python 标准库（http.server + sqlite3），默认监听 Tailscale 内网地址 100.73.31.5:8090。
Web/PWA 网页端拆分在同目录 `pwa/` 包中，数据存储与 WebPush 分别位于 `bookshelf_store.py` 和 `web_push.py`。
"""

import argparse
import base64
import gzip
import ipaddress
import json
import os
import sys
import tempfile
import threading
import urllib.parse
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

_THIS_DIR = os.path.dirname(os.path.abspath(__file__))
if _THIS_DIR not in sys.path:
    sys.path.insert(0, _THIS_DIR)

import bark_notifier as bark_module  # noqa: E402
import ebook_importer  # noqa: E402
import epub_routes  # noqa: E402
import pwa  # noqa: E402
import reading_routes  # noqa: E402
import vocab_module  # noqa: E402
import vps_monitor  # noqa: E402
from bookshelf_store import (  # noqa: E402
    BookshelfStore,
    build_cache_payload,
    canonicalize_chapter_url,
    extract_chapter_number,
    is_safe_http_url,
)
from pwa import (  # noqa: E402
    format_wan_words,
    render_not_found_html,
    render_sync_result_html,
)
from web_push import (  # noqa: E402
    DEFAULT_VAPID_PATH,
    DEFAULT_VAPID_SUBJECT,
    WebPushManager,
)

DEFAULT_HOST = os.environ.get("WPA_HOST", "100.73.31.5")
DEFAULT_PORT = int(os.environ.get("WPA_PORT", "8090"))
DEFAULT_DB = os.environ.get("WPA_DB", "/opt/wpa/wpa.db")
DEFAULT_SCRIPT_PATH = os.environ.get(
    "WPA_SCRIPT_PATH", "/opt/wpa/wpa-reader.user.js"
)


def make_handler(
    store: BookshelfStore,
    script_path: str,
    push_manager: WebPushManager | None = None,
    vocab_store: vocab_module.VocabStore | None = None,
    bark_notifier: bark_module.BarkNotifier | None = None,
    enable_pwa_push: bool = False,
):
    if push_manager is None:
        default_vapid = DEFAULT_VAPID_PATH
        if not default_vapid and getattr(store, "db_path", "") not in ("", ":memory:"):
            default_vapid = os.path.join(
                os.path.dirname(os.path.abspath(store.db_path)), "vapid.json"
            )
        push_manager = WebPushManager(default_vapid)
    if vocab_store is None:
        if getattr(store, "db_path", "") not in ("", ":memory:"):
            vdb = os.path.join(
                os.path.dirname(os.path.abspath(store.db_path)), "vocab.db"
            )
        else:
            vdb = ":memory:"
        vocab_store = vocab_module.VocabStore(vdb)
    if bark_notifier is None:
        bark_notifier = bark_module.BarkNotifier(store=store)

    import_semaphore = threading.Semaphore(1)

    class BookshelfHandler(BaseHTTPRequestHandler):
        timeout = 15

        def _send_bytes(self, status: int, data: bytes, content_type: str, extra_headers=None, head_only=False):
            headers = dict(extra_headers or {})
            accept_enc = (self.headers.get("Accept-Encoding") or "").lower()
            is_binary_image = content_type.startswith("image/")
            if (
                not is_binary_image
                and "gzip" in accept_enc
                and len(data) >= 512
                and "Content-Encoding" not in headers
            ):
                data = gzip.compress(data, compresslevel=6)
                headers["Content-Encoding"] = "gzip"
                headers["Vary"] = "Accept-Encoding"
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(data)))
            if not any(k.lower() == "cache-control" for k in headers):
                self.send_header("Cache-Control", "no-store")
            for k, v in headers.items():
                self.send_header(k, v)
            self.end_headers()
            if not head_only:
                self.wfile.write(data)

        def _send_html(self, status: int, body: str, head_only=False):
            self._send_bytes(
                status,
                body.encode("utf-8"),
                "text/html; charset=utf-8",
                extra_headers={"Cache-Control": "no-cache"},
                head_only=head_only,
            )

        def _send_json(
            self,
            status: int,
            obj: dict,
            head_only=False,
            compact=False,
            content_type="application/json; charset=utf-8",
            extra_headers=None,
        ):
            text = (
                json.dumps(obj, ensure_ascii=False, separators=(",", ":"))
                if compact
                else json.dumps(obj, ensure_ascii=False)
            )
            hdrs = {"Access-Control-Allow-Origin": "*"}
            if extra_headers:
                hdrs.update(extra_headers)
            self._send_bytes(
                status,
                text.encode("utf-8"),
                content_type,
                extra_headers=hdrs,
                head_only=head_only,
            )

        def _send_redirect(self, status: int, location: str):
            self.send_response(status)
            self.send_header("Location", location)
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", "0")
            self.end_headers()

        def _decode_form_bytes(self, val: str) -> str:
            raw_bytes = urllib.parse.unquote_to_bytes(val.replace("+", " "))
            for enc in ("utf-8", "gb18030", "big5"):
                try:
                    return raw_bytes.decode(enc)
                except UnicodeDecodeError:
                    continue
            return raw_bytes.decode("utf-8", "replace")

        def _read_post_params(self) -> dict:
            length = int(self.headers.get("Content-Length", "0") or "0")
            if length <= 0 or length > 2 * 1024 * 1024:
                return {}
            raw_bytes = self.rfile.read(length)
            ctype = (self.headers.get("Content-Type") or "").lower()
            if "application/json" in ctype:
                try:
                    data = json.loads(raw_bytes.decode("utf-8", "replace"))
                    return data if isinstance(data, dict) else {}
                except Exception:
                    return {}
            raw_text = raw_bytes.decode("latin-1")
            out = {}
            for pair in raw_text.split("&"):
                if not pair:
                    continue
                if "=" in pair:
                    k_raw, v_raw = pair.split("=", 1)
                else:
                    k_raw, v_raw = pair, ""
                out[self._decode_form_bytes(k_raw)] = self._decode_form_bytes(v_raw)

            if "payload_b64" in out and out["payload_b64"]:
                try:
                    decoded = base64.b64decode(out["payload_b64"]).decode("utf-8")
                    data = json.loads(decoded)
                    if isinstance(data, dict):
                        return data
                except Exception:
                    pass
            return out

        def do_OPTIONS(self):
            self.send_response(204)
            self.send_header("Access-Control-Allow-Origin", "*")
            self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
            self.send_header("Access-Control-Allow-Headers", "Content-Type")
            self.end_headers()

        def do_HEAD(self):
            self._handle_get(head_only=True)

        def do_GET(self):
            self._handle_get(head_only=False)

        def _handle_get(self, head_only=False):
            parsed = urllib.parse.urlparse(self.path)
            qs = urllib.parse.parse_qs(parsed.query)

            if pwa.handle_pwa_get(
                self,
                parsed,
                qs,
                store=store,
                vocab_store=vocab_store,
                vocab_module=vocab_module,
                service_worker_js=pwa.SERVICE_WORKER_JS,
                head_only=head_only,
            ):
                return

            if parsed.path == "/api/books":
                q = qs.get("q", [""])[0]
                self._send_json(200, {"ok": True, "books": store.list_books(q)}, head_only=head_only)
                return

            if parsed.path == "/api/read-target":
                book_key = qs.get("key", [""])[0]
                target = store.resolve_read_target(book_key)
                if not target:
                    self._send_json(404, {"ok": False, "error": "not found"}, head_only=head_only)
                    return
                self._send_json(
                    200,
                    {
                        "ok": True,
                        "mode": target["mode"],
                        "url": target.get("url") or "",
                        "book_key": book_key,
                    },
                    head_only=head_only,
                )
                return

            if epub_routes.handle_epub_get(self, parsed, qs, store=store, head_only=head_only):
                return

            if parsed.path == "/api/book":
                book_key = qs.get("key", [""])[0]
                lite = qs.get("lite", [""])[0].lower() in ("1", "true", "yes")
                book = store.get_book(book_key)
                if lite:
                    links = store.list_cached_chapter_links(book_key) if book else []
                    self._send_json(
                        200,
                        {"ok": True, "exists": bool(book), "count": len(links), "links": links},
                        head_only=head_only,
                        compact=True,
                    )
                    return
                if not book:
                    self._send_json(404, {"ok": False, "error": "not found"}, head_only=head_only)
                    return
                chapters = store.list_cached_chapters(book_key, desc=False)
                self._send_json(200, {"ok": True, "book": book, "chapters": chapters}, head_only=head_only)
                return

            if parsed.path == "/api/vps":
                # Only on loopback / Tailscale listeners, without the bookshelf's wildcard CORS.
                host = ipaddress.ip_address(self.server.server_address[0])
                if not (host.is_loopback or host in ipaddress.ip_network("100.64.0.0/10")):
                    self.send_error(403)
                    return
                try:
                    payload = vps_monitor.snapshot()
                    status = 200
                except (OSError, ValueError, KeyError, IndexError, ZeroDivisionError):
                    payload = {"error": "无法读取主机指标"}
                    status = 503
                self._send_bytes(
                    status,
                    json.dumps(payload).encode("utf-8"),
                    "application/json; charset=utf-8",
                    head_only=head_only,
                )
                return

            if parsed.path == "/health":
                self._send_json(200, {"ok": True}, head_only=head_only)
                return

            if parsed.path == "/api/push/status":
                pub_key = ""
                if push_manager.is_supported:
                    try:
                        pub_key = push_manager.get_public_key()
                    except Exception:
                        pub_key = ""
                bark_cfg = bark_notifier.get_public_config()
                self._send_json(
                    200,
                    {
                        "ok": True,
                        "supported": push_manager.is_supported,
                        "public_key": pub_key,
                        "subscription_count": store.count_push_subscriptions(),
                        "pwa_push_disabled": not enable_pwa_push,
                        "bark_configured": bark_cfg["configured"],
                        "bark_enabled": bark_cfg["enabled"],
                        "bark_active": bark_cfg["active"],
                        "bark_server": bark_cfg["bark_server"],
                        "bark_key_masked": bark_cfg["bark_key_masked"],
                    },
                    head_only=head_only,
                )
                return

            if parsed.path == "/api/bark/config":
                self._send_json(
                    200,
                    {"ok": True, **bark_notifier.get_public_config()},
                    head_only=head_only,
                )
                return

            if parsed.path == "/api/vocab/list":
                try:
                    page = int(qs.get("page", ["1"])[0])
                except ValueError:
                    page = 1
                try:
                    size = int(qs.get("size", ["10"])[0])
                except ValueError:
                    size = 10
                desc = qs.get("desc", ["0"])[0] == "1"
                q = qs.get("q", [""])[0]
                mf = qs.get("filter", ["all"])[0]
                list_data = vocab_store.list_learned_words(
                    page=page, page_size=size, desc=desc, query=q, mastered_filter=mf
                )
                self._send_json(
                    200,
                    {
                        "ok": True,
                        "list_data": list_data,
                        "stats": vocab_store.get_stats(),
                        "latest_word": vocab_store.get_word(),
                    },
                    head_only=head_only,
                )
                return

            if parsed.path == "/api/vocab/word":
                seq_raw = qs.get("seq", [""])[0]
                id_raw = qs.get("id", [""])[0]
                w_raw = qs.get("word", [""])[0]
                try:
                    seq_val = int(seq_raw) if seq_raw else None
                except ValueError:
                    seq_val = None
                try:
                    id_val = int(id_raw) if id_raw else None
                except ValueError:
                    id_val = None
                word_obj = vocab_store.get_word(seq=seq_val, word_id=id_val, word=w_raw)
                if not word_obj:
                    self._send_json(404, {"ok": False, "error": "word not found"}, head_only=head_only)
                    return
                self._send_json(200, {"ok": True, "word": word_obj}, head_only=head_only)
                return

            if parsed.path == "/api/cache":
                ch_url = qs.get("url", [""])[0]
                should_sync = qs.get("sync", ["1"])[0].lower() not in ("0", "false", "no")
                row, prev_cached, next_cached = store.get_cached_chapter_with_neighbors(ch_url)
                if not row:
                    self._send_json(404, {"ok": False, "error": "not found"}, head_only=head_only)
                    return
                if not head_only and should_sync:
                    store.update_reading_progress(
                        row["book_key"], row["chapter_title"], row["chapter_url"]
                    )
                self._send_json(
                    200,
                    build_cache_payload(row, prev_cached, next_cached),
                    head_only=head_only,
                    compact=True,
                )
                return

            if parsed.path == "/api/cache/batch":
                ch_url = qs.get("url", [""])[0]
                include_start = qs.get("include_start", ["1"])[0].lower() not in ("0", "false", "no")
                should_sync = qs.get("sync", ["0"])[0].lower() in ("1", "true", "yes")
                try:
                    count = int(qs.get("count", ["10"])[0])
                except ValueError:
                    count = 10
                items = store.get_cached_chapters_batch(
                    ch_url, count=count, include_start=include_start
                )
                if not items:
                    self._send_json(404, {"ok": False, "error": "not found"}, head_only=head_only)
                    return
                if not head_only and should_sync:
                    first = items[0]
                    store.update_reading_progress(
                        first["book_key"], first["chapter_title"], first["chapter_url"]
                    )
                self._send_json(
                    200,
                    {"ok": True, "count": len(items), "chapters": items},
                    head_only=head_only,
                    compact=True,
                )
                return

            if parsed.path in ("/script", "/wpa-reader.user.js"):
                if not os.path.isfile(script_path):
                    self._send_html(
                        404,
                        render_not_found_html("脚本文件未部署", clear_last_view=False),
                        head_only=head_only,
                    )
                    return
                with open(script_path, "rb") as f:
                    data = f.read()
                self._send_bytes(
                    200,
                    data,
                    "application/javascript; charset=utf-8",
                    extra_headers={
                        "Content-Disposition": 'attachment; filename="wpa-reader.user.js"'
                    },
                    head_only=head_only,
                )
                return

            if parsed.path == "/sync":
                params = {k: v[0] for k, v in qs.items()}
                self._process_sync(params, want_json=False)
                return

            self.send_error(404)

        def do_POST(self):
            parsed = urllib.parse.urlparse(self.path)
            if parsed.path == "/api/import/ebook":
                self._handle_import_ebook(parsed)
                return
            params = self._read_post_params()

            if parsed.path in ("/sync", "/api/sync"):
                want_json = parsed.path == "/api/sync" or (
                    "application/json" in (self.headers.get("Content-Type") or "").lower()
                )
                self._process_sync(params, want_json=want_json)
                return

            if parsed.path == "/api/progress":
                book_key = str(params.get("book_key") or "")
                chapter_title = str(params.get("chapter_title") or "")
                chapter_url = str(params.get("chapter_url") or "")
                if not book_key or not is_safe_http_url(chapter_url):
                    self._send_json(400, {"ok": False, "error": "invalid progress params"})
                    return
                updated = store.update_reading_progress(book_key, chapter_title, chapter_url)
                if not updated:
                    self._send_json(404, {"ok": False, "error": "book not found"})
                    return
                self._send_json(200, {"ok": True, "book_key": book_key, "chapter_url": chapter_url})
                return

            if parsed.path == "/api/book/meta":
                book_key = str(params.get("book_key") or "").strip()
                if not book_key:
                    self._send_json(400, {"ok": False, "error": "missing book_key"})
                    return
                category = params.get("category") if "category" in params else None
                if category is not None:
                    category = str(category)
                category_source = params.get("category_source")
                if category_source is not None:
                    category_source = str(category_source)
                read_finished = None
                if "read_finished" in params:
                    raw_rf = params.get("read_finished")
                    if isinstance(raw_rf, bool):
                        read_finished = raw_rf
                    elif isinstance(raw_rf, (int, float)):
                        read_finished = bool(raw_rf)
                    else:
                        read_finished = str(raw_rf).strip().lower() in ("1", "true", "yes")
                book = store.update_book_meta(
                    book_key=book_key,
                    category=category,
                    read_finished=read_finished,
                    category_source=category_source,
                )
                if not book:
                    self._send_json(404, {"ok": False, "error": "book not found"})
                    return
                self._send_json(200, {"ok": True, "book": book})
                return

            if parsed.path == "/api/push/subscribe":
                sub = params.get("subscription")
                if not isinstance(sub, dict):
                    sub = params
                keys = sub.get("keys") if isinstance(sub.get("keys"), dict) else {}
                endpoint = str(sub.get("endpoint") or "")
                p256dh = str(keys.get("p256dh") or sub.get("p256dh") or "")
                auth = str(keys.get("auth") or sub.get("auth") or "")
                ua = str(self.headers.get("User-Agent") or "")
                try:
                    store.upsert_push_subscription(endpoint, p256dh, auth, user_agent=ua)
                except ValueError:
                    self._send_json(400, {"ok": False, "error": "invalid push subscription"})
                    return
                self._send_json(
                    200,
                    {
                        "ok": True,
                        "subscription_count": store.count_push_subscriptions(),
                    },
                )
                return

            if parsed.path == "/api/push/unsubscribe":
                endpoint = str(params.get("endpoint") or "")
                if not endpoint:
                    self._send_json(400, {"ok": False, "error": "missing endpoint"})
                    return
                removed = store.delete_push_subscription(endpoint)
                self._send_json(
                    200,
                    {
                        "ok": True,
                        "removed": removed,
                        "subscription_count": store.count_push_subscriptions(),
                    },
                )
                return

            if parsed.path == "/api/bark/config":
                bark_server = params.get("bark_server")
                bark_key = params.get("bark_key")
                default_group = params.get("default_group") or params.get("group")
                clear_key = params.get("clear_key") in (True, 1, "1", "true", "True")
                if clear_key:
                    bark_key = ""
                elif bark_key is not None and str(bark_key).strip() == "":
                    bark_key = None
                enabled_raw = params.get("enabled")
                enabled_val = None
                if enabled_raw is not None:
                    enabled_val = enabled_raw in (True, 1, "1", "true", "True")
                cfg = bark_notifier.save_config(
                    bark_server=str(bark_server) if bark_server is not None else None,
                    bark_key=str(bark_key) if bark_key is not None else None,
                    enabled=enabled_val,
                    default_group=str(default_group) if default_group is not None else None,
                )
                self._send_json(200, {"ok": True, **cfg})
                return

            if parsed.path in ("/api/bark/test", "/api/notify/bark"):
                is_test = parsed.path == "/api/bark/test"
                title = str(params.get("title") or ("WPA · Bark 推送已打通" if is_test else ""))
                body = str(
                    params.get("body")
                    or ("点击此通知可直接跳回「WPA」App" if is_test else "")
                )
                target_url = str(params.get("url") or ("wpa://bookshelf" if is_test else ""))
                group = str(params.get("group") or "")
                icon = str(params.get("icon") or "")
                sound = str(params.get("sound") or "")
                level = str(params.get("level") or "")
                ttl_raw = params.get("ttl")
                try:
                    ttl_val = int(ttl_raw) if ttl_raw not in (None, "") else None
                except (TypeError, ValueError):
                    ttl_val = None
                res = bark_notifier.send(
                    title=title,
                    body=body,
                    url=target_url,
                    group=group,
                    icon=icon,
                    sound=sound,
                    level=level,
                    ttl=ttl_val,
                )
                self._send_json(200 if res.get("ok") else 400, res)
                return

            if parsed.path == "/api/push/test":
                web_ok = bool(enable_pwa_push and push_manager.is_supported)
                bark_ok = bark_notifier.is_active
                if not web_ok and not bark_ok:
                    self._send_json(
                        400 if bark_notifier.is_configured else 503,
                        {"ok": False, "error": "已停止向 PWA 推送，且 Bark 未配置或未启用"},
                    )
                    return
                title = str(params.get("title") or "WPA · 测试通知")
                body = str(params.get("body") or "通知通道已打通，点击可直达 WPA！")
                target_url = str(params.get("url") or "/")
                endpoint = str(params.get("endpoint") or "")
                res = (
                    push_manager.send_to_subscriptions(
                        store,
                        title=title,
                        body=body,
                        url=target_url,
                        tag="ncr-test",
                        endpoint=endpoint,
                    )
                    if web_ok
                    else {"ok": False, "total": 0, "sent": 0, "failed": 0, "removed": 0}
                )
                if bark_ok:
                    bark_url = str(params.get("bark_url") or "")
                    if not bark_url:
                        bark_url = target_url if target_url.startswith("wpa://") else "wpa://bookshelf"
                    bark_res = bark_notifier.send(title=title, body=body, url=bark_url)
                    res["bark"] = bark_res
                    if bark_res.get("ok"):
                        res["ok"] = True
                status = 200 if (res.get("total", 0) > 0 or res.get("ok")) else 400
                self._send_json(status, res)
                return

            if parsed.path == "/api/vocab/draw":
                word_obj = vocab_store.draw_new_word_only()
                if not word_obj:
                    self._send_json(404, {"ok": False, "error": "no unlearned words left"})
                    return
                self._send_json(
                    200,
                    {"ok": True, "word": word_obj, "stats": vocab_store.get_stats()},
                )
                return

            if parsed.path == "/api/vocab/master":
                try:
                    word_id = int(params.get("id") or 0)
                except (TypeError, ValueError):
                    word_id = 0
                mastered = params.get("mastered") in (True, 1, "1", "true", "True")
                if word_id <= 0:
                    self._send_json(400, {"ok": False, "error": "invalid word id"})
                    return
                word_obj = vocab_store.set_mastered(word_id, mastered)
                if not word_obj:
                    self._send_json(404, {"ok": False, "error": "word not found"})
                    return
                self._send_json(
                    200,
                    {"ok": True, "word": word_obj, "stats": vocab_store.get_stats()},
                )
                return

            if parsed.path == "/api/vocab/schedule":
                enabled = params.get("enabled") in (True, 1, "1", "true", "True")
                vocab_store.set_schedule_enabled(enabled)
                self._send_json(
                    200,
                    {
                        "ok": True,
                        "schedule_enabled": vocab_store.is_schedule_enabled(),
                    },
                )
                return

            if parsed.path == "/api/vocab/push-now":
                has_web_push = bool(enable_pwa_push and push_manager.is_supported and store.count_push_subscriptions() > 0)
                has_bark = bool(bark_notifier.is_active)
                if not has_web_push and not has_bark:
                    if not bark_notifier.is_configured:
                        self._send_json(503, {"ok": False, "error": "已停用 PWA 推送，请先配置 Bark"})
                    else:
                        self._send_json(400, {"ok": False, "error": "Bark 推送未开启"})
                    return
                pair = vocab_store.draw_daily_pair(force=True)
                res = vocab_module.dispatch_vocab_pair_push(
                    vocab_store,
                    store,
                    push_manager,
                    pair,
                    bark_notifier=bark_notifier,
                    enable_web_push=enable_pwa_push,
                )
                res["stats"] = vocab_store.get_stats()
                self._send_json(200 if res.get("ok") else 400, res)
                return

            if epub_routes.handle_epub_post(self, parsed, params, store=store):
                return

            if reading_routes.handle_reading_post(self, parsed, params, store=store):
                return

            if pwa.handle_pwa_post(self, parsed, params, store=store):
                return

            self.send_error(404)

        def _process_sync(self, params: dict, want_json: bool):
            chapter_url = str(params.get("chapter_url") or "")
            book_title = str(params.get("book_title") or "")
            chapter_title = str(params.get("chapter_title") or "")
            site_name = str(params.get("site_name") or "")
            catalog_url = str(params.get("catalog_url") or "")
            book_key = str(params.get("book_key") or "")
            content_text = str(params.get("content_text") or "")
            prev_url = str(params.get("prev_url") or "")
            next_url = str(params.get("next_url") or "")
            cache_only_raw = params.get("cache_only")
            cache_only = cache_only_raw in (True, "1", "true", "True")
            auto_return = str(params.get("return") or "") == "1"

            try:
                res = store.upsert_progress(
                    book_title=book_title,
                    chapter_title=chapter_title,
                    chapter_url=chapter_url,
                    site_name=site_name,
                    catalog_url=catalog_url,
                    book_key=book_key,
                    content_text=content_text,
                    prev_url=prev_url,
                    next_url=next_url,
                    cache_only=cache_only,
                )
            except ValueError:
                if want_json:
                    self._send_json(400, {"ok": False, "error": "invalid chapter_url"})
                else:
                    self._send_html(400, "<h3>无效的章节链接</h3><a href='/'>返回书架</a>")
                return

            if want_json:
                self._send_json(200, res)
            elif auto_return:
                self._send_html(
                    200,
                    render_sync_result_html(
                        book_title or "未命名书籍",
                        chapter_title or chapter_url,
                        chapter_url,
                        auto_return=True,
                    ),
                )
            else:
                self.send_response(303)
                self.send_header(
                    "Location",
                    "/?" + urllib.parse.urlencode({"notice": f"已保存《{book_title or '书籍'}》进度"}),
                )
                self.end_headers()

        def _handle_import_ebook(self, parsed):
            try:
                self.connection.settimeout(120)
            except Exception:
                pass

            qs = urllib.parse.parse_qs(parsed.query)
            filename = (qs.get("filename", [""])[0] or "").strip()
            book_title = (qs.get("book_title", [""])[0] or "").strip()
            book_id = (qs.get("book_id", [""])[0] or "").strip()
            author = (qs.get("author", [""])[0] or "").strip()
            year = (qs.get("year", [""])[0] or "").strip()
            site_name = (qs.get("site_name", ["Z-Library"])[0] or "").strip() or "Z-Library"
            catalog_url = (qs.get("catalog_url", [""])[0] or "").strip()

            try:
                content_length = int(self.headers.get("Content-Length", "0") or "0")
            except ValueError:
                content_length = 0

            if content_length <= 0:
                self._send_json(400, {"ok": False, "error": "上传内容为空"})
                return
            if content_length > ebook_importer.MAX_EBOOK_UPLOAD_BYTES:
                limit_mb = ebook_importer.MAX_EBOOK_UPLOAD_BYTES // (1024 * 1024)
                self._send_json(413, {"ok": False, "error": f"文件体积超过上限（最大 {limit_mb} MB）"})
                return

            if not import_semaphore.acquire(blocking=True, timeout=30):
                self._send_json(429, {"ok": False, "error": "服务器正在导入另一本书，请稍后再试"})
                return

            tmp_path = ""
            try:
                ext = os.path.splitext(filename)[1].lower()
                safe_suffix = ext if ext in (".epub", ".txt", ".pdf", ".mobi", ".azw3") else ".bin"
                with tempfile.NamedTemporaryFile(
                    prefix="ncr_ebook_", suffix=safe_suffix, delete=False
                ) as tmp_fp:
                    tmp_path = tmp_fp.name
                    remaining = content_length
                    while remaining > 0:
                        chunk = self.rfile.read(min(65536, remaining))
                        if not chunk:
                            break
                        tmp_fp.write(chunk)
                        remaining -= len(chunk)

                if remaining != 0:
                    self._send_json(400, {"ok": False, "error": "上传数据未接收完整"})
                    return

                mode = (qs.get("mode", [""])[0] or "").strip().lower()
                detected_ext = ebook_importer._detect_extension(tmp_path, filename)
                if detected_ext == ".epub" and mode != "text":
                    res = ebook_importer.import_epub_raw_into_store(
                        store=store,
                        file_path=tmp_path,
                        filename=filename,
                        book_title=book_title,
                        book_id=book_id,
                        author=author,
                        site_name=site_name,
                        catalog_url=catalog_url,
                        year=year,
                    )
                else:
                    res = ebook_importer.import_ebook_into_store(
                        store=store,
                        file_path=tmp_path,
                        filename=filename,
                        book_title=book_title,
                        book_id=book_id,
                        author=author,
                        site_name=site_name,
                        catalog_url=catalog_url,
                        year=year,
                    )
                self._send_json(200, res)
            except (BrokenPipeError, ConnectionResetError, TimeoutError):
                return
            except (ValueError, zipfile.BadZipFile) as exc:
                msg = str(exc) if isinstance(exc, ValueError) else "EPUB 文件损坏或不是有效的压缩包"
                self._send_json(400, {"ok": False, "error": msg})
            except Exception as exc:
                self._send_json(500, {"ok": False, "error": f"电子书导入失败：{exc}"})
            finally:
                if tmp_path:
                    try:
                        os.unlink(tmp_path)
                    except OSError:
                        pass
                import_semaphore.release()

        def log_message(self, format, *args):
            pass

    return BookshelfHandler


def create_server(
    host: str,
    port: int,
    db_path: str,
    script_path: str,
    push_manager: WebPushManager | None = None,
    vocab_db_path: str = "",
    vocab_seed_path: str = vocab_module.DEFAULT_VOCAB_SEED_PATH,
    start_scheduler: bool = False,
    bark: bark_module.BarkNotifier | None = None,
    enable_pwa_push: bool = False,
):
    store = BookshelfStore(db_path)
    if push_manager is None:
        default_vapid = DEFAULT_VAPID_PATH
        if not default_vapid and db_path not in ("", ":memory:"):
            default_vapid = os.path.join(
                os.path.dirname(os.path.abspath(db_path)), "vapid.json"
            )
        push_manager = WebPushManager(default_vapid)
    if bark is None:
        bark = bark_module.BarkNotifier(store=store)

    vdb = (vocab_db_path or "").strip()
    if not vdb:
        if db_path not in ("", ":memory:"):
            vdb = os.path.join(os.path.dirname(os.path.abspath(db_path)), "vocab.db")
        else:
            vdb = ":memory:"
    vocab_store = vocab_module.VocabStore(vdb, seed_path=vocab_seed_path)

    handler_cls = make_handler(
        store,
        script_path,
        push_manager=push_manager,
        vocab_store=vocab_store,
        bark_notifier=bark,
        enable_pwa_push=enable_pwa_push,
    )
    server = ThreadingHTTPServer((host, port), handler_cls)
    server.daemon_threads = True
    server.vocab_store = vocab_store
    server.push_manager = push_manager
    server.bark_notifier = bark
    scheduler = vocab_module.VocabScheduler(
        vocab_store,
        store,
        push_manager,
        bark_notifier=bark,
        enable_web_push=enable_pwa_push,
    )
    server.vocab_scheduler = scheduler
    if start_scheduler:
        scheduler.start()
    return server, store


def main():
    parser = argparse.ArgumentParser(description="WPA (Wenc's Personal Agent) VPS Server")
    parser.add_argument("--host", default=DEFAULT_HOST)
    parser.add_argument("--port", type=int, default=DEFAULT_PORT)
    parser.add_argument("--db", default=DEFAULT_DB)
    parser.add_argument("--script", default=DEFAULT_SCRIPT_PATH)
    parser.add_argument("--vocab-db", default=os.environ.get("WPA_VOCAB_DB", ""))
    args = parser.parse_args()

    server, store = create_server(
        args.host,
        args.port,
        args.db,
        args.script,
        vocab_db_path=args.vocab_db,
        start_scheduler=True,
    )
    threading.Thread(
        target=lambda: store.backfill_books_metadata(ebook_importer),
        name="wpa-epub-backfill",
        daemon=True,
    ).start()
    print(f"WPA Server listening on http://{args.host}:{args.port} (db={args.db})")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        if getattr(server, "vocab_scheduler", None):
            server.vocab_scheduler.stop()
        server.server_close()
        if getattr(server, "vocab_store", None):
            server.vocab_store.close()
        store.close()


if __name__ == "__main__":
    main()
