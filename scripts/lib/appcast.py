#!/usr/bin/env python3
"""Parse, merge, generate, and verify Sparkle 2 appcast.xml files.

Uses only the Python 3 standard library.
"""

from __future__ import annotations

import argparse
import base64
import binascii
import dataclasses
import datetime
import email.utils
import html
import os
import re
import sys
import tempfile
import urllib.parse
import xml.etree.ElementTree as ET
from xml.sax.saxutils import escape as xml_escape
from xml.sax.saxutils import quoteattr

SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
DC_NS = "http://purl.org/dc/elements/1.1/"

DEFAULT_MIN_SYSTEM_VERSION = "15.0"
DEFAULT_FEED_TITLE = "SnapCat"
DEFAULT_FEED_LINK = "https://github.com/zfsherman/SnapCat"
DEFAULT_FEED_DESCRIPTION = "SnapCat macOS 更新源"
DEFAULT_ENCLOSURE_TYPE = "application/octet-stream"

SEMVER_RE = re.compile(
    r"^[0-9]+\.[0-9]+(?:\.[0-9]+)?(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$"
)
POSITIVE_INT_RE = re.compile(r"^[1-9][0-9]*$")
BULLET_RE = re.compile(r"^(?:[-*•]\s+)(.+)$")


class AppcastError(ValueError):
    """Raised when appcast input or validation fails."""


@dataclasses.dataclass
class AppcastItem:
    title: str
    build: int
    short_version: str
    pub_date: str
    enclosure_url: str
    ed_signature: str
    length: int
    enclosure_type: str = DEFAULT_ENCLOSURE_TYPE
    minimum_system_version: str = DEFAULT_MIN_SYSTEM_VERSION
    hardware_requirements: str = ""
    description_html: str = ""
    link: str = ""
    guid: str = ""


def _normalize_hardware_requirements(raw: str) -> str:
    tokens = [part.strip().lower() for part in re.split(r"[\s,]+", raw.strip()) if part.strip()]
    seen: list[str] = []
    for tok in tokens:
        if not re.fullmatch(r"[a-z0-9_+-]+", tok):
            raise AppcastError(f"sparkle:hardwareRequirements 包含非法项: {tok!r}")
        if tok not in seen:
            seen.append(tok)
    return ",".join(seen)


def _item_sort_key(item: AppcastItem) -> tuple[int, int, str]:
    reqs = [r for r in item.hardware_requirements.split(",") if r]
    # Sparkle picks the first matching item when versions are equal, so arm64 must precede generic/x86_64.
    arch_priority = 0 if "arm64" in reqs else 1
    return (-item.build, arch_priority, item.hardware_requirements)


def _sparkle_tag(local: str) -> str:
    return f"{{{SPARKLE_NS}}}{local}"


def _format_rfc2822_now() -> str:
    return email.utils.format_datetime(datetime.datetime.now(datetime.timezone.utc))


def _escape_cdata(content: str) -> str:
    """Safely wrap content in a CDATA section."""
    safe = content.replace("]]>", "]]]]><![CDATA[>")
    return f"<![CDATA[{safe}]]>"


def _validate_url(url: str) -> str:
    value = url.strip()
    if not value:
        raise AppcastError("enclosure url 不能为空")
    parsed = urllib.parse.urlparse(value)
    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        raise AppcastError(f"enclosure url 非法（需要 http/https 且包含主机名）: {value}")
    return value


def _validate_positive_int(raw: str | int, field_name: str) -> int:
    text = str(raw).strip()
    if not POSITIVE_INT_RE.fullmatch(text):
        raise AppcastError(f"{field_name} 必须是正整数，实际为: {raw!r}")
    return int(text)


def _validate_signature(raw: str) -> str:
    sig = raw.strip()
    if not sig:
        raise AppcastError("sparkle:edSignature 不能为空")
    if any(ch.isspace() for ch in sig):
        raise AppcastError("sparkle:edSignature 不得包含空白字符")
    try:
        decoded = base64.b64decode(sig, validate=True)
    except (binascii.Error, ValueError) as exc:
        raise AppcastError(f"sparkle:edSignature 不是合法 Base64: {exc}") from exc
    if len(decoded) != 64:
        raise AppcastError(
            f"sparkle:edSignature 解码后长度必须为 64 字节（Ed25519），实际为 {len(decoded)} 字节"
        )
    return sig


