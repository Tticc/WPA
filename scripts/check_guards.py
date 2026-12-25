#!/usr/bin/env python3
"""Static architecture, security, and pre-flight guards for WPA (Wenc's Personal Agent).

Pure Python 3 standard library so it runs identically on Windows (local dev)
and Ubuntu (GitHub Actions pre-flight gate before macos-latest xcodebuild).
"""

from __future__ import annotations

import argparse
import json
import plistlib
import re
import sys
from dataclasses import dataclass
from pathlib import Path

# Effective (non-blank, non-comment) Swift code line ratchet budgets.
# Never raise these without an explicit architectural reason; split modules instead.
DEFAULT_SWIFT_LINE_BUDGET = 650
GRANDFATHERED_SWIFT_LINE_BUDGETS: dict[str, int] = {
    "ios/WPA/Views/TranslateView.swift": 1455,
    "ios/WPA/Views/ReaderView.swift": 1270,
    "ios/WPA/Views/AgentView.swift": 730,
}

# Agent module must remain decoupled from WPA's book/reader/learning/updater modules.
AGENT_FORBIDDEN_SYMBOLS: frozenset[str] = frozenset(
    {
        "APIClient",
        "LocalStore",
        "ReaderSettings",
        "SpeechManager",
        "NotificationManager",
        "LocalDictionary",
        "AppUpdater",
        "DebugLogStore",
        "BookshelfView",
        "ReaderView",
        "TOCView",
        "LearningView",
        "VocabView",
        "TranslateView",
        "SettingsView",
        "Book",
        "Chapter",
        "VocabWord",
        "TranslationRecord",
    }
)

KEYCHAIN_ALLOWED_FILES: frozenset[str] = frozenset(
    {"ios/WPA/Agent/Runtime/AgentKeychainStore.swift"}
)
KEYCHAIN_API_RE = re.compile(
    r"\bSecItem(?:CopyMatching|Add|Update|Delete)\b"
)

DIRECT_IP_ALLOWED_FILES: frozenset[str] = frozenset(
    {"ios/WPA/Services/ReaderSettings.swift"}
)
DIRECT_IP_LITERAL = "100.73.31.5:8090"

PERSISTED_AGENT_MODEL_FILES: tuple[str, ...] = (
    "ios/WPA/Agent/Models/AgentConfig.swift",
    "ios/WPA/Agent/Models/AgentSession.swift",
    "ios/WPA/Agent/Models/AgentMessage.swift",
)
FORBIDDEN_PERSISTED_SECRET_FIELD_RE = re.compile(
    r"\b(?:var|let)\s+(?:apiKey|tavilyKey|tavilyAPIKey|secretKey|accessToken|authToken|password)\b",
    re.IGNORECASE,
)

HARDCODED_SECRET_RES: tuple[tuple[str, re.Pattern[str]], ...] = (
    ("OpenAI/DeepSeek-style sk- token", re.compile(r"\bsk-[A-Za-z0-9_-]{20,}\b")),
    ("Tavily tvly- token", re.compile(r"\btvly-[A-Za-z0-9_-]{16,}\b")),
)

# Persistence keys and sandbox paths locked for SideStore overwrite-install compatibility.
# Changing any of these requires explicit data migration and updating this contract table.
PERSISTENCE_CONTRACTS: dict[str, tuple[str, ...]] = {
    "ios/WPA/Agent/Runtime/AgentKeychainStore.swift": (
        '"com.tticc.wpa.agent"',
    ),
    "ios/WPA/Agent/Storage/AgentConfigStore.swift": (
        '"wpa_agent_config_v1"',
        '"apikey.tavily"',
        '"apikey.\\(preset.rawValue)"',
    ),
    "ios/WPA/Agent/Storage/AgentSessionStore.swift": (
        '"WPA"',
        '"agent"',
        '"sessions"',
        '"index.json"',
    ),
    "ios/WPA/Services/ReaderSettings.swift": (
        '"wpa_server_url"',
        '"wpa_zlibrary_url"',
        '"wpa_reader_theme"',
        '"wpa_font_family"',
        '"wpa_font_size"',
        '"wpa_line_spacing"',
        '"wpa_paragraph_spacing"',
        '"wpa_horizontal_padding"',
        '"wpa_first_line_indent"',
        '"wpa_speech_rate"',
        '"wpa_speech_voice_id"',
        '"wpa_auto_prefetch"',
        '"wpa_prefetch_count"',
        '"wpa_tap_to_page"',
        '"wpa_debug_enabled"',
        '"wpa_vocab_notify_enabled"',
        '"wpa_vocab_morning_hour"',
        '"wpa_vocab_morning_minute"',
        '"wpa_vocab_evening_hour"',
        '"wpa_vocab_evening_minute"',
    ),
    "ios/WPA/Services/LocalStore.swift": (
        '"WPA"',
        '"books"',
        '"chapters"',
        '"books_snapshot.json"',
        '"toc.json"',
        '"progress.json"',
        '"scroll_positions.json"',
        '"pending_progress.json"',
        '"vocab_cache.json"',
        '"translation_history.json"',
    ),
}

