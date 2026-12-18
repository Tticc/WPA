"""独立 Web/PWA 前端模块：静态资源、Manifest/图标、SSR 页面与页面路由。"""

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
    build_service_worker,
)
from .icons import build_manifest_dict, generate_app_icon_png, get_app_icon_png
from .pages import (
    build_cache_payload,
    format_relative_time,
    format_wan_words,
    render_book_toc_html,
    render_bookshelf_html,
    render_cached_chapter_html,
    render_not_found_html,
    render_reader_body_markup,
    render_sync_result_html,
)
from .routes import handle_pwa_get, handle_pwa_post

UI_BUILD_HASH, SERVICE_WORKER_JS = build_service_worker([render_reader_body_markup()])

__all__ = [
    "BASE_THEME_CSS",
    "BOOKSHELF_CSS",
    "BOOKSHELF_HEAD_SCRIPT",
    "BOOKSHELF_MAIN_SCRIPT",
    "OFFLINE_IDB_SCRIPT",
    "PWA_HOME_BOOT_SCRIPT",
    "PWA_META_COMMON",
    "PWA_STANDALONE_NAV_SCRIPT",
    "PWA_THEME_COLOR_AUTO",
    "READER_CORE_SCRIPT",
    "READER_STYLES",
    "READER_THEME_BOOT_SCRIPT",
    "SERVICE_WORKER_JS",
    "UI_BUILD_HASH",
    "build_cache_payload",
    "build_manifest_dict",
    "build_service_worker",
    "format_relative_time",
    "format_wan_words",
    "generate_app_icon_png",
    "get_app_icon_png",
    "handle_pwa_get",
    "handle_pwa_post",
    "render_book_toc_html",
    "render_bookshelf_html",
    "render_cached_chapter_html",
    "render_not_found_html",
    "render_reader_body_markup",
    "render_sync_result_html",
]
