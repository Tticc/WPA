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


def _parse_nav_toc_tree(zf: zipfile.ZipFile, nav_path: str) -> list[dict]:
    """解析 EPUB3 nav.xhtml 目录树，保留多级层级与页内锚点。"""
    items: list[dict] = []
    try:
        raw = _read_zip_member_capped(zf, nav_path, max_bytes=4 * 1024 * 1024)
        root = ET.fromstring(_decode_bytes(raw))
    except Exception:
        return items
    base_dir = posixpath.dirname(nav_path)

    def walk_list(list_elem: ET.Element, level: int) -> None:
        for child in list_elem:
            if _local_tag(child.tag) != "li":
                continue
            label = ""
            raw_href = ""
            sublists: list[ET.Element] = []
            for sub in child:
                slt = _local_tag(sub.tag)
                if slt in ("a", "span") and not label:
                    label = _normalize_ws("".join(sub.itertext()))
                    if slt == "a":
                        raw_href = sub.attrib.get("href", "")
                elif slt in ("ol", "ul"):
                    sublists.append(sub)
            if raw_href:
                parts = raw_href.split("#", 1)
                zpath = _normalize_zip_path(base_dir, parts[0])
                frag = urllib.parse.unquote(parts[1].strip()) if len(parts) > 1 else ""
                if zpath:
                    items.append(
                        {
                            "title": label or posixpath.basename(zpath),
                            "href": zpath,
                            "fragment": frag,
                            "level": min(level, 4),
                        }
                    )
            for subl in sublists:
                walk_list(subl, level + 1)

    for nav in root.iter():
        if _local_tag(nav.tag) != "nav":
            continue
        nav_type = " ".join(
            str(v).lower()
            for k, v in nav.attrib.items()
            if k.lower().endswith("type")
        )
        if "toc" not in nav_type and items:
            continue
        for child in nav:
            if _local_tag(child.tag) in ("ol", "ul"):
                walk_list(child, 0)
        if items and "toc" in nav_type:
            break
    return items


def _parse_ncx_toc_tree(zf: zipfile.ZipFile, ncx_path: str) -> list[dict]:
    """解析 EPUB2 toc.ncx 目录树，保留多级层级与页内锚点。"""
    items: list[dict] = []
    try:
        raw = _read_zip_member_capped(zf, ncx_path, max_bytes=4 * 1024 * 1024)
        root = ET.fromstring(_decode_bytes(raw))
    except Exception:
        return items
    base_dir = posixpath.dirname(ncx_path)

    def walk_np(elem: ET.Element, level: int) -> None:
        label = ""
        raw_src = ""
        child_nps: list[ET.Element] = []
        for sub in elem:
            slt = _local_tag(sub.tag)
            if slt == "navlabel" and not label:
                for text_el in sub.iter():
                    if _local_tag(text_el.tag) == "text":
                        label = _normalize_ws("".join(text_el.itertext()))
                        if label:
                            break
            elif slt == "content" and not raw_src:
                raw_src = sub.attrib.get("src", "")
            elif slt == "navpoint":
                child_nps.append(sub)
        if raw_src:
            parts = raw_src.split("#", 1)
            zpath = _normalize_zip_path(base_dir, parts[0])
            frag = urllib.parse.unquote(parts[1].strip()) if len(parts) > 1 else ""
            if zpath:
                items.append(
                    {
                        "title": label or posixpath.basename(zpath),
                        "href": zpath,
                        "fragment": frag,
                        "level": min(level, 4),
                    }
                )
        for cnp in child_nps:
            walk_np(cnp, level + 1)

    navmap = None
    for el in root.iter():
        if _local_tag(el.tag) == "navmap":
            navmap = el
            break
    if navmap is not None:
        for child in navmap:
            if _local_tag(child.tag) == "navpoint":
                walk_np(child, 0)
    return items