def _validate_short_version(raw: str) -> str:
    version = raw.strip()
    if not SEMVER_RE.fullmatch(version):
        raise AppcastError(f"sparkle:shortVersionString 版本格式非法: {raw!r}")
    return version


def _validate_pub_date(raw: str) -> str:
    text = raw.strip()
    if not text:
        raise AppcastError("pubDate 不能为空")
    try:
        parsed = email.utils.parsedate_to_datetime(text)
    except (TypeError, ValueError) as exc:
        raise AppcastError(f"pubDate 不是合法 RFC 2822 时间: {raw!r}") from exc
    if parsed is None:
        raise AppcastError(f"pubDate 不是合法 RFC 2822 时间: {raw!r}")
    return text


def render_release_notes_html(notes: str) -> str:
    """Convert plain-text release notes (with optional bullets/newlines) to safe HTML."""
    normalized = notes.replace("\r\n", "\n").replace("\r", "\n").strip()
    if not normalized:
        return ""

    blocks: list[str] = []
    paragraph_lines: list[str] = []
    bullet_items: list[str] = []

    def flush_paragraph() -> None:
        if paragraph_lines:
            joined = "<br/>\n".join(html.escape(line, quote=True) for line in paragraph_lines)
            blocks.append(f"<p>{joined}</p>")
            paragraph_lines.clear()

    def flush_bullets() -> None:
        if bullet_items:
            items_html = "".join(
                f"<li>{html.escape(item, quote=True)}</li>" for item in bullet_items
            )
            blocks.append(f"<ul>{items_html}</ul>")
            bullet_items.clear()

    for raw_line in normalized.split("\n"):
        line = raw_line.strip()
        if not line:
            flush_paragraph()
            flush_bullets()
            continue

        bullet_match = BULLET_RE.match(line)
        if bullet_match:
            flush_paragraph()
            bullet_items.append(bullet_match.group(1).strip())
        else:
            flush_bullets()
            paragraph_lines.append(line)

    flush_paragraph()
    flush_bullets()
    return "\n".join(blocks)


def _child_text(elem: ET.Element, tag: str) -> str:
    child = elem.find(tag)
    if child is None or child.text is None:
        return ""
    return child.text.strip()


def _item_attr_or_child(item_elem: ET.Element, enclosure_elem: ET.Element | None, name: str) -> str:
    sp_tag = _sparkle_tag(name)
    child_val = _child_text(item_elem, sp_tag)
    if child_val:
        return child_val
    if enclosure_elem is not None:
        attr_val = enclosure_elem.attrib.get(sp_tag, "").strip()
        if attr_val:
            return attr_val
    return ""


