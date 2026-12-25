"""PWA 网页与离线阅读 SSR HTML 渲染器。"""

import html
import json
import time
import urllib.parse

from bookshelf_store import build_cache_payload, is_safe_http_url

from .assets_loader import (
    BASE_THEME_CSS,
    BOOKSHELF_CSS,
    BOOKSHELF_HEAD_SCRIPT,
    BOOKSHELF_MAIN_SCRIPT,
    OFFLINE_IDB_SCRIPT,
    PWA_HOME_BOOT_SCRIPT,
    PWA_META_COMMON,
    PWA_STANDALONE_NAV_SCRIPT,
    PWA_THEME_COLOR_AUTO,
    READER_CORE_SCRIPT,
    READER_STYLES,
    READER_THEME_BOOT_SCRIPT,
)


def format_relative_time(ts: int) -> str:
    diff = max(0, int(time.time()) - int(ts))
    if diff < 60:
        return "刚刚"
    if diff < 3600:
        return f"{diff // 60} 分钟前"
    if diff < 86400:
        return f"{diff // 3600} 小时前"
    return time.strftime("%m-%d %H:%M", time.localtime(ts))


def format_wan_words(total_chars: int) -> str:
    """将总字数换算为以万为单位的四舍五入一位小数字符串。"""
    chars = max(0, int(total_chars or 0))
    tenths = (chars + 500) // 1000
    return f"{tenths // 10}.{tenths % 10} 万字"