TEXT_SCAN_SUFFIXES: frozenset[str] = frozenset(
    {".swift", ".yml", ".yaml", ".py", ".md", ".plist", ".json", ".sh", ".js", ".mjs", ".service"}
)
TEXT_SCAN_NAMES: frozenset[str] = frozenset({".gitignore", ".gitattributes"})
SKIP_DIRS: frozenset[str] = frozenset(
    {".git", "build", "dist", "DerivedData", "__pycache__", "WPA.xcodeproj", "node_modules"}
)

ALLOWED_TARGET_TYPES: frozenset[str] = frozenset({"application", "bundle.unit-test"})


@dataclass
class SwiftScanResult:
    syntax_errors: list[str]
    effective_lines: int
    code_no_comments: str
    code_no_comments_or_strings: str


def rel_posix(path: Path, root: Path) -> str:
    return path.relative_to(root).as_posix()


def iter_repo_files(root: Path) -> list[Path]:
    result: list[Path] = []
    for path in root.rglob("*"):
        if not path.is_file():
            continue
        rel_parts = path.relative_to(root).parts
        if any(part in SKIP_DIRS for part in rel_parts[:-1]):
            continue
        result.append(path)
    result.sort()
    return result


def scan_swift_source(text: str) -> SwiftScanResult:
    """Lex Swift source to verify balanced delimiters/strings/comments and count effective code lines."""
    normalized = text.replace("\r\n", "\n").replace("\r", "\n")
    n = len(normalized)
    i = 0
    line = 1

    syntax_errors: list[str] = []
    code_no_comments: list[str] = []
    code_no_strings: list[str] = []
    effective_line_numbers: set[int] = set()

    # Unified scope stack supporting arbitrary nesting of strings, interpolations, and brackets:
    # - ("string", raw_hashes, is_multiline, start_line)
    # - ("interp", start_line)
    # - ("bracket", open_char, start_line)
    stack: list[tuple[object, ...]] = []
    block_comment_depth = 0
    block_comment_start_line = 0
    in_line_comment = False

    matching = {")": "(", "]": "[", "}": "{"}

    def mark_effective(ch: str) -> None:
        if ch not in (" ", "\t", "\n"):
            effective_line_numbers.add(line)

    while i < n:
        ch = normalized[i]

        # 1. Line comment
        if in_line_comment:
            if ch == "\n":
                in_line_comment = False
                code_no_comments.append("\n")
                code_no_strings.append("\n")
                line += 1
            i += 1
            continue

        # 2. Nested block comment
        if block_comment_depth > 0:
            if ch == "/" and i + 1 < n and normalized[i + 1] == "*":
                block_comment_depth += 1
                i += 2
                continue
            if ch == "*" and i + 1 < n and normalized[i + 1] == "/":
                block_comment_depth -= 1
                i += 2
                continue
            if ch == "\n":
                code_no_comments.append("\n")
                code_no_strings.append("\n")
                line += 1
            i += 1
            continue

        # 3. Inside a string literal
        if stack and stack[-1][0] == "string":
            raw_hashes = int(stack[-1][1])
            is_multiline = bool(stack[-1][2])
            start_line = int(stack[-1][3])

            # Escape or interpolation: \ + '#' * raw_hashes
            if ch == "\\":
                hash_end = i + 1 + raw_hashes
                if (
                    hash_end <= n
                    and normalized[i + 1 : hash_end] == "#" * raw_hashes
                ):
                    if hash_end < n and normalized[hash_end] == "(":
                        # Enter string interpolation \( ... )
                        stack.append(("interp", line))
                        mark_effective("(")
                        code_no_comments.append(normalized[i : hash_end + 1])
                        code_no_strings.append(" (")
                        i = hash_end + 1
                        continue
                    if hash_end < n:
                        escaped = normalized[i : hash_end + 1]
                        code_no_comments.append(escaped)
                        if normalized[hash_end] == "\n":
                            code_no_strings.append("\n")
                            line += 1
                        else:
                            mark_effective(ch)
                        i = hash_end + 1
                        continue

            # Closing delimiter
            if is_multiline:
                close_end = i + 3 + raw_hashes
                if (
                    normalized[i : i + 3] == '"""'
                    and close_end <= n
                    and normalized[i + 3 : close_end] == "#" * raw_hashes
                ):
                    code_no_comments.append(normalized[i:close_end])
                    code_no_strings.append(" ")
                    mark_effective('"')
                    stack.pop()
                    i = close_end
                    continue
            else:
                close_end = i + 1 + raw_hashes
                if (
                    ch == '"'
                    and close_end <= n
                    and normalized[i + 1 : close_end] == "#" * raw_hashes
                ):
                    code_no_comments.append(normalized[i:close_end])
                    code_no_strings.append(" ")
                    mark_effective('"')
                    stack.pop()
                    i = close_end
                    continue
                if ch == "\n":
                    syntax_errors.append(
                        f"line {start_line}: unclosed single-line string literal"
                    )
                    stack.pop()
                    code_no_comments.append("\n")
                    code_no_strings.append("\n")
                    line += 1
                    i += 1
                    continue

            code_no_comments.append(ch)
            if ch == "\n":
                code_no_strings.append("\n")
                line += 1
            else:
                mark_effective(ch)
            i += 1
            continue

        # 4. Normal Swift code (including inside string interpolation)
        if ch == "/" and i + 1 < n and normalized[i + 1] == "/":
            in_line_comment = True
            i += 2
            continue
        if ch == "/" and i + 1 < n and normalized[i + 1] == "*":
            block_comment_depth = 1
            block_comment_start_line = line
            i += 2
            continue

        # Raw string #"..."# or #"""..."""#
        if ch == "#":
            j = i
            while j < n and normalized[j] == "#":
                j += 1
            if j < n and normalized[j] == '"':
                raw_hashes = j - i
                if normalized[j : j + 3] == '"""':
                    stack.append(("string", raw_hashes, True, line))
                    code_no_comments.append(normalized[i : j + 3])
                    code_no_strings.append(" ")
                    mark_effective('"')
                    i = j + 3
                    continue
                stack.append(("string", raw_hashes, False, line))
                code_no_comments.append(normalized[i : j + 1])
                code_no_strings.append(" ")
                mark_effective('"')
                i = j + 1
                continue

        # Regular or multiline string
        if ch == '"':
            if normalized[i : i + 3] == '"""':
                stack.append(("string", 0, True, line))
                code_no_comments.append('"""')
                code_no_strings.append(" ")
                mark_effective('"')
                i += 3
                continue
            stack.append(("string", 0, False, line))
            code_no_comments.append('"')
            code_no_strings.append(" ")
            mark_effective('"')
            i += 1
            continue

        # Delimiters
        if ch in "([{":
            stack.append(("bracket", ch, line))
        elif ch in ")]}":
            if not stack:
                syntax_errors.append(f"line {line}: unexpected closing '{ch}'")
            elif ch == ")" and stack[-1][0] == "interp":
                stack.pop()
            elif stack[-1][0] == "bracket" and stack[-1][1] == matching[ch]:
                stack.pop()
            else:
                top = stack[-1]
                if top[0] == "bracket":
                    syntax_errors.append(
                        f"line {line}: mismatched '{ch}' (expected closing for '{top[1]}' opened at line {top[2]})"
                    )
                elif top[0] == "interp":
                    syntax_errors.append(
                        f"line {line}: mismatched '{ch}' inside string interpolation opened at line {top[1]}"
                    )
                else:
                    syntax_errors.append(f"line {line}: unexpected closing '{ch}'")

        code_no_comments.append(ch)
        code_no_strings.append(ch)
        if ch == "\n":
            line += 1
        else:
            mark_effective(ch)
        i += 1

    if block_comment_depth > 0:
        syntax_errors.append(
            f"line {block_comment_start_line}: unclosed block comment"
        )
    for frame in stack:
        if frame[0] == "string":
            syntax_errors.append(f"line {frame[3]}: unclosed string literal")
        elif frame[0] == "interp":
            syntax_errors.append(f"line {frame[1]}: unclosed string interpolation")
        elif frame[0] == "bracket":
            syntax_errors.append(f"line {frame[2]}: unclosed '{frame[1]}'")

    return SwiftScanResult(
        syntax_errors=syntax_errors,
        effective_lines=len(effective_line_numbers),
        code_no_comments="".join(code_no_comments),
        code_no_comments_or_strings="".join(code_no_strings),
    )


