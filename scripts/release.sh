#!/usr/bin/env bash
set -euo pipefail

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
SKIP_NOTARIZE=0
DRY_RUN=0
SPARKLE_ACCOUNT="snapcat"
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
  --skip-notarize           显式跳过 Apple 公证与 staple（用于本地演练或免公证构建）
  --dry-run                 全流程真实构建、签名、打包、EdDSA 签名与 appcast.xml 生成校验；
                            不修改 project.yml、不提交 git、不调用 gh release create
  --sparkle-account <name>  Sparkle EdDSA Keychain 账户名（默认: snapcat）
  --output-dir <dir>        产物输出目录（默认: .build/release/<version>）
  --repo <owner/name>       GitHub 仓库（默认: zfsherman/SnapCat）
  --download-url <url>      自定义 appcast enclosure 下载地址
                            （默认: https://github.com/<repo>/releases/download/v<version>/SnapCat-<version>.zip）
  -h, --help                显示本帮助信息

示例:
  # 本地演练（零脏工作区）
  ./scripts/release.sh --version 1.0.1 --build 2 --notes "自动化发版演练" --skip-notarize --dry-run

  # 正式发版（含公证）
  SNAPCAT_NOTARY_PROFILE=snapcat-notary ./scripts/release.sh --version 1.0.1 --notes-file NOTES.md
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

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      [[ $# -ge 2 ]] || die "--version 需要参数"
      VERSION="$2"
      shift 2
      ;;
    --build)
      [[ $# -ge 2 ]] || die "--build 需要参数"
      BUILD="$2"
      shift 2
      ;;
    --notes)
      [[ $# -ge 2 ]] || die "--notes 需要参数"
      NOTES="$2"
      shift 2
      ;;
    --notes-file)
      [[ $# -ge 2 ]] || die "--notes-file 需要参数"
      NOTES_FILE="$2"
      shift 2
      ;;
    --notary-profile)
      [[ $# -ge 2 ]] || die "--notary-profile 需要参数"
      NOTARY_PROFILE="$2"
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
    --sparkle-account)
      [[ $# -ge 2 ]] || die "--sparkle-account 需要参数"
      SPARKLE_ACCOUNT="$2"
      shift 2
      ;;
    --output-dir)
      [[ $# -ge 2 ]] || die "--output-dir 需要参数"
      OUTPUT_DIR="$2"
      shift 2
      ;;
    --repo)
      [[ $# -ge 2 ]] || die "--repo 需要参数"
      REPO="$2"
      shift 2
      ;;
    --download-url)
      [[ $# -ge 2 ]] || die "--download-url 需要参数"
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

if [[ -z "$BUILD" ]]; then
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
  DOWNLOAD_URL="https://github.com/${REPO}/releases/download/v${VERSION}/SnapCat-${VERSION}.zip"
fi

if [[ "$SKIP_NOTARIZE" -eq 0 && -z "$NOTARY_PROFILE" ]]; then
  die "未提供公证凭证：请传入 --notary-profile <name>、设置环境变量 SNAPCAT_NOTARY_PROFILE，或显式传入 --skip-notarize。
提示：可通过以下命令创建 notarytool Keychain profile：
  xcrun notarytool store-credentials \"snapcat-notary\" --apple-id <APPLE_ID> --team-id 56G4374H4G --password <APP_SPECIFIC_PASSWORD>"
fi

# 1. 工具与密钥预检
log "步骤 1/6: 工具与密钥预检"
for cmd in xcodegen xcodebuild codesign ditto python3 curl tar shasum; do
  require_cmd "$cmd"
done
[[ -x /usr/libexec/PlistBuddy ]] || die "缺少 /usr/libexec/PlistBuddy"

if [[ "$DRY_RUN" -eq 0 ]]; then
  require_cmd gh
  gh auth status >/dev/null 2>&1 || die "gh 未登录，请先执行 gh auth login"
  if git -C "$REPO_ROOT" rev-parse -q --verify "refs/tags/v${VERSION}" >/dev/null 2>&1; then
    die "本地 git tag v${VERSION} 已存在"
  fi
  if gh release view "v${VERSION}" --repo "$REPO" >/dev/null 2>&1; then
    die "GitHub Release v${VERSION} 在 ${REPO} 上已存在"
  fi
fi

# 定位 Sparkle CLI 工具
SPARKLE_RESOLVED_BIN=""
if [[ -x "$SPARKLE_CACHE_DIR/bin/generate_keys" && -x "$SPARKLE_CACHE_DIR/bin/sign_update" ]]; then
  SPARKLE_RESOLVED_BIN="$SPARKLE_CACHE_DIR/bin"
elif [[ -n "${SPARKLE_BIN_DIR:-}" && -x "$SPARKLE_BIN_DIR/generate_keys" && -x "$SPARKLE_BIN_DIR/sign_update" ]]; then
  SPARKLE_RESOLVED_BIN="$SPARKLE_BIN_DIR"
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

KEYCHAIN_PUBKEY="$("$GENERATE_KEYS" --account "$SPARKLE_ACCOUNT" -p | tr -d '[:space:]')"
if [[ "$KEYCHAIN_PUBKEY" != "$EXPECTED_PUBKEY" ]]; then
  die "Sparkle 公钥不匹配（account=${SPARKLE_ACCOUNT}）！
  Info.plist SUPublicEDKey: $EXPECTED_PUBKEY
  Keychain 公钥:           $KEYCHAIN_PUBKEY"
fi
log "EdDSA 公钥校验通过（account=${SPARKLE_ACCOUNT}）"

# 临时目录统一清理
WORK_TMP="$(mktemp -d "${TMPDIR:-/tmp}/snapcat-release.XXXXXX")"
trap 'rm -rf "$WORK_TMP"' EXIT

# 2. 版本号处理
log "步骤 2/6: 版本号处理 (${VERSION} / build ${BUILD}, dry-run=${DRY_RUN})"
if [[ "$DRY_RUN" -eq 0 ]]; then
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

# 3. Release 构建与签名核验
log "步骤 3/6: 生成工程并执行 Release 构建"
DERIVED_DATA_PATH="$REPO_ROOT/.build/ReleaseDerivedData"
xcodegen generate --spec "$REPO_ROOT/project.yml" --project "$REPO_ROOT"
xcodebuild \
  -project "$REPO_ROOT/SnapCat.xcodeproj" \
  -scheme SnapCat \
  -configuration Release \
  -derivedDataPath "$DERIVED_DATA_PATH" \
  MARKETING_VERSION="$VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD" \
  build

APP_PATH="$DERIVED_DATA_PATH/Build/Products/Release/SnapCat.app"
[[ -d "$APP_PATH" ]] || die "未找到构建产物: $APP_PATH"
[[ -d "$APP_PATH/Contents/Frameworks/Sparkle.framework" ]] \
  || die "产物缺少内嵌 Sparkle.framework: $APP_PATH/Contents/Frameworks/Sparkle.framework"

BUILT_PLIST="$APP_PATH/Contents/Info.plist"
BUILT_VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$BUILT_PLIST")"
BUILT_BUILD="$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$BUILT_PLIST")"
BUILT_PUBKEY="$(/usr/libexec/PlistBuddy -c "Print :SUPublicEDKey" "$BUILT_PLIST")"

[[ "$BUILT_VERSION" == "$VERSION" ]] || die "产物 CFBundleShortVersionString 不一致: $BUILT_VERSION != $VERSION"
[[ "$BUILT_BUILD" == "$BUILD" ]] || die "产物 CFBundleVersion 不一致: $BUILT_BUILD != $BUILD"
[[ "$BUILT_PUBKEY" == "$EXPECTED_PUBKEY" ]] || die "产物 SUPublicEDKey 不一致"

log "执行 codesign --verify --deep --strict --verbose=2"
codesign --verify --deep --strict --verbose=2 "$APP_PATH"

# 4. 归档与公证
log "步骤 4/6: 归档与公证"
mkdir -p "$OUTPUT_DIR"
ZIP_PATH="$OUTPUT_DIR/SnapCat-${VERSION}.zip"
APPCAST_PATH="$OUTPUT_DIR/appcast.xml"
rm -f "$ZIP_PATH" "$APPCAST_PATH"

ditto -c -k --keepParent "$APP_PATH" "$ZIP_PATH"

NOTARIZED_STATUS="skipped"
if [[ "$SKIP_NOTARIZE" -eq 0 ]]; then
  log "提交 Apple 公证 (profile=${NOTARY_PROFILE})..."
  xcrun notarytool submit "$ZIP_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
  log "执行 stapler staple..."
  xcrun stapler staple "$APP_PATH"
  rm -f "$ZIP_PATH"
  ditto -c -k --keepParent "$APP_PATH" "$ZIP_PATH"
  codesign --verify --deep --strict "$APP_PATH"
  NOTARIZED_STATUS="notarized+stapled"
else
  log "已显式跳过公证 (--skip-notarize)"
fi

# 5. EdDSA 签名与 appcast.xml 生成
log "步骤 5/6: EdDSA 签名与 appcast.xml 生成"
SIGN_OUTPUT="$("$SIGN_UPDATE" --account "$SPARKLE_ACCOUNT" "$ZIP_PATH")"
log "sign_update 输出: $SIGN_OUTPUT"

read -r ED_SIGNATURE ZIP_LENGTH < <(python3 -c '
import re, sys
text = sys.argv[1]
sig_m = re.search(r"sparkle:edSignature=\"([^\"]+)\"", text)
len_m = re.search(r"length=\"([0-9]+)\"", text)
if not sig_m or not len_m:
    sys.exit(f"无法解析 sign_update 输出: {text!r}")
print(sig_m.group(1), len_m.group(1))
' "$SIGN_OUTPUT")

ACTUAL_ZIP_SIZE="$(stat -f%z "$ZIP_PATH")"
if [[ "$ZIP_LENGTH" != "$ACTUAL_ZIP_SIZE" ]]; then
  die "sign_update 返回的 length ($ZIP_LENGTH) 与实际 zip 大小 ($ACTUAL_ZIP_SIZE) 不一致"
fi

EXISTING_APPCAST="$WORK_TMP/existing-appcast.xml"
APPCAST_INPUT_ARGS=()
LATEST_APPCAST_URL="https://github.com/${REPO}/releases/latest/download/appcast.xml"
if curl -fsSL --max-time 15 "$LATEST_APPCAST_URL" -o "$EXISTING_APPCAST" 2>/dev/null; then
  if python3 "$SCRIPT_DIR/lib/appcast.py" verify "$EXISTING_APPCAST" >/dev/null 2>&1; then
    log "已拉取并校验既有线上 appcast.xml，将合并历史版本"
    APPCAST_INPUT_ARGS=(--input "$EXISTING_APPCAST")
  else
    log "拉取到的线上 appcast.xml 未通过校验，改为从空新建"
  fi
else
  log "未能拉取线上 appcast.xml（首次发版或离线），改为从空新建"
fi

NOTES_TMP="$WORK_TMP/notes.txt"
printf '%s' "$NOTES" > "$NOTES_TMP"

python3 "$SCRIPT_DIR/lib/appcast.py" generate \
  ${APPCAST_INPUT_ARGS[@]+"${APPCAST_INPUT_ARGS[@]}"} \
  --output "$APPCAST_PATH" \
  --version "$VERSION" \
  --build "$BUILD" \
  --url "$DOWNLOAD_URL" \
  --ed-signature "$ED_SIGNATURE" \
  --length "$ZIP_LENGTH" \
  --min-system-version "15.0" \
  --notes-file "$NOTES_TMP" \
  --feed-link "https://github.com/${REPO}" \
  --link "https://github.com/${REPO}/releases/tag/v${VERSION}"

python3 "$SCRIPT_DIR/lib/appcast.py" verify "$APPCAST_PATH"

# 6. 发布或演练收尾
ZIP_SHA256="$(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')"
log "步骤 6/6: 汇总"
cat <<EOF
------------------------------------------------------------
SnapCat Release 摘要
  模式:         $([[ "$DRY_RUN" -eq 1 ]] && echo "dry-run（未改动 git / 未发布）" || echo "正式发布")
  版本:         ${VERSION} (${BUILD})
  公证状态:     ${NOTARIZED_STATUS}
  App 产物:     ${APP_PATH}
  ZIP 产物:     ${ZIP_PATH}
  ZIP 大小:     ${ZIP_LENGTH} bytes
  ZIP SHA-256:  ${ZIP_SHA256}
  EdDSA 签名:   ${ED_SIGNATURE}
  下载地址:     ${DOWNLOAD_URL}
  Appcast 产物: ${APPCAST_PATH}
------------------------------------------------------------
EOF

if [[ "$DRY_RUN" -eq 1 ]]; then
  log "dry-run 完成，已跳过 gh release create。"
  exit 0
fi

log "创建 GitHub Release v${VERSION} (${REPO})..."
gh release create "v${VERSION}" "$ZIP_PATH" "$APPCAST_PATH" \
  --repo "$REPO" \
  --title "SnapCat ${VERSION}" \
  --notes "$NOTES"
log "发布完成: https://github.com/${REPO}/releases/tag/v${VERSION}"