def extract_epub_metadata(file_path: str, fallback_title: str = "") -> dict:
    """轻量读取 EPUB 元数据、spine 阅读顺序与多级目录树（不解压/不解析正文 HTML）。"""
    with zipfile.ZipFile(file_path, "r") as zf:
        all_names = [info.filename for info in zf.infolist() if not info.is_dir()]
        names_set = set(all_names)
        lower_lookup = {n.lower(): n for n in all_names}

        def resolve_name(candidate: str) -> str:
            if candidate in names_set:
                return candidate
            return lower_lookup.get(candidate.lower(), "")

        opf_path = _find_opf_path(zf, names_set)
        parsed_title = ""
        parsed_author = ""
        parsed_year = ""
        parsed_description = ""
        raw_subjects: list[str] = []
        meta_cover_id = ""
        cover_href = ""
        manifest: dict[str, tuple[str, str, str]] = {}
        spine_items: list[dict] = []
        toc_tree: list[dict] = []
        toc_map: dict[str, str] = {}

        if opf_path:
            opf_raw = _read_zip_member_capped(zf, opf_path, max_bytes=8 * 1024 * 1024)
            opf_root = ET.fromstring(_decode_bytes(opf_raw))
            opf_dir = posixpath.dirname(opf_path)

            spine_ids: list[str] = []
            spine_toc_id = ""

            for elem in opf_root.iter():
                lt = _local_tag(elem.tag)
                if lt == "title" and not parsed_title:
                    t = _normalize_ws("".join(elem.itertext()))
                    if t:
                        parsed_title = t
                elif lt == "creator" and not parsed_author:
                    a = _normalize_ws("".join(elem.itertext()))
                    if a:
                        parsed_author = a
                elif lt == "date" and not parsed_year:
                    y = extract_year_from_text("".join(elem.itertext()))
                    if y:
                        parsed_year = y
                elif lt == "subject":
                    s = _normalize_ws("".join(elem.itertext()))
                    if s and s not in raw_subjects:
                        raw_subjects.append(s)
                elif lt == "description" and not parsed_description:
                    raw_desc = "".join(elem.itertext())
                    cleaned_desc = _normalize_ws(re.sub(r"<[^>]+>", " ", raw_desc))
                    if cleaned_desc:
                        parsed_description = cleaned_desc[:400]
                elif lt == "meta" and not meta_cover_id:
                    if (elem.attrib.get("name") or "").lower() == "cover":
                        cid = (elem.attrib.get("content") or "").strip()
                        if cid:
                            meta_cover_id = cid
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

            cover_href = _find_cover_href(manifest, meta_cover_id, resolve_name)

            # 优先 EPUB3 nav，其次 EPUB2 ncx
            for zpath, mtype, props in manifest.values():
                if "nav" in props.split():
                    real = resolve_name(zpath)
                    if real:
                        toc_tree = _parse_nav_toc_tree(zf, real)
                        if toc_tree:
                            break
            if not toc_tree:
                ncx_candidates: list[str] = []
                if spine_toc_id and spine_toc_id in manifest:
                    ncx_candidates.append(manifest[spine_toc_id][0])
                for zpath, mtype, _ in manifest.values():
                    if mtype == "application/x-dtbncx+xml":
                        ncx_candidates.append(zpath)
                for cand in ncx_candidates:
                    real = resolve_name(cand)
                    if real:
                        toc_tree = _parse_ncx_toc_tree(zf, real)
                        if toc_tree:
                            break

            # 规范化 toc_tree 路径大小写
            cleaned_toc: list[dict] = []
            for entry in toc_tree:
                real = resolve_name(entry["href"])
                if not real:
                    continue
                cleaned_toc.append(
                    {
                        "title": entry["title"],
                        "href": real,
                        "fragment": entry.get("fragment", ""),
                        "level": int(entry.get("level", 0)),
                    }
                )
                toc_map.setdefault(real, entry["title"])
            toc_tree = cleaned_toc

            for idref in spine_ids:
                entry = manifest.get(idref)
                if not entry:
                    continue
                zpath, mtype, _ = entry
                real = resolve_name(zpath)
                if not real:
                    continue
                is_html = "html" in mtype or real.lower().endswith(
                    (".xhtml", ".html", ".htm")
                )
                if is_html:
                    idx = len(spine_items)
                    spine_items.append(
                        {
                            "index": idx,
                            "href": real,
                            "title": toc_map.get(real, "") or f"第 {idx + 1} 节",
                        }
                    )

        if not spine_items:
            fallback_paths = sorted(
                n
                for n in all_names
                if n.lower().endswith((".xhtml", ".html", ".htm"))
                and not posixpath.basename(n).lower().startswith("nav")
            )
            for idx, real in enumerate(fallback_paths):
                spine_items.append(
                    {
                        "index": idx,
                        "href": real,
                        "title": toc_map.get(real, "") or f"第 {idx + 1} 节",
                    }
                )

        if not spine_items:
            raise ValueError("EPUB 文件中未找到可读章节页面")

        if not toc_tree:
            toc_tree = [
                {
                    "title": s["title"],
                    "href": s["href"],
                    "fragment": "",
                    "level": 0,
                }
                for s in spine_items
            ]

        word_count = estimate_epub_word_count(zf, spine_items)

    final_title = parsed_title or fallback_title or "未命名书籍"
    category = normalize_epub_category(raw_subjects, description=parsed_description)
    return {
        "title": final_title,
        "author": parsed_author,
        "published_year": parsed_year,
        "description": parsed_description,
        "subjects": raw_subjects[:20],
        "category": category,
        "cover_href": cover_href,
        "word_count": word_count,
        "spine": spine_items,
        "toc": toc_tree,
    }


