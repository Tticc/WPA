"""SQLite 书架、章节缓存与 URL/章节号工具。"""

import hashlib
import json
import os
import re
import shutil
import sqlite3
import threading
import time
import urllib.parse


_CF_QUERY_PARAMS = {
    "__cf_chl_rt_tk",
    "__cf_chl_f_tk",
    "__cf_chl_jschl_tk__",
    "__cf_chl_captcha_tk__",
    "__cf_chl_managed_tk__",
    "__cf_chl_tk",
}


def canonicalize_chapter_url(url: str) -> str:
    """剥离 Cloudflare 临时验证参数与 Google 插屏锚点，防止生成重复分身章节。"""
    s = (url or "").strip()
    if not s:
        return ""
    try:
        parsed = urllib.parse.urlparse(s)
        if parsed.query:
            pairs = urllib.parse.parse_qsl(parsed.query, keep_blank_values=True)
            kept = [(k, v) for (k, v) in pairs if k not in _CF_QUERY_PARAMS]
            new_query = urllib.parse.urlencode(kept, doseq=True)
        else:
            new_query = ""
        frag = "" if parsed.fragment.lower().startswith("google_vignette") else parsed.fragment
        return urllib.parse.urlunparse(
            (parsed.scheme, parsed.netloc, parsed.path, parsed.params, new_query, frag)
        )
    except Exception:
        return s


def is_safe_http_url(url: str) -> bool:
    if not url:
        return False
    try:
        parsed = urllib.parse.urlparse(url.strip())
        return parsed.scheme in ("http", "https") and bool(parsed.netloc)
    except Exception:
        return False


