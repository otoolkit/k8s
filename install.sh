#!/usr/bin/env bash
#
# k8stoolbox 一键安装 / 卸载。
#
# 用法：
#   本地（离线，克隆/拷贝仓库后）：
#     ./install.sh
#   在线一键（拉最新 Release，校验 SHA256 后安装）：
#     curl -fsSL https://raw.githubusercontent.com/yi-nology/k8stoolbox/main/install.sh | bash
#
# 选项：
#   --prefix DIR     安装位置（默认 ~/.local/share/k8stoolbox）
#   --link-dir DIR   可执行软链目录（默认 ~/.local/bin）
#   --yes, -y        不询问（脚本/CI 用）
#   --uninstall      卸载（删软链与安装目录）
#
# 说明：
#   - 配置文件 PREFIX/config 不会被覆盖（tar 包里本来就没有它）。
#   - 校验和用 shasum（macOS）或 sha256sum（Linux），都没有则拒绝在线安装。
set -euo pipefail

NAME="k8stoolbox"
REPO="yi-nology/k8stoolbox"
PREFIX="${HOME}/.local/share/${NAME}"
LINK_DIR="${HOME}/.local/bin"
ASSUME_YES=0
DO_UNINSTALL=0

usage() {
  cat <<EOF
Usage: install.sh [--prefix DIR] [--link-dir DIR] [--yes] [--uninstall]

  --prefix DIR     install location (default: ~/.local/share/${NAME})
  --link-dir DIR   symlink directory   (default: ~/.local/bin)
  --yes, -y        no prompts
  --uninstall      remove symlinks and install dir
  -h, --help       this help
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --prefix)
      shift
      [ -n "${1:-}" ] || { echo "install.sh: --prefix needs a value" >&2; exit 2; }
      PREFIX=$1
      ;;
    --prefix=*) PREFIX=${1#*=} ;;
    --link-dir)
      shift
      [ -n "${1:-}" ] || { echo "install.sh: --link-dir needs a value" >&2; exit 2; }
      LINK_DIR=$1
      ;;
    --link-dir=*) LINK_DIR=${1#*=} ;;
    --yes | -y) ASSUME_YES=1 ;;
    --uninstall) DO_UNINSTALL=1 ;;
    -h | --help) usage; exit 0 ;;
    *)
      echo "install.sh: unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

# 脚本从仓库内运行时（./install.sh 或 bash install.sh），能定位到源码；管道执行时不能。
SRC_DIR=""
_self=${BASH_SOURCE[0]:-}
if [ -n "$_self" ] && [ -f "$_self" ]; then
  _dir=$(cd -P "$(dirname "$_self")" &>/dev/null && pwd)
  if [ -x "$_dir/bin/$NAME" ] || [ -f "$_dir/bin/$NAME" ]; then
    SRC_DIR=$_dir
  fi
fi

confirm() {
  # confirm PROMPT —— y/n；--yes 直接过；非交互且没 --yes 时拒绝（rc 3）
  local __p=${1:-continue?} __a=""
  if [ "$ASSUME_YES" -eq 1 ]; then
    return 0
  fi
  if [ ! -t 0 ]; then
    echo "install.sh: 非交互环境，请加 --yes" >&2
    return 3
  fi
  printf '%s [y/N] ' "$__p"
  read -r __a
  case "$__a" in
    y | Y | yes | YES) return 0 ;;
    *) return 1 ;;
  esac
}

sha256_of() {
  # sha256_of FILE —— 输出摘要；两种工具都没有时返回 1
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  elif command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    return 1
  fi
}

fetch() {
  # fetch URL DEST —— curl 优先，wget 兜底
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$1" -o "$2"
  elif command -v wget >/dev/null 2>&1; then
    wget -qO "$2" "$1"
  else
    echo "install.sh: 需要 curl 或 wget" >&2
    return 1
  fi
}

