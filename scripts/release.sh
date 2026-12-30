#!/usr/bin/env bash
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

SPARKLE_VERSION="2.11.2"
SPARKLE_ARCHIVE_URL="https://github.com/sparkle-project/Sparkle/releases/download/${SPARKLE_VERSION}/Sparkle-${SPARKLE_VERSION}.tar.xz"
SPARKLE_CACHE_DIR="$REPO_ROOT/.build/sparkle-tools/${SPARKLE_VERSION}"

VERSION=""
BUILD=""
NOTES=""
NOTES_FILE=""
NOTARY_PROFILE="${SNAPCAT_NOTARY_PROFILE:-}"
NOTARY_KEYCHAIN="${SNAPCAT_NOTARY_KEYCHAIN:-}"
SKIP_NOTARIZE=0
DRY_RUN=0
ALLOW_EXISTING_TAG=0
NO_BUMP_PROJECT_YML=0
SPARKLE_ACCOUNT="snapcat"
ED_KEY_FILE=""
OUTPUT_DIR=""
REPO="zfsherman/SnapCat"
DOWNLOAD_URL=""

usage() {
  cat <<'EOF'
用法:
  ./scripts/release.sh --version <X.Y.Z> [选项]

必填选项:
  --version <X.Y.Z>         发布版本号（semver，例如 1.0.1）

可选选项:
  --build <N>               构建号（正整数；省略时从 project.yml 当前值自动 +1）
  --notes <text>            更新说明文本（默认: "SnapCat <version> 常规优化与稳定性提升"）
  --notes-file <path>       从文件读取更新说明（与 --notes 互斥）
  --notary-profile <name>   notarytool keychain profile（也可通过环境变量 SNAPCAT_NOTARY_PROFILE 提供）
  --notary-keychain <path>  notarytool 专用 keychain 路径（也可通过 SNAPCAT_NOTARY_KEYCHAIN 提供）
  --skip-notarize           显式跳过 Apple 公证与 staple（用于本地演练或免公证构建）
  --dry-run                 全流程真实构建、签名、打包、EdDSA 签名与 appcast.xml 生成校验；
                            不修改 project.yml、不提交 git、不调用 gh release create
  --sparkle-account <name>  Sparkle EdDSA Keychain 账户名（默认: snapcat）
  --ed-key-file <path>      从私钥文件读取 Sparkle EdDSA 私钥（用于 CI 无钥匙串场景，
                            优先级高于 --sparkle-account）
  --allow-existing-tag      允许本地已存在 refs/tags/v<version>（用于 GitHub Actions tag 触发）
  --no-bump-project-yml     不回写 project.yml（仅通过 xcodebuild 覆盖版本号，适合 CI 构建）
  --output-dir <dir>        产物输出目录（默认: .build/release/<version>）
  --repo <owner/name>       GitHub 仓库（默认: zfsherman/SnapCat）
  --download-url <url>      自定义 appcast enclosure 下载地址模板（支持 {arch} 占位符，
                            默认: https://github.com/<repo>/releases/download/v<version>/SnapCat-<version>-{arch}.zip）
  -h, --help                显示本帮助信息

产物说明（每次发版自动产出 Apple Silicon 与 Intel 双架构独立安装包）:
  - SnapCat-<version>-arm64.dmg   （Apple Silicon 手动安装包）
  - SnapCat-<version>-x86_64.dmg  （Intel 手动安装包）
  - SnapCat-<version>-arm64.zip   （Apple Silicon Sparkle 自动更新包）
  - SnapCat-<version>-x86_64.zip  （Intel Sparkle 自动更新包）
  - appcast.xml                   （双架构 Sparkle 更新源）

示例:
  # 本地演练（零脏工作区）
  ./scripts/release.sh --version 1.0.0 --build 1 --notes "自动化发版演练" --skip-notarize --dry-run

  # 正式发版（含公证）
  SNAPCAT_NOTARY_PROFILE=snapcat-notary ./scripts/release.sh --version 1.0.0 --notes-file NOTES.md
EOF
}

log() {
  printf '[release] %s\n' "$*"
}

die() {
  printf '[release] ERROR: %s\n' "$*" >&2
  exit 1
}

require_cmd() {
  local cmd="$1"
  command -v "$cmd" >/dev/null 2>&1 || die "缺少必需命令: $cmd"
}

require_option_value() {
  local opt="$1"
  if [[ $# -lt 2 ]]; then
    die "${opt} 缺少参数值"
  fi
  local val="$2"
  if [[ -z "$val" ]]; then
    die "${opt} 参数值不能为空"
  fi
  case "$val" in
    -h|--*)
      die "${opt} 缺少参数值（检测到疑似选项: ${val}）"
      ;;
  esac
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      require_option_value "$@"
      VERSION="$2"
      shift 2
      ;;
    --build)
      require_option_value "$@"
      BUILD="$2"
      shift 2
      ;;
    --notes)
      require_option_value "$@"
      NOTES="$2"
      shift 2
      ;;
    --notes-file)
      require_option_value "$@"
      NOTES_FILE="$2"
      shift 2
      ;;
    --notary-profile)
      require_option_value "$@"
      NOTARY_PROFILE="$2"
      shift 2
      ;;
    --notary-keychain)
      require_option_value "$@"
      NOTARY_KEYCHAIN="$2"
      shift 2
      ;;
    --skip-notarize)
      SKIP_NOTARIZE=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --allow-existing-tag)
      ALLOW_EXISTING_TAG=1
      shift
      ;;
    --no-bump-project-yml)
      NO_BUMP_PROJECT_YML=1
      shift
      ;;
    --sparkle-account)
      require_option_value "$@"
      SPARKLE_ACCOUNT="$2"
      shift 2
      ;;
    --ed-key-file)
      require_option_value "$@"
      ED_KEY_FILE="$2"
      shift 2
      ;;
    --output-dir)
      require_option_value "$@"
      OUTPUT_DIR="$2"
      shift 2
      ;;
    --repo)
      require_option_value "$@"
      REPO="$2"
      shift 2
      ;;
    --download-url)
      require_option_value "$@"
      DOWNLOAD_URL="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "未知参数: $1（使用 --help 查看用法）"
      ;;
  esac
