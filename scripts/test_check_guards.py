#!/usr/bin/env python3
"""Self-tests proving every guard in scripts/check_guards.py fails on real regressions."""

from __future__ import annotations

import json
import plistlib
import tempfile
import unittest
from pathlib import Path

import check_guards


def write_text(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8", newline="\n")


def make_minimal_valid_repo(root: Path) -> None:
    write_text(
        root / "ios/project.yml",
        """name: WPA
settings:
  base:
    MARKETING_VERSION: "1.0.0"
    CURRENT_PROJECT_VERSION: "1"
targets:
  WPA:
    type: application
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: com.tticc.wpa
""",
    )

    plist_path = root / "ios/WPA/Resources/Info.plist"
    plist_path.parent.mkdir(parents=True, exist_ok=True)
    with plist_path.open("wb") as fh:
        plistlib.dump(
            {
                "UILaunchScreen": {},
                "UIBackgroundModes": ["audio"],
                "CFBundleURLTypes": [{"CFBundleURLSchemes": ["wpa"]}],
                "NSAppTransportSecurity": {"NSAllowsArbitraryLoads": True},
                "NSMicrophoneUsageDescription": "用于语音输入",
                "NSSpeechRecognitionUsageDescription": "用于语音转文字",
                "NSAlarmKitUsageDescription": "用于闹钟",
            },
            fh,
        )

    vocab_path = root / "ios/WPA/Resources/cet46_vocab.json"
    vocab = [
        {"word": f"w{i}", "level": "CET4", "meanings": [{"pos": "n.", "cn": "词"}]}
        for i in range(10_000)
    ]
    write_text(vocab_path, json.dumps(vocab, ensure_ascii=False))

    write_text(
        root / "ios/WPA/Agent/Runtime/AgentKeychainStore.swift",
        """import Security
enum AgentKeychainStore {
    private static let serviceName = "com.tticc.wpa.agent"
    static func read() { _ = SecItemCopyMatching([:] as CFDictionary, nil) }
}
""",
    )
    write_text(
        root / "ios/WPA/Agent/Storage/AgentConfigStore.swift",
        """final class AgentConfigStore {
    private static let configDefaultsKey = "wpa_agent_config_v1"
    private static let tavilyKeyAccount = "apikey.tavily"
    static func keyAccount(for preset: String) -> String { "apikey.\\(preset.rawValue)" }
}
""",
    )
    write_text(
        root / "ios/WPA/Agent/Storage/AgentSessionStore.swift",
        """final class AgentSessionStore {
    let paths = ["WPA", "agent", "sessions", "index.json"]
}
""",
    )
    write_text(
        root / "ios/WPA/Agent/Models/AgentConfig.swift",
        "struct AgentConfig: Codable { var model: String }\n",
    )
    write_text(
        root / "ios/WPA/Agent/Models/AgentSession.swift",
        "struct AgentSession: Codable { var id: String }\n",
    )
    write_text(
        root / "ios/WPA/Agent/Models/AgentMessage.swift",
        "struct AgentMessage: Codable { var text: String }\n",
    )
    write_text(
        root / "ios/WPA/Services/ReaderSettings.swift",
        """final class ReaderSettings {
    static let defaultDirectIPServerURL = "http://100.73.31.5:8090"
    let keys = [
        "wpa_server_url", "wpa_zlibrary_url", "wpa_reader_theme", "wpa_font_family", "wpa_font_size",
        "wpa_line_spacing", "wpa_paragraph_spacing", "wpa_horizontal_padding",
        "wpa_first_line_indent", "wpa_speech_rate", "wpa_speech_voice_id",
        "wpa_auto_prefetch", "wpa_prefetch_count", "wpa_tap_to_page",
        "wpa_debug_enabled", "wpa_vocab_notify_enabled", "wpa_vocab_morning_hour",
        "wpa_vocab_morning_minute", "wpa_vocab_evening_hour", "wpa_vocab_evening_minute"
    ]
}
""",
    )
    write_text(
        root / "ios/WPA/Services/LocalStore.swift",
        """final class LocalStore {
    let paths = [
        "WPA", "books", "chapters", "books_snapshot.json",
        "toc.json", "progress.json", "scroll_positions.json",
        "pending_progress.json", "vocab_cache.json", "translation_history.json"
    ]
}
""",
    )
    write_text(
        root / "ios/WPA/Models/AppTheme.swift",
        """import SwiftUI
enum AppTheme {
    enum Spacing { static let md: CGFloat = 16 }
    enum Radius { static let lg: CGFloat = 16 }
    enum ControlSize { static let touchTarget: CGFloat = 44 }
    enum Layout { static let readableMaxWidth: CGFloat = 720 }
}
""",
    )
    css_tokens = "\n".join(f"  {tok}: 16px;" for tok in check_guards.REQUIRED_CSS_DESIGN_TOKENS)
    write_text(
        root / "server/pwa/assets/base_theme.css",
        f":root {{\n{css_tokens}\n}}\n",
    )
    write_text(root / "DESIGN.md", "# WPA Design System\nSee [README](README.md).\n")
    write_text(
        root / ".agents/skills/wpa-frontend-design/SKILL.md",
        "---\nname: wpa-frontend-design\ndescription: Design skill\n---\nRead [DESIGN.md](../../../DESIGN.md) and verify with ego-browser.\n",
    )
    write_text(root / "AGENTS.md", "See [README](README.md).\n")
    write_text(root / "README.md", "# WPA\n")


class CheckGuardsTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        make_minimal_valid_repo(self.root)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_valid_minimal_repo_passes(self) -> None:
        self.assertEqual(check_guards.run_all_guards(self.root), [])

    def test_catches_merge_conflict_marker(self) -> None:
        write_text(self.root / "ios/WPA/Views/Sample.swift", "<<<<<<< HEAD\nlet x = 1\n")
        errs = check_guards.check_merge_conflicts(self.root)
        self.assertTrue(any("[merge-conflict]" in e for e in errs))

    def test_catches_extension_target_but_allows_unit_test(self) -> None:
        p = self.root / "ios/project.yml"
        base = p.read_text(encoding="utf-8")
        write_text(
            p,
            base + "  WPATests:\n    type: bundle.unit-test\n",
        )
        self.assertEqual(check_guards.check_project_yml(self.root), [])

        write_text(
            p,
            base + "  WPAWidget:\n    type: app-extension\n",
        )
        errs = check_guards.check_project_yml(self.root)
        self.assertTrue(any("forbidden extension type" in e for e in errs))

    def test_catches_ns_allows_local_networking(self) -> None:
        plist_path = self.root / "ios/WPA/Resources/Info.plist"
        with plist_path.open("rb") as fh:
            data = plistlib.load(fh)
        data["NSAppTransportSecurity"]["NSAllowsLocalNetworking"] = True
        with plist_path.open("wb") as fh:
            plistlib.dump(data, fh)
        errs = check_guards.check_info_plist(self.root)
        self.assertTrue(any("NSAllowsLocalNetworking" in e for e in errs))

    def test_catches_missing_voice_usage_descriptions(self) -> None:
        plist_path = self.root / "ios/WPA/Resources/Info.plist"
        for key in (
            "NSMicrophoneUsageDescription",
            "NSSpeechRecognitionUsageDescription",
            "NSAlarmKitUsageDescription",
        ):
            with plist_path.open("rb") as fh:
                data = plistlib.load(fh)
            data[key] = "   "
            with plist_path.open("wb") as fh:
                plistlib.dump(data, fh)
            errs = check_guards.check_info_plist(self.root)
            self.assertTrue(any(key in e for e in errs))

            del data[key]
            with plist_path.open("wb") as fh:
                plistlib.dump(data, fh)
            errs = check_guards.check_info_plist(self.root)
            self.assertTrue(any(key in e for e in errs))
            make_minimal_valid_repo(self.root)

    def test_catches_unbalanced_swift_and_budget_ignoring_comments(self) -> None:
        # 650 comment lines + 5 code lines must pass budget
        comments = "\n".join(f"// comment {i}" for i in range(700))
        write_text(
            self.root / "ios/WPA/Views/CommentHeavy.swift",
            comments + "\nlet a = 1\n",
        )
        self.assertEqual(check_guards.check_swift_files(self.root), [])

        # 651 real code lines must fail budget (CRLF/LF neutral)
        code = "\r\n".join(f"let v{i} = {i}" for i in range(651))
        write_text(self.root / "ios/WPA/Views/TooBig.swift", code)
        errs = check_guards.check_swift_files(self.root)
        self.assertTrue(any("[code-budget]" in e and "TooBig.swift" in e for e in errs))

        # Unbalanced brace must fail syntax guard
        write_text(self.root / "ios/WPA/Views/Broken.swift", "struct A {\n    let x = 1\n")
        errs = check_guards.check_swift_files(self.root)
        self.assertTrue(any("[swift-syntax]" in e and "Broken.swift" in e for e in errs))

    def test_catches_agent_business_coupling(self) -> None:
        write_text(
            self.root / "ios/WPA/Views/AgentView.swift",
            "struct AgentView { let x = LocalStore.shared }\n",
        )
        errs = check_guards.check_swift_files(self.root)
        self.assertTrue(any("[agent-isolation]" in e and "LocalStore" in e for e in errs))

    def test_catches_keychain_and_secret_violations(self) -> None:
        write_text(
            self.root / "ios/WPA/Services/Other.swift",
            'let k = "sk-1234567890abcdefghijklmno"\nlet s = SecItemDelete([:] as CFDictionary)\n',
        )
        write_text(
            self.root / "ios/WPA/Agent/Models/AgentConfig.swift",
            "struct AgentConfig: Codable { var apiKey: String }\n",
        )
        errs = check_guards.check_swift_files(self.root)
        self.assertTrue(any("[secret]" in e for e in errs))
        self.assertTrue(any("[keychain]" in e and "Other.swift" in e for e in errs))
        self.assertTrue(any("[keychain]" in e and "AgentConfig.swift" in e for e in errs))

    def test_catches_duplicate_direct_ip(self) -> None:
        write_text(
            self.root / "ios/WPA/Views/Other.swift",
            'let u = "http://100.73.31.5:8090"\n',
        )
        errs = check_guards.check_swift_files(self.root)
        self.assertTrue(any("[single-source]" in e for e in errs))

    def test_catches_persistence_key_rename(self) -> None:
        p = self.root / "ios/WPA/Services/ReaderSettings.swift"
        write_text(p, p.read_text(encoding="utf-8").replace("wpa_server_url", "wpa_host_v2"))
        errs = check_guards.check_persistence_contracts(self.root)
        self.assertTrue(any("[persistence]" in e and "wpa_server_url" in e for e in errs))

    def test_catches_broken_markdown_link(self) -> None:
        write_text(self.root / "AGENTS.md", "Broken [doc](docs/does-not-exist.md).\n")
        errs = check_guards.check_markdown_links(self.root)
        self.assertTrue(any("[md-links]" in e for e in errs))

    def test_catches_design_token_and_design_system_violations(self) -> None:
        write_text(
            self.root / "server/pwa/assets/bookshelf.css",
            ".bad { font-size: 13px; border-radius: 11px; height: 38px; background: #f6f1e7; }\n",
        )
        write_text(
            self.root / "server/pwa/pages.py",
            'HTML = \'<div style="font-size:16px;padding:10px;">x</div>\'\n',
        )
        write_text(
            self.root / "userscript/wpa-reader.user.js",
            "styleEl.textContent = `.btn { border-radius: 9px; min-height: 34px; font-size: 13px; }`;\n",
        )
        errs = check_guards.check_design_system(self.root)
        self.assertTrue(any("hardcoded font-size px" in e and "bookshelf.css" in e for e in errs))
        self.assertTrue(any("hardcoded border-radius px" in e and "bookshelf.css" in e for e in errs))
        self.assertTrue(any("hardcoded control height px" in e and "bookshelf.css" in e for e in errs))
        self.assertTrue(any("legacy parchment color" in e and "bookshelf.css" in e for e in errs))
        self.assertTrue(any("inline layout style attribute" in e and "pages.py" in e for e in errs))
        self.assertTrue(any("missing 'const DESIGN_TOKENS'" in e for e in errs))
        self.assertTrue(any("Shadow DOM CSS" in e for e in errs))

    def test_swift_lexer_handles_nested_comments_raw_strings_and_interpolation(self) -> None:
        sample = '''/* outer /* inner */ still comment */
let a = #"raw string with ) and "quotes" and \\(not interp)"#
let b = "hello \\("world (nested)")!"
let c = """
multi-line \\(1 + (2 * 3))
"""
'''
        scan = check_guards.scan_swift_source(sample)
        self.assertEqual(scan.syntax_errors, [])
        self.assertEqual(scan.effective_lines, 5)


if __name__ == "__main__":
    unittest.main()