def check_merge_conflicts(root: Path) -> list[str]:
    errors: list[str] = []
    for path in iter_repo_files(root):
        if path.suffix not in TEXT_SCAN_SUFFIXES and path.name not in TEXT_SCAN_NAMES:
            continue
        try:
            content = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            errors.append(f"[merge-conflict] {rel_posix(path, root)}: file is not valid UTF-8")
            continue
        for idx, raw_line in enumerate(content.splitlines(), start=1):
            if (
                raw_line.startswith("<<<<<<< ")
                or raw_line == "======="
                or raw_line.startswith(">>>>>>> ")
            ):
                errors.append(
                    f"[merge-conflict] {rel_posix(path, root)}:{idx}: unresolved git conflict marker"
                )
    return errors


def check_project_yml(root: Path) -> list[str]:
    errors: list[str] = []
    proj_path = root / "ios/project.yml"
    if not proj_path.is_file():
        return ["[project.yml] missing ios/project.yml"]

    text = proj_path.read_text(encoding="utf-8")
    m_ver = re.search(r'^\s*MARKETING_VERSION:\s*"?([^"\s#]+)"?', text, re.MULTILINE)
    if not m_ver:
        errors.append("[project.yml] missing MARKETING_VERSION")
    elif not re.fullmatch(r"\d+\.\d+\.\d+", m_ver.group(1)):
        errors.append(
            f"[project.yml] MARKETING_VERSION '{m_ver.group(1)}' must match X.Y.Z"
        )

    m_build = re.search(
        r'^\s*CURRENT_PROJECT_VERSION:\s*"?([^"\s#]+)"?', text, re.MULTILINE
    )
    if not m_build:
        errors.append("[project.yml] missing CURRENT_PROJECT_VERSION")
    elif not re.fullmatch(r"[1-9]\d*", m_build.group(1)):
        errors.append(
            f"[project.yml] CURRENT_PROJECT_VERSION '{m_build.group(1)}' must be a positive integer"
        )

    m_bundle = re.search(
        r'^\s*PRODUCT_BUNDLE_IDENTIFIER:\s*"?([^"\s#]+)"?', text, re.MULTILINE
    )
    if not m_bundle or m_bundle.group(1) != "com.tticc.wpa":
        errors.append(
            "[project.yml] PRODUCT_BUNDLE_IDENTIFIER must remain 'com.tticc.wpa'"
        )

    # Parse targets section (indentation-based, stdlib only)
    lines = text.splitlines()
    in_targets = False
    current_target: str | None = None
    target_types: dict[str, str] = {}
    for raw in lines:
        stripped = raw.strip()
        if not stripped or stripped.startswith("#"):
            continue
        indent = len(raw) - len(raw.lstrip(" "))
        if indent == 0:
            in_targets = stripped == "targets:"
            current_target = None
            continue
        if in_targets:
            if indent == 2 and stripped.endswith(":"):
                current_target = stripped[:-1].strip()
            elif indent == 4 and current_target and stripped.startswith("type:"):
                val = stripped.split(":", 1)[1].strip().strip('"').strip("'")
                target_types[current_target] = val

    app_targets = [t for t, tp in target_types.items() if tp == "application"]
    if len(app_targets) != 1:
        errors.append(
            f"[project.yml] expected exactly 1 application target for SideStore single App ID, found {app_targets}"
        )

    for t_name, t_type in target_types.items():
        if "extension" in t_type.lower():
            errors.append(
                f"[project.yml] target '{t_name}' uses forbidden extension type '{t_type}' (SideStore single App ID limit)"
            )
        elif t_type not in ALLOWED_TARGET_TYPES:
            errors.append(
                f"[project.yml] target '{t_name}' uses disallowed type '{t_type}' (allowed: {sorted(ALLOWED_TARGET_TYPES)})"
            )

    return errors