done

# 参数校验
[[ -n "$VERSION" ]] || { usage >&2; die "必须指定 --version <X.Y.Z>"; }
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?$ ]]; then
  die "--version 格式非法（需要 semver，例如 1.0.1）: $VERSION"
fi

if [[ -n "$NOTES" && -n "$NOTES_FILE" ]]; then
  die "--notes 与 --notes-file 不能同时指定"
fi

if [[ -n "$NOTES_FILE" ]]; then
  [[ -f "$NOTES_FILE" ]] || die "--notes-file 不存在: $NOTES_FILE"
  NOTES="$(cat "$NOTES_FILE")"
fi

if [[ -z "$NOTES" ]]; then
  NOTES="SnapCat ${VERSION} 常规优化与稳定性提升"
fi

BUILD_WAS_EXPLICIT=1
if [[ -z "$BUILD" ]]; then
  BUILD_WAS_EXPLICIT=0
  CURRENT_BUILD="$(python3 -c '
import re, sys
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    text = fh.read()
m = re.search(r"^\s*CURRENT_PROJECT_VERSION:\s*[\"\x27]?([0-9]+)[\"\x27]?\s*$", text, re.MULTILINE)
if not m:
    sys.exit("无法在 project.yml 中找到 CURRENT_PROJECT_VERSION")
print(m.group(1))
' "$REPO_ROOT/project.yml")"
  BUILD="$((CURRENT_BUILD + 1))"
fi

if [[ ! "$BUILD" =~ ^[1-9][0-9]*$ ]]; then
  die "--build 必须是正整数: $BUILD"
fi

if [[ -z "$OUTPUT_DIR" ]]; then
  OUTPUT_DIR="$REPO_ROOT/.build/release/${VERSION}"