def render_reader_body_markup(
    book_title: str = "",
    chapter_title: str = "",
    chapter_url: str = "",
    paragraphs_html: str = "",
    prev_href: str = "",
    next_href: str = "",
    toc_href: str = "/",
) -> str:
    esc = html.escape
    prev_foot = (
        f'<a id="r-foot-prev" class="nav-btn" data-nav="prev" href="{esc(prev_href)}">上一章</a>'
        if prev_href
        else '<a id="r-foot-prev" class="nav-btn disabled" data-nav="prev" href="#" aria-disabled="true">上一章</a>'
    )
    next_foot = (
        f'<a id="r-foot-next" class="nav-btn primary" data-nav="next" href="{esc(next_href)}">下一章</a>'
        if next_href
        else '<a id="r-foot-next" class="nav-btn disabled" data-nav="next" href="#" aria-disabled="true">已到缓存末章</a>'
    )
    return f"""  <div id="ncr-reader-root">
    <header class="r-topbar" id="r-topbar">
      <a class="tb-btn" id="r-home-btn" href="/?home=1" data-go-home="1">← 书架</a>
      <div class="r-topbar-title" id="r-topbar-title">{esc(chapter_title)}</div>
      <a class="tb-btn" id="r-origin-link" href="{esc(chapter_url or '#')}" target="_blank" rel="noopener noreferrer">原站</a>
    </header>

    <main class="wrap" id="r-main">
      <div class="status-line">
        <span class="book-name" id="r-book-name">{esc(book_title)}</span>
        <span class="status-right">
          <span class="cache-pill" id="r-cache-badge"></span>
        </span>
      </div>
      <h1 id="r-title">{esc(chapter_title)}</h1>
      <article id="r-content">{paragraphs_html}</article>
      <div id="r-tail-spacer"></div>
      <div class="nav-row">
        {next_foot}
        <a id="r-foot-toc" class="nav-btn" href="{esc(toc_href)}">目录</a>
        {prev_foot}
      </div>
    </main>

    <footer class="r-bottombar" id="r-bottombar">
      <a id="r-bar-prev" class="tb-btn{' disabled' if not prev_href else ''}" data-nav="prev" href="{esc(prev_href or '#')}">上一章</a>
      <a id="r-bar-toc" class="tb-btn" href="{esc(toc_href)}">目录</a>
      <button id="r-bar-tts" type="button" class="tb-btn">听书</button>
      <button id="r-bar-settings" type="button" class="tb-btn">设置</button>
      <a id="r-bar-next" class="tb-btn primary{' disabled' if not next_href else ''}" data-nav="next" href="{esc(next_href or '#')}">下一章</a>
    </footer>

    <div class="r-tts-dock" id="r-tts-dock" aria-hidden="true">
      <button type="button" class="tts-dock-btn primary" id="r-tts-toggle">暂停</button>
      <button type="button" class="tts-dock-btn" id="r-tts-prev">上段</button>
      <button type="button" class="tts-dock-btn" id="r-tts-next">下段</button>
      <button type="button" class="tts-dock-btn" id="r-tts-rate-quick">1.0x</button>
      <span class="tts-sleep-pill" id="r-tts-sleep-pill"></span>
      <span class="tts-dock-spacer"></span>
      <button type="button" class="tts-dock-btn danger" id="r-tts-stop">停止</button>
    </div>

    <section class="r-sheet" id="r-sheet" aria-hidden="true">
      <div class="sheet-head">
        <span>阅读设置</span>
        <button type="button" class="seg-btn" id="r-sheet-close">完成</button>
      </div>
      <div class="sheet-row">
        <span class="sheet-label">主题配色</span>
        <div class="seg-group" id="r-theme-group">
          <button type="button" class="seg-btn" data-set-theme="paper">羊皮纸</button>
          <button type="button" class="seg-btn" data-set-theme="green">豆沙绿</button>
          <button type="button" class="seg-btn" data-set-theme="light">纯净白</button>
          <button type="button" class="seg-btn" data-set-theme="oled">OLED 黑</button>
        </div>
      </div>
      <div class="sheet-row">
        <span class="sheet-label">字号大小</span>
        <div class="seg-group">
          <button type="button" class="seg-btn" id="r-fs-dec">A-</button>
          <span class="fs-val" id="r-fs-val">19px</span>
          <button type="button" class="seg-btn" id="r-fs-inc">A+</button>
        </div>
      </div>
      <div class="sheet-row">
        <span class="sheet-label">字体风格</span>
        <div class="seg-group" id="r-font-group">
          <button type="button" class="seg-btn" data-set-font="sans">黑体</button>
          <button type="button" class="seg-btn" data-set-font="serif">宋体</button>
          <button type="button" class="seg-btn" data-set-font="kai">楷体</button>
        </div>
      </div>
      <div class="sheet-row">
        <span class="sheet-label">预缓章数</span>
        <div class="seg-group" id="r-prefetch-group">
          <button type="button" class="seg-btn" data-set-prefetch="5">5章</button>
          <button type="button" class="seg-btn" data-set-prefetch="10">10章</button>
          <button type="button" class="seg-btn" data-set-prefetch="20">20章</button>
          <button type="button" class="seg-btn" data-set-prefetch="30">30章</button>
        </div>
      </div>
      <div class="sheet-row">
        <span class="sheet-label">本地缓存</span>
        <div class="seg-group">
          <span class="cache-stat-txt" id="r-local-stat">--</span>
          <button type="button" class="seg-btn" id="r-cache-now">补齐缓存</button>
          <button type="button" class="seg-btn" id="r-cache-clear">清空</button>
        </div>
      </div>
      <div class="sheet-row">
        <span class="sheet-label">点击翻屏</span>
        <div class="seg-group">
          <button type="button" class="seg-btn" id="r-tap-toggle">已开启</button>
        </div>
      </div>
      <div class="sheet-divider"></div>
      <div class="sheet-row">
        <span class="sheet-label">朗读语速</span>
        <div class="seg-group">
          <button type="button" class="seg-btn" id="r-tts-rate-dec">-</button>
          <span class="fs-val" id="r-tts-rate-val">1.0x</span>
          <button type="button" class="seg-btn" id="r-tts-rate-inc">+</button>
        </div>
      </div>
      <div class="sheet-row">
        <span class="sheet-label">朗读音色</span>
        <div class="seg-group">
          <select id="r-tts-voice" class="tts-select" aria-label="朗读音色">
            <option value="">跟随系统中文</option>
          </select>
        </div>
      </div>
      <div class="sheet-row">
        <span class="sheet-label">定时停止</span>
        <div class="seg-group" id="r-tts-sleep-group">
          <button type="button" class="seg-btn active" data-set-sleep="0">关闭</button>
          <button type="button" class="seg-btn" data-set-sleep="chapter">本章末</button>
          <button type="button" class="seg-btn" data-set-sleep="15">15分</button>
          <button type="button" class="seg-btn" data-set-sleep="30">30分</button>
          <button type="button" class="seg-btn" data-set-sleep="60">60分</button>
        </div>
      </div>
    </section>
  </div>
  <div class="r-toast" id="r-toast"></div>"""