def check_info_plist(root: Path) -> list[str]:
    errors: list[str] = []
    plist_path = root / "ios/WPA/Resources/Info.plist"
    if not plist_path.is_file():
        return ["[info-plist] missing ios/WPA/Resources/Info.plist"]

    try:
        with plist_path.open("rb") as fh:
            data = plistlib.load(fh)
    except Exception as exc:
        return [f"[info-plist] invalid plist XML: {exc}"]

    if not isinstance(data, dict):
        return ["[info-plist] root element must be a dict"]

    if "UILaunchScreen" not in data:
        errors.append("[info-plist] missing required key 'UILaunchScreen'")

    bg_modes = data.get("UIBackgroundModes")
    if not isinstance(bg_modes, list) or "audio" not in bg_modes:
        errors.append("[info-plist] UIBackgroundModes must contain 'audio'")

    url_types = data.get("CFBundleURLTypes")
    schemes: set[str] = set()
    if isinstance(url_types, list):
        for entry in url_types:
            if isinstance(entry, dict) and isinstance(entry.get("CFBundleURLSchemes"), list):
                schemes.update(str(s) for s in entry["CFBundleURLSchemes"])
    if "wpa" not in schemes:
        errors.append("[info-plist] CFBundleURLTypes must register 'wpa' scheme")

    ats = data.get("NSAppTransportSecurity")
    if not isinstance(ats, dict):
        errors.append("[info-plist] missing NSAppTransportSecurity dict")
    else:
        if ats.get("NSAllowsArbitraryLoads") is not True:
            errors.append(
                "[info-plist] NSAppTransportSecurity.NSAllowsArbitraryLoads must be true"
            )
        if "NSAllowsLocalNetworking" in ats:
            errors.append(
                "[info-plist] NSAllowsLocalNetworking is forbidden (breaks HTTP direct IP / ATS behavior)"
            )

    for perm_key in (
        "NSMicrophoneUsageDescription",
        "NSSpeechRecognitionUsageDescription",
        "NSAlarmKitUsageDescription",
    ):
        val = data.get(perm_key)
        if not isinstance(val, str) or not val.strip():
            errors.append(f"[info-plist] missing or empty '{perm_key}'")

    return errors