# ---------- 卸载 ----------
if [ "$DO_UNINSTALL" -eq 1 ]; then
  confirm "卸载 ${NAME}（删除 $LINK_DIR/$NAME 与 ${PREFIX}）?" || {
    echo "已取消" >&2
    exit 1
  }
  rm -f "$LINK_DIR/$NAME"
  case "$PREFIX" in
    "" | "/" | "$HOME" | "/usr" | "/usr/local" | "/opt")
      echo "install.sh: 拒绝删除可疑目录: '$PREFIX'" >&2
      exit 3
      ;;
  esac
  rm -rf "$PREFIX"
  echo "已卸载 ${NAME}"
  exit 0
fi

# ---------- 安装 ----------
# STAGE        = 源码树位置（本地仓库或解包结果）——只读，绝不能进清理逻辑
# DOWNLOAD_DIR = 在线下载的临时目录——退出时唯一允许删除的路径
# （历史教训：曾把本地仓库赋给 STAGE 并在 trap 里 rm，直接删掉了整个工程）
STAGE=""
DOWNLOAD_DIR=""
cleanup() {
  if [ -n "${DOWNLOAD_DIR:-}" ] && [ -d "$DOWNLOAD_DIR" ]; then
    # 双保险：疑似源码目录（有 .git 或 bin/）一律不删
    if [ -e "$DOWNLOAD_DIR/.git" ] || [ -e "$DOWNLOAD_DIR/bin" ]; then
      echo "install.sh: 拒绝清理疑似源码目录: $DOWNLOAD_DIR" >&2
      return 0
    fi
    rm -rf "$DOWNLOAD_DIR"
  fi
}
trap cleanup EXIT

if [ -n "$SRC_DIR" ]; then
  echo "==> 从本地仓库安装: ${SRC_DIR}（离线）"
  STAGE=$SRC_DIR
