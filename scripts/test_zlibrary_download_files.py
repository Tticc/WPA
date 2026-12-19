"""Exercise the iOS temporary-file cleaner without WebKit or an iOS SDK."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
import uuid


SOURCE = Path(__file__).resolve().parents[1] / "ios/WPA/Services/ZLibraryDownloadFiles.swift"


@unittest.skipUnless(shutil.which("swift"), "Swift interpreter unavailable")
class ZLibraryDownloadFilesTests(unittest.TestCase):
    def test_only_downloads_at_top_level_are_removed(self):
        program = SOURCE.read_text(encoding="utf-8") + r'''
let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for _ in 0..<2 {
    let result = try ZLibraryDownloadFiles.clean(in: dir)
    print(result.removed, result.bytes, result.failed)
}
'''
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            first = root / f"zlib_{str(uuid.uuid4()).upper()}"
            second = root / f"zlib_{uuid.uuid4()}"
            first.write_bytes(b"123")
            second.write_bytes(b"4567")
            directory = root / f"zlib_{uuid.uuid4()}"
            directory.mkdir()
            keep = [root / "zlib_other", root / (first.name + ".epub"), root / "other",
                    directory / first.name]
            for path in keep:
                path.write_bytes(b"keep")
            link = root / f"zlib_{uuid.uuid4()}"
            link.symlink_to(keep[0])
            run = subprocess.run(["swift", "-swift-version", "5", "-", folder], input=program,
                                 text=True, stdout=subprocess.PIPE, check=True, timeout=60)
            self.assertEqual(run.stdout.splitlines(), ["2 7 0", "0 0 0"])
            self.assertFalse(first.exists() or second.exists())
            self.assertTrue(link.is_symlink())
            for path in keep:
                self.assertEqual(path.read_bytes(), b"keep")
