#!/usr/bin/env bash
#
# build-image-dtb.sh
#
# 使用 Google AOSP 最新 Clang 预编译工具链，编译指定机型的
# arch/arm64/boot/Image-dtb。只产出 Image-dtb，不做 AnyKernel 打包。
#
# 用法:
#   ./build-image-dtb.sh <raphael|cepheus|crux|all> [选项]
#
# 选项:
#   -j <N>                 并行任务数（默认 nproc）
#   --clang-version <ver>  指定 clang 版本，如 clang-r547379 / r547379 / 547379
#                          默认从 AOSP main 分支取最新版本
#   --print-version        只打印将要使用的 clang 版本并退出
#   --clean                编译前删除所选机型的 out/<device>
#   -h, --help             显示帮助
#
# 产物:
#   dist/<device>/Image-dtb
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

DEVICES=(raphael cepheus crux)
ARCH=arm64
TARGET=Image-dtb
CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"
CLANG_TRIPLE="${CLANG_TRIPLE:-aarch64-linux-gnu-}"
CLANG_REPO="https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86"
TOOLCHAIN_ROOT="$ROOT/toolchains"
OUT_ROOT="$ROOT/out"
DIST_ROOT="$ROOT/dist"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 4)}"
CLANG_VERSION="${CLANG_VERSION:-}"
CLANG_URL="${CLANG_URL:-}"
CLANG_DIR=""
CLANG_VERSION_ARG=0
CLANG_URL_ARG=0
CLEAN=0
PRINT_VERSION=0
PREPARE=0
TARGETS=()

log() { printf '\033[1;34m==>\033[0m %s\n' "$*" >&2; }
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
	cat <<'EOF'
用法:
  ./build-image-dtb.sh <raphael|cepheus|crux|all> [选项]

选项:
  -j <N>                 并行任务数（默认 nproc）
  --clang-version <ver>  指定 clang 版本，如 clang-r547379 / r547379 / 547379
                         默认从 AOSP main 分支取最新版本
  --clang-url <url>      直接使用指定 tarball URL 作为工具链
                         （如 ZyCromerZ Clang 的 GitHub Release 包）
  --print-version        只打印将要使用的 clang 版本并退出
  --download-toolchain   只下载/解压工具链并退出
  --clean                编译前删除所选机型的 out/<device>
  -h, --help             显示帮助

产物:
  dist/<device>/Image-dtb
EOF
}

normalize_version() {
	case "$1" in
		clang-r*) echo "$1" ;;
		r[0-9]*)  echo "clang-$1" ;;
		[0-9]*)   echo "clang-r$1" ;;
		*)        echo "$1" ;;
	esac
}

latest_clang_version() {
	local body
	body="$(curl -fsSL --retry 3 --retry-all-errors --max-time 30 \
		"${CLANG_REPO}/+/refs/heads/main/?format=JSON")" || return 1
	printf '%s\n' "$body" \
		| sed "1s/)]}'//" \
		| grep -o '"clang-r[0-9]*"' \
		| tr -d '"' \
		| sort -V \
		| tail -n 1
}

archive_ext() {
	case "$1" in
		*.tar.gz|*.tgz)  echo ".tar.gz" ;;
		*.tar.xz|*.txz)  echo ".tar.xz" ;;
		*.tar.bz2|*.tbz2) echo ".tar.bz2" ;;
		*)               echo ".tar.gz" ;;
	esac
}

toolchain_name_from_url() {
	local base="${1##*/}"
	base="${base%.tar.gz}"
	base="${base%.tgz}"
	base="${base%.tar.xz}"
	base="${base%.txz}"
	base="${base%.tar.bz2}"
	base="${base%.tbz2}"
	printf '%s' "${base//[^A-Za-z0-9._-]/_}"
}

