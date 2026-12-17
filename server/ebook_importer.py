#!/usr/bin/env python3
"""
电子书（EPUB / TXT）流式拆章与纯文字入库模块（仅依赖 Python 3 标准库）。
设计目标：适应 VPS 200MB 内存上限，逐条读取 ZIP 内 HTML/XHTML，遇 <img> 插入纯文本占位符，
自动拆分超长章节，复用 BookshelfStore 原有表结构与阅读协议。
"""

from __future__ import annotations

import hashlib
import os
import posixpath
import re
import urllib.parse
import xml.etree.ElementTree as ET
import zipfile
from html.parser import HTMLParser

MAX_EBOOK_UPLOAD_BYTES = 80 * 1024 * 1024
MAX_CHAPTER_CHARS = 30000
MAX_ZIP_ENTRY_BYTES = 20 * 1024 * 1024
MAX_TOTAL_HTML_BYTES = 120 * 1024 * 1024

_SKIP_TAGS = frozenset({"script", "style", "head", "svg", "noscript"})
_BLOCK_TAGS = frozenset(
    {
        "p",
        "div",
        "li",
        "blockquote",
        "h1",
        "h2",
        "h3",
        "h4",
        "h5",
        "h6",
        "tr",
        "section",
        "article",
        "dt",
        "dd",
        "pre",
        "figcaption",
    }
)
_VOID_BREAK_TAGS = frozenset({"br", "hr"})
_HEADING_TAGS = frozenset({"h1", "h2", "h3"})

_GENERIC_IMG_TOKENS = frozenset(
    {
        "img",
        "image",
        "pic",
        "picture",
        "photo",
        "cover",
        "illustration",
        "figure",
        "fig",
        "插图",
        "图片",
        "封面",
    }
)
_FILENAME_LIKE_RE = re.compile(
    r"^(?:[a-z0-9_./\\-]+\.(?:jpe?g|png|gif|webp|svg|bmp|tiff?)|(?:img|image|pic|fig|p)[_-]?\d+)$",
    re.IGNORECASE,
)

_TXT_HEADING_RE = re.compile(
    r"^(?:"
    r"第\s*[0-9零〇一二两三四五六七八九十百千万]+\s*[章回节卷部篇集话](?:\s+.*|[：:、].*)?"
    r"|(?:序|自序|代自序|序言|序章|序论|前言|引言|引子|楔子|导言|尾声|后记|番外)(?:\s+.*|[：:、].*)?"
    r"|Chapter\s+[0-9IVXLC]+(?:\s+.*|[:.\-].*)?"
    r")$",
    re.IGNORECASE,
)


def _local_tag(tag: str) -> str:
    if "}" in tag:
        return tag.rsplit("}", 1)[1].lower()
    return tag.lower()


def _normalize_ws(text: str) -> str:
    return re.sub(r"\s+", " ", text or "").strip()


def _is_meaningful_alt(alt: str) -> bool:
    cleaned = _normalize_ws(alt)
    if not cleaned:
        return False
    low = cleaned.lower()
    if low in _GENERIC_IMG_TOKENS:
        return False
    if _FILENAME_LIKE_RE.match(cleaned):
        return False
    return True


def _decode_bytes(raw: bytes) -> str:
    for enc in ("utf-8-sig", "utf-8", "gb18030", "big5"):
        try:
            return raw.decode(enc)
        except UnicodeDecodeError:
            continue
    return raw.decode("utf-8", "replace")


def _is_safe_http_url(url: str) -> bool:
    if not url:
        return False
    try:
        parsed = urllib.parse.urlparse(url.strip())
        return parsed.scheme in ("http", "https") and bool(parsed.netloc)
    except Exception:
        return False