def render_not_found_html(message: str, clear_last_view: bool = True) -> str:
    esc = html.escape
    clear_js = (
        "<script>try{localStorage.removeItem('ncr_pwa_last_view_v1');}catch(e){}</script>"
        if clear_last_view
        else ""
    )
    return f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
{PWA_META_COMMON}
{PWA_THEME_COLOR_AUTO}
<title>{esc(message)} - 小说书架</title>
<style>
{BASE_THEME_CSS}
  .box {{
    max-width: var(--card-narrow-max); margin: var(--space-3xl) auto;
    background: var(--card); border: 1px solid var(--border);
    border-radius: var(--radius-xl); padding: var(--space-xl);
    text-align: center; box-shadow: var(--shadow-card);
  }}
  h1 {{ font-size: var(--fs-title2); margin: 0 0 var(--space-md); }}
</style>
{clear_js}
</head>
<body>
  <div class="box">
    <h1>{esc(message)}</h1>
    <a class="btn primary" href="/?home=1" data-go-home="1">返回书架</a>
  </div>
{PWA_STANDALONE_NAV_SCRIPT}
</body>
</html>"""


def render_bookshelf_html(books: list[dict], query: str = "", notice: str = "") -> str:
    esc = html.escape
    cards_html = []
    for b in books:
        pin_badge = '<span class="badge pin">置顶</span>' if b.get("pinned") else ""
        site_badge = f'<span class="badge">{esc(b.get("site_name") or "网页")}</span>'
        cache_count = int(b.get("cache_count") or 0)
        total_chars = int(b.get("total_chars") or 0)
        cache_badge = (
            f'<span class="badge cache">已离线 {cache_count} 章</span>'
            if cache_count > 0
            else ""
        )
        words_badge = (
            f'<span class="badge words">{esc(format_wan_words(total_chars))}</span>'
            if cache_count > 0 and total_chars > 0
            else ""
        )
        complete_badge = (
            '<span class="badge complete">✓ 已囤完</span>'
            if cache_count > 0 and b.get("is_complete")
            else ""
        )

        cat_btn = ""
        if b.get("catalog_url"):
            cat_btn = f'<a class="btn ghost" href="{esc(b["catalog_url"])}" target="_blank" rel="noopener noreferrer">原站目录</a>'

        if cache_count > 0:
            read_href = "/read?" + urllib.parse.urlencode({"key": b["book_key"]})
            toc_href = "/book?" + urllib.parse.urlencode({"key": b["book_key"]})
            actions_html = (
                f'<a class="btn primary js-read-btn" href="{esc(read_href)}" data-book-key="{esc(b["book_key"])}">继续阅读</a>'
                f'<a class="btn" href="{esc(toc_href)}">离线目录 ({cache_count})</a>'
                f'<a class="btn ghost" href="{esc(b["chapter_url"])}" target="_blank" rel="noopener noreferrer">原站打开</a>'
                f"{cat_btn}"
            )
        else:
            actions_html = (
                f'<a class="btn primary" href="{esc(b["chapter_url"])}" target="_blank" rel="noopener noreferrer">原站阅读</a>'
                f"{cat_btn}"
            )

        cards_html.append(
            f"""
            <article class="book-card" data-book-key="{esc(b["book_key"])}">
              <div class="card-top">
                <div class="title-wrap">
                  <h2>{esc(b["book_title"])}</h2>
                  <div class="badges">{pin_badge}{site_badge}{cache_badge}{words_badge}{complete_badge}<span class="time">{esc(format_relative_time(b["updated_at"]))}</span></div>
                </div>
                <div class="mini-actions">
                  <form method="POST" action="/pin" class="inline-form">
                    <input type="hidden" name="book_key" value="{esc(b["book_key"])}">
                    <button type="submit" class="icon-btn">{"取消置顶" if b.get("pinned") else "置顶"}</button>
                  </form>
                  <form method="POST" action="/delete" class="inline-form" onsubmit="return confirm('确定从书架移除《{esc(b["book_title"])}》及其离线缓存吗？')">
                    <input type="hidden" name="book_key" value="{esc(b["book_key"])}">
                    <button type="submit" class="icon-btn danger">删除</button>
                  </form>
                </div>
              </div>
              <p class="chapter-name">读至：{esc(b["chapter_title"])}</p>
              <div class="card-actions">
                {actions_html}
              </div>
            </article>
            """
        )

    empty_html = (
        '<div class="empty">书架还是空的。<br>在 iPhone Safari 看小说时开启「自动存」或点「存书架」，即可在这里查看并离线连续阅读。</div>'
        if not cards_html
        else "".join(cards_html)
    )
    notice_html = f'<div class="notice">{esc(notice)}</div>' if notice else ""
    snap_books = (
        [
            {
                "book_key": b["book_key"],
                "book_title": b["book_title"],
                "chapter_title": b["chapter_title"],
                "chapter_url": b["chapter_url"],
                "updated_at": b["updated_at"],
                "cache_count": int(b.get("cache_count") or 0),
            }
            for b in books
        ]
        if not query
        else None
    )
    snap_json = json.dumps(snap_books, ensure_ascii=False).replace("</", "<\\/")
    reader_markup = render_reader_body_markup()

    return f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
{PWA_META_COMMON}
<meta name="theme-color" id="ncr-theme-color" content="#f4fbfc">
{PWA_THEME_COLOR_AUTO}
{READER_THEME_BOOT_SCRIPT}
{PWA_HOME_BOOT_SCRIPT}
<title>我的书架 - WPA (Wenc's Personal Agent)</title>
<style>
{BASE_THEME_CSS}
{BOOKSHELF_CSS}
{READER_STYLES}
</style>
</head>
<body>
  <div id="ncr-boot-splash">
    <div class="boot-splash-title">正在恢复上次阅读...</div>
    <button type="button" class="btn" id="ncr-boot-cancel">直接查看书架</button>
  </div>
  <div id="bookshelf-root">
    <div class="wrap">
      <div class="ncr-ptr" id="ncr-ptr">↓ 下拉刷新</div>
      <header>
        <h1>小说书架</h1>
        <div class="header-actions">
          <a class="btn" href="/vocab">每日单词</a>
          <button type="button" class="btn" id="ncr-push-toggle">推送测试</button>
          <button type="button" class="btn" id="ncr-refresh-btn" title="刷新书架">↻</button>
          <a class="btn" href="/script" download="wpa-reader.user.js" data-pwa-external="1" data-no-pwa-intercept="1">下载/更新脚本</a>
        </div>
      </header>
      <section class="push-panel" id="ncr-push-panel" aria-label="Web Push 推送测试">
        <div class="push-panel-head">
          <div class="push-panel-title">PWA 推送通知验证（最小原型）</div>
          <button type="button" class="icon-btn" id="ncr-push-close">收起</button>
        </div>
        <div class="push-status" id="ncr-push-status">正在检测设备与推送服务状态...</div>
        <div class="push-hint" id="ncr-push-hint"></div>
        <div class="push-inputs">
          <input type="text" id="ncr-push-title" value="WPA · 测试通知" placeholder="通知标题">
          <input type="text" id="ncr-push-body" value="恭喜，你的 iPhone PWA Web Push 弹窗通路已打通！" placeholder="通知正文">
        </div>
        <div class="push-btns">
          <button type="button" class="btn primary" id="ncr-push-sub-btn">开启本机推送</button>
          <button type="button" class="btn" id="ncr-push-test-btn">发送测试通知</button>
          <button type="button" class="btn ghost danger" id="ncr-push-unsub-btn">取消订阅</button>
        </div>
        <div class="push-log" id="ncr-push-log"></div>
      </section>
{BOOKSHELF_HEAD_SCRIPT}
      <div class="offline-banner" id="ncr-offline-banner">
        <span>当前处于离线/弱网模式，可点击「继续阅读」直接读取本地缓存章节。</span>
      </div>
      {notice_html}
      <form class="search-bar" method="GET" action="/">
        <input type="search" name="q" value="{esc(query)}" placeholder="搜索书名、章节或站点...">
        <button type="submit" class="btn">搜索</button>
      </form>
      <div id="bookshelf-list">{empty_html}</div>
      <details class="add-box">
        <summary>+ 手动添加网址到书架</summary>
        <form class="add-grid" method="POST" action="/sync">
          <input type="text" name="book_title" placeholder="书名（如：巫师之旅）" required>
          <input type="text" name="chapter_title" placeholder="当前章节名（可选）">
          <input type="url" name="chapter_url" placeholder="章节完整 URL（https://...）" required>
          <input type="url" name="catalog_url" placeholder="目录页 URL（可选）">
          <input type="text" name="site_name" placeholder="站点名称（如：69书吧）">
          <button type="submit" class="btn primary">添加到书架</button>
        </form>
      </details>
    </div>
  </div>
{reader_markup}
<script>
window.__NCR_EMBEDDED_READER__ = true;
window.__NCR_INITIAL_CHAPTER__ = {{ is_shell: true }};
window.__NCR_INITIAL_BOOKS__ = {snap_json};
</script>
{OFFLINE_IDB_SCRIPT}
{READER_CORE_SCRIPT}
{BOOKSHELF_MAIN_SCRIPT}
{PWA_STANDALONE_NAV_SCRIPT}
</body>
</html>"""