else
  echo "==> 在线安装: 拉取 ${REPO} 最新 Release"
  if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
    echo "install.sh: 在线安装需要 curl 或 wget；离线环境请先克隆仓库再运行 ./install.sh" >&2
    exit 3
  fi
  if ! command -v shasum >/dev/null 2>&1 && ! command -v sha256sum >/dev/null 2>&1; then
    echo "install.sh: 没有 shasum/sha256sum，拒绝在线安装（无法校验）" >&2
    exit 3
  fi

  DOWNLOAD_DIR=$(mktemp -d "${TMPDIR:-/tmp}/k8stoolbox-install.XXXXXX")
  STAGE=$DOWNLOAD_DIR

  # 最新 release：解析 API 拿 tag 与 tar 包/校验和 URL
  _api=$(mktemp "${TMPDIR:-/tmp}/k8stoolbox-api.XXXXXX")
  if ! fetch "https://api.github.com/repos/${REPO}/releases/latest" "$_api"; then
    echo "install.sh: 拉取 release 元数据失败（网络或限流）" >&2
    rm -f "$_api"
    exit 4
  fi
  _tag=$(sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' "$_api" | head -1)
  _tar_url=$(grep -o '"browser_download_url": *"[^"]*\.tar\.gz"' "$_api" | head -1 | sed 's/.*"\(http[^"]*\)".*/\1/')
  _sum_url=$(grep -o '"browser_download_url": *"[^"]*SHA256SUMS"' "$_api" | head -1 | sed 's/.*"\(http[^"]*\)".*/\1/')
  rm -f "$_api"
  if [ -z "$_tag" ] || [ -z "$_tar_url" ] || [ -z "$_sum_url" ]; then
    echo "install.sh: 解析 release 失败（${REPO} 可能还没有 Release）" >&2
    exit 4
  fi
  echo "    版本 $_tag"

  _tar="$STAGE/pkg.tar.gz"
  _sum="$STAGE/SHA256SUMS"
  fetch "$_tar_url" "$_tar" || { echo "install.sh: 下载 tar 包失败" >&2; exit 4; }
  fetch "$_sum_url" "$_sum" || { echo "install.sh: 下载校验和失败" >&2; exit 4; }

  # 只校验这一个文件（SUMS 里还有别的条目时按名字匹配）
  _want=$(awk -v f="$(basename "$_tar")" '$2 ~ f "$" {print $1; exit}' "$_sum")
  if [ -z "$_want" ]; then
    _want=$(awk '{print $1; exit}' "$_sum")
  fi
  _got=$(sha256_of "$_tar") || {
    echo "install.sh: 没有 shasum/sha256sum，无法校验" >&2
    exit 3
  }
  if [ "$_want" != "$_got" ]; then
    echo "install.sh: SHA256 校验失败（期望 ${_want}，实际 ${_got}）" >&2
    exit 5
  fi
  echo "    SHA256 校验通过"

  mkdir -p "$STAGE/x"
  tar -xzf "$_tar" -C "$STAGE/x"
  # tar 包顶层是 <name>-<ver>/，找到含 bin/ 的那层
  _inner=$(find "$STAGE/x" -maxdepth 2 -type d -name bin | head -1)
  if [ -z "$_inner" ]; then
    echo "install.sh: 包结构异常（找不到 bin/）" >&2
    exit 5
  fi
  STAGE=$(dirname "$_inner")
fi

# 确认要装的东西在
if [ ! -f "$STAGE/bin/$NAME" ]; then
  echo "install.sh: 源里没有 bin/$NAME" >&2
  exit 3
fi

echo "==> 安装到 $PREFIX"
if [ -d "$PREFIX" ]; then
  confirm "覆盖已存在的 $PREFIX?（config 会保留）" || {
    echo "已取消" >&2
    exit 1
  }
fi
mkdir -p "$PREFIX"
# 只换代码目录，其余（config 等）原样保留
rm -rf "${PREFIX:?}/bin" "${PREFIX:?}/lib" "${PREFIX:?}/commands" "${PREFIX:?}/ext" \
  "$PREFIX/plugins" "$PREFIX/vendor" "$PREFIX/tests" "$PREFIX/docs"
for _d in bin lib commands ext plugins vendor tests docs; do
  if [ -d "$STAGE/$_d" ]; then
    cp -R "$STAGE/$_d" "$PREFIX/"
  fi
done
for _f in Makefile README.md AGENTS.md VERSION config.example \
  .shellcheckrc .shellkit-manifest; do
  if [ -f "$STAGE/$_f" ]; then
    cp "$STAGE/$_f" "$PREFIX/"
  fi
done
chmod +x "$PREFIX/bin/$NAME" 2>/dev/null || true

# 配置：没有就从模板建一份
if [ ! -f "$PREFIX/config" ] && [ -f "$PREFIX/config.example" ]; then
  cp "$PREFIX/config.example" "$PREFIX/config"
  echo "    已生成配置: $PREFIX/config（按需修改）"
fi

echo "==> 软链 $LINK_DIR/$NAME"
mkdir -p "$LINK_DIR"
# link-dir 在 prefix 里面时，链接目标就是链接本身 → 跳过（二进制已就位）
if [ "$(cd "$(dirname "$LINK_DIR/$NAME")" && pwd)/$(basename "$LINK_DIR/$NAME")" = "$PREFIX/bin/$NAME" ]; then
  echo "    跳过（$LINK_DIR 已在安装目录内，二进制已就位）"
else
  ln -sfn "$PREFIX/bin/$NAME" "$LINK_DIR/$NAME"
fi

# PATH 提示
case ":$PATH:" in
  *":$LINK_DIR:"*) ;;
  *)
    echo "    提示: $LINK_DIR 不在 PATH，加入后可直接敲 ${NAME}："
    echo "      export PATH=\"$LINK_DIR:\$PATH\""
    ;;
esac

# 冒烟：装完立刻自证
if ! "$LINK_DIR/$NAME" --version >/dev/null 2>&1; then
  echo "install.sh: 安装后自检失败（$LINK_DIR/$NAME --version）" >&2
  exit 1
fi

echo ""
echo "${NAME} 安装完成 ✓"
echo "  下一步:"
echo "    ${NAME} doctor     # 工具链自检"
echo "    ${NAME} llms       # AI 参考文档"
echo "    ${NAME}            # 交互式菜单（需终端）"
exit 0
