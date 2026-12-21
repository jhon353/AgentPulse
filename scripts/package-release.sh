#!/bin/bash
set -euo pipefail

# Agent Pulse release packager (DMG + ZIP + SHA256 + beta announcement text)
#
# Usage:
#   bash scripts/package-release.sh [--universal] [--skip-build] [--version X.Y.Z] [--output-dir DIR]
#
# Environment variables:
#   OUTPUT_DIR       Directory for built .app and release artifacts (default: ./dist)
#   APP_VERSION      Version string override (defaults to Info.plist CFBundleShortVersionString)
#   APP_BUILD        Optional CFBundleVersion override
#   BUILD_UNIVERSAL  Set to 1 to build arm64 + x86_64 universal binary
#   SCRATCH_PATH     Optional SwiftPM --scratch-path
#   SIGN_IDENTITY    Code signing identity (default: "-" ad-hoc)
#   REPO_URL         Optional GitHub repo URL shown in beta announcement

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

APP_NAME="Agent Pulse"
ARTIFACT_PREFIX="AgentPulse"

OUTPUT_DIR="${OUTPUT_DIR:-$ROOT_DIR/dist}"
APP_VERSION="${APP_VERSION:-}"
APP_BUILD="${APP_BUILD:-}"
BUILD_UNIVERSAL="${BUILD_UNIVERSAL:-0}"
SCRATCH_PATH="${SCRATCH_PATH:-}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
REPO_URL="${REPO_URL:-}"
SKIP_BUILD=0

usage() {
    cat <<'EOF'
Usage: bash scripts/package-release.sh [options]

Options:
  --universal         Build a universal (arm64 + x86_64) macOS binary
  --skip-build        Package an existing Agent Pulse.app in OUTPUT_DIR
  --version <ver>     Override CFBundleShortVersionString (e.g. 0.2.0)
  --output-dir <dir>  Output directory (default: ./dist)
  -h, --help          Show this help message
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --universal)
            BUILD_UNIVERSAL=1
            shift
            ;;
        --skip-build)
            SKIP_BUILD=1
            shift
            ;;
        --version)
            if [ "$#" -lt 2 ]; then
                echo "Error: --version requires a value" >&2
                exit 1
            fi
            APP_VERSION="$2"
            shift 2
            ;;
        --output-dir)
            if [ "$#" -lt 2 ]; then
                echo "Error: --output-dir requires a value" >&2
                exit 1
            fi
            OUTPUT_DIR="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Error: unknown argument: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"
APP_PATH="$OUTPUT_DIR/$APP_NAME.app"

if [ "$SKIP_BUILD" -eq 0 ]; then
    OUTPUT_DIR="$OUTPUT_DIR" \
    APP_VERSION="$APP_VERSION" \
    APP_BUILD="$APP_BUILD" \
    BUILD_UNIVERSAL="$BUILD_UNIVERSAL" \
    SCRATCH_PATH="$SCRATCH_PATH" \
    SIGN_IDENTITY="$SIGN_IDENTITY" \
    BUNDLE_LOCAL_AGY=0 \
    bash "$ROOT_DIR/build.sh"
fi

if [ ! -d "$APP_PATH" ]; then
    echo "Error: app bundle not found at $APP_PATH" >&2
    exit 1
fi

if [ -e "$APP_PATH/Contents/Helpers/agy" ]; then
    echo "Error: proprietary Contents/Helpers/agy detected inside $APP_PATH. Refusing to package for public release." >&2
    exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_PATH/Contents/Info.plist")"
ARCH_LIST="$(lipo -archs "$APP_PATH/Contents/MacOS/AgentPulse" 2>/dev/null || uname -m)"
if [[ "$ARCH_LIST" == *"arm64"* && "$ARCH_LIST" == *"x86_64"* ]]; then
    ARCH_TAG="universal"
else
    ARCH_TAG="$(echo "$ARCH_LIST" | awk '{print $1}')"
fi

BASE_NAME="${ARTIFACT_PREFIX}-v${VERSION}-macos-${ARCH_TAG}"
DMG_PATH="$OUTPUT_DIR/${BASE_NAME}.dmg"
ZIP_PATH="$OUTPUT_DIR/${BASE_NAME}.zip"
SHA_FILE="$OUTPUT_DIR/SHA256SUMS.txt"

STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/agentpulse-dmg.XXXXXX")"
cleanup() {
    rm -rf "$STAGE_DIR"
}
trap cleanup EXIT

echo "==> Preparing DMG staging directory..."
cp -R "$APP_PATH" "$STAGE_DIR/$APP_NAME.app"
ln -s /Applications "$STAGE_DIR/Applications"

