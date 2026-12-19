"""Exercise AgentLLMErrorParser directly with the Swift interpreter."""
from pathlib import Path
import shutil
import subprocess
import unittest

HERE = Path(__file__).resolve().parent
PARSER = HERE.parent / "ios" / "WPA" / "Agent" / "Runtime" / "AgentLLMErrorParser.swift"
TESTS = HERE / "agent_llm_error_tests.swift"


class AgentLLMErrorTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swift"), "Swift interpreter unavailable")
    def test_error_parser(self):
        sources = [PARSER, TESTS]
        body = "\n".join(path.read_text(encoding="utf-8") for path in sources)
        body = body.replace("import Foundation", "")
        program = "import Foundation\n" + body
        subprocess.run(["swift", "-swift-version", "5", "-"], input=program.encode("utf-8"), check=True, timeout=90)