def render_book_toc_html(
    book: dict,
    page_data: dict,
    desc: bool = False,
    query: str = "",
) -> str:
    esc = html.escape
    book_key = book["book_key"]
    current_url = book.get("chapter_url") or ""
    chapters = page_data["items"]
    total = page_data["total"]
    total_all = page_data["total_all"]
    page = page_data["page"]
    page_size = page_data["page_size"]
    total_pages = page_data["total_pages"]
    progress_page = page_data["progress_page"]

    def make_toc_url(p=1, d=desc, q=query):
        params = {"key": book_key, "page": str(p), "size": str(page_size)}
        if d:
            params["desc"] = "1"
        if q:
            params["q"] = q
        return "/book?" + urllib.parse.urlencode(params)

    toggle_order_href = make_toc_url(p=1, d=not desc, q=query)
    locate_btn = ""
    if progress_page > 0 and progress_page != page:
        locate_btn = f'<a class="btn" href="{esc(make_toc_url(p=progress_page, d=desc, q=""))}">定位当前 (第{progress_page}页)</a>'

    read_href = "/read?" + urllib.parse.urlencode({"key": book_key})
    read_btn = (
        f'<a class="btn primary" href="{esc(read_href)}">继续阅读</a>'
        if total_all > 0
        else ""
    )

    items_html = []
    for ch in chapters:
        is_current = ch["chapter_url"] == current_url
        cur_tag = '<span class="cur-badge">当前进度</span>' if is_current else ""
        ch_href = "/cache?" + urllib.parse.urlencode({"url": ch["chapter_url"]})
        items_html.append(
            f"""
            <div class="toc-row {'current' if is_current else ''}">
              <a class="toc-link" href="{esc(ch_href)}">
                <div class="toc-title">{esc(ch["chapter_title"])} {cur_tag}</div>
                <div class="toc-meta">{int(ch.get("char_count") or 0)} 字 · 缓存于 {esc(format_relative_time(ch["cached_at"]))}</div>
              </a>
              <form method="POST" action="/cache/delete" class="inline-form">
                <input type="hidden" name="chapter_url" value="{esc(ch["chapter_url"])}">
                <button type="submit" class="del-btn" title="删除此章缓存">删</button>
              </form>
            </div>
            """
        )

    list_body = (
        "".join(items_html)
        if items_html
        else '<div class="empty">没有匹配的离线章节。</div>'
    )

    pager_html = ""
    if total_pages > 1:
        options = []
        for p in range(1, total_pages + 1):
            start_idx = (p - 1) * page_size + 1
            end_idx = min(p * page_size, total)
            sel = " selected" if p == page else ""
            options.append(
                f'<option value="{esc(make_toc_url(p=p))}"{sel}>第 {p}/{total_pages} 页（{start_idx}-{end_idx}）</option>'
            )
        prev_p = (
            f'<a class="btn" href="{esc(make_toc_url(p=page - 1))}">上一页</a>'
            if page > 1
            else '<span class="btn disabled">上一页</span>'
        )
        next_p = (
            f'<a class="btn" href="{esc(make_toc_url(p=page + 1))}">下一页</a>'
            if page < total_pages
            else '<span class="btn disabled">下一页</span>'
        )
        pager_html = f"""
        <div class="pager">
          {prev_p}
          <select class="page-select" onchange="if(this.value)location.href=this.value">{"".join(options)}</select>
          {next_p}
        </div>
        """

    return f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
{PWA_META_COMMON}
{PWA_THEME_COLOR_AUTO}
<title>{esc(book["book_title"])} - 离线目录</title>
<style>
{BASE_THEME_CSS}
  .topbar {{ display: flex; justify-content: space-between; align-items: center; gap: var(--space-xs); margin-bottom: var(--space-md); flex-wrap: wrap; }}
  .topbar-actions {{ display: flex; gap: var(--space-xs); flex-wrap: wrap; }}
  .head-card {{ background: var(--card); border: 1px solid var(--border); border-radius: var(--radius-lg); padding: var(--space-md); margin-bottom: var(--space-sm); box-shadow: var(--shadow-card); }}
  .head-card h1 {{ font-size: var(--fs-title2); margin: 0 0 var(--space-xs); line-height: 1.35; }}
  .sub {{ font-size: var(--fs-callout); color: var(--muted); margin-bottom: var(--space-sm); }}
  .head-actions {{ display: flex; gap: var(--space-xs); flex-wrap: wrap; }}
  .search-bar {{ display: flex; gap: var(--space-xs); margin-bottom: var(--space-sm); }}
  input[type="search"] {{
    flex: 1; min-width: 0; height: var(--ctrl-md); padding: 0 var(--space-sm); border-radius: var(--radius-md);
    border: 1px solid var(--border); background: var(--card); color: var(--text); font-family: inherit; font-size: var(--fs-body);
  }}
  .pager {{ display: flex; gap: var(--space-xs); align-items: center; margin: var(--space-sm) 0; }}
  .page-select {{
    flex: 1; min-width: 0; height: var(--ctrl-md); padding: 0 var(--space-sm); border-radius: var(--radius-md);
    border: 1px solid var(--border); background: var(--card); color: var(--text); font-family: inherit; font-size: var(--fs-callout); font-weight: 600;
  }}
  .toc-list {{ background: var(--card); border: 1px solid var(--border); border-radius: var(--radius-lg); overflow: hidden; box-shadow: var(--shadow-card); }}
  .toc-row {{ display: flex; align-items: center; border-bottom: 1px solid var(--border); padding: var(--space-2xs) var(--space-sm) var(--space-2xs) 0; }}
  .toc-row:last-child {{ border-bottom: none; }}
  .toc-row.current {{ background: var(--accent-soft); }}
  .toc-link {{ flex: 1; min-width: 0; min-height: var(--ctrl-lg); display: flex; flex-direction: column; justify-content: center; padding: var(--space-sm) var(--space-md); text-decoration: none; color: var(--text); }}
  .toc-title {{ font-size: var(--fs-body); font-weight: 600; margin-bottom: var(--space-2xs); word-break: break-word; }}
  .toc-meta {{ font-size: var(--fs-caption); color: var(--muted); }}
  .cur-badge {{ display: inline-block; font-size: var(--fs-micro); background: var(--accent); color: var(--accent-fg); padding: 2px var(--space-xs); border-radius: var(--radius-xs); margin-left: var(--space-xs); vertical-align: middle; }}
  .complete-badge {{ display: inline-block; font-size: var(--fs-caption); background: var(--lemon-bg); color: var(--lemon-fg); padding: 2px var(--space-xs); border-radius: var(--radius-xs); margin-left: var(--space-xs); vertical-align: middle; font-weight: 600; }}
  .inline-form {{ margin: 0; }}
  .del-btn {{
    min-height: var(--ctrl-sm); border: 1px solid var(--border); background: var(--surface-muted);
    color: var(--muted); border-radius: var(--radius-sm); padding: 0 var(--space-sm);
    font-family: inherit; font-size: var(--fs-caption); font-weight: 600; cursor: pointer;
  }}
  .empty {{ padding: var(--space-2xl) var(--space-md); text-align: center; color: var(--muted); font-size: var(--fs-callout); }}