MAX_COVER_BYTES = 5 * 1024 * 1024
_MAX_WORDCOUNT_ENTRY_BYTES = 4 * 1024 * 1024
_MAX_WORDCOUNT_TOTAL_BYTES = 40 * 1024 * 1024
_CJK_CHAR_RE = re.compile(r"[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\u3040-\u30ff\uac00-\ud7af]")
_LATIN_WORD_RE = re.compile(r"[A-Za-z0-9]+(?:['’-][A-Za-z0-9]+)*")
_YEAR_RE = re.compile(r"(?<!\d)(1[89]\d{2}|20\d{2}|2100)(?!\d)")

_NOISE_SUBJECTS = frozenset(
    {
        "general",
        "ebook",
        "ebooks",
        "epub",
        "calibre",
        "z-library",
        "unknown",
        "nonfiction",
        "non-fiction",
        "books",
        "chinese",
        "english",
        "中文",
        "电子书",
        "图书",
        "书籍",
        "畅销书",
        "好书",
    }
)

_CATEGORY_RULES: tuple[tuple[str, tuple[str, ...]], ...] = (
    ("计算机", ("计算机", "编程", "程序设计", "软件", "算法", "人工智能", "机器学习", "深度学习", "python", "java", "swift", "javascript", "computer", "programming", "software", "algorithm", "machine learning", "artificial intelligence", "data science", "coding", "linux", "database", "network")),
    ("经济理财", ("经济", "金融", "投资", "理财", "商业", "管理", "营销", "创业", "股票", "基金", "货币", "economics", "finance", "business", "management", "investing", "investment", "marketing", "accounting", "entrepreneurship", "wealth", "trading")),
    ("心理", ("心理", "认知", "情绪", "精神分析", "抑郁", "焦虑", "心理学", "psychology", "cognitive", "psychotherapy", "neuroscience", "behavioral")),
    ("哲学宗教", ("哲学", "宗教", "思想", "伦理", "逻辑", "佛学", "基督教", "道家", "儒家", "philosophy", "religion", "ethics", "theology", "metaphysics", "buddhism", "christianity", "stoicism")),
    ("政治军事", ("政治", "军事", "战争", "国际关系", "外交", "政府", "法律", "法学", "politics", "political", "military", "war", "law", "legal", "diplomacy", "geopolitics")),
    ("历史", ("历史", "通史", "断代史", "古代史", "近代史", "世界史", "中国史", "史记", "考古", "history", "historical", "archaeology", "civilization", "ancient", "medieval")),
    ("科幻奇幻", ("科幻", "奇幻", "玄幻", "仙侠", "幻想", "science fiction", "sci-fi", "scifi", "fantasy", "cyberpunk", "dystopian", "speculative")),
    ("悬疑推理", ("悬疑", "推理", "侦探", "犯罪", "惊悚", "惊险", "mystery", "thriller", "detective", "crime", "suspense")),
    ("科学技术", ("科学", "物理", "化学", "生物", "天文", "数学", "医学", "工程", "科普", "science", "physics", "chemistry", "biology", "astronomy", "mathematics", "math", "medicine", "engineering", "technology")),
    ("艺术", ("艺术", "摄影", "绘画", "音乐", "建筑", "设计", "电影", "美术", "书法", "art", "photography", "music", "architecture", "design", "cinema", "film", "painting")),
    ("个人成长", ("个人成长", "自我提升", "励志", "习惯", "沟通", "效率", "时间管理", "领导力", "职场", "self-help", "self help", "personal growth", "productivity", "habits", "leadership", "career", "communication")),
    ("教育学习", ("教育", "学习", "英语", "外语", "语言学", "考试", "考研", "托福", "雅思", "四六级", "教学", "育儿", "education", "learning", "language", "study", "teaching", "parenting")),
    ("社会文化", ("社会", "文化", "人类学", "社会学", "传播", "媒体", "女性", "城市", "民俗", "sociology", "social", "culture", "cultural", "anthropology", "media", "gender")),
    ("传记回忆", ("传记", "自传", "回忆录", "名人", "纪实", "biography", "autobiography", "memoir")),
    ("生活百科", ("生活", "健康", "美食", "旅行", "地理", "运动", "健身", "家居", "养生", "烹饪", "health", "travel", "cooking", "food", "lifestyle", "fitness", "sports", "geography")),
    ("精品小说", ("小说", "言情", "都市", "青春", "武侠", "轻小说", "故事", "fiction", "novel", "romance", "short stories", "young adult")),
    ("文学", ("文学", "散文", "诗歌", "随笔", "戏剧", "古典文学", "外国文学", "中国文学", "名著", "literature", "literary", "poetry", "essays", "drama", "classics", "classic")),
)


