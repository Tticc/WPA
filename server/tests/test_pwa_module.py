import re
import shutil
import subprocess
import sys
import unittest
from pathlib import Path

SERVER_DIR = Path(__file__).resolve().parent.parent
if str(SERVER_DIR) not in sys.path:
    sys.path.insert(0, str(SERVER_DIR))

import pwa  # noqa: E402


EXPECTED_JS_ASSETS = (
    "bookshelf_head.js",
    "bookshelf_main.js",
    "offline_idb.js",
    "pwa_home_boot.js",
    "pwa_standalone_nav.js",
    "reader_core.js",
    "reader_theme_boot.js",
    "sw.js",
)


class PWAModuleTest(unittest.TestCase):
    @unittest.skipUnless(shutil.which("node"), "Node.js unavailable")
    def test_all_pwa_js_assets_pass_node_syntax_check(self):
        assets_dir = SERVER_DIR / "pwa" / "assets"
        js_files = sorted(assets_dir.glob("*.js"))
        self.assertEqual([p.name for p in js_files], list(EXPECTED_JS_ASSETS))
        for js_path in js_files:
            content = js_path.read_text(encoding="utf-8")
            self.assertTrue(content.strip(), f"{js_path.name} is empty")
            subprocess.run(
                ["node", "--check", str(js_path)],
                check=True,
                capture_output=True,
                text=True,
                timeout=30,
            )

    def test_service_worker_hash_substituted(self):
        sw_template = (SERVER_DIR / "pwa" / "assets" / "sw.js").read_text(encoding="utf-8")
        self.assertIn("__UI_BUILD_HASH__", sw_template)
        self.assertRegex(pwa.UI_BUILD_HASH, r"^[0-9a-f]{10}$")
        self.assertIn(pwa.UI_BUILD_HASH, pwa.SERVICE_WORKER_JS)
        self.assertNotIn("__UI_BUILD_HASH__", pwa.SERVICE_WORKER_JS)

    def test_wpa_server_stays_decoupled_from_pwa_templates(self):
        server_src = (SERVER_DIR / "wpa_server.py").read_text(encoding="utf-8")
        self.assertLess(len(server_src.splitlines()), 1000)
        self.assertNotIn("<!DOCTYPE html>", server_src)
        self.assertNotIn("<script>", server_src)

    def test_pwa_render_helpers_and_assets_smoke(self):
        home_html = pwa.render_bookshelf_html([])
        self.assertIn("<!DOCTYPE html>", home_html)
        self.assertIn("/manifest.json", home_html)
        self.assertIn("window.__NCR_INITIAL_BOOKS__", home_html)

        shell_html = pwa.render_cached_chapter_html({}, is_shell=True)
        self.assertIn('"is_shell": true', shell_html)

        manifest = pwa.build_manifest_dict()
        self.assertEqual(manifest.get("start_url"), "/")
        self.assertEqual(manifest.get("display"), "standalone")

        png_192 = pwa.get_app_icon_png(192)
        self.assertTrue(png_192.startswith(b"\x89PNG\r\n\x1a\n"))
        self.assertGreater(len(png_192), 500)


if __name__ == "__main__":
    unittest.main()
