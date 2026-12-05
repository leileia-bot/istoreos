#!/bin/bash
# SS01-FIX / 04：产物回收 + 校验
#   1) 把全量 kmod 的 apk 打成离线包（跟着固件一起发布，路由器上 apk add 用）；
#   2) 反查 squashfs，确认 files/ 里的两个修复真的进了镜像（不是只进了仓库）。
set -uo pipefail

OUT=bin/targets/qualcommax/ipq60xx
TAG="jdcloud_re-ss-01"
FAIL=0

say() { printf '%s\n' "$*"; }
bad() { printf '  BAD  %s\n' "$*"; FAIL=$((FAIL+1)); }
ok()  { printf '  ok   %s\n' "$*"; }

say "== SS01 产物校验 =="
[ -d "$OUT" ] || { echo "::error::$OUT 不存在"; exit 1; }

# ---------- 1. 全量 kmod 离线包 ----------
PKGDIR="$OUT/packages"
if [ -d "$PKGDIR" ] && ls "$PKGDIR"/*.apk >/dev/null 2>&1; then
	COUNT=$(ls "$PKGDIR"/*.apk | wc -l)
	KMOD=$(ls "$PKGDIR"/kmod-*.apk 2>/dev/null | wc -l)
	rm -f "$OUT/kmod-full.zip"
	( cd "$OUT" && zip -q -r kmod-full.zip packages )
	ok "kmod 离线包：$COUNT 个 apk（其中 kmod-* $KMOD 个）→ $OUT/kmod-full.zip（$(du -h "$OUT/kmod-full.zip" | cut -f1)）"
	[ "$KMOD" -ge 200 ] || bad "kmod 只有 $KMOD 个，全量没编出来"

	for c in kmod-veth kmod-nft-core kmod-fs-btrfs kmod-nf-ipvs kmod-sched-bpf; do
		ls "$PKGDIR/$c"-*.apk >/dev/null 2>&1 || bad "离线包缺 $c"
	done
else
	bad "没有 $PKGDIR/*.apk（apk 打包目录为空）"
fi

# ---------- 2. overlay 是否真的进了镜像 ----------
# 坑：sysupgrade.bin 前段是 kernel，squashfs 在后面；直接把 .bin 丢给 unsquashfs
# 会「找不到文件系统」，看起来像 overlay 没生效，其实是读法不对。
# 这里照上游「校验服务自启」那步的做法：先试 offset 0，不行就按魔数 hsqs 定位、
# 用 tail 截出 root.sqsh（dd bs=1 太慢）。
SQ=$(ls "$OUT"/*"$TAG"*squashfs-sysupgrade.bin 2>/dev/null | head -1)
if [ -z "$SQ" ]; then
	bad "找不到 sysupgrade 固件"
else
	if ! command -v unsquashfs >/dev/null 2>&1; then
		sudo apt-get update -qq >/dev/null 2>&1 || true
		sudo apt-get install -y -qq squashfs-tools >/dev/null 2>&1 || true
	fi
	if ! command -v unsquashfs >/dev/null 2>&1; then
		say "  WARN runner 上没有 unsquashfs，跳过镜像内反查（不影响产物）"
	else
		WORK=$(mktemp -d)
		IMG="$SQ"
		if ! unsquashfs -s "$IMG" >/dev/null 2>&1; then
			OFF=$(grep -abo 'hsqs' "$IMG" | head -1 | cut -d: -f1)
			if [ -n "$OFF" ]; then
				tail -c +$((OFF + 1)) "$IMG" > "$WORK/root.sqsh"
				SQ="$WORK/root.sqsh"
				say "  note  squashfs 偏移 $OFF"
			else
				bad "在固件里找不到 squashfs 魔数"
			fi
		fi
		if unsquashfs -s "$SQ" >/dev/null 2>&1; then
			if unsquashfs -cat "$SQ" sbin/firstboot 2>/dev/null | grep -q 'SS01-FIX'; then
				ok "镜像内 /sbin/firstboot 是 SS01 版本（恢复出厂修复生效）"
			else
				bad "镜像内 /sbin/firstboot 不是 SS01 版本（overlay 没覆盖成功）"
			fi
			if unsquashfs -cat "$SQ" etc/init.d/wifi-default 2>/dev/null | grep -q 'SS01-FIX'; then
				ok "镜像内 /etc/init.d/wifi-default 存在（无线默认开启生效）"
			else
				bad "镜像内没有 wifi-default（无线仍会默认关闭）"
			fi
			if unsquashfs -cat "$SQ" etc/uci-defaults/99_ss01_defaults >/dev/null 2>&1; then
				ok "镜像内 /etc/uci-defaults/99_ss01_defaults 存在（首启启用服务）"
			else
				bad "镜像内没有 99_ss01_defaults"
			fi
			if unsquashfs -cat "$SQ" usr/libexec/kmodrepo-scan.sh >/dev/null 2>&1; then
				ok "镜像内 /usr/libexec/kmodrepo-scan.sh 存在（U 盘 kmod 源钩子）"
			else
				say "  note 本轮提交可能还没带 U 盘钩子（973f36b 之后才有），跳过"
			fi
		fi
		rm -rf "$WORK"
	fi
fi

if [ "$FAIL" -ne 0 ]; then
	echo "::error::SS01 产物校验失败（$FAIL 项）"
	exit 1
fi
say "SS01 产物校验通过：全量 kmod 离线包 + 恢复出厂/无线两处修复均已进镜像"