def extract_year_from_text(text: str) -> str:
    m = _YEAR_RE.search(str(text or ""))
    return m.group(1) if m else ""


def _match_category_in_texts(texts: list[str]) -> str:
    for cat_name, keywords in _CATEGORY_RULES:
        for tok in texts:
            for kw in keywords:
                if kw.isascii():
                    if re.search(rf"(?<![a-z]){re.escape(kw)}(?![a-z])", tok):
                        return cat_name
                elif kw in tok:
                    return cat_name
    return ""


def normalize_epub_category(subjects: list[str] | None, description: str = "") -> str:
    """将 EPUB <dc:subject>（兜底参考 <dc:description>）归一化到 17 个中文分类。"""
    tokens: list[str] = []
    if subjects:
        for raw in subjects:
            for part in re.split(r"[,;/|、；]+|\s+--\s+", str(raw or "")):
                clean = _normalize_ws(part)
                if not clean or len(clean) > 48:
                    continue
                low = clean.lower()
                if low in _NOISE_SUBJECTS or re.fullmatch(r"\d+", clean):
                    continue
                tokens.append(low)
    matched = _match_category_in_texts(tokens)
    if matched:
        return matched
    desc_clean = _normalize_ws(description).lower()
    if desc_clean:
        return _match_category_in_texts([desc_clean])
    return ""