def check_json_files(root: Path) -> list[str]:
    errors: list[str] = []
    wpa_dir = root / "ios/WPA"
    if not wpa_dir.is_dir():
        return ["[json] missing ios/WPA directory"]

    for path in sorted(wpa_dir.rglob("*.json")):
        rel = rel_posix(path, root)
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except Exception as exc:
            errors.append(f"[json] {rel}: invalid JSON: {exc}")
            continue

        if rel == "ios/WPA/Resources/cet46_vocab.json":
            if not isinstance(data, list) or len(data) < 10_000:
                errors.append(
                    f"[json] {rel}: expected >= 10000 vocab entries, got {type(data).__name__} len={len(data) if isinstance(data, list) else 'N/A'}"
                )
            else:
                for idx, item in enumerate(data):
                    if (
                        not isinstance(item, dict)
                        or not isinstance(item.get("word"), str)
                        or not item["word"].strip()
                        or not isinstance(item.get("level"), str)
                        or not isinstance(item.get("meanings"), list)
                    ):
                        errors.append(
                            f"[json] {rel}: entry #{idx} missing required word/level/meanings fields"
                        )
                        break

    return errors


def check_swift_files(root: Path) -> list[str]:
    errors: list[str] = []
    wpa_dir = root / "ios/WPA"
    if not wpa_dir.is_dir():
        return ["[swift] missing ios/WPA directory"]

    swift_files = sorted(wpa_dir.rglob("*.swift"))
    if not swift_files:
        return ["[swift] no .swift files found under ios/WPA/"]

    forbidden_agent_re = re.compile(
        r"\b(" + "|".join(sorted(AGENT_FORBIDDEN_SYMBOLS)) + r")\b"
    )

    for path in swift_files:
        rel = rel_posix(path, root)
        text = path.read_text(encoding="utf-8")
        scan = scan_swift_source(text)

        # 1. Syntax / delimiter balance
        for err in scan.syntax_errors:
            errors.append(f"[swift-syntax] {rel}: {err}")

        # 2. Effective code line budget (comment/blank-line excluded, CRLF/LF neutral)
        budget = GRANDFATHERED_SWIFT_LINE_BUDGETS.get(rel, DEFAULT_SWIFT_LINE_BUDGET)
        if scan.effective_lines > budget:
            errors.append(
                f"[code-budget] {rel}: {scan.effective_lines} effective code lines exceeds budget {budget} (split into smaller modules instead of raising the budget)"
            )

        # 3. Hardcoded API keys / secrets
        for label, pat in HARDCODED_SECRET_RES:
            if pat.search(scan.code_no_comments):
                errors.append(f"[secret] {rel}: detected hardcoded {label}")

        # 4. Keychain API confinement
        if rel not in KEYCHAIN_ALLOWED_FILES and KEYCHAIN_API_RE.search(
            scan.code_no_comments_or_strings
        ):
            errors.append(
                f"[keychain] {rel}: direct SecItem* calls are only allowed in {sorted(KEYCHAIN_ALLOWED_FILES)}"
            )

        # 5. No plaintext secret fields in persisted Agent models
        if rel in PERSISTED_AGENT_MODEL_FILES:
            m_field = FORBIDDEN_PERSISTED_SECRET_FIELD_RE.search(
                scan.code_no_comments_or_strings
            )
            if m_field:
                errors.append(
                    f"[keychain] {rel}: persisted Agent model must not store secret field '{m_field.group(0)}' (use AgentKeychainStore)"
                )

        # 6. Direct IP default URL single source of truth
        if rel not in DIRECT_IP_ALLOWED_FILES and DIRECT_IP_LITERAL in scan.code_no_comments:
            errors.append(
                f"[single-source] {rel}: hardcoded '{DIRECT_IP_LITERAL}' must reference ReaderSettings.defaultDirectIPServerURL"
            )

        # 7. Agent module decoupling
        is_agent_file = rel.startswith("ios/WPA/Agent/") or rel == "ios/WPA/Views/AgentView.swift"
        if is_agent_file:
            found = sorted(set(forbidden_agent_re.findall(scan.code_no_comments_or_strings)))
            if found:
                errors.append(
                    f"[agent-isolation] {rel}: Agent module references forbidden business symbols: {', '.join(found)}"
                )

    return errors