class _EpubHTMLParser(HTMLParser):
    """流式提取 EPUB 单节 XHTML/HTML 正文段落，保留图片占位并捕获标题。"""

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self._skip_stack: list[str] = []
        self._in_title_tag = False
        self._title_buf: list[str] = []
        self._heading_tag: str | None = None
        self._heading_buf: list[str] = []
        self._inline_buf: list[str] = []
        self.head_title: str = ""
        self.heading_title: str = ""
        self.paragraphs: list[str] = []

    def _flush_inline(self) -> None:
        if not self._inline_buf:
            return
        text = _normalize_ws("".join(self._inline_buf))
        self._inline_buf.clear()
        if text:
            self.paragraphs.append(text)

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        t = tag.lower()
        if t == "title" and not self.head_title and self._skip_stack == ["head"]:
            self._in_title_tag = True
            self._title_buf.clear()
            return

        if t in _SKIP_TAGS:
            self._skip_stack.append(t)
            return

        if self._skip_stack:
            return

        if t in _BLOCK_TAGS or t in _VOID_BREAK_TAGS:
            self._flush_inline()

        if t in _HEADING_TAGS and not self.heading_title and self._heading_tag is None:
            self._heading_tag = t
            self._heading_buf.clear()

        if t == "img":
            self._flush_inline()
            attr_map = {k.lower(): (v or "") for k, v in attrs}
            alt = attr_map.get("alt", "") or attr_map.get("title", "")
            if _is_meaningful_alt(alt):
                self.paragraphs.append(f"[插图：{_normalize_ws(alt)}]")
            else:
                self.paragraphs.append("[插图]")

    def handle_startendtag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        t = tag.lower()
        if t in _SKIP_TAGS or self._skip_stack:
            return
        if t in _BLOCK_TAGS or t in _VOID_BREAK_TAGS:
            self._flush_inline()
        if t == "img":
            self._flush_inline()
            attr_map = {k.lower(): (v or "") for k, v in attrs}
            alt = attr_map.get("alt", "") or attr_map.get("title", "")
            if _is_meaningful_alt(alt):
                self.paragraphs.append(f"[插图：{_normalize_ws(alt)}]")
            else:
                self.paragraphs.append("[插图]")

    def handle_endtag(self, tag: str) -> None:
        t = tag.lower()
        if t == "title" and self._in_title_tag:
            self._in_title_tag = False
            cand = _normalize_ws("".join(self._title_buf))
            if cand and not self.head_title:
                self.head_title = cand
            self._title_buf.clear()
            return

        if self._skip_stack:
            for idx in range(len(self._skip_stack) - 1, -1, -1):
                if self._skip_stack[idx] == t:
                    del self._skip_stack[idx:]
                    break
            return

        if self._heading_tag == t:
            cand = _normalize_ws("".join(self._heading_buf))
            if cand and not self.heading_title:
                self.heading_title = cand
            self._heading_tag = None
            self._heading_buf.clear()

        if t in _BLOCK_TAGS:
            self._flush_inline()

    def handle_data(self, data: str) -> None:
        if self._in_title_tag:
            self._title_buf.append(data)
            return
        if self._skip_stack:
            return
        if self._heading_tag is not None:
            self._heading_buf.append(data)
        self._inline_buf.append(data)

    def finish(self) -> tuple[str, list[str]]:
        self._flush_inline()
        title = self.heading_title or self.head_title
        paras = list(self.paragraphs)
        if title and paras and paras[0] == title:
            paras = paras[1:]
        return title, paras


def _split_long_chapter(
    title: str, paragraphs: list[str], max_chars: int = MAX_CHAPTER_CHARS
) -> list[tuple[str, str]]:
    clean_paras = [p.strip() for p in paragraphs if p and p.strip()]
    if not clean_paras:
        return []
    joined = "\n".join(clean_paras)
    if len(joined) <= max_chars:
        return [(title, joined)]

    chunks: list[list[str]] = []
    cur_list: list[str] = []
    cur_len = 0

    for para in clean_paras:
        if len(para) > max_chars:
            if cur_list:
                chunks.append(cur_list)
                cur_list = []
                cur_len = 0
            start = 0
            while start < len(para):
                chunks.append([para[start : start + max_chars]])
                start += max_chars
            continue

        added = len(para) + (1 if cur_list else 0)
        if cur_list and cur_len + added > max_chars:
            chunks.append(cur_list)
            cur_list = [para]
            cur_len = len(para)
        else:
            cur_list.append(para)
            cur_len += added

    if cur_list:
        chunks.append(cur_list)

    if len(chunks) == 1:
        return [(title, "\n".join(chunks[0]))]
    return [(f"{title} ({idx})", "\n".join(ch)) for idx, ch in enumerate(chunks, start=1)]


