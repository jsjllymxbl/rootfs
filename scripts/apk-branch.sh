#!/usr/bin/env bash
# 输出实际 apk 分支：显式值原样返回；为空时按 minirootfs 版本落成 vX.Y。
set -euo pipefail
SRC_DIR=${SRC_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)}
ARCH=${ARCH:-armv7}
MIRROR=${MIRROR:-https://dl-cdn.alpinelinux.org/alpine}
TARBALL=${TARBALL:-}
APK_BRANCH=${APK_BRANCH:-}

branch_from_version() {
	local v=$1 major rest
	major=${v%%.*}; rest=${v#*.}
	printf 'v%s.%s\n' "$major" "${rest%%.*}"
}

if [ -n "$APK_BRANCH" ]; then
	printf '%s\n' "$APK_BRANCH"
	exit 0
fi

if [ -z "$TARBALL" ]; then
	if yaml=$(curl -fsSL --max-time 10 "$MIRROR/latest-stable/releases/$ARCH/latest-releases.yaml" 2>/dev/null); then
		ver=$(printf '%s\n' "$yaml" | awk '/^[[:space:]]*-[[:space:]]*$/{if(ok && v!="" && !found){print v; found=1} ok=0; v=""; next} /^[[:space:]]*flavor: alpine-minirootfs/{ok=1} /^[[:space:]]*version:/{v=$2} END{if(ok && v!="" && !found)print v}')
		[ -n "$ver" ] && branch_from_version "$ver" && exit 0
	fi
	TARBALL=$(ls -1 "$SRC_DIR"/alpine-minirootfs-*-"$ARCH".tar.gz 2>/dev/null | sort -V | tail -1 || true)
fi

base=$(basename "$TARBALL")
ver=${base#alpine-minirootfs-}
[ "$ver" != "$base" ] || { printf 'ERROR: 无法推导 apk 分支\n' >&2; exit 1; }
branch_from_version "${ver%%-*}"