def check_persistence_contracts(root: Path) -> list[str]:
    errors: list[str] = []
    for rel, required_tokens in PERSISTENCE_CONTRACTS.items():
        path = root / rel
        if not path.is_file():
            errors.append(f"[persistence] missing contract file {rel}")
            continue
        text = path.read_text(encoding="utf-8")
        for token in required_tokens:
            if token not in text:
                errors.append(
                    f"[persistence] {rel}: missing locked persistence key/path {token} (SideStore overwrite-install compatibility)"
                )
    return errors


def check_markdown_links(root: Path) -> list[str]:
    errors: list[str] = []
    md_files: list[Path] = []
    for name in ("AGENTS.md", "README.md", "DESIGN.md"):
        p = root / name
        if p.is_file():
            md_files.append(p)
    for extra_dir in (root / "docs", root / ".agents"):
        if extra_dir.is_dir():
            md_files.extend(sorted(extra_dir.rglob("*.md")))

    link_re = re.compile(r"!?\[[^\]]*\]\(([^)]+)\)")

    for md_path in md_files:
        rel = rel_posix(md_path, root)
        in_fence = False
        for line_no, raw_line in enumerate(
            md_path.read_text(encoding="utf-8").splitlines(), start=1
        ):
            stripped = raw_line.strip()
            if stripped.startswith("```"):
                in_fence = not in_fence
                continue
            if in_fence:
                continue
            for match in link_re.finditer(raw_line):
                target = match.group(1).strip()
                if not target or target.startswith(
                    ("#", "http://", "https://", "mailto:", "wpa://", "file://")
                ):
                    continue
                target_no_anchor = target.split("#", 1)[0].strip()
                if not target_no_anchor:
                    continue
                resolved = (md_path.parent / target_no_anchor).resolve()
                try:
                    resolved.relative_to(root.resolve())
                except ValueError:
                    errors.append(
                        f"[md-links] {rel}:{line_no}: link '{target}' escapes repository root"
                    )
                    continue
                if not resolved.exists():
                    errors.append(
                        f"[md-links] {rel}:{line_no}: broken relative link '{target}'"
                    )
    return errors