def _normalize_zip_path(base_dir: str, href: str) -> str:
    clean_href = urllib.parse.unquote((href or "").split("#", 1)[0].strip())
    if not clean_href:
        return ""
    joined = posixpath.join(base_dir, clean_href) if base_dir else clean_href
    norm = posixpath.normpath(joined).lstrip("/")
    return "" if norm == "." else norm


def _read_zip_member_capped(
    zf: zipfile.ZipFile, name: str, max_bytes: int = MAX_ZIP_ENTRY_BYTES
) -> bytes:
    with zf.open(name, "r") as fp:
        data = fp.read(max_bytes + 1)
    if len(data) > max_bytes:
        raise ValueError(f"EPUB 内部章节文件过大（超过 {max_bytes // (1024 * 1024)} MB）")
    return data


def _parse_nav_toc(
    zf: zipfile.ZipFile, nav_path: str, toc_map: dict[str, str]
) -> None:
    try:
        raw = _read_zip_member_capped(zf, nav_path, max_bytes=4 * 1024 * 1024)
        root = ET.fromstring(_decode_bytes(raw))
    except Exception:
        return
    nav_dir = posixpath.dirname(nav_path)
    for elem in root.iter():
        if _local_tag(elem.tag) != "a":
            continue
        href = elem.attrib.get("href", "")
        text = _normalize_ws("".join(elem.itertext()))
        norm = _normalize_zip_path(nav_dir, href)
        if norm and text and norm not in toc_map:
            toc_map[norm] = text


def _parse_ncx_toc(
    zf: zipfile.ZipFile, ncx_path: str, toc_map: dict[str, str]
) -> None:
    try:
        raw = _read_zip_member_capped(zf, ncx_path, max_bytes=4 * 1024 * 1024)
        root = ET.fromstring(_decode_bytes(raw))
    except Exception:
        return
    ncx_dir = posixpath.dirname(ncx_path)
    for np in root.iter():
        if _local_tag(np.tag) != "navpoint":
            continue
        label_text = ""
        src_href = ""
        for child in np:
            lt = _local_tag(child.tag)
            if lt == "navlabel":
                label_text = _normalize_ws("".join(child.itertext()))
            elif lt == "content":
                src_href = child.attrib.get("src", "")
        norm = _normalize_zip_path(ncx_dir, src_href)
        if norm and label_text and norm not in toc_map:
            toc_map[norm] = label_text


def _find_opf_path(zf: zipfile.ZipFile, names_set: set[str]) -> str:
    if "META-INF/container.xml" in names_set:
        try:
            raw = _read_zip_member_capped(zf, "META-INF/container.xml", max_bytes=512 * 1024)
            root = ET.fromstring(_decode_bytes(raw))
            for elem in root.iter():
                if _local_tag(elem.tag) == "rootfile":
                    fp = (elem.attrib.get("full-path") or "").lstrip("/")
                    if fp in names_set:
                        return fp
        except Exception:
            pass
    for name in sorted(names_set):
        if name.lower().endswith(".opf"):
            return name
    return ""


def _is_cover_only_page(title: str, paragraphs: list[str]) -> bool:
    if len(paragraphs) != 1 or not paragraphs[0].startswith("[插图"):
        return False
    t = (title or "").strip().lower()
    return t in ("", "cover", "封面", "cover page", "title page")