_CN_DIGITS = {"零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9}
_CN_UNITS = {"十": 10, "百": 100, "千": 1000, "万": 10000}


def _parse_cn_number(s: str) -> int | None:
    if not s:
        return None
    if s.isdigit():
        return int(s)
    total = 0
    sec = 0
    num = 0
    matched = False
    for ch in s:
        if ch in _CN_DIGITS:
            num = _CN_DIGITS[ch]
            matched = True
        elif ch in _CN_UNITS:
            unit = _CN_UNITS[ch]
            matched = True
            if unit == 10000:
                sec = (sec + num) * unit
                total += sec
                sec = 0
                num = 0
            else:
                if num == 0 and unit == 10:
                    num = 1
                sec += num * unit
                num = 0
        else:
            return None
    if not matched:
        return None
    return total + sec + num


def extract_chapter_number(title: str) -> float:
    t = (title or "").strip()
    m = re.search(r"第\s*([0-9]+|[零〇一二两三四五六七八九十百千万]+)\s*[章回节话卷课]", t)
    if m:
        val = _parse_cn_number(m.group(1))
        if val is not None:
            return float(val)
    m2 = re.match(r"^\s*([0-9]+)(?:[\.、\s：:-]|$)", t)
    if m2:
        return float(int(m2.group(1)))
    if re.search(
        r"(?:^|[\s（(\[【])(?:序)(?:$|[\s）)\]】])|(?:代自序|自序|序言|序章|序论|前言|引言|引子|楔子|导言|凡例|内容简介|内容提要)",
        t,
    ):
        return 0.0
    return float("inf")


def _chapter_paragraphs(content_text: str) -> list[str]:
    return [line.strip() for line in (content_text or "").splitlines() if line.strip()]


def build_cache_payload(row: dict, prev_cached_url: str = "", next_cached_url: str = "") -> dict:
    toc_page = int(row.get("_toc_page") or 1)
    toc_href = "/book?" + urllib.parse.urlencode({"key": row["book_key"], "page": str(toc_page)})
    return {
        "ok": True,
        "book_key": row["book_key"],
        "book_title": row["book_title"],
        "chapter_title": row["chapter_title"],
        "chapter_url": row["chapter_url"],
        "paragraphs": _chapter_paragraphs(row.get("content_text") or ""),
        "prev_cached_url": prev_cached_url or "",
        "next_cached_url": next_cached_url or "",
        "toc_page": toc_page,
        "toc_href": toc_href,
        "chapter_index": int(row.get("_chapter_index") or 1),
        "total_cached": int(row.get("_total_cached") or 1),
    }


class BookshelfStore:
    """线程安全的 SQLite 书架与多章节离线缓存存储。"""

    def __init__(self, db_path: str, epubs_dir: str | None = None):
        self.db_path = db_path
        db_dir = os.path.dirname(os.path.abspath(db_path))
        if db_dir:
            os.makedirs(db_dir, exist_ok=True)
        self.epubs_dir = epubs_dir or os.path.join(db_dir, "epubs")
        os.makedirs(self.epubs_dir, exist_ok=True)
        self._lock = threading.Lock()
        self._conn = sqlite3.connect(db_path, check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        self._init_schema()

    def _init_schema(self):
        with self._lock:
            self._conn.executescript(
                """
                PRAGMA journal_mode=WAL;
                CREATE TABLE IF NOT EXISTS books (
                    book_key TEXT PRIMARY KEY,
                    book_title TEXT NOT NULL,
                    site_name TEXT NOT NULL DEFAULT '',
                    chapter_title TEXT NOT NULL DEFAULT '',
                    chapter_url TEXT NOT NULL,
                    catalog_url TEXT NOT NULL DEFAULT '',
                    pinned INTEGER NOT NULL DEFAULT 0,
                    updated_at INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS cached_chapters (
                    chapter_url TEXT PRIMARY KEY,
                    book_key TEXT NOT NULL,
                    book_title TEXT NOT NULL,
                    chapter_title TEXT NOT NULL,
                    content_text TEXT NOT NULL,
                    cached_at INTEGER NOT NULL,
                    prev_url TEXT NOT NULL DEFAULT '',
                    next_url TEXT NOT NULL DEFAULT '',
                    seq INTEGER NOT NULL DEFAULT 0
                );
                CREATE TABLE IF NOT EXISTS push_subscriptions (
                    endpoint TEXT PRIMARY KEY,
                    p256dh TEXT NOT NULL,
                    auth TEXT NOT NULL,
                    user_agent TEXT NOT NULL DEFAULT '',
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS app_settings (
                    k TEXT PRIMARY KEY,
                    v TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_books_updated
                    ON books(pinned DESC, updated_at DESC);
                """
            )
            book_cols = {
                r["name"]
                for r in self._conn.execute("PRAGMA table_info(books)").fetchall()
            }
            if "book_format" not in book_cols:
                self._conn.execute(
                    "ALTER TABLE books ADD COLUMN book_format TEXT NOT NULL DEFAULT 'text'"
                )
            if "epub_size" not in book_cols:
                self._conn.execute(
                    "ALTER TABLE books ADD COLUMN epub_size INTEGER NOT NULL DEFAULT 0"
                )
            if "epub_chapter_count" not in book_cols:
                self._conn.execute(
                    "ALTER TABLE books ADD COLUMN epub_chapter_count INTEGER NOT NULL DEFAULT 0"
                )
            for col_name, col_ddl in (
                ("created_at", "INTEGER NOT NULL DEFAULT 0"),
                ("author", "TEXT NOT NULL DEFAULT ''"),
                ("published_year", "TEXT NOT NULL DEFAULT ''"),
                ("category", "TEXT NOT NULL DEFAULT ''"),
                ("category_source", "TEXT NOT NULL DEFAULT ''"),
                ("raw_subjects", "TEXT NOT NULL DEFAULT ''"),
                ("description", "TEXT NOT NULL DEFAULT ''"),
                ("word_count", "INTEGER NOT NULL DEFAULT 0"),
                ("read_finished", "INTEGER NOT NULL DEFAULT 0"),
                ("read_seconds", "INTEGER NOT NULL DEFAULT 0"),
                ("started_at", "INTEGER NOT NULL DEFAULT 0"),
                ("finished_at", "INTEGER NOT NULL DEFAULT 0"),
            ):
                if col_name not in book_cols:
                    self._conn.execute(f"ALTER TABLE books ADD COLUMN {col_name} {col_ddl}")
            self._conn.execute(
                """
                CREATE TABLE IF NOT EXISTS reading_sessions (
                    session_id TEXT PRIMARY KEY,
                    book_key TEXT NOT NULL,
                    source TEXT NOT NULL DEFAULT '',
                    started_at INTEGER NOT NULL,
                    ended_at INTEGER NOT NULL,
                    duration_sec INTEGER NOT NULL,
                    created_at INTEGER NOT NULL
                )
                """
            )
            self._conn.execute(
                "CREATE INDEX IF NOT EXISTS idx_reading_sessions_book ON reading_sessions(book_key, started_at DESC)"
            )
            self._conn.execute(
                "UPDATE books SET created_at = updated_at WHERE created_at = 0 AND updated_at > 0"
            )
            # 兼容迁移老版本数据库的 cached_chapters 字段
            cols = {
                r["name"]
                for r in self._conn.execute("PRAGMA table_info(cached_chapters)").fetchall()
            }
            if "prev_url" not in cols:
                self._conn.execute(
                    "ALTER TABLE cached_chapters ADD COLUMN prev_url TEXT NOT NULL DEFAULT ''"
                )
            if "next_url" not in cols:
                self._conn.execute(
                    "ALTER TABLE cached_chapters ADD COLUMN next_url TEXT NOT NULL DEFAULT ''"
                )
            if "seq" not in cols:
                self._conn.execute(
                    "ALTER TABLE cached_chapters ADD COLUMN seq INTEGER NOT NULL DEFAULT 0"
                )
            self._conn.execute(
                "CREATE INDEX IF NOT EXISTS idx_cached_book_seq ON cached_chapters(book_key, seq ASC, cached_at ASC)"
            )
            self._conn.execute(
                "CREATE INDEX IF NOT EXISTS idx_cached_book_next ON cached_chapters(book_key, next_url)"
            )
            book_keys = [
                r[0]
                for r in self._conn.execute(
                    "SELECT DISTINCT book_key FROM cached_chapters"
                ).fetchall()
            ]
            for bk in book_keys:
                self._resequence_book_locked(bk)
            self._conn.commit()

    def _resequence_book_locked(self, book_key: str) -> None:
        rows = self._conn.execute(
            """
            SELECT chapter_url, chapter_title, prev_url, next_url, seq, cached_at
            FROM cached_chapters
            WHERE book_key = ?
            ORDER BY seq ASC, cached_at ASC
            """,
            (book_key,),
        ).fetchall()
        if len(rows) <= 1:
            return

        by_url = {r["chapter_url"]: dict(r) for r in rows}
        next_map = {}
        in_degree = {u: 0 for u in by_url}

        for u, r in by_url.items():
            nxt = r.get("next_url") or ""
            if nxt and nxt in by_url and nxt != u:
                if u not in next_map:
                    next_map[u] = nxt
                    in_degree[nxt] += 1
            prv = r.get("prev_url") or ""
            if prv and prv in by_url and prv != u:
                if prv not in next_map:
                    next_map[prv] = u
                    in_degree[u] += 1

        # 找出所有链头（入度为 0 的节点），按章节号优先、其次原有 seq/cached_at 排序
        roots = [u for u, deg in in_degree.items() if deg == 0]
        roots.sort(
            key=lambda u: (
                extract_chapter_number(by_url[u]["chapter_title"]),
                by_url[u]["seq"],
                by_url[u]["cached_at"],
            )
        )

        ordered = []
        visited = set()

        def walk_chain(start_u):
            cur = start_u
            while cur and cur not in visited:
                visited.add(cur)
                ordered.append(cur)
                cur = next_map.get(cur)

        for r_u in roots:
            walk_chain(r_u)

        # 兜底处理极端环形引用
        if len(ordered) < len(by_url):
            rest = [u for u in by_url if u not in visited]
            rest.sort(
                key=lambda u: (
                    extract_chapter_number(by_url[u]["chapter_title"]),
                    by_url[u]["seq"],
                    by_url[u]["cached_at"],
                )
            )
            for u in rest:
                walk_chain(u)

        for new_seq, u in enumerate(ordered, start=1):
            if by_url[u]["seq"] != new_seq:
                self._conn.execute(
                    "UPDATE cached_chapters SET seq = ? WHERE chapter_url = ?",
                    (new_seq, u),
                )

    def upsert_progress(
        self,
        book_title: str,
        chapter_title: str,
        chapter_url: str,
        site_name: str = "",
        catalog_url: str = "",
        book_key: str = "",
        content_text: str = "",
        prev_url: str = "",
        next_url: str = "",
        cache_only: bool = False,
    ) -> dict:
        if not is_safe_http_url(chapter_url):
            raise ValueError("invalid chapter_url")
        safe_url = canonicalize_chapter_url(chapter_url)
        safe_catalog = canonicalize_chapter_url(catalog_url) if is_safe_http_url(catalog_url) else ""
        safe_prev = canonicalize_chapter_url(prev_url) if is_safe_http_url(prev_url) else ""
        safe_next = canonicalize_chapter_url(next_url) if is_safe_http_url(next_url) else ""
        clean_book = (book_title or "").strip() or "未命名书籍"
        clean_ch = (chapter_title or "").strip() or safe_url
        clean_site = (site_name or "").strip()
        parsed = urllib.parse.urlparse(safe_url)
        key = (
            (book_key or "").strip()
            or safe_catalog
            or f"{parsed.hostname or 'site'}::{clean_book}"
        )
        now = int(time.time())

        with self._lock:
            if cache_only:
                # 预缓存后续章节时：仅在书架尚无此书时创建，不覆盖用户当前阅读进度
                self._conn.execute(
                    """
                    INSERT OR IGNORE INTO books (
                        book_key, book_title, site_name, chapter_title,
                        chapter_url, catalog_url, pinned, updated_at, created_at
                    ) VALUES (?, ?, ?, ?, ?, ?, 0, ?, ?)
                    """,
                    (key, clean_book, clean_site, clean_ch, safe_url, safe_catalog, now, now),
                )
            else:
                self._conn.execute(
                    """
                    INSERT INTO books (
                        book_key, book_title, site_name, chapter_title,
                        chapter_url, catalog_url, pinned, updated_at, created_at
                    ) VALUES (?, ?, ?, ?, ?, ?, 0, ?, ?)
                    ON CONFLICT(book_key) DO UPDATE SET
                        book_title = excluded.book_title,
                        site_name = CASE WHEN excluded.site_name != '' THEN excluded.site_name ELSE books.site_name END,
                        chapter_title = excluded.chapter_title,
                        chapter_url = excluded.chapter_url,
                        catalog_url = CASE WHEN excluded.catalog_url != '' THEN excluded.catalog_url ELSE books.catalog_url END,
                        updated_at = excluded.updated_at
                    """,
                    (key, clean_book, clean_site, clean_ch, safe_url, safe_catalog, now, now),
                )

            if content_text and content_text.strip():
                existing = self._conn.execute(
                    "SELECT seq FROM cached_chapters WHERE chapter_url = ?",
                    (safe_url,),
                ).fetchone()
                if existing is not None:
                    seq = existing["seq"]
                else:
                    max_row = self._conn.execute(
                        "SELECT COALESCE(MAX(seq), 0) AS m FROM cached_chapters WHERE book_key = ?",
                        (key,),
                    ).fetchone()
                    seq = int(max_row["m"]) + 1

                self._conn.execute(
                    """
                    INSERT INTO cached_chapters (
                        chapter_url, book_key, book_title, chapter_title,
                        content_text, cached_at, prev_url, next_url, seq
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(chapter_url) DO UPDATE SET
                        book_key = excluded.book_key,
                        book_title = excluded.book_title,
                        chapter_title = excluded.chapter_title,
                        content_text = excluded.content_text,
                        cached_at = excluded.cached_at,
                        prev_url = CASE WHEN excluded.prev_url != '' THEN excluded.prev_url ELSE cached_chapters.prev_url END,
                        next_url = CASE WHEN excluded.next_url != '' THEN excluded.next_url ELSE cached_chapters.next_url END
                    """,
                    (
                        safe_url,
                        key,
                        clean_book,
                        clean_ch,
                        content_text.strip()[:250000],
                        now,
                        safe_prev,
                        safe_next,
                        seq,
                    ),
                )
                self._resequence_book_locked(key)
            self._conn.commit()
            cache_count = int(
                self._conn.execute(
                    "SELECT COUNT(*) FROM cached_chapters WHERE book_key = ?", (key,)
                ).fetchone()[0]
            )
        return {"ok": True, "book_key": key, "updated_at": now, "cache_count": cache_count}

    def _is_book_complete_locked(self, book_key: str) -> int:
        """判断本书是否已连续囤至末章（仅有 1 个终点 next_url='' 且无任何缺失的 next_url）。"""
        row = self._conn.execute(
            """
            SELECT
              (SELECT COUNT(*) FROM cached_chapters c WHERE c.book_key = ?) AS total_cnt,
              (SELECT COUNT(*) FROM cached_chapters c WHERE c.book_key = ? AND c.next_url = '') AS tail_cnt,
              EXISTS(
                SELECT 1 FROM cached_chapters c
                WHERE c.book_key = ? AND c.next_url != ''
                  AND NOT EXISTS(
                    SELECT 1 FROM cached_chapters c2
                    WHERE c2.book_key = ? AND c2.chapter_url = c.next_url
                  )
              ) AS has_gap
            """,
            (book_key, book_key, book_key, book_key),
        ).fetchone()
        if not row:
            return 0
        ok = int(row["total_cnt"] or 0) > 0 and int(row["tail_cnt"] or 0) == 1 and not row["has_gap"]
        return 1 if ok else 0

    def list_books(self, query: str = "") -> list[dict]:
        q = (query or "").strip()
        with self._lock:
            base_sql = """
                SELECT b.*,
                    (SELECT COUNT(*) FROM cached_chapters c WHERE c.book_key = b.book_key) AS cache_count,
                    COALESCE((SELECT SUM(LENGTH(c.content_text)) FROM cached_chapters c WHERE c.book_key = b.book_key), 0) AS total_chars,
                    EXISTS(SELECT 1 FROM cached_chapters c WHERE c.chapter_url = b.chapter_url) AS has_cache,
                    (SELECT c.chapter_url FROM cached_chapters c WHERE c.book_key = b.book_key ORDER BY c.seq DESC, c.cached_at DESC LIMIT 1) AS latest_cached_url
                FROM books b
            """
            if q:
                like = f"%{q}%"
                rows = self._conn.execute(
                    base_sql
                    + " WHERE b.book_title LIKE ? OR b.chapter_title LIKE ? OR b.site_name LIKE ? ORDER BY b.pinned DESC, b.updated_at DESC",
                    (like, like, like),
                ).fetchall()
            else:
                rows = self._conn.execute(
                    base_sql + " ORDER BY b.pinned DESC, b.updated_at DESC"
                ).fetchall()
            epub_prog_map: dict[str, dict] = {}
            for k_row in self._conn.execute(
                "SELECT k, v FROM app_settings WHERE k LIKE 'epub_prog::%'"
            ).fetchall():
                bk = k_row["k"][len("epub_prog::"):]
                try:
                    parsed = json.loads(k_row["v"])
                    if isinstance(parsed, dict):
                        epub_prog_map[bk] = parsed
                except Exception:
                    pass

            text_pos_map: dict[str, int] = {}
            text_keys = [
                r["book_key"] for r in rows if (r["book_format"] or "text").lower() != "epub"
            ]
            if text_keys:
                cur_urls = {
                    r["book_key"]: r["chapter_url"] for r in rows if r["book_key"] in text_keys
                }
                for bk, cur_url in cur_urls.items():
                    if not cur_url:
                        continue
                    idx_row = self._conn.execute(
                        """
                        SELECT c.seq, c.cached_at
                        FROM cached_chapters c
                        WHERE c.book_key = ? AND c.chapter_url = ?
                        LIMIT 1
                        """,
                        (bk, cur_url),
                    ).fetchone()
                    if idx_row is not None:
                        pos = self._conn.execute(
                            """
                            SELECT COUNT(*) FROM cached_chapters c
                            WHERE c.book_key = ?
                              AND (c.seq < ? OR (c.seq = ? AND c.cached_at <= ?))
                            """,
                            (bk, idx_row["seq"], idx_row["seq"], idx_row["cached_at"]),
                        ).fetchone()[0]
                        text_pos_map[bk] = int(pos)

            out = []
            for r in rows:
                d = dict(r)
                fmt = (d.get("book_format") or "text").lower()
                d["book_format"] = fmt
                if not d.get("created_at"):
                    d["created_at"] = int(d.get("updated_at") or 0)
                if fmt == "epub":
                    d["cache_count"] = int(d.get("epub_chapter_count") or 0)
                    d["has_cache"] = 1 if self._epub_file_exists(d["book_key"]) else 0
                    d["is_complete"] = d["has_cache"]
                    d["latest_cached_url"] = ""
                    wc = int(d.get("word_count") or 0)
                    if wc > 0:
                        d["total_chars"] = wc
                    d["epub_progress"] = epub_prog_map.get(d["book_key"])
                    d["chapter_index"] = int((d["epub_progress"] or {}).get("spine_index") or 0) + 1 if d["epub_progress"] else 0
                else:
                    d["is_complete"] = (
                        self._is_book_complete_locked(d["book_key"])
                        if int(d.get("cache_count") or 0) > 0
                        else 0
                    )
                    d["epub_progress"] = None
                    d["chapter_index"] = text_pos_map.get(d["book_key"], 0)
                    if not int(d.get("word_count") or 0):
                        d["word_count"] = int(d.get("total_chars") or 0)
                out.append(d)
        return out

    def get_book(self, book_key: str) -> dict | None:
        with self._lock:
            row = self._conn.execute(
                "SELECT * FROM books WHERE book_key = ?", (book_key,)
            ).fetchone()
            if not row:
                return None
            d = dict(row)
            fmt = (d.get("book_format") or "text").lower()
            d["book_format"] = fmt
            if not d.get("created_at"):
                d["created_at"] = int(d.get("updated_at") or 0)
            if fmt == "epub":
                wc = int(d.get("word_count") or 0)
                d["total_chars"] = wc
                d["cache_count"] = int(d.get("epub_chapter_count") or 0)
                d["has_cache"] = 1 if self._epub_file_exists(book_key) else 0
                d["is_complete"] = d["has_cache"]
                prog_row = self._conn.execute(
                    "SELECT v FROM app_settings WHERE k = ?", (f"epub_prog::{book_key}",)
                ).fetchone()
                epub_prog = None
                if prog_row:
                    try:
                        parsed = json.loads(prog_row["v"])
                        if isinstance(parsed, dict):
                            epub_prog = parsed
                    except Exception:
                        pass
                d["epub_progress"] = epub_prog
                d["chapter_index"] = int(epub_prog.get("spine_index") or 0) + 1 if epub_prog else 0
            else:
                total_c = int(
                    self._conn.execute(
                        "SELECT COALESCE(SUM(LENGTH(content_text)), 0) FROM cached_chapters WHERE book_key = ?",
                        (book_key,),
                    ).fetchone()[0]
                )
                d["total_chars"] = total_c
                if not int(d.get("word_count") or 0):
                    d["word_count"] = total_c
                d["is_complete"] = self._is_book_complete_locked(book_key)
                d["epub_progress"] = None
                cur_url = d.get("chapter_url") or ""
                ch_idx = 0
                if cur_url:
                    idx_row = self._conn.execute(
                        "SELECT seq, cached_at FROM cached_chapters WHERE book_key = ? AND chapter_url = ? LIMIT 1",
                        (book_key, cur_url),
                    ).fetchone()
                    if idx_row is not None:
                        ch_idx = int(
                            self._conn.execute(
                                "SELECT COUNT(*) FROM cached_chapters WHERE book_key = ? AND (seq < ? OR (seq = ? AND cached_at <= ?))",
                                (book_key, idx_row["seq"], idx_row["seq"], idx_row["cached_at"]),
                            ).fetchone()[0]
                        )
                d["chapter_index"] = ch_idx
        return d

    def list_cached_chapters(self, book_key: str, desc: bool = False) -> list[dict]:
        order = "DESC" if desc else "ASC"
        with self._lock:
            rows = self._conn.execute(
                f"""
                SELECT chapter_url, book_key, book_title, chapter_title,
                       cached_at, prev_url, next_url, seq,
                       LENGTH(content_text) AS char_count
                FROM cached_chapters
                WHERE book_key = ?
                ORDER BY seq {order}, cached_at {order}
                """,
                (book_key,),
            ).fetchall()
        return [dict(r) for r in rows]

    def list_cached_chapter_links(self, book_key: str) -> list[list[str]]:
        """只返回 [chapter_url, next_url]，用于脚本断点续囤快速比对。"""
        with self._lock:
            rows = self._conn.execute(
                """
                SELECT chapter_url, next_url
                FROM cached_chapters
                WHERE book_key = ?
                ORDER BY seq ASC, cached_at ASC
                """,
                (book_key,),
            ).fetchall()
        return [[r["chapter_url"], r["next_url"] or ""] for r in rows]

    def list_cached_chapters_page(
        self,
        book_key: str,
        page: int = 1,
        page_size: int = 50,
        desc: bool = False,
        query: str = "",
        current_url: str = "",
    ) -> dict:
        order = "DESC" if desc else "ASC"
        q = (query or "").strip()
        size = max(10, min(200, int(page_size or 50)))

        with self._lock:
            total_all = self._conn.execute(
                "SELECT COUNT(*) FROM cached_chapters WHERE book_key = ?",
                (book_key,),
            ).fetchone()[0]

            if q:
                like = f"%{q}%"
                total = self._conn.execute(
                    "SELECT COUNT(*) FROM cached_chapters WHERE book_key = ? AND chapter_title LIKE ?",
                    (book_key, like),
                ).fetchone()[0]
            else:
                total = total_all

            total_pages = max(1, (total + size - 1) // size)
            cur_page = max(1, min(int(page or 1), total_pages))
            offset = (cur_page - 1) * size

            if q:
                like = f"%{q}%"
                rows = self._conn.execute(
                    f"""
                    SELECT chapter_url, book_key, book_title, chapter_title,
                           cached_at, prev_url, next_url, seq,
                           LENGTH(content_text) AS char_count
                    FROM cached_chapters
                    WHERE book_key = ? AND chapter_title LIKE ?
                    ORDER BY seq {order}, cached_at {order}
                    LIMIT ? OFFSET ?
                    """,
                    (book_key, like, size, offset),
                ).fetchall()
            else:
                rows = self._conn.execute(
                    f"""
                    SELECT chapter_url, book_key, book_title, chapter_title,
                           cached_at, prev_url, next_url, seq,
                           LENGTH(content_text) AS char_count
                    FROM cached_chapters
                    WHERE book_key = ?
                    ORDER BY seq {order}, cached_at {order}
                    LIMIT ? OFFSET ?
                    """,
                    (book_key, size, offset),
                ).fetchall()

            # 计算当前阅读进度所在页码（在无搜索过滤下定位）
            progress_page = 0
            if current_url and not q:
                ordered_urls = self._conn.execute(
                    f"SELECT chapter_url FROM cached_chapters WHERE book_key = ? ORDER BY seq {order}, cached_at {order}",
                    (book_key,),
                ).fetchall()
                for idx, r in enumerate(ordered_urls):
                    if r["chapter_url"] == current_url:
                        progress_page = (idx // size) + 1
                        break

        return {
            "items": [dict(r) for r in rows],
            "total": total,
            "total_all": total_all,
            "page": cur_page,
            "page_size": size,
            "total_pages": total_pages,
            "progress_page": progress_page,
        }

    def get_cached_chapter_with_neighbors(self, chapter_url: str) -> tuple[dict | None, str, str]:
        with self._lock:
            row = self._conn.execute(
                "SELECT * FROM cached_chapters WHERE chapter_url = ?",
                (chapter_url,),
            ).fetchone()
            if not row:
                canon = canonicalize_chapter_url(chapter_url)
                if canon and canon != chapter_url:
                    row = self._conn.execute(
                        "SELECT * FROM cached_chapters WHERE chapter_url = ?",
                        (canon,),
                    ).fetchone()
            if not row:
                return None, "", ""
            item = dict(row)
            actual_url = item["chapter_url"]
            book_key = item["book_key"]

            # 优先使用章节记录的 prev_url / next_url（需确认也在离线库中），否则按顺序查找相邻缓存章
            prev_cached = ""
            next_cached = ""
            if item.get("prev_url"):
                p = self._conn.execute(
                    "SELECT chapter_url FROM cached_chapters WHERE chapter_url = ?",
                    (item["prev_url"],),
                ).fetchone()
                if p:
                    prev_cached = p["chapter_url"]
            if item.get("next_url"):
                n = self._conn.execute(
                    "SELECT chapter_url FROM cached_chapters WHERE chapter_url = ?",
                    (item["next_url"],),
                ).fetchone()
                if n:
                    next_cached = n["chapter_url"]

            ordered = self._conn.execute(
                """
                SELECT chapter_url FROM cached_chapters
                WHERE book_key = ?
                ORDER BY seq ASC, cached_at ASC
                """,
                (book_key,),
            ).fetchall()
            urls = [r["chapter_url"] for r in ordered]
            item["_total_cached"] = len(urls)
            if actual_url in urls:
                idx = urls.index(actual_url)
                if not prev_cached and idx > 0:
                    prev_cached = urls[idx - 1]
                if not next_cached and idx + 1 < len(urls):
                    next_cached = urls[idx + 1]
                item["_chapter_index"] = idx + 1
                item["_toc_page"] = (idx // 50) + 1
            else:
                item["_chapter_index"] = 1
                item["_toc_page"] = 1

            return item, prev_cached, next_cached

    def get_cached_chapters_batch(
        self, start_url: str, count: int = 10, include_start: bool = True
    ) -> list[dict]:
        """按阅读链顺序批量获取最多 count 章离线正文（默认 10 章，上限 200 章），用于客户端预缓存与全本下载。"""
        limit = max(1, min(200, int(count or 10)))
        if not start_url:
            return []
        with self._lock:
            start_row = self._conn.execute(
                "SELECT chapter_url, book_key FROM cached_chapters WHERE chapter_url = ?",
                (start_url,),
            ).fetchone()
            if not start_row:
                canon = canonicalize_chapter_url(start_url)
                if canon and canon != start_url:
                    start_row = self._conn.execute(
                        "SELECT chapter_url, book_key FROM cached_chapters WHERE chapter_url = ?",
                        (canon,),
                    ).fetchone()
            if not start_row:
                return []

            actual_start = start_row["chapter_url"]
            book_key = start_row["book_key"]

            ordered_rows = self._conn.execute(
                """
                SELECT chapter_url, prev_url, next_url
                FROM cached_chapters
                WHERE book_key = ?
                ORDER BY seq ASC, cached_at ASC
                """,
                (book_key,),
            ).fetchall()
            if not ordered_rows:
                return []

            urls = [r["chapter_url"] for r in ordered_rows]
            url_to_idx = {u: i for i, u in enumerate(urls)}
            link_map = {r["chapter_url"]: (r["prev_url"] or "", r["next_url"] or "") for r in ordered_rows}
            total_cached = len(urls)

            def resolve_prev(u: str) -> str:
                p, _ = link_map.get(u, ("", ""))
                if p and p in url_to_idx:
                    return p
                idx = url_to_idx.get(u, -1)
                return urls[idx - 1] if idx > 0 else ""

            def resolve_next(u: str) -> str:
                _, n = link_map.get(u, ("", ""))
                if n and n in url_to_idx:
                    return n
                idx = url_to_idx.get(u, -1)
                return urls[idx + 1] if 0 <= idx < total_cached - 1 else ""

            selected_urls: list[str] = []
            visited: set[str] = set()
            cur = actual_start if include_start else resolve_next(actual_start)
            while cur and cur not in visited and len(selected_urls) < limit:
                visited.add(cur)
                selected_urls.append(cur)
                cur = resolve_next(cur)

            if not selected_urls:
                return []

            placeholders = ",".join("?" for _ in selected_urls)
            fetched = self._conn.execute(
                f"SELECT * FROM cached_chapters WHERE chapter_url IN ({placeholders})",
                tuple(selected_urls),
            ).fetchall()
            by_url = {r["chapter_url"]: dict(r) for r in fetched}

            result = []
            for u in selected_urls:
                item = by_url.get(u)
                if not item:
                    continue
                idx = url_to_idx.get(u, 0)
                item["_total_cached"] = total_cached
                item["_chapter_index"] = idx + 1
                item["_toc_page"] = (idx // 50) + 1
                result.append(build_cache_payload(item, resolve_prev(u), resolve_next(u)))
            return result

    def update_reading_progress(
        self, book_key: str, chapter_title: str, chapter_url: str
    ) -> bool:
        """离线阅读翻页时同步更新本书在书架中的最新阅读进度。"""
        if not book_key or not is_safe_http_url(chapter_url):
            return False
        safe_url = canonicalize_chapter_url(chapter_url)
        clean_title = (chapter_title or "").strip() or safe_url
        now = int(time.time())
        with self._lock:
            cur = self._conn.execute(
                """
                UPDATE books
                SET chapter_title = ?, chapter_url = ?, updated_at = ?
                WHERE book_key = ?
                """,
                (clean_title, safe_url, now, book_key),
            )
            self._conn.commit()
            return cur.rowcount > 0

    def resolve_read_target(self, book_key: str) -> dict | None:
        """动态解析某书当前应打开的阅读目标（优先当前进度离线缓存，其次最新缓存，最后原站）。"""
        if not book_key:
            return None
        with self._lock:
            book_row = self._conn.execute(
                "SELECT * FROM books WHERE book_key = ?", (book_key,)
            ).fetchone()
            if not book_row:
                return None
            book = dict(book_row)
            cur_url = book.get("chapter_url") or ""
            if cur_url:
                hit = self._conn.execute(
                    "SELECT chapter_url FROM cached_chapters WHERE chapter_url = ?",
                    (cur_url,),
                ).fetchone()
                if hit:
                    return {"mode": "cache", "url": hit["chapter_url"], "book": book}
            latest = self._conn.execute(
                """
                SELECT chapter_url FROM cached_chapters
                WHERE book_key = ?
                ORDER BY seq DESC, cached_at DESC
                LIMIT 1
                """,
                (book_key,),
            ).fetchone()
            if latest:
                return {"mode": "cache", "url": latest["chapter_url"], "book": book}
            return {"mode": "online", "url": cur_url, "book": book}

    def toggle_pin(self, book_key: str) -> None:
        with self._lock:
            self._conn.execute(
                "UPDATE books SET pinned = CASE WHEN pinned = 1 THEN 0 ELSE 1 END WHERE book_key = ?",
                (book_key,),
            )
            self._conn.commit()

    def _epub_hash(self, book_key: str) -> str:
        return hashlib.sha256((book_key or "").encode("utf-8")).hexdigest()

    def _epub_paths(self, book_key: str) -> tuple[str, str]:
        h = self._epub_hash(book_key)
        return (
            os.path.join(self.epubs_dir, f"{h}.epub"),
            os.path.join(self.epubs_dir, f"{h}.meta.json"),
        )

    def _epub_file_exists(self, book_key: str) -> bool:
        epub_path, _ = self._epub_paths(book_key)
        return os.path.isfile(epub_path)

    def get_epub_file_path(self, book_key: str) -> str | None:
        epub_path, _ = self._epub_paths(book_key)
        return epub_path if os.path.isfile(epub_path) else None

    def get_epub_meta(self, book_key: str) -> dict | None:
        _, meta_path = self._epub_paths(book_key)
        if not os.path.isfile(meta_path):
            return None
        try:
            with open(meta_path, "r", encoding="utf-8") as fp:
                data = json.load(fp)
            return data if isinstance(data, dict) else None
        except Exception:
            return None

    def _epub_cover_stem(self, book_key: str) -> str:
        h = hashlib.sha256(book_key.encode("utf-8")).hexdigest()
        return os.path.join(self.epubs_dir, f"{h}.cover")

    def save_epub_cover(self, book_key: str, data: bytes, ext: str = ".jpg") -> str:
        clean_ext = ext.lower() if ext.lower() in (".jpg", ".jpeg", ".png", ".webp", ".gif") else ".jpg"
        stem = self._epub_cover_stem(book_key)
        for old_ext in (".jpg", ".jpeg", ".png", ".webp", ".gif", ".missing"):
            p = stem + old_ext
            if os.path.exists(p):
                try:
                    os.unlink(p)
                except OSError:
                    pass
        target = stem + clean_ext
        tmp = target + ".tmp"
        with open(tmp, "wb") as fp:
            fp.write(data)
        os.replace(tmp, target)
        return target

    def mark_epub_cover_missing(self, book_key: str) -> None:
        stem = self._epub_cover_stem(book_key)
        for old_ext in (".jpg", ".jpeg", ".png", ".webp", ".gif"):
            if os.path.isfile(stem + old_ext):
                return
        try:
            with open(stem + ".missing", "w", encoding="utf-8") as fp:
                fp.write("0")
        except OSError:
            pass

    def get_epub_cover_path(self, book_key: str) -> tuple[str, str] | None:
        stem = self._epub_cover_stem(book_key)
        mime_map = {
            ".jpg": "image/jpeg",
            ".jpeg": "image/jpeg",
            ".png": "image/png",
            ".webp": "image/webp",
            ".gif": "image/gif",
        }
        for ext, mime in mime_map.items():
            p = stem + ext
            if os.path.isfile(p):
                return p, mime
        return None

    def is_epub_cover_missing(self, book_key: str) -> bool:
        return os.path.isfile(self._epub_cover_stem(book_key) + ".missing")

    def import_epub_book(
        self,
        book_key: str,
        book_title: str,
        site_name: str,
        catalog_url: str,
        source_path: str,
        meta: dict,
        author: str = "",
        published_year: str = "",
        category: str = "",
        raw_subjects: list[str] | None = None,
        description: str = "",
        word_count: int = 0,
    ) -> dict:
        """原子保存原始 .epub 文件与轻量元数据/目录 JSON，并登记到 books 表。"""
        clean_key = (book_key or "").strip()
        if not clean_key:
            raise ValueError("missing book_key")
        if not os.path.isfile(source_path):
            raise ValueError("missing source epub file")
        spine = meta.get("spine") or []
        if not spine:
            raise ValueError("empty epub spine")

        clean_title = (book_title or "").strip() or "未命名书籍"
        clean_site = (site_name or "").strip() or "Z-Library"
        clean_author = (author or "").strip() or str(meta.get("author") or "").strip()
        clean_year = (published_year or "").strip() or str(meta.get("published_year") or "").strip()
        clean_category = (category or "").strip() or str(meta.get("category") or "").strip()
        cat_source = "epub" if clean_category else ""
        subjects_json = json.dumps(raw_subjects or [], ensure_ascii=False) if raw_subjects else ""
        clean_desc = (description or "").strip()[:400]
        clean_wc = max(0, int(word_count or 0))
        safe_catalog = canonicalize_chapter_url(catalog_url) if is_safe_http_url(catalog_url) else ""
        chapter_count = len(spine)
        first_title = str(spine[0].get("title") or "").strip()
        virtual_url = safe_catalog or f"https://zh.z-library.sk/book/{urllib.parse.quote(clean_key, safe='')}"

        epub_path, meta_path = self._epub_paths(clean_key)
        tmp_epub = epub_path + ".tmp"
        tmp_meta = meta_path + ".tmp"
        try:
            shutil.copyfile(source_path, tmp_epub)
            epub_size = os.path.getsize(tmp_epub)
            with open(tmp_meta, "w", encoding="utf-8") as fp:
                json.dump(meta, fp, ensure_ascii=False)
            os.replace(tmp_epub, epub_path)
            os.replace(tmp_meta, meta_path)
        finally:
            for p in (tmp_epub, tmp_meta):
                if os.path.exists(p):
                    try:
                        os.unlink(p)
                    except OSError:
                        pass

        now = int(time.time())
        with self._lock:
            self._conn.execute("DELETE FROM cached_chapters WHERE book_key = ?", (clean_key,))
            self._conn.execute(
                """
                INSERT INTO books (
                    book_key, book_title, site_name, chapter_title,
                    chapter_url, catalog_url, pinned, updated_at, created_at,
                    book_format, epub_size, epub_chapter_count,
                    author, published_year, category, category_source, raw_subjects, description, word_count
                ) VALUES (?, ?, ?, ?, ?, ?, 0, ?, ?, 'epub', ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(book_key) DO UPDATE SET
                    book_title = excluded.book_title,
                    site_name = CASE WHEN excluded.site_name != '' THEN excluded.site_name ELSE books.site_name END,
                    chapter_title = excluded.chapter_title,
                    chapter_url = excluded.chapter_url,
                    catalog_url = CASE WHEN excluded.catalog_url != '' THEN excluded.catalog_url ELSE books.catalog_url END,
                    updated_at = excluded.updated_at,
                    book_format = 'epub',
                    epub_size = excluded.epub_size,
                    epub_chapter_count = excluded.epub_chapter_count,
                    author = CASE WHEN excluded.author != '' THEN excluded.author ELSE books.author END,
                    published_year = CASE WHEN excluded.published_year != '' THEN excluded.published_year ELSE books.published_year END,
                    category = CASE WHEN books.category_source IN ('manual', 'ai') THEN books.category WHEN excluded.category != '' THEN excluded.category ELSE books.category END,
                    category_source = CASE WHEN books.category_source IN ('manual', 'ai') THEN books.category_source WHEN excluded.category != '' THEN 'epub' ELSE books.category_source END,
                    raw_subjects = CASE WHEN excluded.raw_subjects != '' THEN excluded.raw_subjects ELSE books.raw_subjects END,
                    description = CASE WHEN excluded.description != '' THEN excluded.description ELSE books.description END,
                    word_count = CASE WHEN excluded.word_count > 0 THEN excluded.word_count ELSE books.word_count END
                """,
                (
                    clean_key,
                    clean_title,
                    clean_site,
                    first_title,
                    virtual_url,
                    safe_catalog,
                    now,
                    now,
                    epub_size,
                    chapter_count,
                    clean_author,
                    clean_year,
                    clean_category,
                    cat_source,
                    subjects_json,
                    clean_desc,
                    clean_wc,
                ),
            )
            self._conn.execute("DELETE FROM app_settings WHERE k = ?", (f"epub_prog::{clean_key}",))
            self._conn.execute("DELETE FROM app_settings WHERE k = ?", (f"epub_meta_backfilled_v2::{clean_key}",))
            self._conn.commit()
        book = self.get_book(clean_key)
        return {
            "ok": True,
            "book_key": clean_key,
            "epub_size": epub_size,
            "epub_chapter_count": chapter_count,
            "book": book,
        }

    def update_book_meta(
        self,
        book_key: str,
        category: str | None = None,
        read_finished: bool | None = None,
        category_source: str | None = None,
    ) -> dict | None:
        clean_key = (book_key or "").strip()
        if not clean_key:
            return None
        requested_source = (category_source or "manual").strip().lower()
        if requested_source not in ("manual", "ai"):
            requested_source = "manual"
        with self._lock:
            existing = self._conn.execute(
                "SELECT category_source, finished_at FROM books WHERE book_key = ?",
                (clean_key,),
            ).fetchone()
            if not existing:
                return None
            updates = []
            values = []
            if category is not None:
                clean_cat = (category or "").strip()[:32]
                # AI 分类绝不能覆盖用户手动锁定的分类
                if requested_source == "ai":
                    if existing["category_source"] != "manual" and clean_cat:
                        updates.extend(["category = ?", "category_source = ?"])
                        values.extend([clean_cat, "ai"])
                else:
                    if clean_cat:
                        updates.extend(["category = ?", "category_source = ?"])
                        values.extend([clean_cat, "manual"])
                    else:
                        updates.extend(["category = ?", "category_source = ?"])
                        values.extend(["", ""])
            if read_finished is not None:
                updates.append("read_finished = ?")
                values.append(1 if read_finished else 0)
                if read_finished:
                    if int(existing["finished_at"] or 0) == 0:
                        updates.append("finished_at = ?")
                        values.append(int(time.time()))
                else:
                    updates.append("finished_at = ?")
                    values.append(0)
            if updates:
                values.append(clean_key)
                self._conn.execute(
                    f"UPDATE books SET {', '.join(updates)} WHERE book_key = ?",
                    tuple(values),
                )
                self._conn.commit()
        return self.get_book(clean_key)

    def backfill_books_metadata(self, importer_module) -> int:
        """启动时幂等回填存量 EPUB 的作者、出版年、简介、分类、字数与封面（绝不覆盖手动/AI分类）。"""
        with self._lock:
            rows = self._conn.execute(
                """
                SELECT book_key, book_title, author, published_year, category, category_source, word_count
                FROM books
                WHERE LOWER(book_format) = 'epub'
                """
            ).fetchall()
            done_keys = {
                r["k"][len("epub_meta_backfilled_v2::"):]
                for r in self._conn.execute(
                    "SELECT k FROM app_settings WHERE k LIKE 'epub_meta_backfilled_v2::%'"
                ).fetchall()
            }
        updated = 0
        for row in rows:
            bk = row["book_key"]
            if bk in done_keys:
                continue
            epub_path = self.get_epub_file_path(bk)
            if not epub_path:
                continue
            try:
                meta = importer_module.extract_epub_metadata(epub_path, fallback_title=row["book_title"])
                clean_author = str(meta.get("author") or "").strip()
                clean_year = str(meta.get("published_year") or "").strip()
                clean_desc = str(meta.get("description") or "").strip()[:400]
                clean_cat = str(meta.get("category") or "").strip()
                raw_subjects = meta.get("subjects") or []
                subjects_json = json.dumps(raw_subjects, ensure_ascii=False) if raw_subjects else ""
                wc = max(0, int(meta.get("word_count") or 0))
                if self.get_epub_cover_path(bk) is None and not self.is_epub_cover_missing(bk):
                    cover_res = importer_module.extract_epub_cover_bytes(
                        epub_path, cover_href=str(meta.get("cover_href") or "")
                    )
                    if cover_res:
                        self.save_epub_cover(bk, cover_res[0], cover_res[1])
                    else:
                        self.mark_epub_cover_missing(bk)
                with self._lock:
                    self._conn.execute(
                        """
                        UPDATE books SET
                            author = CASE WHEN author = '' AND ? != '' THEN ? ELSE author END,
                            published_year = CASE WHEN published_year = '' AND ? != '' THEN ? ELSE published_year END,
                            description = CASE WHEN description = '' AND ? != '' THEN ? ELSE description END,
                            category = CASE WHEN category_source IN ('manual', 'ai') THEN category WHEN category = '' AND ? != '' THEN ? ELSE category END,
                            category_source = CASE WHEN category_source IN ('manual', 'ai') THEN category_source WHEN category = '' AND ? != '' THEN 'epub' ELSE category_source END,
                            raw_subjects = CASE WHEN raw_subjects = '' AND ? != '' THEN ? ELSE raw_subjects END,
                            word_count = CASE WHEN word_count = 0 AND ? > 0 THEN ? ELSE word_count END
                        WHERE book_key = ?
                        """,
                        (
                            clean_author, clean_author,
                            clean_year, clean_year,
                            clean_desc, clean_desc,
                            clean_cat, clean_cat,
                            clean_cat,
                            subjects_json, subjects_json,
                            wc, wc,
                            bk,
                        ),
                    )
                    self._conn.execute(
                        "INSERT INTO app_settings (k, v) VALUES (?, '1') ON CONFLICT(k) DO UPDATE SET v = '1'",
                        (f"epub_meta_backfilled_v2::{bk}",),
                    )
                    self._conn.commit()
                updated += 1
            except Exception:
                continue
        return updated

    def save_epub_progress(
        self,
        book_key: str,
        spine_index: int,
        chapter_href: str,
        chapter_title: str,
        scroll_ratio: float,
    ) -> dict:
        clean_key = (book_key or "").strip()
        if not clean_key:
            raise ValueError("missing book_key")
        ratio = max(0.0, min(1.0, float(scroll_ratio or 0.0)))
        idx = max(0, int(spine_index or 0))
        now = int(time.time())
        payload = {
            "book_key": clean_key,
            "spine_index": idx,
            "chapter_href": (chapter_href or "").strip(),
            "chapter_title": (chapter_title or "").strip(),
            "scroll_ratio": ratio,
            "updated_at": now,
        }
        with self._lock:
            self._conn.execute(
                """
                INSERT INTO app_settings (k, v) VALUES (?, ?)
                ON CONFLICT(k) DO UPDATE SET v = excluded.v
                """,
                (f"epub_prog::{clean_key}", json.dumps(payload, ensure_ascii=False)),
            )
            if payload["chapter_title"]:
                self._conn.execute(
                    "UPDATE books SET chapter_title = ?, updated_at = ? WHERE book_key = ?",
                    (payload["chapter_title"], now, clean_key),
                )
            else:
                self._conn.execute(
                    "UPDATE books SET updated_at = ? WHERE book_key = ?",
                    (now, clean_key),
                )
            self._conn.commit()
        return payload

    def get_epub_progress(self, book_key: str) -> dict | None:
        clean_key = (book_key or "").strip()
        if not clean_key:
            return None
        with self._lock:
            row = self._conn.execute(
                "SELECT v FROM app_settings WHERE k = ?",
                (f"epub_prog::{clean_key}",),
            ).fetchone()
        if not row:
            return None
        try:
            data = json.loads(row["v"])
            return data if isinstance(data, dict) else None
        except Exception:
            return None

    def record_reading_sessions(self, sessions: list[dict]) -> dict:
        """幂等入账客户端上报的阅读会话明细，并累加 books.read_seconds / 更新更早 started_at。"""
        max_batch = 200
        max_duration = 14400
        allowed_sources = {"ios_txt", "ios_epub", "ios_listen", "pwa", "userscript", ""}
        if len(sessions) > max_batch:
            raise ValueError("too many sessions")

        accepted = 0
        duplicate = 0
        ignored = 0
        now = int(time.time())

        def _is_strict_int(val) -> bool:
            return isinstance(val, int) and not isinstance(val, bool)

        with self._lock:
            for item in sessions:
                if not isinstance(item, dict):
                    ignored += 1
                    continue
                session_id = str(item.get("session_id") or "").strip()
                book_key = str(item.get("book_key") or "").strip()
                raw_source = str(item.get("source") or "").strip().lower()
                source = raw_source if raw_source in allowed_sources else ""
                started_at = item.get("started_at")
                ended_at = item.get("ended_at")
                duration_sec = item.get("duration_sec")

                if (
                    not session_id
                    or len(session_id) > 128
                    or not book_key
                    or not _is_strict_int(started_at)
                    or not _is_strict_int(ended_at)
                    or not _is_strict_int(duration_sec)
                    or started_at <= 0
                    or ended_at < started_at
                    or duration_sec < 1
                    or duration_sec > max_duration
                ):
                    ignored += 1
                    continue

                exists = self._conn.execute(
                    "SELECT 1 FROM books WHERE book_key = ?",
                    (book_key,),
                ).fetchone()
                if not exists:
                    ignored += 1
                    continue

                cur = self._conn.execute(
                    """
                    INSERT OR IGNORE INTO reading_sessions
                        (session_id, book_key, source, started_at, ended_at, duration_sec, created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                    (session_id, book_key, source, started_at, ended_at, duration_sec, now),
                )
                if cur.rowcount == 0:
                    duplicate += 1
                    continue

                accepted += 1
                self._conn.execute(
                    """
                    UPDATE books
                    SET read_seconds = read_seconds + ?,
                        started_at = CASE
                            WHEN started_at = 0 OR started_at > ? THEN ?
                            ELSE started_at
                        END
                    WHERE book_key = ?
                    """,
                    (duration_sec, started_at, started_at, book_key),
                )
            self._conn.commit()
        return {"accepted": accepted, "duplicate": duplicate, "ignored": ignored}

    def delete_book(self, book_key: str) -> None:
        with self._lock:
            self._conn.execute("DELETE FROM books WHERE book_key = ?", (book_key,))
            self._conn.execute("DELETE FROM cached_chapters WHERE book_key = ?", (book_key,))
            self._conn.execute("DELETE FROM reading_sessions WHERE book_key = ?", (book_key,))
            self._conn.execute("DELETE FROM app_settings WHERE k = ?", (f"epub_prog::{book_key}",))
            self._conn.execute("DELETE FROM app_settings WHERE k = ?", (f"epub_meta_backfilled_v1::{book_key}",))
            self._conn.commit()
        for p in self._epub_paths(book_key):
            if os.path.exists(p):
                try:
                    os.unlink(p)
                except OSError:
                    pass
        stem = self._epub_cover_stem(book_key)
        for ext in (".jpg", ".jpeg", ".png", ".webp", ".gif", ".missing"):
            p = stem + ext
            if os.path.exists(p):
                try:
                    os.unlink(p)
                except OSError:
                    pass

    def delete_cached_chapter(self, chapter_url: str) -> str:
        with self._lock:
            row = self._conn.execute(
                "SELECT book_key FROM cached_chapters WHERE chapter_url = ?",
                (chapter_url,),
            ).fetchone()
            book_key = row["book_key"] if row else ""
            self._conn.execute(
                "DELETE FROM cached_chapters WHERE chapter_url = ?", (chapter_url,)
            )
            self._conn.commit()
            return book_key

    def clear_book_cache(self, book_key: str) -> None:
        with self._lock:
            self._conn.execute(
                "DELETE FROM cached_chapters WHERE book_key = ?", (book_key,)
            )
            self._conn.commit()

    def import_book_chapters(
        self,
        book_key: str,
        book_title: str,
        site_name: str,
        catalog_url: str,
        chapters: list[tuple[str, str, str]],
        author: str = "",
        published_year: str = "",
    ) -> dict:
        """在单事务内批量导入电子书全部章节并维护上下章链表，供客户端按需离线拉取。"""
        clean_key = (book_key or "").strip()
        if not clean_key:
            raise ValueError("missing book_key")
        if not chapters:
            raise ValueError("empty chapters")
        clean_title = (book_title or "").strip() or "未命名书籍"
        clean_site = (site_name or "").strip() or "Z-Library"
        safe_catalog = canonicalize_chapter_url(catalog_url) if is_safe_http_url(catalog_url) else ""

        normalized: list[tuple[str, str, str]] = []
        for ch_title, ch_url, content_text in chapters:
            if not is_safe_http_url(ch_url):
                raise ValueError(f"invalid chapter_url: {ch_url}")
            safe_url = canonicalize_chapter_url(ch_url)
            clean_ch_title = (ch_title or "").strip() or safe_url
            clean_body = (content_text or "").strip()[:250000]
            if not clean_body:
                continue
            normalized.append((clean_ch_title, safe_url, clean_body))

        if not normalized:
            raise ValueError("empty chapters after normalization")

        now = int(time.time())
        first_title, first_url, _ = normalized[0]
        total_chars = 0

        with self._lock:
            self._conn.execute(
                "DELETE FROM cached_chapters WHERE book_key = ?",
                (clean_key,),
            )
            rows_to_insert = []
            total_len = len(normalized)
            for idx, (ch_title, ch_url, clean_body) in enumerate(normalized):
                prev_url = normalized[idx - 1][1] if idx > 0 else ""
                next_url = normalized[idx + 1][1] if idx + 1 < total_len else ""
                total_chars += len(clean_body)
                rows_to_insert.append(
                    (
                        ch_url,
                        clean_key,
                        clean_title,
                        ch_title,
                        clean_body,
                        now,
                        prev_url,
                        next_url,
                        idx + 1,
                    )
                )

            self._conn.executemany(
                """
                INSERT INTO cached_chapters (
                    chapter_url, book_key, book_title, chapter_title,
                    content_text, cached_at, prev_url, next_url, seq
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(chapter_url) DO UPDATE SET
                    book_key = excluded.book_key,
                    book_title = excluded.book_title,
                    chapter_title = excluded.chapter_title,
                    content_text = excluded.content_text,
                    cached_at = excluded.cached_at,
                    prev_url = excluded.prev_url,
                    next_url = excluded.next_url,
                    seq = excluded.seq
                """,
                rows_to_insert,
            )

            clean_author = (author or "").strip()
            clean_year = (published_year or "").strip()
            self._conn.execute(
                """
                INSERT INTO books (
                    book_key, book_title, site_name, chapter_title,
                    chapter_url, catalog_url, pinned, updated_at, created_at,
                    author, published_year, word_count
                ) VALUES (?, ?, ?, ?, ?, ?, 0, ?, ?, ?, ?, ?)
                ON CONFLICT(book_key) DO UPDATE SET
                    book_title = excluded.book_title,
                    site_name = CASE WHEN excluded.site_name != '' THEN excluded.site_name ELSE books.site_name END,
                    chapter_title = excluded.chapter_title,
                    chapter_url = excluded.chapter_url,
                    catalog_url = CASE WHEN excluded.catalog_url != '' THEN excluded.catalog_url ELSE books.catalog_url END,
                    updated_at = excluded.updated_at,
                    author = CASE WHEN excluded.author != '' THEN excluded.author ELSE books.author END,
                    published_year = CASE WHEN excluded.published_year != '' THEN excluded.published_year ELSE books.published_year END,
                    word_count = excluded.word_count
                """,
                (clean_key, clean_title, clean_site, first_title, first_url, safe_catalog, now, now, clean_author, clean_year, total_chars),
            )
            self._conn.commit()
            is_complete = self._is_book_complete_locked(clean_key)

        book_dict = self.get_book(clean_key) or {
            "book_key": clean_key,
            "book_title": clean_title,
            "site_name": clean_site,
            "chapter_title": first_title,
            "chapter_url": first_url,
            "catalog_url": safe_catalog,
            "pinned": 0,
            "updated_at": now,
            "total_chars": total_chars,
            "is_complete": is_complete,
        }
        book_dict["cache_count"] = len(normalized)
        book_dict["has_cache"] = 1
        book_dict["latest_cached_url"] = normalized[-1][1]
        return {
            "book_key": clean_key,
            "cache_count": len(normalized),
            "total_chars": total_chars,
            "is_complete": is_complete,
            "book": book_dict,
        }

    def upsert_push_subscription(
        self, endpoint: str, p256dh: str, auth: str, user_agent: str = ""
    ) -> dict:
        ep = (endpoint or "").strip()
        k_p256dh = (p256dh or "").strip()
        k_auth = (auth or "").strip()
        if not is_safe_http_url(ep) or not k_p256dh or not k_auth:
            raise ValueError("invalid push subscription")
        now = int(time.time())
        ua = (user_agent or "").strip()[:300]
        with self._lock:
            existing = self._conn.execute(
                "SELECT created_at FROM push_subscriptions WHERE endpoint = ?",
                (ep,),
            ).fetchone()
            created_at = int(existing["created_at"]) if existing else now
            self._conn.execute(
                """
                INSERT INTO push_subscriptions (endpoint, p256dh, auth, user_agent, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(endpoint) DO UPDATE SET
                    p256dh = excluded.p256dh,
                    auth = excluded.auth,
                    user_agent = CASE
                        WHEN excluded.user_agent != '' THEN excluded.user_agent
                        ELSE push_subscriptions.user_agent
                    END,
                    updated_at = excluded.updated_at
                """,
                (ep, k_p256dh, k_auth, ua, created_at, now),
            )
            self._conn.commit()
            return {
                "endpoint": ep,
                "p256dh": k_p256dh,
                "auth": k_auth,
                "user_agent": ua,
                "created_at": created_at,
                "updated_at": now,
            }

    def delete_push_subscription(self, endpoint: str) -> bool:
        ep = (endpoint or "").strip()
        if not ep:
            return False
        with self._lock:
            cur = self._conn.execute(
                "DELETE FROM push_subscriptions WHERE endpoint = ?",
                (ep,),
            )
            self._conn.commit()
            return cur.rowcount > 0

    def list_push_subscriptions(self) -> list[dict]:
        with self._lock:
            rows = self._conn.execute(
                """
                SELECT endpoint, p256dh, auth, user_agent, created_at, updated_at
                FROM push_subscriptions
                ORDER BY updated_at DESC
                """
            ).fetchall()
            return [dict(r) for r in rows]

    def count_push_subscriptions(self) -> int:
        with self._lock:
            row = self._conn.execute(
                "SELECT COUNT(*) AS c FROM push_subscriptions"
            ).fetchone()
            return int(row["c"]) if row else 0

    def get_setting(self, key: str, default: str = "") -> str:
        clean_key = (key or "").strip()
        if not clean_key:
            return default
        with self._lock:
            row = self._conn.execute(
                "SELECT v FROM app_settings WHERE k = ?",
                (clean_key,),
            ).fetchone()
            return str(row["v"]) if row else default

    def set_setting(self, key: str, value: str) -> None:
        clean_key = (key or "").strip()
        if not clean_key:
            return
        with self._lock:
            self._conn.execute(
                """
                INSERT INTO app_settings (k, v) VALUES (?, ?)
                ON CONFLICT(k) DO UPDATE SET v = excluded.v
                """,
                (clean_key, "" if value is None else str(value)),
            )
            self._conn.commit()

    def close(self):
        with self._lock:
            self._conn.close()