cat > "$STAGE_DIR/首次打开必读.txt" <<EOF
Agent Pulse v${VERSION} 内测安装说明
====================================

1. 将「Agent Pulse.app」拖入旁边的「Applications（应用程序）」文件夹。

2. 由于个人开源项目暂未购买 Apple 开发者公证，首次打开若 macOS 提示
   “已损坏，无法打开” 或 “无法验证开发者”，请打开「终端（Terminal）」
   复制并回车执行下面这一行命令即可永久放行：

   xattr -cr "/Applications/Agent Pulse.app"

   然后正常双击打开「Agent Pulse」即可！

3. 实用小贴士：
   - 顶部灵动刘海 / 菜单栏常驻，可随时查看 Codex & Antigravity 任务和额度
   - 按 ⌘D 可体验演示数据；按 ⌘N 可开关顶部灵动刘海；按 ⌘, 打开设置
   - 100% 本地只读，不上传任何对话内容，不读取登录 Token
EOF

echo "==> Creating DMG: $DMG_PATH"
rm -f "$DMG_PATH"
hdiutil create \
    -volname "$APP_NAME v$VERSION" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$DMG_PATH" >/dev/null

echo "==> Creating ZIP: $ZIP_PATH"
rm -f "$ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP_PATH"

echo "==> Generating SHA-256 checksums..."
(
    cd "$OUTPUT_DIR"
    shasum -a 256 "$(basename "$DMG_PATH")" > "$(basename "$DMG_PATH").sha256"
    shasum -a 256 "$(basename "$ZIP_PATH")" > "$(basename "$ZIP_PATH").sha256"
    shasum -a 256 "$(basename "$DMG_PATH")" "$(basename "$ZIP_PATH")" > "$(basename "$SHA_FILE")"
)

DMG_SIZE="$(du -sh "$DMG_PATH" | awk '{print $1}')"
ZIP_SIZE="$(du -sh "$ZIP_PATH" | awk '{print $1}')"
DMG_SHA="$(awk '{print $1}' "${DMG_PATH}.sha256")"
ZIP_SHA="$(awk '{print $1}' "${ZIP_PATH}.sha256")"

echo ""
echo "================================================================"
echo "打包完成！产物位于：$OUTPUT_DIR"
echo "  - DMG: $(basename "$DMG_PATH") ($DMG_SIZE)"
echo "         SHA256: $DMG_SHA"
echo "  - ZIP: $(basename "$ZIP_PATH") ($ZIP_SIZE)"
echo "         SHA256: $ZIP_SHA"
echo "  - 校验清单: $(basename "$SHA_FILE")"
echo "================================================================"
echo ""
echo "👇 可直接复制到微信/飞书内测群的发版公告文案："
echo "----------------------------------------------------------------"
cat <<EOF
🚀 Agent Pulse v${VERSION}（macOS 14+ / ${ARCH_TAG}）内测包来啦！

这是一款原生 macOS 顶部灵动刘海 + 桌面小组件，专门用来实时盯着 Codex & Antigravity：
✅ 顶部刘海实时显示执行中任务数 + 5h/周剩余额度
✅ AI 卡在待审批/待确认或任务跑完时，刘海弹窗 + 系统通知提醒，点击一键跳回处理
✅ 自动估算当前额度还能用多久，提前预警降量或切模型
🔒 100% 本地只读开源，不上传对话，不碰登录 Token

📦 1 分钟安装步骤：
1）下载群里的 $(basename "$DMG_PATH")（或 ZIP），把「Agent Pulse.app」拖进「应用程序（Applications）」；
2）首次打开如果 macOS 提示“已损坏”或“无法验证开发者”（个人开源暂无 Apple 公证），打开「终端」粘贴下面这行回车放行即可：
   xattr -cr "/Applications/Agent Pulse.app"
3）双击打开即可使用！想先看效果可以直接按 ⌘D 切换演示模式。

📌 额度同步前置：
- Codex：本机已登录 Codex CLI / App 即可自动同步
- Antigravity：任务状态开箱即用；如需同步百分比额度，需安装并登录官方 agy CLI（>= 1.5.22）

🐛 反馈方式：
遇到任何问题直接群里带截图反馈${REPO_URL:+，或在 GitHub 提 Issue：$REPO_URL}；
如需排查额度同步问题，可在终端运行脱敏自检并把输出发群里（不会打印任何对话内容）：
"/Applications/Agent Pulse.app/Contents/MacOS/AgentPulse" --check
EOF
echo "----------------------------------------------------------------"