REQUIRED_CSS_DESIGN_TOKENS: tuple[str, ...] = (
    "--space-2xs",
    "--space-xs",
    "--space-sm",
    "--space-md",
    "--space-lg",
    "--space-xl",
    "--space-2xl",
    "--space-3xl",
    "--radius-xs",
    "--radius-sm",
    "--radius-md",
    "--radius-lg",
    "--radius-xl",
    "--radius-pill",
    "--fs-display",
    "--fs-title1",
    "--fs-title2",
    "--fs-headline",
    "--fs-body",
    "--fs-callout",
    "--fs-caption",
    "--fs-micro",
    "--ctrl-sm",
    "--ctrl-md",
    "--ctrl-lg",
    "--content-max",
    "--card-narrow-max",
)

WEB_TOKEN_CONSUMER_FILES: tuple[str, ...] = (
    "server/pwa/assets/bookshelf.css",
    "server/pwa/assets/reader.css",
    "server/pwa/pages.py",
    "server/vocab_module.py",
)

WORKSPACE_SEA_SALT_ONLY_FILES: tuple[str, ...] = (
    "server/pwa/assets/base_theme.css",
    "server/pwa/assets/bookshelf.css",
    "server/pwa/icons.py",
    "server/vocab_module.py",
)

RAW_CSS_FONT_SIZE_PX_RE = re.compile(r"font-size\s*:\s*\d+(?:\.\d+)?px\b", re.IGNORECASE)
RAW_CSS_RADIUS_PX_RE = re.compile(
    r"border(?:-(?:top|bottom)-(?:left|right))?-radius\s*:\s*[^;\n}]*\b[1-9]\d*(?:\.\d+)?px\b",
    re.IGNORECASE,
)
RAW_CSS_CONTROL_HEIGHT_PX_RE = re.compile(
    r"(?<![-\w])(?:min-)?height\s*:\s*[1-9]\d+(?:\.\d+)?px\b",
    re.IGNORECASE,
)
INLINE_LAYOUT_STYLE_RE = re.compile(
    r'style\s*=\s*["\'][^"\']*\b(?:font-size|border-radius|padding|margin|gap)\s*:',
    re.IGNORECASE,
)
LEGACY_PARCHMENT_WORKSPACE_RE = re.compile(r"#(?:f6f1e7|9a5b13)\b", re.IGNORECASE)