</style>
</head>
<body>
  <div class="wrap">
    <div class="topbar">
      <a class="btn" href="/?home=1" data-go-home="1">← 返回书架</a>
      <div class="topbar-actions">
        {locate_btn}
        <a class="btn" href="{esc(toggle_order_href)}">{"切回正序" if desc else "倒序看最新"}</a>
      </div>
    </div>
    <section class="head-card">
      <h1>{esc(book["book_title"])}{' <span class="complete-badge">✓ 已囤完</span>' if total_all > 0 and book.get("is_complete") else ""}</h1>
      <div class="sub">{esc(book.get("site_name") or "")} · 共已离线 {total_all} 章{f" · {esc(format_wan_words(book.get('total_chars') or 0))}" if total_all > 0 and int(book.get("total_chars") or 0) > 0 else ""}{f"（筛选命中 {total} 章）" if query else ""} · 每页 {page_size} 章</div>
      <div class="head-actions">
        {read_btn}
        <a class="btn {'ghost' if total_all > 0 else 'primary'}" href="{esc(book["chapter_url"])}" target="_blank" rel="noopener noreferrer">原站打开</a>
        <form method="POST" action="/cache/delete" class="inline-form" onsubmit="return confirm('确定清空本书所有离线章节缓存吗？（保留书架进度）')">
          <input type="hidden" name="book_key" value="{esc(book_key)}">
          <button type="submit" class="btn danger">清空离线缓存</button>
        </form>
      </div>
    </section>
    <form class="search-bar" method="GET" action="/book">
      <input type="hidden" name="key" value="{esc(book_key)}">
      <input type="hidden" name="size" value="{page_size}">
      {"<input type='hidden' name='desc' value='1'>" if desc else ""}
      <input type="search" name="q" value="{esc(query)}" placeholder="搜索本书已离线章节名...">
      <button type="submit" class="btn">搜章</button>
    </form>
    {pager_html}
    <div class="toc-list">{list_body}</div>
    {pager_html}
  </div>