def parse_epub_file(
    file_path: str, fallback_title: str = ""
) -> tuple[str, list[tuple[str, str]]]:
    with zipfile.ZipFile(file_path, "r") as zf:
        all_names = [info.filename for info in zf.infolist() if not info.is_dir()]
        names_set = set(all_names)
        lower_lookup = {n.lower(): n for n in all_names}

        opf_path = _find_opf_path(zf, names_set)
        parsed_book_title = ""
        spine_paths: list[str] = []
        toc_map: dict[str, str] = {}

        if opf_path:
            opf_raw = _read_zip_member_capped(zf, opf_path, max_bytes=8 * 1024 * 1024)
            opf_root = ET.fromstring(_decode_bytes(opf_raw))
            opf_dir = posixpath.dirname(opf_path)

            manifest: dict[str, tuple[str, str, str]] = {}
            spine_ids: list[str] = []
            spine_toc_id = ""

            for elem in opf_root.iter():
                lt = _local_tag(elem.tag)
                if lt == "title" and not parsed_book_title:
                    t = _normalize_ws("".join(elem.itertext()))
                    if t:
                        parsed_book_title = t
                elif lt == "item":
                    item_id = elem.attrib.get("id", "")
                    href = elem.attrib.get("href", "")
                    mtype = (elem.attrib.get("media-type") or "").lower()
                    props = (elem.attrib.get("properties") or "").lower()
                    zpath = _normalize_zip_path(opf_dir, href)
                    if item_id and zpath:
                        manifest[item_id] = (zpath, mtype, props)
                elif lt == "spine":
                    spine_toc_id = elem.attrib.get("toc", "")
                    for child in elem:
                        if _local_tag(child.tag) == "itemref":
                            idref = child.attrib.get("idref", "")
                            if idref:
                                spine_ids.append(idref)

            # 先解析 EPUB3 nav，再解析 EPUB2 ncx
            for zpath, mtype, props in manifest.values():
                if "nav" in props.split() and zpath in names_set:
                    _parse_nav_toc(zf, zpath, toc_map)
            if spine_toc_id and spine_toc_id in manifest:
                ncx_path = manifest[spine_toc_id][0]
                if ncx_path in names_set:
                    _parse_ncx_toc(zf, ncx_path, toc_map)
            else:
                for zpath, mtype, _ in manifest.values():
                    if mtype == "application/x-dtbncx+xml" and zpath in names_set:
                        _parse_ncx_toc(zf, zpath, toc_map)
                        break

            for idref in spine_ids:
                entry = manifest.get(idref)
                if not entry:
                    continue
                zpath, mtype, _ = entry
                if zpath not in names_set:
                    zpath = lower_lookup.get(zpath.lower(), "")
                if not zpath:
                    continue
                is_html = (
                    "html" in mtype
                    or zpath.lower().endswith((".xhtml", ".html", ".htm"))
                )
                if is_html:
                    spine_paths.append(zpath)

        def extract_paths(paths: list[str]) -> list[tuple[str, str]]:
            chapters_out: list[tuple[str, str]] = []
            total_html_bytes = 0
            seq_idx = 0
            for zpath in paths:
                raw = _read_zip_member_capped(zf, zpath)
                total_html_bytes += len(raw)
                if total_html_bytes > MAX_TOTAL_HTML_BYTES:
                    raise ValueError("EPUB 正文 HTML 总体积超出解析上限")
                parser = _EpubHTMLParser()
                parser.feed(_decode_bytes(raw))
                parser.close()
                extracted_title, paras = parser.finish()
                if not paras:
                    continue
                toc_title = toc_map.get(zpath, "")
                raw_title = toc_title or extracted_title
                if _is_cover_only_page(raw_title, paras):
                    continue
                seq_idx += 1
                ch_title = raw_title or f"第 {seq_idx} 节"
                chapters_out.extend(_split_long_chapter(ch_title, paras))
            return chapters_out

        chapters = extract_paths(spine_paths) if spine_paths else []
        if not chapters:
            fallback_paths = sorted(
                n
                for n in all_names
                if n.lower().endswith((".xhtml", ".html", ".htm"))
                and not posixpath.basename(n).lower().startswith("nav")
            )
            chapters = extract_paths(fallback_paths)

    if not chapters:
        raise ValueError("该电子书未提取到可读文字内容（可能是纯扫描图片版）")

    final_title = parsed_book_title or fallback_title or "未命名书籍"
    return final_title, chapters


