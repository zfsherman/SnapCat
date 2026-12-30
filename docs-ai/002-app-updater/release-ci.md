# GitHub 托管 macOS Runner 自动打包与发版手册

本仓库已配置两套基于 GitHub 托管 Apple Silicon Runner（`macos-26`）的工作流：

1. **`.github/workflows/ci.yml`**（免密钥持续集成）：推送 `main` 或提 PR 时自动运行 `swift test`、发版脚本单测与无签名 Release 构建验证，并上传 `SnapCat-ci-unsigned.zip` 供快速试装。
2. **`.github/workflows/release.yml`**（自动签名打包与 Sparkle 发版）：推送 `v*` tag（如 `v1.0.0`）或在 Actions 页面手动点击 **Run workflow** 触发，自动执行单测门禁，分别构建 Apple Silicon (`arm64`) 与 Intel (`x86_64`) 独立产物，完成 Developer ID 签名、DMG 镜像制作与校验、可选 Apple 公证、`ditto` 归档、Sparkle EdDSA 签名与双架构 `appcast.xml` 生成，并一次性发布 5 个资产到 GitHub Releases（`SnapCat-<ver>-arm64.dmg`、`SnapCat-<ver>-x86_64.dmg`、`SnapCat-<ver>-arm64.zip`、`SnapCat-<ver>-x86_64.zip`、`appcast.xml`）。

## 一次配置 GitHub Actions Secrets

在 GitHub 仓库 `Settings → Secrets and variables → Actions`（或本机终端通过 `gh secret set`）写入以下密钥：

### 必填 Secrets（3 项，签名与 Sparkle 验签）

| Secret 名 | 说明 | 本机快速获取/上传命令 |
| --- | --- | --- |
| `MACOS_CERT_P12_BASE64` | `Developer ID Application: AUTUMUS TECHNOLOGY JOINT STOCK COMPANY (56G4374H4G)` 导出的 `.p12` 证书 Base64 | 在「钥匙串访问」右键导出该证书为 `snapcat-dev-id.p12` 后执行：`base64 -i snapcat-dev-id.p12 \| tr -d '\n' \| gh secret set MACOS_CERT_P12_BASE64 --repo zfsherman/SnapCat` |
| `MACOS_CERT_PASSWORD` | 导出 `.p12` 时设置的保护密码 | `gh secret set MACOS_CERT_PASSWORD --repo zfsherman/SnapCat` |
| `SPARKLE_ED_PRIVATE_KEY` | 本机 Keychain `--account snapcat` 对应的 Sparkle EdDSA 私钥（公钥已固化在 `Resources/Info.plist`） | `.build/sparkle-tools/2.11.2/bin/generate_keys --account snapcat -x /tmp/snapcat-ed.key && gh secret set SPARKLE_ED_PRIVATE_KEY --repo zfsherman/SnapCat < /tmp/snapcat-ed.key && rm -f /tmp/snapcat-ed.key` |

### 可选 Secrets（配置后自动启用 Apple 公证与 Staple）

| Secret 名 | 说明 |
| --- | --- |
| `APPLE_ID` | Apple 开发者账号邮箱 |
| `APPLE_APP_SPECIFIC_PASSWORD` | 在 appleid.apple.com 生成的 App 专用密码 |
| `APPLE_TEAM_ID` | 可选，默认 `56G4374H4G` |

> 未配置 `APPLE_ID` / `APPLE_APP_SPECIFIC_PASSWORD` 时，`release.yml` 会自动以 `--skip-notarize` 完成签名与发版并在 Summary 中提示；补齐两项 Secret 后下次发版即自动开启 Apple 公证与 Staple。

## 触发自动打包与发版

### 方式 A：打 Tag 自动发版（推荐）
```bash
git tag v1.0.1
git push origin v1.0.1
```
Runner 会自动计算严格递增的构建号（`max(project.yml build + 1, 线上最高 build + 1)`），完成测试、签名、打包、`appcast.xml` 合并校验并创建 GitHub Release `v1.0.1`。

### 方式 B：Actions 页面手动触发（支持 `dry_run` 演练）
打开仓库 **Actions → Release (macOS) → Run workflow**，填写版本号（如 `1.0.1`），首次可勾选 `dry_run` 验证证书导入、签名、EdDSA 验签与产物上传（不创建正式 Release）。