<script>
try {{
  localStorage.setItem('ncr_pwa_last_view_v1', JSON.stringify({{
    type: 'book',
    url: window.location.pathname + window.location.search,
    bookKey: {json.dumps(book_key)},
    ts: Date.now()
  }}));
}} catch (e) {{}}
</script>
{OFFLINE_IDB_SCRIPT}
{PWA_STANDALONE_NAV_SCRIPT}
</body>
</html>"""


def render_sync_result_html(book_title: str, chapter_title: str, chapter_url: str, auto_return: bool) -> str:
    esc = html.escape
    auto_js = (
        f'<script>setTimeout(function(){{ window.location.replace({json.dumps(chapter_url)}); }}, 900);</script>'
        if auto_return and is_safe_http_url(chapter_url)
        else ""
    )
    return f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
{PWA_META_COMMON}
{PWA_THEME_COLOR_AUTO}
<title>已同步到 VPS 书架</title>
<style>
{BASE_THEME_CSS}
  .sync-card {{
    max-width: var(--card-narrow-max); margin: var(--space-2xl) auto;
    background: var(--card); border: 1px solid var(--border);
    border-radius: var(--radius-xl); padding: var(--space-xl);
    box-shadow: var(--shadow-card); text-align: center;
  }}
  h1 {{ font-size: var(--fs-title2); margin: 0 0 var(--space-xs); }}
  p {{ font-size: var(--fs-callout); color: var(--muted); line-height: 1.6; margin: var(--space-xs) 0; }}
  .actions {{ display: flex; gap: var(--space-xs); margin-top: var(--space-lg); }}
  .actions .btn {{ flex: 1; min-height: var(--ctrl-lg); }}
</style>
{auto_js}
</head>
<body>
  <div class="sync-card">
    <h1>已同步到 VPS 书架</h1>
    <p><strong>{esc(book_title)}</strong><br>{esc(chapter_title)}</p>
    <p>{"正在自动返回阅读页面..." if auto_return else "进度已保存。"}</p>
    <div class="actions">
      <a class="btn primary" href="{esc(chapter_url)}">继续阅读</a>
      <a class="btn" href="/?home=1" data-go-home="1">查看书架</a>
    </div>
  </div>
</body>
</html>"""