def parse_txt_file(
    file_path: str, fallback_title: str = ""
) -> tuple[str, list[tuple[str, str]]]:
    with open(file_path, "rb") as fp:
        raw = fp.read(MAX_EBOOK_UPLOAD_BYTES + 1)
    if len(raw) > MAX_EBOOK_UPLOAD_BYTES:
        raise ValueError("TXT 文件过大")
    text = _decode_bytes(raw)
    lines = [line.strip() for line in text.replace("\r\n", "\n").replace("\r", "\n").split("\n")]
    if not any(lines):
        raise ValueError("TXT 文件内容为空")

    heading_indices: list[int] = []
    for idx, line in enumerate(lines):
        if line and len(line) <= 60 and _TXT_HEADING_RE.match(line):
            heading_indices.append(idx)

    chapters: list[tuple[str, str]] = []
    if len(heading_indices) >= 2:
        first_idx = heading_indices[0]
        if first_idx > 0:
            lead = [l for l in lines[:first_idx] if l]
            if lead:
                chapters.extend(_split_long_chapter("序 / 前言", lead))
        for pos, start_idx in enumerate(heading_indices):
            end_idx = (
                heading_indices[pos + 1] if pos + 1 < len(heading_indices) else len(lines)
            )
            title = lines[start_idx]
            paras = [l for l in lines[start_idx + 1 : end_idx] if l]
            if paras:
                chapters.extend(_split_long_chapter(title, paras))
    else:
        all_paras = [l for l in lines if l]
        if all_paras:
            chunks = _split_long_chapter("正文", all_paras)
            if len(chunks) == 1:
                chapters = [("第 1 部分", chunks[0][1])]
            else:
                chapters = [
                    (f"第 {i} 部分", body) for i, (_, body) in enumerate(chunks, start=1)
                ]

    if not chapters:
        raise ValueError("TXT 文件内容为空")
    return fallback_title or "未命名书籍", chapters


def _stream_sha256_prefix(file_path: str, length: int = 16) -> str:
    h = hashlib.sha256()
    with open(file_path, "rb") as fp:
        while True:
            chunk = fp.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()[:length]


def _detect_extension(file_path: str, filename: str) -> str:
    ext = os.path.splitext((filename or "").strip())[1].lower()
    if ext:
        return ext
    with open(file_path, "rb") as fp:
        magic = fp.read(4)
    if magic == b"PK\x03\x04":
        return ".epub"
    return ".txt"


def import_ebook_into_store(
    store,
    file_path: str,
    filename: str,
    book_title: str = "",
    book_id: str = "",
    author: str = "",
    site_name: str = "Z-Library",
    catalog_url: str = "",
) -> dict:
    ext = _detect_extension(file_path, filename)
    if ext not in (".epub", ".txt"):
        raise ValueError(
            f"暂不支持 {ext.lstrip('.').upper() or '未知'} 格式，当前纯文字模式仅支持 EPUB / TXT"
        )

    stem = os.path.splitext(os.path.basename((filename or "").strip()))[0]
    fallback_title = (book_title or "").strip() or stem or "未命名书籍"

    if ext == ".epub":
        parsed_title, raw_chapters = parse_epub_file(file_path, fallback_title=fallback_title)
    else:
        parsed_title, raw_chapters = parse_txt_file(file_path, fallback_title=fallback_title)

    final_title = (book_title or "").strip() or parsed_title or fallback_title
    clean_site = (site_name or "").strip() or "Z-Library"
    raw_id = (book_id or "").strip()
    clean_id = re.sub(r"[^A-Za-z0-9_.-]+", "_", raw_id).strip("_") if raw_id else ""
    if not clean_id:
        clean_id = _stream_sha256_prefix(file_path)

    if clean_site.lower() == "z-library" and raw_id:
        book_key = f"zlib::{clean_id}"
    else:
        book_key = f"ebook::{clean_id}"

    encoded_id = urllib.parse.quote(clean_id, safe="")
    chapters_payload: list[tuple[str, str, str]] = []
    for idx, (ch_title, content_text) in enumerate(raw_chapters, start=1):
        ch_url = f"https://zh.z-library.sk/book/{encoded_id}/ch/{idx:04d}"
        chapters_payload.append((ch_title, ch_url, content_text))

    safe_catalog = (
        catalog_url.strip()
        if _is_safe_http_url(catalog_url)
        else f"https://zh.z-library.sk/book/{encoded_id}"
    )

    result = store.import_book_chapters(
        book_key=book_key,
        book_title=final_title,
        site_name=clean_site,
        catalog_url=safe_catalog,
        chapters=chapters_payload,
    )
    return {
        "ok": True,
        "book_key": result["book_key"],
        "book_title": final_title,
        "site_name": clean_site,
        "author": (author or "").strip(),
        "cache_count": result["cache_count"],
        "total_chars": result["total_chars"],
        "is_complete": result["is_complete"],
        "book": result["book"],
    }