elif [[ "$OUTPUT_DIR" != /* ]]; then
  OUTPUT_DIR="$REPO_ROOT/$OUTPUT_DIR"
fi

if [[ -z "$DOWNLOAD_URL" ]]; then
  DOWNLOAD_URL="https://github.com/${REPO}/releases/download/v${VERSION}/SnapCat-${VERSION}-{arch}.zip"
fi

resolve_arch_download_url() {
  local arch="$1"
  if [[ "$DOWNLOAD_URL" == *"{arch}"* ]]; then
    printf '%s' "${DOWNLOAD_URL//\{arch\}/$arch}"
  elif [[ "$DOWNLOAD_URL" == *.zip ]]; then
    printf '%s' "${DOWNLOAD_URL%.zip}-${arch}.zip"
  else
    printf '%s' "${DOWNLOAD_URL}-${arch}"
  fi
}

if [[ "$SKIP_NOTARIZE" -eq 0 && -z "$NOTARY_PROFILE" ]]; then
  die "未提供公证凭证：请传入 --notary-profile <name>、设置环境变量 SNAPCAT_NOTARY_PROFILE，或显式传入 --skip-notarize。
提示：可通过以下命令创建 notarytool Keychain profile：
  xcrun notarytool store-credentials \"snapcat-notary\" --apple-id <APPLE_ID> --team-id 56G4374H4G --password <APP_SPECIFIC_PASSWORD>"
fi

# 1. 工具与密钥预检
log "步骤 1/6: 工具与密钥预检"
for cmd in xcodegen xcodebuild codesign ditto hdiutil lipo python3 curl tar shasum; do
  require_cmd "$cmd"
done
[[ -x /usr/libexec/PlistBuddy ]] || die "缺少 /usr/libexec/PlistBuddy"

if [[ "$DRY_RUN" -eq 0 ]]; then
  require_cmd gh
  gh auth status >/dev/null 2>&1 || die "gh 未登录，请先执行 gh auth login"
  if [[ "$ALLOW_EXISTING_TAG" -eq 0 ]] && git -C "$REPO_ROOT" rev-parse -q --verify "refs/tags/v${VERSION}" >/dev/null 2>&1; then
    die "本地 git tag v${VERSION} 已存在（如在 CI tag 触发下运行请传 --allow-existing-tag）"
  fi
  if gh release view "v${VERSION}" --repo "$REPO" >/dev/null 2>&1; then
    die "GitHub Release v${VERSION} 在 ${REPO} 上已存在"
  fi
fi

# 定位 Sparkle CLI 工具（显式 SPARKLE_BIN_DIR 优先于本地缓存，便于隔离测试与自定义路径）
SPARKLE_RESOLVED_BIN=""
if [[ -n "${SPARKLE_BIN_DIR:-}" && -x "$SPARKLE_BIN_DIR/generate_keys" && -x "$SPARKLE_BIN_DIR/sign_update" ]]; then
  SPARKLE_RESOLVED_BIN="$SPARKLE_BIN_DIR"
elif [[ -x "$SPARKLE_CACHE_DIR/bin/generate_keys" && -x "$SPARKLE_CACHE_DIR/bin/sign_update" ]]; then
  SPARKLE_RESOLVED_BIN="$SPARKLE_CACHE_DIR/bin"
else
  log "未找到本地 Sparkle ${SPARKLE_VERSION} CLI，正在下载官方工具包..."
  TMP_SPARKLE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/snapcat-sparkle.XXXXXX")"
  trap 'rm -rf "$TMP_SPARKLE_DIR"' EXIT
  curl -fSL "$SPARKLE_ARCHIVE_URL" -o "$TMP_SPARKLE_DIR/Sparkle.tar.xz"
  mkdir -p "$TMP_SPARKLE_DIR/extract"
  tar -xf "$TMP_SPARKLE_DIR/Sparkle.tar.xz" -C "$TMP_SPARKLE_DIR/extract"
  [[ -x "$TMP_SPARKLE_DIR/extract/bin/generate_keys" && -x "$TMP_SPARKLE_DIR/extract/bin/sign_update" ]] \
    || die "下载的 Sparkle 压缩包缺少 bin/generate_keys 或 bin/sign_update"
  mkdir -p "$SPARKLE_CACHE_DIR"
  rm -rf "$SPARKLE_CACHE_DIR/bin"
  mv "$TMP_SPARKLE_DIR/extract/bin" "$SPARKLE_CACHE_DIR/bin"
  rm -rf "$TMP_SPARKLE_DIR"
  trap - EXIT
  SPARKLE_RESOLVED_BIN="$SPARKLE_CACHE_DIR/bin"
fi

GENERATE_KEYS="$SPARKLE_RESOLVED_BIN/generate_keys"
SIGN_UPDATE="$SPARKLE_RESOLVED_BIN/sign_update"
log "使用 Sparkle CLI: $SPARKLE_RESOLVED_BIN"

INFO_PLIST_SRC="$REPO_ROOT/Resources/Info.plist"
EXPECTED_PUBKEY="$(/usr/libexec/PlistBuddy -c "Print :SUPublicEDKey" "$INFO_PLIST_SRC" 2>/dev/null || true)"
[[ -n "$EXPECTED_PUBKEY" ]] || die "Resources/Info.plist 缺少 SUPublicEDKey"

SIGN_UPDATE_KEY_ARGS=()
if [[ -n "$ED_KEY_FILE" ]]; then
  [[ -f "$ED_KEY_FILE" ]] || die "--ed-key-file 不存在: $ED_KEY_FILE"
  DERIVED_PUBKEY="$(swift - "$ED_KEY_FILE" <<'SWIFT'
import CryptoKit
import Foundation

let path = CommandLine.arguments[1]
let rawText = try String(contentsOfFile: path, encoding: .utf8)
    .trimmingCharacters(in: .whitespacesAndNewlines)
guard let decoded = Data(base64Encoded: rawText) else {
    fputs("EdDSA 私钥文件不是合法 Base64\n", stderr)
    exit(1)
}
if decoded.count == 32 {
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: decoded)
    print(key.publicKey.rawRepresentation.base64EncodedString())
} else if decoded.count == 96 {
    // Legacy Sparkle 2 exported format: 64-byte private + 32-byte public key.
    print(decoded.suffix(32).base64EncodedString())
} else {
    fputs("不支持的 EdDSA 私钥长度: \(decoded.count) bytes（期望 32 或 96 字节）\n", stderr)
    exit(1)
}
SWIFT
)" || die "无法从 --ed-key-file 推导 EdDSA 公钥"
  DERIVED_PUBKEY="$(printf '%s' "$DERIVED_PUBKEY" | tr -d '[:space:]')"
  if [[ "$DERIVED_PUBKEY" != "$EXPECTED_PUBKEY" ]]; then
    die "Sparkle 公钥不匹配（--ed-key-file）！
  Info.plist SUPublicEDKey: $EXPECTED_PUBKEY
  私钥推导公钥:             $DERIVED_PUBKEY"
  fi
  SIGN_UPDATE_KEY_ARGS=(--ed-key-file "$ED_KEY_FILE")
  log "EdDSA 公钥校验通过（--ed-key-file）"
else
  KEYCHAIN_PUBKEY="$("$GENERATE_KEYS" --account "$SPARKLE_ACCOUNT" -p | tr -d '[:space:]')"
  if [[ "$KEYCHAIN_PUBKEY" != "$EXPECTED_PUBKEY" ]]; then
    die "Sparkle 公钥不匹配（account=${SPARKLE_ACCOUNT}）！
  Info.plist SUPublicEDKey: $EXPECTED_PUBKEY
  Keychain 公钥:           $KEYCHAIN_PUBKEY"
  fi
  SIGN_UPDATE_KEY_ARGS=(--account "$SPARKLE_ACCOUNT")
  log "EdDSA 公钥校验通过（account=${SPARKLE_ACCOUNT}）"
fi

# 临时目录统一清理
WORK_TMP="$(mktemp -d "${TMPDIR:-/tmp}/snapcat-release.XXXXXX")"
trap 'rm -rf "$WORK_TMP"' EXIT

# 预检并拉取线上既有 appcast.xml（正式发布遇非首次拉取/解析失败立即阻断，防丢失历史）
EXISTING_APPCAST="$WORK_TMP/existing-appcast.xml"
APPCAST_INPUT_ARGS=()
LATEST_APPCAST_URL="https://github.com/${REPO}/releases/latest/download/appcast.xml"

read_max_build() {
  python3 -c '
import sys, xml.etree.ElementTree as ET
sp = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
root = ET.parse(sys.argv[1]).getroot()
builds = []
for item in root.findall("./channel/item"):
    raw = (item.findtext(f"{sp}version") or "").strip()
    if not raw:
        enc = item.find("enclosure")
        if enc is not None:
            raw = enc.attrib.get(f"{sp}version", "").strip()
    if raw:
        builds.append(int(raw))
if not builds:
    sys.exit("未找到任何 sparkle:version")
print(max(builds))
' "$1"
}

if [[ "$DRY_RUN" -eq 0 ]]; then
  if ! RELEASE_LIST_JSON="$(gh release list --repo "$REPO" --exclude-drafts --limit 1 --json tagName)"; then
    die "无法查询 ${REPO} 的 Release 列表，已中止正式发布以防覆盖历史 appcast.xml"
  fi
  HAS_PUBLISHED_RELEASE="$(python3 -c '
import json, sys
data = json.loads(sys.argv[1])
if not isinstance(data, list):
    sys.exit("gh release list 返回非列表 JSON")
print("1" if len(data) > 0 else "0")
' "$RELEASE_LIST_JSON")" || die "解析 ${REPO} Release 列表失败，已中止正式发布以防覆盖历史 appcast.xml"

  if [[ "$HAS_PUBLISHED_RELEASE" -eq 0 ]]; then
    log "确认仓库 ${REPO} 尚无已发布 Release，将从空历史新建 appcast.xml"
  else
    CURL_RC=0
    HTTP_CODE="$(curl -sS -L --max-time 15 -o "$EXISTING_APPCAST" -w '%{http_code}' "$LATEST_APPCAST_URL")" || CURL_RC=$?
    if [[ "$CURL_RC" -ne 0 ]]; then
      die "拉取线上 appcast.xml 失败（curl 退出码 ${CURL_RC}），已中止正式发布以防丢失历史版本"
    fi
    if [[ "$HTTP_CODE" != "200" ]]; then
      die "仓库 ${REPO} 已有已发布 Release，但拉取线上 appcast.xml 返回 HTTP ${HTTP_CODE}，已中止正式发布以防丢失历史版本"
    fi
    if ! python3 "$SCRIPT_DIR/lib/appcast.py" verify "$EXISTING_APPCAST"; then
      die "线上 appcast.xml 未通过严格校验，已中止正式发布以防覆盖损坏历史"
    fi
    MAX_EXISTING_BUILD="$(read_max_build "$EXISTING_APPCAST")" \
      || die "无法解析线上 appcast.xml 最高 sparkle:version，已中止正式发布"
    if [[ "$BUILD_WAS_EXPLICIT" -eq 0 && "$BUILD" -le "$MAX_EXISTING_BUILD" ]]; then
      BUILD="$((MAX_EXISTING_BUILD + 1))"
      log "未显式指定 --build，已自动递增为线上最高 build + 1 -> ${BUILD}"
    fi
    if [[ "$BUILD" -le "$MAX_EXISTING_BUILD" ]]; then
      die "正式发布要求新 build (${BUILD}) 严格大于线上最高 sparkle:version (${MAX_EXISTING_BUILD})"
    fi
    log "已拉取并校验线上 appcast.xml（最高 build=${MAX_EXISTING_BUILD}），将合并历史版本"
    APPCAST_INPUT_ARGS=(--input "$EXISTING_APPCAST")
  fi
else
  CURL_RC=0
  HTTP_CODE="$(curl -sS -L --max-time 15 -o "$EXISTING_APPCAST" -w '%{http_code}' "$LATEST_APPCAST_URL" 2>/dev/null)" || CURL_RC=$?
  if [[ "$CURL_RC" -eq 0 && "$HTTP_CODE" == "200" ]]; then
    if python3 "$SCRIPT_DIR/lib/appcast.py" verify "$EXISTING_APPCAST" >/dev/null 2>&1; then
      MAX_EXISTING_BUILD="$(read_max_build "$EXISTING_APPCAST" || echo "")"
      log "dry-run: 已拉取并校验既有线上 appcast.xml，将合并历史版本"
      if [[ -n "$MAX_EXISTING_BUILD" && "$BUILD" -le "$MAX_EXISTING_BUILD" ]]; then
        log "WARNING: dry-run 新 build (${BUILD}) 未严格大于线上最高 sparkle:version (${MAX_EXISTING_BUILD})（正式发布会被阻断）"
      fi
      APPCAST_INPUT_ARGS=(--input "$EXISTING_APPCAST")
    else
      log "WARNING: dry-run 拉取到的线上 appcast.xml 未通过校验，将从空新建用于本地演练（正式发布会被阻断）"
    fi
  elif [[ "$CURL_RC" -eq 0 && "$HTTP_CODE" == "404" ]]; then
    log "dry-run: 线上暂无 latest appcast.xml (HTTP 404)，将从空新建"
  else
    log "WARNING: dry-run 无法拉取线上 appcast.xml（curl=${CURL_RC}, http=${HTTP_CODE:-N/A}），将从空新建用于本地演练（正式发布会被阻断）"
  fi
fi

# 2. 版本号处理
log "步骤 2/6: 版本号处理 (${VERSION} / build ${BUILD}, dry-run=${DRY_RUN}, no-bump=${NO_BUMP_PROJECT_YML})"
if [[ "$DRY_RUN" -eq 0 && "$NO_BUMP_PROJECT_YML" -eq 0 ]]; then
  python3 - "$REPO_ROOT/project.yml" "$VERSION" "$BUILD" <<'PY'
import re, sys
path, version, build = sys.argv[1], sys.argv[2], sys.argv[3]
with open(path, "r", encoding="utf-8") as fh:
    text = fh.read()
text, n_ver = re.subn(
    r'^(\s*MARKETING_VERSION:\s*).*$',
    rf'\1"{version}"',
    text,
    flags=re.MULTILINE,
)
text, n_build = re.subn(
    r'^(\s*CURRENT_PROJECT_VERSION:\s*).*$',
    rf'\1"{build}"',
    text,
    flags=re.MULTILINE,
)
if n_ver != 1 or n_build != 1:
    sys.exit(f"更新 project.yml 失败（MARKETING_VERSION 命中 {n_ver} 次，CURRENT_PROJECT_VERSION 命中 {n_build} 次）")
with open(path, "w", encoding="utf-8") as fh:
    fh.write(text)
PY
  log "已更新 project.yml -> MARKETING_VERSION=${VERSION}, CURRENT_PROJECT_VERSION=${BUILD}"
else
  log "dry-run 模式：不修改 project.yml，改用 xcodebuild 命令行覆盖版本号"
fi

# 3. 双架构（arm64 / x86_64）独立 Release 构建、签名、DMG/ZIP 归档与公证
log "步骤 3/6: 生成工程并分别构建 arm64（Apple Silicon）与 x86_64（Intel）Release 产物"
xcodegen generate --spec "$REPO_ROOT/project.yml" --project "$REPO_ROOT"

mkdir -p "$OUTPUT_DIR"
APPCAST_PATH="$OUTPUT_DIR/appcast.xml"
rm -f "$APPCAST_PATH"

DMG_VOLICON_PATH="$WORK_TMP/SnapCat-Volume.icns"
build_dmg_volume_icns() {
  local src_iconset="$REPO_ROOT/Resources/Assets.xcassets/AppIcon.appiconset"
  local tmp_iconset="$WORK_TMP/SnapCat.iconset"
  if [[ ! -d "$src_iconset" ]] || ! command -v iconutil >/dev/null 2>&1; then
    DMG_VOLICON_PATH=""
    return 0
  fi
  rm -rf "$tmp_iconset"
  mkdir -p "$tmp_iconset"
  cp "$src_iconset/icon_16x16.png"     "$tmp_iconset/icon_16x16.png"
  cp "$src_iconset/icon_32x32.png"     "$tmp_iconset/icon_16x16@2x.png"
  cp "$src_iconset/icon_32x32.png"     "$tmp_iconset/icon_32x32.png"
  cp "$src_iconset/icon_64x64.png"     "$tmp_iconset/icon_32x32@2x.png"
  cp "$src_iconset/icon_128x128.png"   "$tmp_iconset/icon_128x128.png"
  cp "$src_iconset/icon_256x256.png"   "$tmp_iconset/icon_128x128@2x.png"
  cp "$src_iconset/icon_256x256.png"   "$tmp_iconset/icon_256x256.png"
  cp "$src_iconset/icon_512x512.png"   "$tmp_iconset/icon_256x256@2x.png"
  cp "$src_iconset/icon_512x512.png"   "$tmp_iconset/icon_512x512.png"
  cp "$src_iconset/icon_1024x1024.png" "$tmp_iconset/icon_512x512@2x.png"
  iconutil -c icns "$tmp_iconset" -o "$DMG_VOLICON_PATH"
  rm -rf "$tmp_iconset"
}
build_dmg_volume_icns

NOTARIZED_STATUS="skipped"
if [[ "$SKIP_NOTARIZE" -eq 0 ]]; then
  NOTARIZED_STATUS="notarized+stapled"
fi

ARM64_APP_PATH=""
ARM64_DMG_PATH=""
ARM64_DMG_LENGTH=""
ARM64_DMG_SHA256=""
ARM64_ZIP_PATH=""
ARM64_ZIP_LENGTH=""
ARM64_ZIP_SHA256=""
ARM64_ED_SIGNATURE=""
ARM64_DOWNLOAD_URL=""

X86_64_APP_PATH=""
X86_64_DMG_PATH=""
X86_64_DMG_LENGTH=""
X86_64_DMG_SHA256=""
X86_64_ZIP_PATH=""
X86_64_ZIP_LENGTH=""
X86_64_ZIP_SHA256=""
X86_64_ED_SIGNATURE=""
X86_64_DOWNLOAD_URL=""

build_and_package_arch() {
  local arch="$1"
  local derived_data_path="$REPO_ROOT/.build/ReleaseDerivedData-${arch}"
  local app_path="$derived_data_path/Build/Products/Release/SnapCat.app"
  local zip_path="$OUTPUT_DIR/SnapCat-${VERSION}-${arch}.zip"
  local dmg_path="$OUTPUT_DIR/SnapCat-${VERSION}-${arch}.dmg"
  local dmg_stage="$WORK_TMP/dmg-stage-${arch}"

  log "  [${arch}] 执行 Release 构建 (ARCHS=${arch}, ONLY_ACTIVE_ARCH=NO)..."
  xcodebuild \
    -project "$REPO_ROOT/SnapCat.xcodeproj" \
    -scheme SnapCat \
    -configuration Release \
    -derivedDataPath "$derived_data_path" \
    ARCHS="$arch" \
    ONLY_ACTIVE_ARCH=NO \
    MARKETING_VERSION="$VERSION" \
    CURRENT_PROJECT_VERSION="$BUILD" \
    build

  [[ -d "$app_path" ]] || die "未找到 ${arch} 构建产物: $app_path"
  [[ -d "$app_path/Contents/Frameworks/Sparkle.framework" ]] \
    || die "${arch} 产物缺少内嵌 Sparkle.framework: $app_path/Contents/Frameworks/Sparkle.framework"

  local built_plist="$app_path/Contents/Info.plist"
  local built_version built_build built_pubkey built_archs
  built_version="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$built_plist")"
  built_build="$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$built_plist")"
  built_pubkey="$(/usr/libexec/PlistBuddy -c "Print :SUPublicEDKey" "$built_plist")"

  [[ "$built_version" == "$VERSION" ]] || die "${arch} 产物 CFBundleShortVersionString 不一致: $built_version != $VERSION"
  [[ "$built_build" == "$BUILD" ]] || die "${arch} 产物 CFBundleVersion 不一致: $built_build != $BUILD"
  [[ "$built_pubkey" == "$EXPECTED_PUBKEY" ]] || die "${arch} 产物 SUPublicEDKey 不一致"

  built_archs="$(lipo -archs "$app_path/Contents/MacOS/SnapCat" | xargs)"
  [[ "$built_archs" == "$arch" ]] \
    || die "${arch} 产物可执行文件架构校验失败: 期望 '${arch}'，实际为 '${built_archs}'"
  log "  [${arch}] 架构校验通过 (lipo -archs: ${built_archs})"

  log "  [${arch}] 执行 codesign --verify --deep --strict --verbose=2"
  codesign --verify --deep --strict --verbose=2 "$app_path"

  local sign_identity
  sign_identity="$(codesign -dvv "$app_path" 2>&1 | sed -n 's/^Authority=//p' | head -n 1 || true)"
  if [[ -z "$sign_identity" ]]; then
    sign_identity="Developer ID Application: AUTUMUS TECHNOLOGY JOINT STOCK COMPANY (56G4374H4G)"
  fi

  # 打包 ZIP（Sparkle 静默更新包）
  rm -f "$zip_path" "$dmg_path"
  ditto -c -k --keepParent "$app_path" "$zip_path"

  if [[ "$SKIP_NOTARIZE" -eq 0 ]]; then
    log "  [${arch}] 提交 ZIP 至 Apple 公证 (profile=${NOTARY_PROFILE})..."
    local notary_extra_args=()
    if [[ -n "$NOTARY_KEYCHAIN" ]]; then
      notary_extra_args+=(--keychain "$NOTARY_KEYCHAIN")
    fi
    xcrun notarytool submit "$zip_path" --keychain-profile "$NOTARY_PROFILE" ${notary_extra_args[@]+"${notary_extra_args[@]}"} --wait
    log "  [${arch}] 对 SnapCat.app 执行 stapler staple..."
    xcrun stapler staple "$app_path"
    rm -f "$zip_path"
    ditto -c -k --keepParent "$app_path" "$zip_path"
    codesign --verify --deep --strict "$app_path"
  else
    log "  [${arch}] 已显式跳过公证 (--skip-notarize)"
  fi

  # 打包 DMG（用户手动下载安装包：Retina 品牌视觉背景 + create-dmg 窗口布局 + Applications 快捷拖入）
  log "  [${arch}] 制作定制视觉 DMG 安装镜像: $dmg_path"
  rm -rf "$dmg_stage"
  mkdir -p "$dmg_stage"
  ditto "$app_path" "$dmg_stage/SnapCat.app"

  local dmg_built_styled=0
  local render_script="$SCRIPT_DIR/lib/render_dmg_bg.swift"
  local cat_topper="$SCRIPT_DIR/assets/dmg-cat-topper.png"
  if command -v create-dmg >/dev/null 2>&1 && [[ -f "$render_script" ]]; then
    local bg_1x="$WORK_TMP/dmg-bg-${arch}.png"
    local bg_2x="$WORK_TMP/dmg-bg-${arch}@2x.png"
    local bg_tiff="$WORK_TMP/dmg-bg-${arch}.tiff"
    local render_args=(
      --version "$VERSION"
      --arch "$arch"
      --output-1x "$bg_1x"
      --output-2x "$bg_2x"
    )
    if [[ -f "$cat_topper" ]]; then
      render_args+=(--cat-topper "$cat_topper")
    fi
    swift "$render_script" "${render_args[@]}"

    local bg_arg="$bg_2x"
    if command -v tiffutil >/dev/null 2>&1; then
      tiffutil -cathidpicheck "$bg_1x" "$bg_2x" -out "$bg_tiff" >/dev/null 2>&1
      bg_arg="$bg_tiff"
    fi

    local create_dmg_args=(
      --volname "SnapCat"
      --background "$bg_arg"
      --window-pos 200 120
      --window-size 660 460
      --icon-size 112
      --text-size 13
      --icon "SnapCat.app" 190 220
      --hide-extension "SnapCat.app"
      --app-drop-link 470 220
      --no-internet-enable
      --format UDZO
      --hdiutil-retries 5
    )
    if [[ -n "$DMG_VOLICON_PATH" && -f "$DMG_VOLICON_PATH" ]]; then
      create_dmg_args+=(--volicon "$DMG_VOLICON_PATH")
    fi

    rm -f "$dmg_path"
    if create-dmg "${create_dmg_args[@]}" "$dmg_path" "$dmg_stage"; then
      dmg_built_styled=1
      log "  [${arch}] create-dmg 定制视觉镜像制作完成"
    else
      if [[ "${CI:-}" == "true" || "${SNAPCAT_ALLOW_PLAIN_DMG_FALLBACK:-0}" == "1" ]]; then
        log "  [${arch}] WARNING: create-dmg 在无头环境失败，回退至标准 hdiutil 镜像"
        rm -f "$dmg_path"
      else
        die "${arch} create-dmg 制作定制视觉镜像失败（若需在无头环境降级请设 SNAPCAT_ALLOW_PLAIN_DMG_FALLBACK=1）"
      fi
    fi
  elif [[ "${CI:-}" != "true" && "${SNAPCAT_ALLOW_PLAIN_DMG_FALLBACK:-0}" != "1" ]]; then
    die "缺少 create-dmg，请先执行 brew install create-dmg（或设置 SNAPCAT_ALLOW_PLAIN_DMG_FALLBACK=1 降级为普通 DMG）"
  fi

  if [[ "$dmg_built_styled" -eq 0 ]]; then
    ln -s /Applications "$dmg_stage/Applications"
    hdiutil create \
      -volname "SnapCat" \
      -srcfolder "$dmg_stage" \
      -ov \
      -format UDZO \
      -imagekey zlib-level=9 \
      "$dmg_path"
  fi
  rm -rf "$dmg_stage"

  local dmg_sign_args=(--force --sign "$sign_identity")
  if [[ "$SKIP_NOTARIZE" -eq 0 ]]; then
    dmg_sign_args+=(--timestamp)
  else
    dmg_sign_args+=(--timestamp=none)
  fi
  log "  [${arch}] 对 DMG 执行代码签名 (${sign_identity})..."
  codesign "${dmg_sign_args[@]}" "$dmg_path"
  codesign --verify --verbose=2 "$dmg_path"
  hdiutil verify "$dmg_path"

  if [[ "$SKIP_NOTARIZE" -eq 0 ]]; then
    log "  [${arch}] 提交 DMG 至 Apple 公证 (profile=${NOTARY_PROFILE})..."
    local notary_extra_args=()
    if [[ -n "$NOTARY_KEYCHAIN" ]]; then
      notary_extra_args+=(--keychain "$NOTARY_KEYCHAIN")
    fi
    xcrun notarytool submit "$dmg_path" --keychain-profile "$NOTARY_PROFILE" ${notary_extra_args[@]+"${notary_extra_args[@]}"} --wait
    log "  [${arch}] 对 DMG 执行 stapler staple..."
    xcrun stapler staple "$dmg_path"
    xcrun stapler validate "$dmg_path"
  fi

  # Sparkle EdDSA 签名（针对 ZIP 更新包）
  log "  [${arch}] 执行 Sparkle EdDSA 签名与复验..."
  local sign_output ed_signature zip_length actual_zip_size dmg_length zip_sha256 dmg_sha256 dl_url
  sign_output="$("$SIGN_UPDATE" "${SIGN_UPDATE_KEY_ARGS[@]}" "$zip_path")"
  log "  [${arch}] sign_update 输出: $sign_output"

  read -r ed_signature zip_length < <(python3 -c '
import re, sys
text = sys.argv[1]
sig_m = re.search(r"sparkle:edSignature=\"([^\"]+)\"", text)
len_m = re.search(r"length=\"([0-9]+)\"", text)
if not sig_m or not len_m:
    sys.exit(f"无法解析 sign_update 输出: {text!r}")
print(sig_m.group(1), len_m.group(1))
' "$sign_output")

  actual_zip_size="$(stat -f%z "$zip_path")"
  if [[ "$zip_length" != "$actual_zip_size" ]]; then
    die "${arch} sign_update 返回的 length ($zip_length) 与实际 zip 大小 ($actual_zip_size) 不一致"
  fi

  "$SIGN_UPDATE" "${SIGN_UPDATE_KEY_ARGS[@]}" --verify "$zip_path" "$ed_signature"

  dmg_length="$(stat -f%z "$dmg_path")"
  zip_sha256="$(shasum -a 256 "$zip_path" | awk '{print $1}')"
  dmg_sha256="$(shasum -a 256 "$dmg_path" | awk '{print $1}')"
  dl_url="$(resolve_arch_download_url "$arch")"

  case "$arch" in
    arm64)
      ARM64_APP_PATH="$app_path"
      ARM64_DMG_PATH="$dmg_path"
      ARM64_DMG_LENGTH="$dmg_length"
      ARM64_DMG_SHA256="$dmg_sha256"
      ARM64_ZIP_PATH="$zip_path"
      ARM64_ZIP_LENGTH="$zip_length"
      ARM64_ZIP_SHA256="$zip_sha256"
      ARM64_ED_SIGNATURE="$ed_signature"
      ARM64_DOWNLOAD_URL="$dl_url"
      ;;
    x86_64)
      X86_64_APP_PATH="$app_path"
      X86_64_DMG_PATH="$dmg_path"
      X86_64_DMG_LENGTH="$dmg_length"
      X86_64_DMG_SHA256="$dmg_sha256"
      X86_64_ZIP_PATH="$zip_path"
      X86_64_ZIP_LENGTH="$zip_length"
      X86_64_ZIP_SHA256="$zip_sha256"
      X86_64_ED_SIGNATURE="$ed_signature"
      X86_64_DOWNLOAD_URL="$dl_url"
      ;;
  esac
}

log "步骤 4/6: 分别完成 arm64 与 x86_64 的构建、签名、DMG/ZIP 打包与 EdDSA 验签"
build_and_package_arch "arm64"
build_and_package_arch "x86_64"

# 5. 双架构 appcast.xml 合并生成与严格校验
log "步骤 5/6: 生成双架构 appcast.xml（arm64 硬件约束优先 + x86_64 Intel 条目）"
NOTES_TMP="$WORK_TMP/notes.txt"
printf '%s' "$NOTES" > "$NOTES_TMP"

APPCAST_EXTRA_ARGS=()
if [[ "$DRY_RUN" -eq 0 ]]; then
  APPCAST_EXTRA_ARGS+=(--require-newer-than-existing)
fi

python3 "$SCRIPT_DIR/lib/appcast.py" generate \
  ${APPCAST_INPUT_ARGS[@]+"${APPCAST_INPUT_ARGS[@]}"} \
  ${APPCAST_EXTRA_ARGS[@]+"${APPCAST_EXTRA_ARGS[@]}"} \
  --output "$APPCAST_PATH" \
  --version "$VERSION" \
  --build "$BUILD" \
  --hardware-requirements "arm64" \
  --guid "snapcat-${VERSION}-${BUILD}-arm64" \
  --url "$ARM64_DOWNLOAD_URL" \
  --ed-signature "$ARM64_ED_SIGNATURE" \
  --length "$ARM64_ZIP_LENGTH" \
  --min-system-version "15.0" \
  --notes-file "$NOTES_TMP" \
  --feed-link "https://github.com/${REPO}" \
  --link "https://github.com/${REPO}/releases/tag/v${VERSION}"

python3 "$SCRIPT_DIR/lib/appcast.py" generate \
  --input "$APPCAST_PATH" \
  --output "$APPCAST_PATH" \
  --version "$VERSION" \
  --build "$BUILD" \
  --guid "snapcat-${VERSION}-${BUILD}-x86_64" \
  --url "$X86_64_DOWNLOAD_URL" \
  --ed-signature "$X86_64_ED_SIGNATURE" \
  --length "$X86_64_ZIP_LENGTH" \
  --min-system-version "15.0" \
  --notes-file "$NOTES_TMP" \
  --feed-link "https://github.com/${REPO}" \
  --link "https://github.com/${REPO}/releases/tag/v${VERSION}"

python3 "$SCRIPT_DIR/lib/appcast.py" verify "$APPCAST_PATH"

# 6. 发布或演练收尾
log "步骤 6/6: 汇总"
cat <<EOF
------------------------------------------------------------
SnapCat Release 摘要（Apple Silicon + Intel 分架构）
  模式:               $([[ "$DRY_RUN" -eq 1 ]] && echo "dry-run（未改动 git / 未发布）" || echo "正式发布")
  版本:               ${VERSION} (${BUILD})
  公证状态:           ${NOTARIZED_STATUS}
  [arm64] App:        ${ARM64_APP_PATH}
  [arm64] DMG:        ${ARM64_DMG_PATH} (${ARM64_DMG_LENGTH} bytes, sha256=${ARM64_DMG_SHA256})
  [arm64] ZIP:        ${ARM64_ZIP_PATH} (${ARM64_ZIP_LENGTH} bytes, sha256=${ARM64_ZIP_SHA256})
  [arm64] EdDSA:      ${ARM64_ED_SIGNATURE}
  [arm64] Feed URL:   ${ARM64_DOWNLOAD_URL}
  [x86_64] App:       ${X86_64_APP_PATH}
  [x86_64] DMG:       ${X86_64_DMG_PATH} (${X86_64_DMG_LENGTH} bytes, sha256=${X86_64_DMG_SHA256})
  [x86_64] ZIP:       ${X86_64_ZIP_PATH} (${X86_64_ZIP_LENGTH} bytes, sha256=${X86_64_ZIP_SHA256})
  [x86_64] EdDSA:     ${X86_64_ED_SIGNATURE}
  [x86_64] Feed URL:  ${X86_64_DOWNLOAD_URL}
  Appcast 产物:       ${APPCAST_PATH}
------------------------------------------------------------
EOF

if [[ "$DRY_RUN" -eq 1 ]]; then
  log "dry-run 完成，已跳过 gh release create。"
  exit 0
fi

log "创建 GitHub Release v${VERSION} (${REPO})..."
gh release create "v${VERSION}" \
  "$ARM64_DMG_PATH" \
  "$X86_64_DMG_PATH" \
  "$ARM64_ZIP_PATH" \
  "$X86_64_ZIP_PATH" \
  "$APPCAST_PATH" \
  --repo "$REPO" \
  --title "SnapCat ${VERSION}" \
  --notes "$NOTES"
log "发布完成: https://github.com/${REPO}/releases/tag/v${VERSION}"
