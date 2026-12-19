"""Exercise the actual Swift loop with deterministic model/tool replies and no iOS runtime."""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import unittest


HERE = Path(__file__).resolve().parent
AGENT = HERE.parent / "ios" / "WPA" / "Agent"


class AgentRunnerTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swift"), "Swift interpreter unavailable")
    def test_agent_queue(self):
        sources = sorted((AGENT / "Models").glob("*.swift"))
        sources += [
            AGENT / "Tools" / "AgentWebFetchTool.swift",
            AGENT / "Tools" / "AgentAlarmSpec.swift",
            AGENT / "Tools" / "AgentAlarmTools.swift",
        ]
        sources += [AGENT / "Runtime" / f"Agent{name}.swift" for name in (
            "Tool", "PermissionPolicy", "PromptBuilder", "HookPipeline", "ContextCompactor", "Runner"
        )]
        sources.append(HERE / "agent_runner_tests.swift")
        program = "\n".join(path.read_text(encoding="utf-8") for path in sources)
        program = program.replace("import SwiftUI", "").replace("import UIKit", "")
        subprocess.run(["swift", "-swift-version", "5", "-"], input=program.encode(), check=True, timeout=90)

    @unittest.skipUnless(shutil.which("swift"), "Swift interpreter unavailable")
    def test_web_content(self):
        sdk = Path("/")
        if sys.platform == "darwin":
            sdk = Path(subprocess.check_output(["xcrun", "--show-sdk-path"], text=True).strip())
        includes = [sdk / "usr/include/libxml2", *map(Path, os.getenv("CPATH", "").split(os.pathsep))]
        headers = next((p for p in includes if (p / "libxml/HTMLparser.h").is_file()), None)
        if headers is None:
            self.skipTest("libxml2 headers unavailable")
        tools = AGENT / "Tools"
        program = "enum AgentWebFetchTool { static let maxBytes = 2 * 1024 * 1024 }\n"
        program += (tools / "AgentWebContent.swift").read_text(encoding="utf-8")
        program += (HERE / "agent_web_content_tests.swift").read_text(encoding="utf-8")
        subprocess.run(["swift", "-swift-version", "5", "-Xcc", f"-I{headers}", "-import-objc-header",
                        str(tools / "AgentHTML.h"), "-lxml2", "-"], input=program.encode(), check=True, timeout=90)

    @unittest.skipUnless(shutil.which("swift"), "Swift interpreter unavailable")
    def test_markdown_parser(self):
        views = AGENT / "Views"
        sources = [
            views / "AgentMarkdownParser.swift",
            views / "AgentLatexFormatter.swift",
            HERE / "agent_markdown_tests.swift",
        ]
        body = "\n".join(path.read_text(encoding="utf-8") for path in sources)
        body = body.replace("import Foundation", "")
        program = "import Foundation\n" + body
        subprocess.run(["swift", "-swift-version", "5", "-"], input=program.encode(), check=True, timeout=90)