ensure_toolchain() {
	local ver="$1"
	local dir="$TOOLCHAIN_ROOT/$ver"
	local tgz url

	if [[ -n "$CLANG_URL" ]]; then
		tgz="$TOOLCHAIN_ROOT/${ver}$(archive_ext "$CLANG_URL")"
		url="$CLANG_URL"
	else
		tgz="$TOOLCHAIN_ROOT/${ver}.tar.gz"
		url="${CLANG_REPO}/+archive/refs/heads/main/${ver}.tar.gz"
	fi

	if [[ -x "$dir/bin/clang" ]]; then
		CLANG_DIR="$dir"
		log "复用工具链: $dir"
		return
	fi

	mkdir -p "$TOOLCHAIN_ROOT"

	if [[ ! -s "$tgz" ]]; then
		log "下载工具链: $url"
		curl -fL --retry 3 --retry-all-errors -o "${tgz}.part" "$url"
		mv -f "${tgz}.part" "$tgz"
	fi

	log "解压工具链到: $dir"
	local tmp="${dir}.tmp.$$"
	rm -rf "$tmp"
	mkdir -p "$tmp"
	tar -xf "$tgz" -C "$tmp"

	if [[ ! -x "$tmp/bin/clang" ]]; then
		local found root
		found="$(find "$tmp" -maxdepth 4 -type f -path '*/bin/clang' | head -n 1)"
		[[ -n "$found" ]] || die "压缩包内没有 bin/clang"
		root="$(dirname "$(dirname "$found")")"
		if [[ "$root" != "$tmp" ]]; then
			shopt -s dotglob nullglob
			mv "$root"/* "$tmp"/ 2>/dev/null || true
			shopt -u dotglob nullglob
			rmdir "$root" 2>/dev/null || true
		fi
	fi

	rm -rf "$dir"
	mv "$tmp" "$dir"

	[[ -x "$dir/bin/clang" ]] || die "工具链解压异常，缺少 $dir/bin/clang"
	[[ -x "$dir/bin/ld.lld" ]] || die "工具链缺少 bin/ld.lld"
	[[ -x "$dir/bin/llvm-ar" ]] || die "工具链缺少 bin/llvm-ar"
	CLANG_DIR="$dir"
}

export_toolchain_env() {
	export PATH="$CLANG_DIR/bin:$PATH"
	export ARCH="$ARCH"
	export CROSS_COMPILE
	export CLANG_TRIPLE
}

# 必须通过 make 命令行传入：4.14 的 Makefile 用 "CC = $(CROSS_COMPILE)gcc"
# 无条件赋值，环境变量会被覆盖。
if command -v ccache >/dev/null 2>&1; then
	CC_CMD="ccache clang"
	HOSTCC_CMD="ccache gcc"
	export CCACHE_DIR="${CCACHE_DIR:-$HOME/.cache/ccache}"
	mkdir -p "$CCACHE_DIR"
else
	CC_CMD="clang"
	HOSTCC_CMD="gcc"
fi

MAKE_TOOL_ARGS=(
	CC="$CC_CMD"
	LD=ld.lld
	AR=llvm-ar
	NM=llvm-nm
	OBJCOPY=llvm-objcopy
	OBJDUMP=llvm-objdump
	STRIP=llvm-strip
	HOSTCC="$HOSTCC_CMD"
	HOSTCXX=g++
	CROSS_COMPILE="$CROSS_COMPILE"
	CLANG_TRIPLE="$CLANG_TRIPLE"
)

preflight() {
	local t
	for t in make curl tar gcc flex bison bc; do
		command -v "$t" >/dev/null 2>&1 || die "缺少依赖: $t"
	done
	if ! command -v "${CROSS_COMPILE}as" >/dev/null 2>&1; then
		die "缺少 ${CROSS_COMPILE}as。该内核 Makefile 强制 -no-integrated-as，需要 aarch64 binutils:
    sudo apt install binutils-aarch64-linux-gnu"
	fi
}

build_one() {
	local dev="$1"
	local out="$OUT_ROOT/$dev"
	local dist="$DIST_ROOT/$dev"
	local img="$out/arch/arm64/boot/$TARGET"

	[[ -f "$ROOT/arch/arm64/configs/${dev}_defconfig" ]] \
		|| die "找不到 defconfig: arch/arm64/configs/${dev}_defconfig"

	if [[ "$CLEAN" -eq 1 ]]; then
		log "[$dev] 清理 $out"
		rm -rf "$out"
	fi

	mkdir -p "$out" "$dist"

	log "[$dev] defconfig"
	make -C "$ROOT" ARCH="$ARCH" O="$out" "${MAKE_TOOL_ARGS[@]}" "${dev}_defconfig"

	log "[$dev] 编译 $TARGET (-j$JOBS)"
	if ! make -C "$ROOT" ARCH="$ARCH" O="$out" "${MAKE_TOOL_ARGS[@]}" -j"$JOBS" "$TARGET" 2>&1 \
		| tee "$out/build.log"; then
		die "[$dev] 编译失败，日志: $out/build.log"
	fi

	[[ -f "$img" ]] || die "[$dev] 未生成 $img"

	cp -f "$img" "$dist/$TARGET"
	log "[$dev] 输出: $dist/$TARGET ($(du -h "$img" | cut -f1))"
}

# ---- 参数解析 ----
while [[ $# -gt 0 ]]; do
	case "$1" in
		-j)
			[[ $# -ge 2 ]] || die "-j 需要一个数字参数"
			JOBS="$2"
			shift 2
			;;
		-j*)
			JOBS="${1#-j}"
			shift
			;;
		--clang-version)
			[[ $# -ge 2 ]] || die "--clang-version 需要一个版本参数"
			CLANG_VERSION="$(normalize_version "$2")"
			CLANG_VERSION_ARG=1
			shift 2
			;;
		--clang-url)
			[[ $# -ge 2 ]] || die "--clang-url 需要一个 URL"
			CLANG_URL="$2"
			CLANG_URL_ARG=1
			shift 2
			;;
		--print-version)
			PRINT_VERSION=1
			shift
			;;
		--download-toolchain)
			PREPARE=1
			shift
			;;
		--clean)
			CLEAN=1
			shift
			;;
		-h|--help)
			usage
			exit 0
			;;
		all)
			TARGETS=("${DEVICES[@]}")
			shift
			;;
		raphael|cepheus|crux)
			TARGETS+=("$1")
			shift
			;;
		*)
			die "未知参数: $1（-h 查看用法）"
			;;
	esac
done

if [[ "$PRINT_VERSION" -eq 0 && "$PREPARE" -eq 0 && ${#TARGETS[@]} -eq 0 ]]; then
	die "缺少机型参数（raphael / cepheus / crux / all）"
fi

if [[ "$CLANG_URL_ARG" -eq 1 && "$CLANG_VERSION_ARG" -eq 1 ]]; then
	die "--clang-url 与 --clang-version 不能同时指定"
fi

if [[ -n "$CLANG_URL" ]]; then
	CLANG_VERSION="$(toolchain_name_from_url "$CLANG_URL")"
	[[ -n "$CLANG_VERSION" ]] || die "无法从 URL 推导工具链名称"
elif [[ -z "$CLANG_VERSION" ]]; then
	log "查询 AOSP main 最新 Clang 版本"
	CLANG_VERSION="$(latest_clang_version)" \
		|| die "无法获取最新 Clang 版本，请用 --clang-version 指定"
	[[ -n "$CLANG_VERSION" ]] || die "未解析到 Clang 版本，请用 --clang-version 指定"
	CLANG_VERSION="$(normalize_version "$CLANG_VERSION")"
else
	CLANG_VERSION="$(normalize_version "$CLANG_VERSION")"
fi

if [[ "$PRINT_VERSION" -eq 1 ]]; then
	echo "$CLANG_VERSION"
	exit 0
fi

if [[ "$PREPARE" -eq 1 ]]; then
	local_tools="curl tar"
	for t in $local_tools; do
		command -v "$t" >/dev/null 2>&1 || die "缺少依赖: $t"
	done
	ensure_toolchain "$CLANG_VERSION"
	log "工具链已准备: $CLANG_DIR"
	exit 0
fi

preflight
ensure_toolchain "$CLANG_VERSION"
export_toolchain_env

log "工具链: $CLANG_DIR"
"$CLANG_DIR/bin/clang" --version | head -n 1
if command -v ccache >/dev/null 2>&1; then
	log "ccache: 已启用 (CCACHE_DIR=$CCACHE_DIR)"
else
	log "ccache: 未安装，使用直接编译"
fi

for dev in "${TARGETS[@]}"; do
	build_one "$dev"
done

echo
if command -v ccache >/dev/null 2>&1; then
	log "ccache 统计"
	ccache -s >&2 || true
fi

log "全部完成"
for dev in "${TARGETS[@]}"; do
	ls -lh "$DIST_ROOT/$dev/$TARGET" 2>/dev/null || true
done
