#!/usr/bin/env python3
"""Unit tests for scripts/lib/appcast.py."""

from __future__ import annotations

import os
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET

SCRIPT_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
APPCAST_SCRIPT = os.path.join(SCRIPT_DIR, "lib", "appcast.py")
SPARKLE_NS = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def run_appcast(*args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, APPCAST_SCRIPT, *args],
        capture_output=True,
        text=True,
        check=False,
    )


class AppcastTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmpdir = tempfile.TemporaryDirectory(prefix="snapcat-appcast-test-")
        self.addCleanup(self.tmpdir.cleanup)

    def _path(self, name: str) -> str:
        return os.path.join(self.tmpdir.name, name)

    def test_generate_new_and_verify_passes(self) -> None:
        out = self._path("appcast.xml")
        res = run_appcast(
            "generate",
            "--output",
            out,
            "--version",
            "1.0.1",
            "--build",
            "2",
            "--url",
            "https://github.com/zfsherman/SnapCat/releases/download/v1.0.1/SnapCat-1.0.1.zip",
            "--ed-signature",
            "AbCdEf1234567890+/==",
            "--length",
            "1234567",
            "--notes",
            "常规优化与稳定性提升",
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr)
        self.assertTrue(os.path.exists(out))

        verify_res = run_appcast("verify", out)
        self.assertEqual(verify_res.returncode, 0, msg=verify_res.stderr)

        tree = ET.parse(out)
        root = tree.getroot()
        self.assertEqual(root.tag, "rss")
        self.assertEqual(root.attrib.get("version"), "2.0")

        items = root.findall("./channel/item")
        self.assertEqual(len(items), 1)
        item = items[0]
        self.assertEqual(item.findtext(f"{SPARKLE_NS}version"), "2")
        self.assertEqual(item.findtext(f"{SPARKLE_NS}shortVersionString"), "1.0.1")
        self.assertEqual(item.findtext(f"{SPARKLE_NS}minimumSystemVersion"), "15.0")
        self.assertTrue(item.findtext("pubDate"))

        enc = item.find("enclosure")
        self.assertIsNotNone(enc)
        assert enc is not None
        self.assertEqual(
            enc.attrib.get("url"),
            "https://github.com/zfsherman/SnapCat/releases/download/v1.0.1/SnapCat-1.0.1.zip",
        )
        self.assertEqual(enc.attrib.get(f"{SPARKLE_NS}edSignature"), "AbCdEf1234567890+/==")
        self.assertEqual(enc.attrib.get("length"), "1234567")
        self.assertEqual(enc.attrib.get("type"), "application/octet-stream")

    def test_merge_preserves_history_sorted_descending_by_build(self) -> None:
        out = self._path("appcast.xml")
        for ver, build in [("1.0.0", "1"), ("1.2.0", "5"), ("1.1.0", "3")]:
            res = run_appcast(
                "generate",
                "--input",
                out,
                "--output",
                out,
                "--version",
                ver,
                "--build",
                build,
                "--url",
                f"https://example.com/SnapCat-{ver}.zip",
                "--ed-signature",
                f"SIG{build}==",
                "--length",
                str(1000 + int(build)),
                "--notes",
                f"版本 {ver}",
            )
            self.assertEqual(res.returncode, 0, msg=res.stderr)

        tree = ET.parse(out)
        items = tree.findall("./channel/item")
        builds = [int(it.findtext(f"{SPARKLE_NS}version") or "0") for it in items]
        self.assertEqual(builds, [5, 3, 1])

        shorts = [it.findtext(f"{SPARKLE_NS}shortVersionString") for it in items]
        self.assertEqual(shorts, ["1.2.0", "1.1.0", "1.0.0"])

        self.assertEqual(run_appcast("verify", out).returncode, 0)

    def test_same_build_overwrites_idempotently(self) -> None:
        out = self._path("appcast.xml")
        res1 = run_appcast(
            "generate",
            "--output",
            out,
            "--version",
            "1.0.1",
            "--build",
            "2",
            "--url",
            "https://example.com/old.zip",
            "--ed-signature",
            "OLDSIG==",
            "--length",
            "1000",
            "--notes",
            "旧说明",
        )
        self.assertEqual(res1.returncode, 0, msg=res1.stderr)

        res2 = run_appcast(
            "generate",
            "--input",
            out,
            "--output",
            out,
            "--version",
            "1.0.1",
            "--build",
            "2",
            "--url",
            "https://example.com/new.zip",
            "--ed-signature",
            "NEWSIG==",
            "--length",
            "2048",
            "--notes",
            "新说明",
        )
        self.assertEqual(res2.returncode, 0, msg=res2.stderr)

        tree = ET.parse(out)
        items = tree.findall("./channel/item")
        self.assertEqual(len(items), 1)
        enc = items[0].find("enclosure")
        assert enc is not None
        self.assertEqual(enc.attrib.get("url"), "https://example.com/new.zip")
        self.assertEqual(enc.attrib.get(f"{SPARKLE_NS}edSignature"), "NEWSIG==")
        self.assertEqual(enc.attrib.get("length"), "2048")
        self.assertIn("新说明", items[0].findtext("description") or "")

    def test_xml_special_chars_and_multiline_chinese_notes(self) -> None:
        out = self._path("appcast.xml")
        notes = (
            "本次更新包含 <截图> & \"录屏\" ]]> 安全增强：\n"
            "\n"
            "- 新增静默后台下载\n"
            "- 修复 macOS 15 <权限> 提示 & 稳定性\n"
            "• 优化内存占用\n"
        )
        res = run_appcast(
            "generate",
            "--output",
            out,
            "--version",
            "1.1.0",
            "--build",
            "10",
            "--url",
            "https://example.com/SnapCat-1.1.0.zip?a=1&b=2",
            "--ed-signature",
            "SAFE_SIG+1/2==",
            "--length",
            "99999",
            "--notes",
            notes,
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr)
        self.assertEqual(run_appcast("verify", out).returncode, 0)

        with open(out, "r", encoding="utf-8") as fh:
            raw = fh.read()
        self.assertIn("<![CDATA[", raw)

        tree = ET.parse(out)
        item = tree.find("./channel/item")
        assert item is not None
        desc = item.findtext("description") or ""
        self.assertIn("&lt;截图&gt; &amp; &quot;录屏&quot; ]]&gt;", desc)
        self.assertIn("<ul><li>新增静默后台下载</li>", desc)
        self.assertIn("<li>优化内存占用</li></ul>", desc)

        enc = item.find("enclosure")
        assert enc is not None
        self.assertEqual(enc.attrib.get("url"), "https://example.com/SnapCat-1.1.0.zip?a=1&b=2")

        # Merging another release must preserve existing description cleanly without double-escaping.
        res2 = run_appcast(
            "generate",
            "--input",
            out,
            "--output",
            out,
            "--version",
            "1.1.1",
            "--build",
            "11",
            "--url",
            "https://example.com/SnapCat-1.1.1.zip",
            "--ed-signature",
            "SIG11==",
            "--length",
            "100001",
            "--notes",
            "小修补",
        )
        self.assertEqual(res2.returncode, 0, msg=res2.stderr)
        tree2 = ET.parse(out)
        old_item = tree2.findall("./channel/item")[1]
        old_desc = old_item.findtext("description") or ""
        self.assertIn("&lt;截图&gt; &amp; &quot;录屏&quot; ]]&gt;", old_desc)
        self.assertNotIn("&amp;lt;", old_desc)

    def test_verify_rejects_malformed_or_missing_fields(self) -> None:
        base_out = self._path("valid.xml")
        res = run_appcast(
            "generate",
            "--output",
            base_out,
            "--version",
            "1.0.1",
            "--build",
            "2",
            "--url",
            "https://example.com/SnapCat-1.0.1.zip",
            "--ed-signature",
            "VALID_SIG==",
            "--length",
            "12345",
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr)
        with open(base_out, "r", encoding="utf-8") as fh:
            valid_xml = fh.read()

        cases = {
            "broken_xml": "<rss><channel><item>",
            "empty_signature": valid_xml.replace('sparkle:edSignature="VALID_SIG=="', 'sparkle:edSignature=""'),
            "missing_signature": valid_xml.replace('sparkle:edSignature="VALID_SIG==" ', ""),
            "zero_length": valid_xml.replace('length="12345"', 'length="0"'),
            "non_numeric_length": valid_xml.replace('length="12345"', 'length="abc"'),
            "missing_version": valid_xml.replace("<sparkle:version>2</sparkle:version>", ""),
            "missing_short_version": valid_xml.replace(
                "<sparkle:shortVersionString>1.0.1</sparkle:shortVersionString>", ""
            ),
            "bad_url": valid_xml.replace(
                "https://example.com/SnapCat-1.0.1.zip", "ftp://example.com/SnapCat.zip"
            ),
            "no_items": (
                '<?xml version="1.0" encoding="utf-8"?>'
                '<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">'
                "<channel><title>SnapCat</title></channel></rss>"
            ),
        }

        for name, content in cases.items():
            with self.subTest(case=name):
                bad = self._path(f"{name}.xml")
                with open(bad, "w", encoding="utf-8") as fh:
                    fh.write(content)
                ver = run_appcast("verify", bad)
                self.assertNotEqual(ver.returncode, 0, msg=f"{name} 应当校验失败")


if __name__ == "__main__":
    unittest.main()