def parse_appcast_xml(xml_text: str) -> tuple[dict[str, str], list[AppcastItem]]:
    """Parse an existing Sparkle 2 appcast XML string into channel metadata and items."""
    try:
        root = ET.fromstring(xml_text)
    except ET.ParseError as exc:
        raise AppcastError(f"XML 解析失败: {exc}") from exc

    if root.tag != "rss":
        raise AppcastError(f"根节点必须是 <rss>，实际为 <{root.tag}>")

    rss_version = root.attrib.get("version", "").strip()
    if rss_version != "2.0":
        raise AppcastError(f"<rss> version 必须是 2.0，实际为 {rss_version!r}")

    channel = root.find("channel")
    if channel is None:
        raise AppcastError("缺少 <channel> 节点")

    meta = {
        "title": _child_text(channel, "title") or DEFAULT_FEED_TITLE,
        "link": _child_text(channel, "link") or DEFAULT_FEED_LINK,
        "description": _child_text(channel, "description") or DEFAULT_FEED_DESCRIPTION,
        "language": _child_text(channel, "language") or "zh-Hans",
    }

    items: list[AppcastItem] = []
    for index, item_elem in enumerate(channel.findall("item"), start=1):
        enclosure = item_elem.find("enclosure")
        if enclosure is None:
            raise AppcastError(f"第 {index} 个 <item> 缺少 <enclosure>")

        raw_build = _item_attr_or_child(item_elem, enclosure, "version")
        if not raw_build:
            raise AppcastError(f"第 {index} 个 <item> 缺少 sparkle:version")
        build = _validate_positive_int(raw_build, f"item[{index}].sparkle:version")

        raw_short = _item_attr_or_child(item_elem, enclosure, "shortVersionString")
        if not raw_short:
            raise AppcastError(f"第 {index} 个 <item> 缺少 sparkle:shortVersionString")
        short_version = _validate_short_version(raw_short)

        min_sys = _item_attr_or_child(item_elem, enclosure, "minimumSystemVersion")
        if not min_sys:
            raise AppcastError(f"第 {index} 个 <item> 缺少 sparkle:minimumSystemVersion")
        hw_req_raw = _item_attr_or_child(item_elem, enclosure, "hardwareRequirements")
        hardware_requirements = _normalize_hardware_requirements(hw_req_raw) if hw_req_raw else ""
        title = _child_text(item_elem, "title") or f"SnapCat {short_version}"
        pub_date = _validate_pub_date(_child_text(item_elem, "pubDate"))
        url = _validate_url(enclosure.attrib.get("url", ""))
        ed_sig = _validate_signature(enclosure.attrib.get(_sparkle_tag("edSignature"), ""))
        length = _validate_positive_int(
            enclosure.attrib.get("length", ""), f"item[{index}].enclosure.length"
        )
        enc_type = enclosure.attrib.get("type", "").strip()
        if not enc_type:
            raise AppcastError(f"第 {index} 个 <item> 的 <enclosure> 缺少 type 属性")

        desc_elem = item_elem.find("description")
        description_html = desc_elem.text.strip() if (desc_elem is not None and desc_elem.text) else ""
        link = _child_text(item_elem, "link")
        guid = _child_text(item_elem, "guid")

        items.append(
            AppcastItem(
                title=title,
                build=build,
                short_version=short_version,
                pub_date=pub_date,
                enclosure_url=url,
                ed_signature=ed_sig,
                length=length,
                enclosure_type=enc_type,
                minimum_system_version=min_sys,
                hardware_requirements=hardware_requirements,
                description_html=description_html,
                link=link,
                guid=guid,
            )
        )

    return meta, items


def merge_item(existing_items: list[AppcastItem], new_item: AppcastItem) -> list[AppcastItem]:
    """Upsert new_item by (build, hardware_requirements) and sort descending by build (arm64 first)."""
    by_key: dict[tuple[int, str], AppcastItem] = {
        (item.build, item.hardware_requirements): item for item in existing_items
    }
    by_key[(new_item.build, new_item.hardware_requirements)] = new_item
    return sorted(by_key.values(), key=_item_sort_key)


def render_appcast_xml(meta: dict[str, str], items: list[AppcastItem]) -> str:
    """Render a Sparkle 2 compliant appcast.xml document."""
    sorted_items = sorted(items, key=_item_sort_key)
    lines: list[str] = [
        '<?xml version="1.0" encoding="utf-8"?>',
        (
            '<rss version="2.0" '
            f'xmlns:sparkle="{SPARKLE_NS}" '
            f'xmlns:dc="{DC_NS}">'
        ),
        "  <channel>",
        f"    <title>{xml_escape(meta.get('title', DEFAULT_FEED_TITLE))}</title>",
        f"    <link>{xml_escape(meta.get('link', DEFAULT_FEED_LINK))}</link>",
        f"    <description>{xml_escape(meta.get('description', DEFAULT_FEED_DESCRIPTION))}</description>",
        f"    <language>{xml_escape(meta.get('language', 'zh-Hans'))}</language>",
    ]

    for item in sorted_items:
        lines.append("    <item>")
        lines.append(f"      <title>{xml_escape(item.title)}</title>")
        if item.link:
            lines.append(f"      <link>{xml_escape(item.link)}</link>")
        if item.guid:
            lines.append(f'      <guid isPermaLink="false">{xml_escape(item.guid)}</guid>')
        lines.append(f"      <sparkle:version>{item.build}</sparkle:version>")
        lines.append(
            f"      <sparkle:shortVersionString>{xml_escape(item.short_version)}</sparkle:shortVersionString>"
        )
        lines.append(
            "      <sparkle:minimumSystemVersion>"
            f"{xml_escape(item.minimum_system_version)}"
            "</sparkle:minimumSystemVersion>"
        )
        if item.hardware_requirements:
            lines.append(
                "      <sparkle:hardwareRequirements>"
                f"{xml_escape(item.hardware_requirements)}"
                "</sparkle:hardwareRequirements>"
            )
        lines.append(f"      <pubDate>{xml_escape(item.pub_date)}</pubDate>")
        if item.description_html:
            lines.append(f"      <description>{_escape_cdata(item.description_html)}</description>")
        lines.append(
            "      <enclosure "
            f"url={quoteattr(item.enclosure_url)} "
            f"sparkle:edSignature={quoteattr(item.ed_signature)} "
            f'length="{item.length}" '
            f"type={quoteattr(item.enclosure_type)} />"
        )
        lines.append("    </item>")

    lines.append("  </channel>")
    lines.append("</rss>")
    return "\n".join(lines) + "\n"


