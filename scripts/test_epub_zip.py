"""Exercise EpubZipExtractor with real Python-generated ZIP/EPUB archives."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
import zipfile


SOURCE = Path(__file__).resolve().parents[1] / "ios/WPA/Epub/EpubZipExtractor.swift"


@unittest.skipUnless(shutil.which("swift"), "Swift interpreter unavailable")
class EpubZipExtractorTests(unittest.TestCase):
    def _run_swift(self, args: list[str]) -> subprocess.CompletedProcess[str]:
        src = SOURCE.read_text(encoding="utf-8")
        harness = src + r'''
let mode = CommandLine.arguments[1]
let zipURL = URL(fileURLWithPath: CommandLine.arguments[2])
let outURL = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true)
do {
    try EpubZipExtractor.extract(epubURL: zipURL, to: outURL)
    if mode == "expect-fail" {
        fputs("EXPECTED FAILURE\n", stderr)
        exit(2)
    }
    print("EXTRACTED_OK")
} catch {
    if mode == "expect-fail" {
        print("FAILED_AS_EXPECTED: \(error.localizedDescription)")
        exit(0)
    }
    fputs("UNEXPECTED FAILURE: \(error)\n", stderr)
    exit(1)
}
'''
        with tempfile.NamedTemporaryFile("w", suffix=".h", delete=False) as hdr:
            hdr.write("#include <zlib.h>\n")
            hdr_path = hdr.name
        try:
            return subprocess.run(
                ["swift", "-swift-version", "5", "-import-objc-header", hdr_path, "-lz", "-", *args],
                input=harness,
                text=True,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                timeout=60,
            )
        finally:
            Path(hdr_path).unlink(missing_ok=True)

    def test_extract_valid_epub_with_store_deflate_unicode_and_binary(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            epub = root / "sample.epub"
            out = root / "out"
            img_bytes = bytes(range(256)) * 40
            xhtml_text = "<html><body><h1>第一章</h1><p>你好，EPUB 原版渲染！</p></body></html>"
            with zipfile.ZipFile(epub, "w") as zf:
                zf.writestr("mimetype", "application/epub+zip", compress_type=zipfile.ZIP_STORED)
                zf.writestr("OEBPS/Text/第一章.xhtml", xhtml_text, compress_type=zipfile.ZIP_DEFLATED)
                zf.writestr("OEBPS/Images/cover.bin", img_bytes, compress_type=zipfile.ZIP_DEFLATED)
                zf.writestr("OEBPS/Styles/empty.css", "", compress_type=zipfile.ZIP_DEFLATED)
            proc = self._run_swift(["expect-ok", str(epub), str(out)])
            self.assertEqual(proc.returncode, 0, msg=proc.stderr + proc.stdout)
            self.assertIn("EXTRACTED_OK", proc.stdout)
            self.assertEqual((out / "mimetype").read_bytes(), b"application/epub+zip")
            self.assertEqual((out / "OEBPS/Text/第一章.xhtml").read_text(encoding="utf-8"), xhtml_text)
            self.assertEqual((out / "OEBPS/Images/cover.bin").read_bytes(), img_bytes)
            self.assertEqual((out / "OEBPS/Styles/empty.css").read_bytes(), b"")

    def test_extract_cover_image_from_epub_without_full_unzip(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            epub = root / "with_cover.epub"
            fake_jpg = b"\xff\xd8\xff\xe0" + b"COVERDATA" * 16
            container_xml = """<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>"""
            opf_xml = """<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0">
  <metadata><dc:title>Test</dc:title></metadata>
  <manifest>
    <item id="img-cover" href="Images/front.jpg" media-type="image/jpeg" properties="cover-image"/>
  </manifest>
  <spine/>
</package>"""
            with zipfile.ZipFile(epub, "w") as zf:
                zf.writestr("META-INF/container.xml", container_xml)
                zf.writestr("OEBPS/content.opf", opf_xml)
                zf.writestr("OEBPS/Images/front.jpg", fake_jpg, compress_type=zipfile.ZIP_DEFLATED)

            src = SOURCE.read_text(encoding="utf-8")
            harness = src + r'''
let zipURL = URL(fileURLWithPath: CommandLine.arguments[1])
guard let data = EpubZipExtractor.extractCoverImage(epubURL: zipURL) else {
    fputs("NO_COVER\n", stderr)
    exit(1)
}
print("COVER_LEN=\(data.count)")
'''
            with tempfile.NamedTemporaryFile("w", suffix=".h", delete=False) as hdr:
                hdr.write("#include <zlib.h>\n")
                hdr_path = hdr.name
            try:
                proc = subprocess.run(
                    ["swift", "-swift-version", "5", "-import-objc-header", hdr_path, "-lz", "-", str(epub)],
                    input=harness,
                    text=True,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    timeout=60,
                )
            finally:
                Path(hdr_path).unlink(missing_ok=True)
            self.assertEqual(proc.returncode, 0, msg=proc.stderr + proc.stdout)
            self.assertIn(f"COVER_LEN={len(fake_jpg)}", proc.stdout)

    def test_rejects_zip_slip_and_absolute_paths_and_corrupt_archive(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            slip = root / "slip.epub"
            with zipfile.ZipFile(slip, "w") as zf:
                zf.writestr("../escape.txt", "boom")
            proc = self._run_swift(["expect-fail", str(slip), str(root / "o1")])
            self.assertEqual(proc.returncode, 0, msg=proc.stderr + proc.stdout)
            self.assertFalse((root / "escape.txt").exists())

            abs_zip = root / "abs.epub"
            with zipfile.ZipFile(abs_zip, "w") as zf:
                zf.writestr("/tmp/abs.txt", "boom")
            proc = self._run_swift(["expect-fail", str(abs_zip), str(root / "o2")])
            self.assertEqual(proc.returncode, 0, msg=proc.stderr + proc.stdout)

            bad = root / "bad.epub"
            bad.write_bytes(b"not a zip archive at all")
            proc = self._run_swift(["expect-fail", str(bad), str(root / "o3")])
            self.assertEqual(proc.returncode, 0, msg=proc.stderr + proc.stdout)