class _WordCountParser(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self._skip_depth = 0
        self.count = 0

    def handle_starttag(self, tag, attrs):
        if tag.lower() in _SKIP_TAGS:
            self._skip_depth += 1

    def handle_endtag(self, tag):
        if tag.lower() in _SKIP_TAGS and self._skip_depth > 0:
            self._skip_depth -= 1

    def handle_data(self, data):
        if self._skip_depth > 0 or not data:
            return
        self.count += len(_CJK_CHAR_RE.findall(data))
        stripped = _CJK_CHAR_RE.sub(" ", data)
        self.count += len(_LATIN_WORD_RE.findall(stripped))


def estimate_epub_word_count(zf: zipfile.ZipFile, spine_items: list[dict]) -> int:
    """轻量流式估算 EPUB 总字数（中文按字、英文/数字按词），严控内存占用。"""
    total_words = 0
    total_bytes = 0
    for item in spine_items:
        href = str(item.get("href") or "")
        if not href:
            continue
        try:
            info = zf.getinfo(href)
        except KeyError:
            continue
        if info.file_size <= 0 or info.file_size > _MAX_WORDCOUNT_ENTRY_BYTES:
            continue
        if total_bytes + info.file_size > _MAX_WORDCOUNT_TOTAL_BYTES:
            break
        try:
            raw = zf.read(info)
        except Exception:
            continue
        total_bytes += len(raw)
        parser = _WordCountParser()
        try:
            parser.feed(_decode_bytes(raw))
            parser.close()
        except Exception:
            continue
        total_words += parser.count
    return total_words


def _is_image_manifest_item(zpath: str, mtype: str) -> bool:
    if mtype.startswith("image/"):
        return True
    return zpath.lower().endswith((".jpg", ".jpeg", ".png", ".webp", ".gif"))


def _find_cover_href(manifest: dict[str, tuple[str, str, str]], meta_cover_id: str, resolve_name) -> str:
    # 1) EPUB3 properties="cover-image"
    for zpath, mtype, props in manifest.values():
        if "cover-image" in props.split() and _is_image_manifest_item(zpath, mtype):
            real = resolve_name(zpath)
            if real:
                return real
    # 2) EPUB2 <meta name="cover" content="<id>">
    if meta_cover_id and meta_cover_id in manifest:
        zpath, mtype, _ = manifest[meta_cover_id]
        if _is_image_manifest_item(zpath, mtype):
            real = resolve_name(zpath)
            if real:
                return real
    # 3) 兜底：id 或文件名包含 cover 的图片资源
    for item_id, (zpath, mtype, _) in manifest.items():
        if not _is_image_manifest_item(zpath, mtype):
            continue
        base = posixpath.basename(zpath).lower()
        if "cover" in item_id.lower() or "cover" in base:
            real = resolve_name(zpath)
            if real:
                return real
    return ""


def _guess_image_ext(path: str, data: bytes) -> str:
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return ".png"
    if data.startswith(b"\xff\xd8\xff"):
        return ".jpg"
    if data.startswith(b"RIFF") and data[8:12] == b"WEBP":
        return ".webp"
    if data.startswith((b"GIF87a", b"GIF89a")):
        return ".gif"
    ext = posixpath.splitext(path)[1].lower()
    return ext if ext in (".jpg", ".jpeg", ".png", ".webp", ".gif") else ".jpg"


def extract_epub_cover_bytes(file_path: str, cover_href: str = "") -> tuple[bytes, str] | None:
    """轻量读取 EPUB 封面图片字节与扩展名（不解压整包）。"""
    try:
        with zipfile.ZipFile(file_path, "r") as zf:
            target = cover_href
            if not target:
                all_names = [info.filename for info in zf.infolist() if not info.is_dir()]
                names_set = set(all_names)
                lower_lookup = {n.lower(): n for n in all_names}

                def resolve_name(candidate: str) -> str:
                    if candidate in names_set:
                        return candidate
                    return lower_lookup.get(candidate.lower(), "")

                opf_path = _find_opf_path(zf, names_set)
                if not opf_path:
                    return None
                opf_raw = _read_zip_member_capped(zf, opf_path, max_bytes=8 * 1024 * 1024)
                opf_root = ET.fromstring(_decode_bytes(opf_raw))
                opf_dir = posixpath.dirname(opf_path)
                manifest: dict[str, tuple[str, str, str]] = {}
                meta_cover_id = ""
                for elem in opf_root.iter():
                    lt = _local_tag(elem.tag)
                    if lt == "meta" and not meta_cover_id and (elem.attrib.get("name") or "").lower() == "cover":
                        meta_cover_id = (elem.attrib.get("content") or "").strip()
                    elif lt == "item":
                        item_id = elem.attrib.get("id", "")
                        href = elem.attrib.get("href", "")
                        mtype = (elem.attrib.get("media-type") or "").lower()
                        props = (elem.attrib.get("properties") or "").lower()
                        zpath = _normalize_zip_path(opf_dir, href)
                        if item_id and zpath:
                            manifest[item_id] = (zpath, mtype, props)
                target = _find_cover_href(manifest, meta_cover_id, resolve_name)
            if not target:
                return None
            info = zf.getinfo(target)
            if info.file_size <= 0 or info.file_size > MAX_COVER_BYTES:
                return None
            data = zf.read(info)
            if not data or len(data) > MAX_COVER_BYTES:
                return None
            return data, _guess_image_ext(target, data)
    except Exception:
        return None


def import_epub_raw_into_store(
    store,
    file_path: str,
    filename: str,
    book_title: str = "",
    book_id: str = "",
    author: str = "",
    site_name: str = "Z-Library",
    catalog_url: str = "",
    year: str = "",
) -> dict:
    """原版 EPUB 直存模式：提取元数据/目录树/字数/封面，保留原始 .epub 文件供 WKWebView 渲染。"""
    stem = os.path.splitext(os.path.basename((filename or "").strip()))[0]
    fallback_title = (book_title or "").strip() or stem or "未命名书籍"
    meta = extract_epub_metadata(file_path, fallback_title=fallback_title)

    final_title = (book_title or "").strip() or meta["title"] or fallback_title
    final_author = (author or "").strip() or meta.get("author", "")
    final_year = extract_year_from_text(year) or meta.get("published_year", "")
    category = str(meta.get("category") or "")
    raw_subjects = meta.get("subjects") or []
    description = str(meta.get("description") or "")
    word_count = int(meta.get("word_count") or 0)
    cover_href = str(meta.get("cover_href") or "")
    meta["title"] = final_title
    meta["author"] = final_author
    meta["published_year"] = final_year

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
    safe_catalog = (
        catalog_url.strip()
        if _is_safe_http_url(catalog_url)
        else f"https://zh.z-library.sk/book/{encoded_id}"
    )

    result = store.import_epub_book(
        book_key=book_key,
        book_title=final_title,
        site_name=clean_site,
        catalog_url=safe_catalog,
        source_path=file_path,
        meta=meta,
        author=final_author,
        published_year=final_year,
        category=category,
        raw_subjects=raw_subjects,
        description=description,
        word_count=word_count,
    )
    cover_res = extract_epub_cover_bytes(file_path, cover_href=cover_href)
    if cover_res:
        store.save_epub_cover(book_key, cover_res[0], cover_res[1])
    else:
        store.mark_epub_cover_missing(book_key)
    return {
        "ok": True,
        "book_key": result["book_key"],
        "book_title": final_title,
        "site_name": clean_site,
        "author": final_author,
        "published_year": final_year,
        "category": (result.get("book") or {}).get("category", category),
        "book_format": "epub",
        "epub_size": result["epub_size"],
        "epub_chapter_count": result["epub_chapter_count"],
        "cache_count": result["epub_chapter_count"],
        "total_chars": word_count,
        "word_count": word_count,
        "is_complete": 1,
        "book": result["book"],
    }


def import_ebook_into_store(
    store,
    file_path: str,
    filename: str,
    book_title: str = "",
    book_id: str = "",
    author: str = "",
    site_name: str = "Z-Library",
    catalog_url: str = "",
    year: str = "",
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
    final_author = (author or "").strip()
    final_year = extract_year_from_text(year)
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
        author=final_author,
        published_year=final_year,
    )
    return {
        "ok": True,
        "book_key": result["book_key"],
        "book_title": final_title,
        "site_name": clean_site,
        "author": final_author,
        "published_year": final_year,
        "cache_count": result["cache_count"],
        "total_chars": result["total_chars"],
        "is_complete": result["is_complete"],
        "book": result["book"],
    }
