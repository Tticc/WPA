"""PWA 前端静态资源加载与 Service Worker 构建哈希计算。"""

import hashlib
from pathlib import Path

_ASSETS_DIR = Path(__file__).resolve().parent / "assets"


def _read_asset(filename: str) -> str:
    return (_ASSETS_DIR / filename).read_text(encoding="utf-8").strip("\n")


def _wrap_script(js_source: str) -> str:
    return f"<script>\n{js_source}\n</script>"


PWA_META_COMMON = """<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="apple-mobile-web-app-capable" content="yes">
<meta name="mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-status-bar-style" content="default">
<meta name="apple-mobile-web-app-title" content="小说书架">
<link rel="manifest" href="/manifest.json">
<link rel="apple-touch-icon" sizes="180x180" href="/apple-touch-icon.png?v=2">
<link rel="icon" type="image/png" sizes="192x192" href="/icon-192.png?v=2">"""

PWA_THEME_COLOR_AUTO = """<meta name="theme-color" content="#f6f1e7" media="(prefers-color-scheme: light)">
<meta name="theme-color" content="#0f0f11" media="(prefers-color-scheme: dark)">"""

BASE_THEME_CSS = _read_asset("base_theme.css")
READER_STYLES = _read_asset("reader.css")
BOOKSHELF_CSS = _read_asset("bookshelf.css")

OFFLINE_IDB_SCRIPT = _wrap_script(_read_asset("offline_idb.js"))
PWA_HOME_BOOT_SCRIPT = _wrap_script(_read_asset("pwa_home_boot.js"))
PWA_STANDALONE_NAV_SCRIPT = _wrap_script(_read_asset("pwa_standalone_nav.js"))
READER_THEME_BOOT_SCRIPT = _wrap_script(_read_asset("reader_theme_boot.js"))
READER_CORE_SCRIPT = _wrap_script(_read_asset("reader_core.js"))
BOOKSHELF_HEAD_SCRIPT = _wrap_script(_read_asset("bookshelf_head.js"))
BOOKSHELF_MAIN_SCRIPT = _wrap_script(_read_asset("bookshelf_main.js"))

SW_TEMPLATE_JS = _read_asset("sw.js") + "\n"


def build_service_worker(extra_parts: list[str] | None = None) -> tuple[str, str]:
    """根据当前 PWA 前端资产与附加模板计算确定性构建哈希并注入 Service Worker。"""
    parts = [
        BASE_THEME_CSS,
        BOOKSHELF_CSS,
        READER_STYLES,
        READER_CORE_SCRIPT,
        OFFLINE_IDB_SCRIPT,
        PWA_HOME_BOOT_SCRIPT,
        PWA_STANDALONE_NAV_SCRIPT,
        READER_THEME_BOOT_SCRIPT,
        BOOKSHELF_HEAD_SCRIPT,
        BOOKSHELF_MAIN_SCRIPT,
    ]
    if extra_parts:
        parts.extend(extra_parts)
    parts.append("vocab-v2")
    ui_hash = hashlib.sha1("".join(parts).encode("utf-8")).hexdigest()[:10]
    sw_js = SW_TEMPLATE_JS.replace("__UI_BUILD_HASH__", ui_hash)
    return ui_hash, sw_js