def check_design_system(root: Path) -> list[str]:
    errors: list[str] = []

    design_md = root / "DESIGN.md"
    if not design_md.is_file() or not design_md.read_text(encoding="utf-8").strip():
        errors.append("[design-system] missing or empty root DESIGN.md")

    skill_md = root / ".agents/skills/wpa-frontend-design/SKILL.md"
    if not skill_md.is_file():
        errors.append(
            "[design-system] missing .agents/skills/wpa-frontend-design/SKILL.md"
        )
    else:
        skill_text = skill_md.read_text(encoding="utf-8")
        for marker in ("DESIGN.md", "ego-browser"):
            if marker not in skill_text:
                errors.append(
                    f"[design-system] .agents/skills/wpa-frontend-design/SKILL.md must reference '{marker}'"
                )

    app_theme = root / "ios/WPA/Models/AppTheme.swift"
    if not app_theme.is_file():
        errors.append("[design-system] missing ios/WPA/Models/AppTheme.swift")
    else:
        theme_text = app_theme.read_text(encoding="utf-8")
        for enum_name in ("enum Spacing", "enum Radius", "enum ControlSize", "enum Layout"):
            if enum_name not in theme_text:
                errors.append(
                    f"[design-system] ios/WPA/Models/AppTheme.swift missing '{enum_name}' token namespace"
                )

    base_css = root / "server/pwa/assets/base_theme.css"
    if not base_css.is_file():
        errors.append("[design-system] missing server/pwa/assets/base_theme.css")
    else:
        base_text = base_css.read_text(encoding="utf-8")
        for tok in REQUIRED_CSS_DESIGN_TOKENS:
            if f"{tok}:" not in base_text:
                errors.append(
                    f"[design-system] server/pwa/assets/base_theme.css missing required token '{tok}'"
                )

    for rel in WORKSPACE_SEA_SALT_ONLY_FILES:
        path = root / rel
        if not path.is_file():
            continue
        for idx, line in enumerate(path.read_text(encoding="utf-8").splitlines(), start=1):
            m = LEGACY_PARCHMENT_WORKSPACE_RE.search(line)
            if m:
                errors.append(
                    f"[design-tokens] {rel}:{idx}: legacy parchment color '{m.group(0)}' forbidden in Sea-Salt workspace surface"
                )

    for rel in WEB_TOKEN_CONSUMER_FILES:
        path = root / rel
        if not path.is_file():
            continue
        lines = path.read_text(encoding="utf-8").splitlines()
        for idx, line in enumerate(lines, start=1):
            if RAW_CSS_FONT_SIZE_PX_RE.search(line):
                errors.append(
                    f"[design-tokens] {rel}:{idx}: hardcoded font-size px forbidden (use var(--fs-*) token)"
                )
            if RAW_CSS_RADIUS_PX_RE.search(line):
                errors.append(
                    f"[design-tokens] {rel}:{idx}: hardcoded border-radius px forbidden (use var(--radius-*) token)"
                )
            if RAW_CSS_CONTROL_HEIGHT_PX_RE.search(line):
                errors.append(
                    f"[design-tokens] {rel}:{idx}: hardcoded control height px forbidden (use var(--ctrl-*) token)"
                )
            if rel.endswith(".py") and INLINE_LAYOUT_STYLE_RE.search(line):
                errors.append(
                    f"[design-tokens] {rel}:{idx}: inline layout style attribute forbidden (use token-backed CSS classes)"
                )

    userscript = root / "userscript/wpa-reader.user.js"
    if userscript.is_file():
        us_text = userscript.read_text(encoding="utf-8")
        if "const DESIGN_TOKENS" not in us_text:
            errors.append(
                "[design-tokens] userscript/wpa-reader.user.js missing 'const DESIGN_TOKENS'"
            )
        m_style = re.search(
            r"styleEl\.textContent\s*=\s*`(?P<css>[\s\S]*?)`;",
            us_text,
        )
        if m_style:
            start_line = us_text[: m_style.start("css")].count("\n") + 1
            for offset, line in enumerate(m_style.group("css").splitlines()):
                line_no = start_line + offset
                if RAW_CSS_FONT_SIZE_PX_RE.search(line):
                    errors.append(
                        f"[design-tokens] userscript/wpa-reader.user.js:{line_no}: hardcoded font-size px in Shadow DOM CSS (use DESIGN_TOKENS)"
                    )
                if RAW_CSS_RADIUS_PX_RE.search(line):
                    errors.append(
                        f"[design-tokens] userscript/wpa-reader.user.js:{line_no}: hardcoded border-radius px in Shadow DOM CSS (use DESIGN_TOKENS)"
                    )
                if RAW_CSS_CONTROL_HEIGHT_PX_RE.search(line):
                    errors.append(
                        f"[design-tokens] userscript/wpa-reader.user.js:{line_no}: hardcoded control height px in Shadow DOM CSS (use DESIGN_TOKENS)"
                    )

    return errors


def run_all_guards(root: Path) -> list[str]:
    errors: list[str] = []
    errors.extend(check_merge_conflicts(root))
    errors.extend(check_project_yml(root))
    errors.extend(check_info_plist(root))
    errors.extend(check_json_files(root))
    errors.extend(check_swift_files(root))
    errors.extend(check_persistence_contracts(root))
    errors.extend(check_design_system(root))
    errors.extend(check_markdown_links(root))
    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Run static architecture & pre-flight guards for WPA."
    )
    parser.add_argument(
        "--root",
        type=Path,
        default=Path(__file__).resolve().parent.parent,
        help="Repository root directory (default: parent of scripts/).",
    )
    args = parser.parse_args(argv)
    root = args.root.resolve()

    errors = run_all_guards(root)
    if errors:
        print(f"GUARD FAIL ({len(errors)} issue(s)):")
        for err in errors:
            print(f"  - {err}")
        return 1

    swift_count = len(list((root / "ios/WPA").rglob("*.swift")))
    print(f"GUARD OK: all checks passed ({swift_count} Swift files scanned).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