def render_cached_chapter_html(
    row: dict, prev_cached_url: str = "", next_cached_url: str = "", is_shell: bool = False
) -> str:
    esc = html.escape
    if is_shell:
        payload = {"is_shell": True, "ok": True}
        paragraphs_html = ""
        toc_href = "/?home=1"
        prev_href = ""
        next_href = ""
        title_txt = "离线阅读 - 小说书架"
    else:
        payload = build_cache_payload(row, prev_cached_url, next_cached_url)
        paragraphs_html = "".join(f"<p>{esc(p)}</p>" for p in payload["paragraphs"])
        toc_href = payload["toc_href"]
        prev_href = "/cache?" + urllib.parse.urlencode({"url": prev_cached_url}) if prev_cached_url else ""
        next_href = "/cache?" + urllib.parse.urlencode({"url": next_cached_url}) if next_cached_url else ""
        title_txt = f"{row['chapter_title']} - 离线阅读"

    initial_json = json.dumps(payload, ensure_ascii=False).replace("</", "<\\/")
    reader_markup = render_reader_body_markup(
        book_title=row.get("book_title", "") if not is_shell else "离线阅读",
        chapter_title=row.get("chapter_title", "") if not is_shell else "正在载入本地缓存...",
        chapter_url=row.get("chapter_url", "") if not is_shell else "",
        paragraphs_html=paragraphs_html,
        prev_href=prev_href,
        next_href=next_href,
        toc_href=toc_href,
    )

    return f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
{PWA_META_COMMON}
<meta name="theme-color" id="ncr-theme-color" content="#f6f1e7">
{READER_THEME_BOOT_SCRIPT}
<title>{esc(title_txt)}</title>
<style>
{BASE_THEME_CSS}
{READER_STYLES}
</style>
</head>
<body class="ncr-reader-active">
{reader_markup}
<script>
window.__NCR_EMBEDDED_READER__ = false;
window.__NCR_INITIAL_CHAPTER__ = {initial_json};
</script>
{OFFLINE_IDB_SCRIPT}
{READER_CORE_SCRIPT}
{PWA_STANDALONE_NAV_SCRIPT}
</body>
</html>"""