def verify_appcast_xml(xml_text: str) -> list[AppcastItem]:
    """Strictly verify an appcast.xml document and return parsed items."""
    _, items = parse_appcast_xml(xml_text)

    if not items:
        raise AppcastError("appcast.xml 必须至少包含一个 <item>")

    seen_keys: set[tuple[int, str]] = set()
    prev_build: int | None = None
    prev_non_arm64_for_build: dict[int, bool] = {}
    for item in items:
        key = (item.build, item.hardware_requirements)
        if key in seen_keys:
            suffix = f" ({item.hardware_requirements})" if item.hardware_requirements else ""
            raise AppcastError(f"检测到重复的 sparkle:version: {item.build}{suffix}")
        seen_keys.add(key)

        if prev_build is not None and item.build > prev_build:
            raise AppcastError(
                f"<item> 未按 sparkle:version 降序排列: {prev_build} -> {item.build}"
            )
        prev_build = item.build

        is_arm64 = "arm64" in [r for r in item.hardware_requirements.split(",") if r]
        if is_arm64 and prev_non_arm64_for_build.get(item.build, False):
            raise AppcastError(
                f"同一 build ({item.build}) 中带 arm64 硬件要求的 <item> 必须排在通用/Intel 条目之前"
            )
        if not is_arm64:
            prev_non_arm64_for_build[item.build] = True

        if not item.title.strip():
            raise AppcastError(f"build {item.build} 缺少标题")
        if not item.minimum_system_version.strip():
            raise AppcastError(f"build {item.build} 缺少 sparkle:minimumSystemVersion")

    return items


