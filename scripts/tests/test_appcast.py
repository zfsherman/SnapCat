#!/usr/bin/env python3
"""Unit and regression tests for scripts/lib/appcast.py and scripts/release.sh."""

from __future__ import annotations

import base64
import importlib.util
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET

SCRIPT_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
REPO_ROOT = os.path.abspath(os.path.join(SCRIPT_DIR, ".."))
APPCAST_SCRIPT = os.path.join(SCRIPT_DIR, "lib", "appcast.py")
RELEASE_SCRIPT = os.path.join(SCRIPT_DIR, "release.sh")
SPARKLE_NS = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def make_ed_signature(seed: int) -> str:
    """Return a deterministic valid-format 64-byte base64 Ed25519 signature."""
    payload = bytes([(seed + idx) % 256 for idx in range(64)])
    return base64.b64encode(payload).decode("ascii")


def run_appcast(*args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, APPCAST_SCRIPT, *args],
        capture_output=True,
        text=True,
        check=False,
    )


def load_appcast_module():
    spec = importlib.util.spec_from_file_location("snapcat_appcast", APPCAST_SCRIPT)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules["snapcat_appcast"] = mod
    spec.loader.exec_module(mod)
    return mod


def write_executable(path: str, content: str) -> None:
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(content)
    os.chmod(path, os.stat(path).st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


class AppcastTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmpdir = tempfile.TemporaryDirectory(prefix="snapcat-appcast-test-")
        self.addCleanup(self.tmpdir.cleanup)

    def _path(self, name: str) -> str:
        return os.path.join(self.tmpdir.name, name)

    def _generate_valid(self, path: str, version: str = "1.0.1", build: str = "2", seed: int = 1) -> str:
        sig = make_ed_signature(seed)
        res = run_appcast(
            "generate",
            "--output",
            path,
            "--version",
            version,
            "--build",
            build,
            "--url",
            f"https://github.com/zfsherman/SnapCat/releases/download/v{version}/SnapCat-{version}.zip",
            "--ed-signature",
            sig,
            "--length",
            "1234567",
            "--notes",
            "常规优化与稳定性提升",
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr)
        return sig

    def test_generate_new_and_verify_passes(self) -> None:
        out = self._path("appcast.xml")
        sig = self._generate_valid(out)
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
        self.assertEqual(enc.attrib.get(f"{SPARKLE_NS}edSignature"), sig)
        self.assertEqual(enc.attrib.get("length"), "1234567")
        self.assertEqual(enc.attrib.get("type"), "application/octet-stream")

    def test_merge_preserves_history_sorted_descending_by_build(self) -> None:
        out = self._path("appcast.xml")
        for idx, (ver, build) in enumerate([("1.0.0", "1"), ("1.2.0", "5"), ("1.1.0", "3")]):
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
                make_ed_signature(10 + idx),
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
        old_sig = make_ed_signature(1)
        new_sig = make_ed_signature(2)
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
            old_sig,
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
            new_sig,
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
        self.assertEqual(enc.attrib.get(f"{SPARKLE_NS}edSignature"), new_sig)
        self.assertEqual(enc.attrib.get("length"), "2048")
        self.assertIn("新说明", items[0].findtext("description") or "")

    def test_require_newer_than_existing_enforces_strict_increase(self) -> None:
        out = self._path("appcast.xml")
        self._generate_valid(out, version="1.2.0", build="5", seed=5)

        for ver, build in [("1.2.0", "5"), ("1.1.0", "4")]:
            with self.subTest(rejected_build=build):
                res = run_appcast(
                    "generate",
                    "--input",
                    out,
                    "--output",
                    out,
                    "--require-newer-than-existing",
                    "--version",
                    ver,
                    "--build",
                    build,
                    "--url",
                    f"https://example.com/SnapCat-{ver}.zip",
                    "--ed-signature",
                    make_ed_signature(20 + int(build)),
                    "--length",
                    "4096",
                )
                self.assertNotEqual(res.returncode, 0)
                self.assertIn("严格大于", res.stderr)

        ok = run_appcast(
            "generate",
            "--input",
            out,
            "--output",
            out,
            "--require-newer-than-existing",
            "--version",
            "1.2.1",
            "--build",
            "6",
            "--url",
            "https://example.com/SnapCat-1.2.1.zip",
            "--ed-signature",
            make_ed_signature(26),
            "--length",
            "4096",
        )
        self.assertEqual(ok.returncode, 0, msg=ok.stderr)
        self.assertEqual(run_appcast("verify", out).returncode, 0)

    def test_escape_cdata_splits_end_markers(self) -> None:
        mod = load_appcast_module()
        cases = [
            "a]]>b",
            "start]]>mid]]>end",
            "]]]]>",
        ]
        for raw in cases:
            with self.subTest(raw=raw):
                wrapped = mod._escape_cdata(raw)
                xml_doc = f"<root>{wrapped}</root>"
                parsed = ET.fromstring(xml_doc)
                self.assertEqual(parsed.text, raw)
                self.assertIn("]]]]><![CDATA[>", wrapped)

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
            make_ed_signature(42),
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
            make_ed_signature(43),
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

    def test_verify_rejects_malformed_signatures_and_missing_fields(self) -> None:
        base_out = self._path("valid.xml")
        valid_sig = self._generate_valid(base_out, version="1.0.1", build="2", seed=7)
        with open(base_out, "r", encoding="utf-8") as fh:
            valid_xml = fh.read()

        sig_32 = base64.b64encode(b"x" * 32).decode("ascii")
        sig_63 = base64.b64encode(b"x" * 63).decode("ascii")
        sig_65 = base64.b64encode(b"x" * 65).decode("ascii")

        cases = {
            "broken_xml": "<rss><channel><item>",
            "empty_signature": valid_xml.replace(
                f'sparkle:edSignature="{valid_sig}"', 'sparkle:edSignature=""'
            ),
            "missing_signature": valid_xml.replace(f'sparkle:edSignature="{valid_sig}" ', ""),
            "invalid_base64_signature": valid_xml.replace(
                f'sparkle:edSignature="{valid_sig}"', 'sparkle:edSignature="not-base64!!!"'
            ),
            "short_32_byte_signature": valid_xml.replace(
                f'sparkle:edSignature="{valid_sig}"', f'sparkle:edSignature="{sig_32}"'
            ),
            "short_63_byte_signature": valid_xml.replace(
                f'sparkle:edSignature="{valid_sig}"', f'sparkle:edSignature="{sig_63}"'
            ),
            "long_65_byte_signature": valid_xml.replace(
                f'sparkle:edSignature="{valid_sig}"', f'sparkle:edSignature="{sig_65}"'
            ),
            "zero_length": valid_xml.replace('length="1234567"', 'length="0"'),
            "non_numeric_length": valid_xml.replace('length="1234567"', 'length="abc"'),
            "missing_version": valid_xml.replace("<sparkle:version>2</sparkle:version>", ""),
            "missing_short_version": valid_xml.replace(
                "<sparkle:shortVersionString>1.0.1</sparkle:shortVersionString>", ""
            ),
            "missing_min_system_version": valid_xml.replace(
                "<sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>", ""
            ),
            "empty_min_system_version": valid_xml.replace(
                "<sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>",
                "<sparkle:minimumSystemVersion>   </sparkle:minimumSystemVersion>",
            ),
            "bad_url": valid_xml.replace(
                "https://github.com/zfsherman/SnapCat/releases/download/v1.0.1/SnapCat-1.0.1.zip",
                "ftp://example.com/SnapCat.zip",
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

    def test_verify_rejects_duplicate_and_out_of_order_builds(self) -> None:
        sig1 = make_ed_signature(11)
        sig2 = make_ed_signature(12)

        def build_xml(build_a: int, ver_a: str, build_b: int, ver_b: str) -> str:
            return f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>SnapCat</title>
    <item>
      <title>SnapCat {ver_a}</title>
      <sparkle:version>{build_a}</sparkle:version>
      <sparkle:shortVersionString>{ver_a}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
      <pubDate>Wed, 30 Dec 2026 12:00:00 +0000</pubDate>
      <enclosure url="https://example.com/a.zip" sparkle:edSignature="{sig1}" length="100" type="application/octet-stream" />
    </item>
    <item>
      <title>SnapCat {ver_b}</title>
      <sparkle:version>{build_b}</sparkle:version>
      <sparkle:shortVersionString>{ver_b}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
      <pubDate>Wed, 30 Dec 2026 11:00:00 +0000</pubDate>
      <enclosure url="https://example.com/b.zip" sparkle:edSignature="{sig2}" length="200" type="application/octet-stream" />
    </item>
  </channel>
</rss>
"""

        dup_path = self._path("dup.xml")
        with open(dup_path, "w", encoding="utf-8") as fh:
            fh.write(build_xml(5, "1.2.0", 5, "1.2.0"))
        self.assertNotEqual(run_appcast("verify", dup_path).returncode, 0)

        asc_path = self._path("asc.xml")
        with open(asc_path, "w", encoding="utf-8") as fh:
            fh.write(build_xml(2, "1.0.1", 5, "1.2.0"))
        self.assertNotEqual(run_appcast("verify", asc_path).returncode, 0)

    def test_dual_arch_same_build_orders_arm64_first_and_verifies(self) -> None:
        out = self._path("dual.xml")
        # Insert x86_64 first, then arm64: output must still place arm64 before x86_64.
        sig_x86 = make_ed_signature(31)
        sig_arm = make_ed_signature(32)
        res_x86 = run_appcast(
            "generate",
            "--output",
            out,
            "--version",
            "1.0.0",
            "--build",
            "1",
            "--guid",
            "snapcat-1.0.0-1-x86_64",
            "--url",
            "https://github.com/zfsherman/SnapCat/releases/download/v1.0.0/SnapCat-1.0.0-x86_64.zip",
            "--ed-signature",
            sig_x86,
            "--length",
            "6000000",
        )
        self.assertEqual(res_x86.returncode, 0, msg=res_x86.stderr)

        res_arm = run_appcast(
            "generate",
            "--input",
            out,
            "--output",
            out,
            "--version",
            "1.0.0",
            "--build",
            "1",
            "--hardware-requirements",
            "arm64",
            "--guid",
            "snapcat-1.0.0-1-arm64",
            "--url",
            "https://github.com/zfsherman/SnapCat/releases/download/v1.0.0/SnapCat-1.0.0-arm64.zip",
            "--ed-signature",
            sig_arm,
            "--length",
            "5500000",
        )
        self.assertEqual(res_arm.returncode, 0, msg=res_arm.stderr)

        self.assertEqual(run_appcast("verify", out).returncode, 0)
        tree = ET.parse(out)
        items = tree.findall("./channel/item")
        self.assertEqual(len(items), 2)
        self.assertEqual(items[0].findtext(f"{SPARKLE_NS}hardwareRequirements"), "arm64")
        self.assertEqual(items[0].findtext("guid"), "snapcat-1.0.0-1-arm64")
        self.assertIsNone(items[1].find(f"{SPARKLE_NS}hardwareRequirements"))
        self.assertEqual(items[1].findtext("guid"), "snapcat-1.0.0-1-x86_64")

        # Reversed ordering (x86_64 before arm64 for the same build) must fail verification.
        reversed_xml = f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>SnapCat</title>
    <item>
      <title>SnapCat 1.0.0</title>
      <sparkle:version>1</sparkle:version>
      <sparkle:shortVersionString>1.0.0</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
      <pubDate>Wed, 30 Dec 2026 12:00:00 +0000</pubDate>
      <enclosure url="https://example.com/x86_64.zip" sparkle:edSignature="{sig_x86}" length="100" type="application/octet-stream" />
    </item>
    <item>
      <title>SnapCat 1.0.0</title>
      <sparkle:version>1</sparkle:version>
      <sparkle:shortVersionString>1.0.0</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
      <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
      <pubDate>Wed, 30 Dec 2026 12:00:00 +0000</pubDate>
      <enclosure url="https://example.com/arm64.zip" sparkle:edSignature="{sig_arm}" length="100" type="application/octet-stream" />
    </item>
  </channel>
</rss>
"""
        rev_path = self._path("reversed.xml")
        with open(rev_path, "w", encoding="utf-8") as fh:
            fh.write(reversed_xml)
        rev_ver = run_appcast("verify", rev_path)
        self.assertNotEqual(rev_ver.returncode, 0)
        self.assertIn("arm64", rev_ver.stderr)


class ReleaseScriptTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmpdir = tempfile.TemporaryDirectory(prefix="snapcat-release-test-")
        self.addCleanup(self.tmpdir.cleanup)
        self.fake_bin = os.path.join(self.tmpdir.name, "bin")
        self.fake_sparkle = os.path.join(self.tmpdir.name, "sparkle")
        self.fake_repo = os.path.join(self.tmpdir.name, "repo")
        os.makedirs(self.fake_bin, exist_ok=True)
        os.makedirs(self.fake_sparkle, exist_ok=True)
        os.makedirs(os.path.join(self.fake_repo, "scripts", "lib"), exist_ok=True)
        os.makedirs(os.path.join(self.fake_repo, "scripts", "assets"), exist_ok=True)
        os.makedirs(os.path.join(self.fake_repo, "Resources"), exist_ok=True)

        # Isolate shell tests in a temporary repo copy so real project.yml / caches are never touched.
        shutil.copy2(RELEASE_SCRIPT, os.path.join(self.fake_repo, "scripts", "release.sh"))
        shutil.copy2(APPCAST_SCRIPT, os.path.join(self.fake_repo, "scripts", "lib", "appcast.py"))
        render_bg = os.path.join(SCRIPT_DIR, "lib", "render_dmg_bg.swift")
        if os.path.exists(render_bg):
            shutil.copy2(render_bg, os.path.join(self.fake_repo, "scripts", "lib", "render_dmg_bg.swift"))
        cat_topper = os.path.join(SCRIPT_DIR, "assets", "dmg-cat-topper.png")
        if os.path.exists(cat_topper):
            shutil.copy2(cat_topper, os.path.join(self.fake_repo, "scripts", "assets", "dmg-cat-topper.png"))
        shutil.copy2(os.path.join(REPO_ROOT, "project.yml"), os.path.join(self.fake_repo, "project.yml"))
        shutil.copy2(
            os.path.join(REPO_ROOT, "Resources", "Info.plist"),
            os.path.join(self.fake_repo, "Resources", "Info.plist"),
        )
        self.isolated_release_script = os.path.join(self.fake_repo, "scripts", "release.sh")

        pubkey = subprocess.check_output(
            [
                "/usr/libexec/PlistBuddy",
                "-c",
                "Print :SUPublicEDKey",
                os.path.join(self.fake_repo, "Resources", "Info.plist"),
            ],
            text=True,
        ).strip()

        write_executable(
            os.path.join(self.fake_sparkle, "generate_keys"),
            f"#!/usr/bin/env bash\necho '{pubkey}'\n",
        )
        write_executable(
            os.path.join(self.fake_sparkle, "sign_update"),
            "#!/usr/bin/env bash\nexit 0\n",
        )
        for tool in ("codesign", "ditto", "xcodebuild"):
            write_executable(
                os.path.join(self.fake_bin, tool),
                f"#!/usr/bin/env bash\necho 'SENTINEL_{tool.upper()}_CALLED' >&2\nexit 99\n",
            )
        write_executable(
            os.path.join(self.fake_bin, "xcodegen"),
            "#!/usr/bin/env bash\necho 'SENTINEL_XCODEGEN_CALLED' >&2\nexit 98\n",
        )

    def _run_release(self, args: list[str], extra_env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
        env = os.environ.copy()
        env["PATH"] = f"{self.fake_bin}:{env.get('PATH', '')}"
        env["SPARKLE_BIN_DIR"] = self.fake_sparkle
        if extra_env:
            env.update(extra_env)
        return subprocess.run(
            ["bash", self.isolated_release_script, *args],
            cwd=self.fake_repo,
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )

    def _write_fake_gh(self, script: str) -> None:
        write_executable(os.path.join(self.fake_bin, "gh"), script)

    def _write_fake_curl(self, script: str) -> None:
        write_executable(os.path.join(self.fake_bin, "curl"), script)

    def _make_valid_appcast_file(self, name: str = "live.xml", build: str = "5") -> str:
        path = os.path.join(self.tmpdir.name, name)
        res = run_appcast(
            "generate",
            "--output",
            path,
            "--version",
            "1.2.0",
            "--build",
            build,
            "--url",
            "https://github.com/zfsherman/SnapCat/releases/download/v1.2.0/SnapCat-1.2.0.zip",
            "--ed-signature",
            make_ed_signature(88),
            "--length",
            "123456",
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr)
        return path

    def test_option_parser_rejects_swallowed_flags(self) -> None:
        cases = [
            ["--version", "1.0.1", "--notes", "--dry-run"],
            ["--version", "--skip-notarize"],
            ["--version", "1.0.1", "--build", "--dry-run"],
            ["--version", "1.0.1", "--notes-file", "--dry-run"],
        ]
        for args in cases:
            with self.subTest(args=args):
                res = self._run_release(args)
                self.assertNotEqual(res.returncode, 0)
                self.assertIn("缺少参数值", res.stderr)

    def test_formal_release_blocks_when_gh_release_list_fails(self) -> None:
        self._write_fake_gh(
            """#!/usr/bin/env bash
case "$1 $2" in
  "auth status") exit 0 ;;
  "release view") exit 1 ;;
  "release list") exit 1 ;;
esac
exit 1
"""
        )
        res = self._run_release(["--version", "1.3.0", "--build", "6", "--skip-notarize"])
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("Release 列表", res.stderr)
        self.assertNotIn("SENTINEL_XCODEGEN_CALLED", res.stderr)

    def test_formal_release_blocks_on_live_appcast_fetch_errors(self) -> None:
        self._write_fake_gh(
            """#!/usr/bin/env bash
case "$1 $2" in
  "auth status") exit 0 ;;
  "release view") exit 1 ;;
  "release list") echo '[{"tagName":"v1.2.0"}]'; exit 0 ;;
esac
exit 1
"""
        )
        scenarios = [
            ("curl_timeout", "#!/usr/bin/env bash\nexit 28\n", "curl 退出码 28"),
            (
                "http_500",
                "#!/usr/bin/env bash\nout=''\nwhile [[ $# -gt 0 ]]; do [[ $1 == '-o' ]] && out=$2 && shift 2 || shift; done\n: > \"$out\"\nprintf '500'\n",
                "HTTP 500",
            ),
            (
                "http_404_when_release_exists",
                "#!/usr/bin/env bash\nout=''\nwhile [[ $# -gt 0 ]]; do [[ $1 == '-o' ]] && out=$2 && shift 2 || shift; done\n: > \"$out\"\nprintf '404'\n",
                "HTTP 404",
            ),
            (
                "corrupt_xml_http_200",
                "#!/usr/bin/env bash\nout=''\nwhile [[ $# -gt 0 ]]; do [[ $1 == '-o' ]] && out=$2 && shift 2 || shift; done\nprintf '<broken>' > \"$out\"\nprintf '200'\n",
                "未通过严格校验",
            ),
        ]
        for name, curl_script, expected_msg in scenarios:
            with self.subTest(scenario=name):
                self._write_fake_curl(curl_script)
                res = self._run_release(["--version", "1.3.0", "--build", "6", "--skip-notarize"])
                self.assertNotEqual(res.returncode, 0)
                self.assertIn(expected_msg, res.stderr)
                self.assertNotIn("SENTINEL_XCODEGEN_CALLED", res.stderr)

    def test_formal_release_blocks_non_increasing_build_against_live_appcast(self) -> None:
        live_path = self._make_valid_appcast_file(build="5")
        self._write_fake_gh(
            """#!/usr/bin/env bash
case "$1 $2" in
  "auth status") exit 0 ;;
  "release view") exit 1 ;;
  "release list") echo '[{"tagName":"v1.2.0"}]'; exit 0 ;;
esac
exit 1
"""
        )
        self._write_fake_curl(
            f"""#!/usr/bin/env bash
out=''
while [[ $# -gt 0 ]]; do
  if [[ "$1" == "-o" ]]; then
    out="$2"
    shift 2
  else
    shift
  fi
done
cp "{live_path}" "$out"
printf '200'
"""
        )
        res = self._run_release(["--version", "1.3.0", "--build", "5", "--skip-notarize"])
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("严格大于", res.stderr)
        self.assertNotIn("SENTINEL_XCODEGEN_CALLED", res.stderr)

    def test_formal_release_allows_first_release_when_no_published_releases(self) -> None:
        self._write_fake_gh(
            """#!/usr/bin/env bash
case "$1 $2" in
  "auth status") exit 0 ;;
  "release view") exit 1 ;;
  "release list")
    for arg in "$@"; do
      if [[ "$arg" == "--exclude-pre-releases" ]]; then
        echo "UNEXPECTED_EXCLUDE_PRERELEASES" >&2
        exit 77
      fi
    done
    echo '[]'
    exit 0
    ;;
esac
exit 1
"""
        )
        # Reaches build step (sentinel 98) in isolated repo copy without touching real project.yml.
        res = self._run_release(["--version", "1.0.0", "--build", "1", "--skip-notarize"])
        self.assertEqual(res.returncode, 98, msg=res.stderr)
        self.assertIn("尚无已发布 Release", res.stdout)
        self.assertIn("SENTINEL_XCODEGEN_CALLED", res.stderr)

    def test_formal_release_blocks_when_only_prerelease_exists_without_appcast(self) -> None:
        self._write_fake_gh(
            """#!/usr/bin/env bash
case "$1 $2" in
  "auth status") exit 0 ;;
  "release view") exit 1 ;;
  "release list")
    for arg in "$@"; do
      if [[ "$arg" == "--exclude-pre-releases" ]]; then
        echo '[]'
        exit 0
      fi
    done
    echo '[{"tagName":"v1.0.0-rc.1"}]'
    exit 0
    ;;
esac
exit 1
"""
        )
        self._write_fake_curl(
            "#!/usr/bin/env bash\nout=''\nwhile [[ $# -gt 0 ]]; do [[ $1 == '-o' ]] && out=$2 && shift 2 || shift; done\n: > \"$out\"\nprintf '404'\n"
        )
        res = self._run_release(["--version", "1.0.0", "--build", "2", "--skip-notarize"])
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("HTTP 404", res.stderr)
        self.assertNotIn("SENTINEL_XCODEGEN_CALLED", res.stderr)

    def test_ci_flags_ed_key_file_no_bump_and_auto_build(self) -> None:
        # Derive a deterministic Ed25519 keypair via CryptoKit in temp dir (no keychain access).
        seed = bytes([0x33] * 32)
        seed_b64 = base64.b64encode(seed).decode("ascii")
        ed_key_file = os.path.join(self.tmpdir.name, "test-ed25519.key")
        with open(ed_key_file, "w", encoding="utf-8") as fh:
            fh.write(seed_b64)

        derived_pub = subprocess.check_output(
            [
                "swift",
                "-",
                ed_key_file,
            ],
            input=(
                "import CryptoKit\n"
                "import Foundation\n"
                "let t = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)\n"
                "let k = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(base64Encoded: t)!)\n"
                "print(k.publicKey.rawRepresentation.base64EncodedString())\n"
            ),
            text=True,
        ).strip()

        # Mismatched key against real Info.plist SUPublicEDKey must fail before build.
        self._write_fake_gh(
            """#!/usr/bin/env bash
case "$1 $2" in
  "auth status") exit 0 ;;
  "release view") exit 1 ;;
  "release list") echo '[]'; exit 0 ;;
esac
exit 1
"""
        )
        bad_res = self._run_release(
            ["--version", "1.2.0", "--ed-key-file", ed_key_file, "--skip-notarize", "--no-bump-project-yml"]
        )
        self.assertNotEqual(bad_res.returncode, 0)
        self.assertIn("Sparkle 公钥不匹配", bad_res.stderr)

        # Update isolated repo Info.plist SUPublicEDKey to match our test key.
        isolated_plist = os.path.join(self.fake_repo, "Resources", "Info.plist")
        subprocess.check_call(
            ["/usr/libexec/PlistBuddy", "-c", f"Set :SUPublicEDKey {derived_pub}", isolated_plist]
        )

        # Online appcast has build 5; omitting --build must auto-bump to 6 and --no-bump-project-yml must not touch project.yml.
        live_path = self._make_valid_appcast_file(build="5")
        self._write_fake_gh(
            """#!/usr/bin/env bash
case "$1 $2" in
  "auth status") exit 0 ;;
  "release view") exit 1 ;;
  "release list") echo '[{"tagName":"v1.2.0"}]'; exit 0 ;;
esac
exit 1
"""
        )
        self._write_fake_curl(
            f"""#!/usr/bin/env bash
out=''
while [[ $# -gt 0 ]]; do
  if [[ "$1" == "-o" ]]; then
    out="$2"
    shift 2
  else
    shift
  fi
done
cp "{live_path}" "$out"
printf '200'
"""
        )
        project_yml_path = os.path.join(self.fake_repo, "project.yml")
        with open(project_yml_path, "rb") as fh:
            before_project_yml = fh.read()

        ok_res = self._run_release(
            [
                "--version",
                "1.3.0",
                "--ed-key-file",
                ed_key_file,
                "--allow-existing-tag",
                "--no-bump-project-yml",
                "--skip-notarize",
            ]
        )
        self.assertEqual(ok_res.returncode, 98, msg=ok_res.stderr)
        self.assertIn("EdDSA 公钥校验通过（--ed-key-file）", ok_res.stdout)
        self.assertIn("自动递增为线上最高 build + 1 -> 6", ok_res.stdout)
        self.assertIn("SENTINEL_XCODEGEN_CALLED", ok_res.stderr)
        with open(project_yml_path, "rb") as fh:
            self.assertEqual(fh.read(), before_project_yml)

    def test_dual_arch_dmg_and_zip_release_pipeline_end_to_end(self) -> None:
        gh_log = os.path.join(self.tmpdir.name, "gh-release-args.log")
        create_dmg_log = os.path.join(self.tmpdir.name, "create-dmg-args.log")
        sig_arm = make_ed_signature(61)
        sig_x86 = make_ed_signature(62)

        write_executable(
            os.path.join(self.fake_bin, "create-dmg"),
            f"""#!/usr/bin/env bash
printf '%s\\n' "$@" >> "{create_dmg_log}"
args=("$@")
n=${{#args[@]}}
out="${{args[$((n - 2))]}}"
printf 'fake-styled-dmg-payload-%s' "$(basename "$out")" > "$out"
exit 0
""",
        )
        write_executable(
            os.path.join(self.fake_bin, "xcodegen"),
            "#!/usr/bin/env bash\nexit 0\n",
        )
        write_executable(
            os.path.join(self.fake_bin, "xcodebuild"),
            """#!/usr/bin/env bash
set -euo pipefail
derived=''
arch=''
ver=''
build=''
for arg in "$@"; do
  case "$arg" in
    ARCHS=*) arch="${arg#ARCHS=}" ;;
    MARKETING_VERSION=*) ver="${arg#MARKETING_VERSION=}" ;;
    CURRENT_PROJECT_VERSION=*) build="${arg#CURRENT_PROJECT_VERSION=}" ;;
  esac
done
while [[ $# -gt 0 ]]; do
  if [[ "$1" == "-derivedDataPath" ]]; then
    derived="$2"
    shift 2
  else
    shift
  fi
done
app="${derived}/Build/Products/Release/SnapCat.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks/Sparkle.framework"
printf '%s' "$arch" > "$app/Contents/MacOS/SnapCat"
cp "Resources/Info.plist" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $ver" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $build" "$app/Contents/Info.plist"
""",
        )
        write_executable(
            os.path.join(self.fake_bin, "lipo"),
            """#!/usr/bin/env bash
cat "$2"
printf '\\n'
""",
        )
        write_executable(
            os.path.join(self.fake_bin, "codesign"),
            """#!/usr/bin/env bash
for arg in "$@"; do
  if [[ "$arg" == "-dvv" ]]; then
    echo "Authority=Developer ID Application: Test (56G4374H4G)" >&2
    exit 0
  fi
done
exit 0
""",
        )
        write_executable(
            os.path.join(self.fake_bin, "ditto"),
            """#!/usr/bin/env bash
if [[ "$1" == "-c" ]]; then
  out="${@: -1}"
  printf 'fake-zip-payload-%s' "$(basename "$out")" > "$out"
  exit 0
fi
mkdir -p "$2"
""",
        )
        write_executable(
            os.path.join(self.fake_bin, "hdiutil"),
            """#!/usr/bin/env bash
if [[ "$1" == "create" ]]; then
  out="${@: -1}"
  printf 'fake-dmg-payload-%s' "$(basename "$out")" > "$out"
  exit 0
fi
if [[ "$1" == "verify" ]]; then
  [[ -f "$2" ]] && exit 0 || exit 1
fi
exit 0
""",
        )
        write_executable(
            os.path.join(self.fake_sparkle, "sign_update"),
            f"""#!/usr/bin/env bash
for arg in "$@"; do
  if [[ "$arg" == "--verify" ]]; then
    exit 0
  fi
done
zip_path="${{@: -1}}"
size="$(stat -f%z "$zip_path")"
if [[ "$zip_path" == *"-arm64.zip" ]]; then
  printf 'sparkle:edSignature="{sig_arm}" length="%s"\\n' "$size"
else
  printf 'sparkle:edSignature="{sig_x86}" length="%s"\\n' "$size"
fi
""",
        )
        self._write_fake_gh(
            f"""#!/usr/bin/env bash
case "$1 $2" in
  "auth status") exit 0 ;;
  "release view") exit 1 ;;
  "release list") echo '[]'; exit 0 ;;
  "release create")
    printf '%s\\n' "$@" > "{gh_log}"
    exit 0
    ;;
esac
exit 1
"""
        )

        res = self._run_release(
            [
                "--version",
                "1.0.0",
                "--build",
                "1",
                "--notes",
                "首个正式版",
                "--skip-notarize",
                "--no-bump-project-yml",
            ]
        )
        self.assertEqual(res.returncode, 0, msg=f"stdout:\n{res.stdout}\nstderr:\n{res.stderr}")

        out_dir = os.path.join(self.fake_repo, ".build", "release", "1.0.0")
        for fname in (
            "SnapCat-1.0.0-arm64.dmg",
            "SnapCat-1.0.0-x86_64.dmg",
            "SnapCat-1.0.0-arm64.zip",
            "SnapCat-1.0.0-x86_64.zip",
            "appcast.xml",
        ):
            self.assertTrue(os.path.exists(os.path.join(out_dir, fname)), msg=f"缺少产物 {fname}")

        appcast_tree = ET.parse(os.path.join(out_dir, "appcast.xml"))
        items = appcast_tree.findall("./channel/item")
        self.assertEqual(len(items), 2)
        self.assertEqual(items[0].findtext(f"{SPARKLE_NS}hardwareRequirements"), "arm64")
        self.assertTrue((items[0].find("enclosure").attrib["url"]).endswith("SnapCat-1.0.0-arm64.zip"))
        self.assertIsNone(items[1].find(f"{SPARKLE_NS}hardwareRequirements"))
        self.assertTrue((items[1].find("enclosure").attrib["url"]).endswith("SnapCat-1.0.0-x86_64.zip"))

        with open(gh_log, "r", encoding="utf-8") as fh:
            gh_args = [line.strip() for line in fh if line.strip()]
        uploaded_basenames = [os.path.basename(arg) for arg in gh_args if arg.startswith(out_dir)]
        self.assertEqual(
            uploaded_basenames,
            [
                "SnapCat-1.0.0-arm64.dmg",
                "SnapCat-1.0.0-x86_64.dmg",
                "SnapCat-1.0.0-arm64.zip",
                "SnapCat-1.0.0-x86_64.zip",
                "appcast.xml",
            ],
        )

        with open(create_dmg_log, "r", encoding="utf-8") as fh:
            dmg_args_text = fh.read()
        self.assertIn("--background", dmg_args_text)
        self.assertIn("--window-size", dmg_args_text)
        self.assertIn("--app-drop-link", dmg_args_text)
        self.assertIn("SnapCat-1.0.0-arm64.dmg", dmg_args_text)
        self.assertIn("SnapCat-1.0.0-x86_64.dmg", dmg_args_text)


if __name__ == "__main__":
    unittest.main()
