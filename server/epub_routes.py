"""原版 EPUB HTTP 路由处理器（与 wpa_server.py 解耦）。"""

import os

import ebook_importer


def handle_epub_get(handler, parsed, qs: dict, *, store, head_only: bool = False) -> bool:
    if parsed.path == "/api/epub/meta":
        book_key = qs.get("key", [""])[0]
        book = store.get_book(book_key)
        if not book or book.get("book_format") != "epub":
            handler._send_json(404, {"ok": False, "error": "epub not found"}, head_only=head_only)
            return True
        meta = store.get_epub_meta(book_key)
        if not meta:
            handler._send_json(404, {"ok": False, "error": "epub meta missing"}, head_only=head_only)
            return True
        handler._send_json(200, {"ok": True, "book": book, "meta": meta}, head_only=head_only)
        return True

    if parsed.path == "/api/epub/progress":
        book_key = qs.get("key", [""])[0]
        prog = store.get_epub_progress(book_key)
        handler._send_json(200, {"ok": True, "progress": prog}, head_only=head_only)
        return True

    if parsed.path == "/api/epub/cover":
        book_key = qs.get("key", [""])[0]
        if not book_key:
            handler._send_json(400, {"ok": False, "error": "missing key"}, head_only=head_only)
            return True
        found = store.get_epub_cover_path(book_key)
        if not found and not store.is_epub_cover_missing(book_key):
            epub_path = store.get_epub_file_path(book_key)
            if epub_path:
                extracted = ebook_importer.extract_epub_cover_bytes(epub_path)
                if extracted:
                    store.save_epub_cover(book_key, extracted[0], extracted[1])
                    found = store.get_epub_cover_path(book_key)
                else:
                    store.mark_epub_cover_missing(book_key)
        if not found:
            handler._send_json(404, {"ok": False, "error": "cover not found"}, head_only=head_only)
            return True
        cover_path, mime = found
        try:
            with open(cover_path, "rb") as fp:
                raw = fp.read()
        except OSError:
            handler._send_json(404, {"ok": False, "error": "cover unreadable"}, head_only=head_only)
            return True
        handler.send_response(200)
        handler.send_header("Content-Type", mime)
        handler.send_header("Content-Length", str(len(raw)))
        handler.send_header("Cache-Control", "public, max-age=86400")
        handler.send_header("Access-Control-Allow-Origin", "*")
        handler.end_headers()
        if not head_only and raw:
            handler.wfile.write(raw)
        return True

    if parsed.path == "/api/epub/file":
        book_key = qs.get("key", [""])[0]
        epub_path = store.get_epub_file_path(book_key)
        if not epub_path:
            handler._send_json(404, {"ok": False, "error": "epub file not found"}, head_only=head_only)
            return True
        file_size = os.path.getsize(epub_path)
        range_hdr = (handler.headers.get("Range") or "").strip()
        start, end, status = 0, max(0, file_size - 1), 200
        if range_hdr.startswith("bytes=") and file_size > 0:
            spec = range_hdr[6:].split(",", 1)[0].strip()
            if "-" in spec:
                s_raw, e_raw = spec.split("-", 1)
                try:
                    if s_raw == "" and e_raw != "":
                        suffix = int(e_raw)
                        start = max(0, file_size - suffix)
                        end = file_size - 1
                    else:
                        start = int(s_raw) if s_raw else 0
                        end = int(e_raw) if e_raw else file_size - 1
                    if start < 0 or start >= file_size or end < start:
                        handler.send_response(416)
                        handler.send_header("Content-Range", f"bytes */{file_size}")
                        handler.end_headers()
                        return True
                    end = min(end, file_size - 1)
                    status = 206
                except ValueError:
                    start, end, status = 0, file_size - 1, 200
        length = (end - start + 1) if file_size > 0 else 0
        handler.send_response(status)
        handler.send_header("Content-Type", "application/epub+zip")
        handler.send_header("Accept-Ranges", "bytes")
        handler.send_header("Content-Length", str(length))
        if status == 206:
            handler.send_header("Content-Range", f"bytes {start}-{end}/{file_size}")
        handler.send_header("Access-Control-Allow-Origin", "*")
        handler.end_headers()
        if not head_only and length > 0:
            with open(epub_path, "rb") as fp:
                fp.seek(start)
                remaining = length
                while remaining > 0:
                    chunk = fp.read(min(65536, remaining))
                    if not chunk:
                        break
                    handler.wfile.write(chunk)
                    remaining -= len(chunk)
        return True

    return False


def handle_epub_post(handler, parsed, params: dict, *, store) -> bool:
    if parsed.path != "/api/epub/progress":
        return False
    book_key = str(params.get("book_key") or "").strip()
    if not book_key:
        handler._send_json(400, {"ok": False, "error": "missing book_key"})
        return True
    try:
        spine_index = int(params.get("spine_index") or 0)
    except (TypeError, ValueError):
        spine_index = 0
    try:
        scroll_ratio = float(params.get("scroll_ratio") or 0.0)
    except (TypeError, ValueError):
        scroll_ratio = 0.0
    prog = store.save_epub_progress(
        book_key=book_key,
        spine_index=spine_index,
        chapter_href=str(params.get("chapter_href") or ""),
        chapter_title=str(params.get("chapter_title") or ""),
        scroll_ratio=scroll_ratio,
    )
    handler._send_json(200, {"ok": True, "progress": prog})
    return True