def _atomic_write_text(path: str, content: str) -> None:
    parent = os.path.dirname(os.path.abspath(path))
    os.makedirs(parent, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(prefix=".appcast.", suffix=".tmp", dir=parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(content)
        os.chmod(tmp_path, 0o644)
        os.replace(tmp_path, path)
    except Exception:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
        raise


def _cmd_generate(args: argparse.Namespace) -> int:
    if args.notes is not None and args.notes_file is not None:
        raise AppcastError("--notes 与 --notes-file 不能同时指定")

    if args.notes_file is not None:
        with open(args.notes_file, "r", encoding="utf-8") as fh:
            raw_notes = fh.read()
    elif args.notes is not None:
        raw_notes = args.notes
    else:
        raw_notes = f"SnapCat {args.version} 常规优化与稳定性提升"

    short_version = _validate_short_version(args.version)
    build = _validate_positive_int(args.build, "build")
    url = _validate_url(args.url)
    ed_sig = _validate_signature(args.ed_signature)
    length = _validate_positive_int(args.length, "length")
    pub_date = _validate_pub_date(args.pub_date) if args.pub_date else _format_rfc2822_now()
    min_sys = args.min_system_version.strip()
    if not min_sys:
        raise AppcastError("--min-system-version 不能为空")
    hw_req = _normalize_hardware_requirements(args.hardware_requirements) if args.hardware_requirements else ""

    meta: dict[str, str] = {
        "title": args.feed_title,
        "link": args.feed_link,
        "description": args.feed_description,
        "language": "zh-Hans",
    }
    existing_items: list[AppcastItem] = []

    if args.input and os.path.exists(args.input):
        with open(args.input, "r", encoding="utf-8") as fh:
            existing_xml = fh.read()
        if existing_xml.strip():
            existing_meta, existing_items = parse_appcast_xml(existing_xml)
            if not args.feed_title:
                meta["title"] = existing_meta["title"]
            if not args.feed_link:
                meta["link"] = existing_meta["link"]
            if not args.feed_description:
                meta["description"] = existing_meta["description"]
            meta["language"] = existing_meta["language"]

    if existing_items and args.require_newer_than_existing:
        max_existing_build = max(item.build for item in existing_items)
        if build <= max_existing_build:
            raise AppcastError(
                f"新 build ({build}) 必须严格大于既有 appcast 最高 sparkle:version ({max_existing_build})"
            )

    default_guid = f"snapcat-{short_version}-{build}"
    if hw_req:
        default_guid = f"{default_guid}-{hw_req.replace(',', '-')}"

    new_item = AppcastItem(
        title=args.title or f"SnapCat {short_version}",
        build=build,
        short_version=short_version,
        pub_date=pub_date,
        enclosure_url=url,
        ed_signature=ed_sig,
        length=length,
        enclosure_type=args.enclosure_type,
        minimum_system_version=min_sys,
        hardware_requirements=hw_req,
        description_html=render_release_notes_html(raw_notes),
        link=args.link or "",
        guid=(args.guid.strip() if args.guid else default_guid),
    )

    merged = merge_item(existing_items, new_item)
    xml_out = render_appcast_xml(meta, merged)
    verify_appcast_xml(xml_out)
    _atomic_write_text(args.output, xml_out)
    print(f"appcast generated: {args.output} (items={len(merged)}, latest={short_version} ({build}))")
    return 0


def _cmd_verify(args: argparse.Namespace) -> int:
    path = args.path
    if not os.path.exists(path):
        raise AppcastError(f"文件不存在: {path}")
    with open(path, "r", encoding="utf-8") as fh:
        xml_text = fh.read()
    items = verify_appcast_xml(xml_text)
    latest = items[0]
    print(
        f"appcast verified: {path} (items={len(items)}, "
        f"latest={latest.short_version} ({latest.build}), length={latest.length})"
    )
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="appcast.py",
        description="Sparkle 2 appcast.xml 生成与校验工具（纯 Python 3 标准库）",
    )
    subparsers = parser.add_subparsers(dest="command", required=True)

    gen = subparsers.add_parser("generate", help="将新版本 item 合并入已有 appcast.xml 或新建")
    gen.add_argument("--input", default="", help="已有 appcast.xml 路径（不存在时新建）")
    gen.add_argument("--output", required=True, help="输出 appcast.xml 路径")
    gen.add_argument("--version", required=True, help="CFBundleShortVersionString（如 1.0.1）")
    gen.add_argument("--build", required=True, help="CFBundleVersion / sparkle:version（正整数）")
    gen.add_argument("--url", required=True, help="更新包下载 URL")
    gen.add_argument("--ed-signature", required=True, help="Sparkle EdDSA 签名（sparkle:edSignature）")
    gen.add_argument("--length", required=True, help="更新包字节大小（正整数）")
    gen.add_argument("--min-system-version", default=DEFAULT_MIN_SYSTEM_VERSION, help="最低 macOS 版本，默认 15.0")
    gen.add_argument(
        "--hardware-requirements",
        default="",
        help="Sparkle 硬件要求（例如 arm64，留空表示 Intel/通用）",
    )
    gen.add_argument("--guid", default="", help="自定义 item guid（可选）")
    gen.add_argument("--title", default="", help="版本条目标题，默认 SnapCat <version>")
    gen.add_argument("--notes", default=None, help="更新说明文本")
    gen.add_argument("--notes-file", default=None, help="更新说明文件路径")
    gen.add_argument("--pub-date", default="", help="RFC 2822 发布时间，默认当前 UTC")
    gen.add_argument("--link", default="", help="Release 页面链接（可选）")
    gen.add_argument("--enclosure-type", default=DEFAULT_ENCLOSURE_TYPE, help="enclosure MIME type")
    gen.add_argument("--feed-title", default=DEFAULT_FEED_TITLE, help="channel 标题")
    gen.add_argument("--feed-link", default=DEFAULT_FEED_LINK, help="channel 链接")
    gen.add_argument("--feed-description", default=DEFAULT_FEED_DESCRIPTION, help="channel 描述")
    gen.add_argument(
        "--require-newer-than-existing",
        action="store_true",
        help="要求新 build 严格大于既有 appcast 中最高的 sparkle:version（正式发布开启）",
    )
    gen.set_defaults(func=_cmd_generate)

    ver = subparsers.add_parser("verify", help="强校验 appcast.xml 合法性与必填属性")
    ver.add_argument("path", help="待校验的 appcast.xml 路径")
    ver.set_defaults(func=_cmd_verify)

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        return args.func(args)
    except AppcastError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    except OSError as exc:
        print(f"ERROR: 文件读写失败: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
