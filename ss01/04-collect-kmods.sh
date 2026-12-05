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
SQ=$(ls "$OUT"/*"$TAG"*squashfs-sysupgrade.bin 2>/dev/null | head -1)
if [ -z "$SQ" ]; then
	bad "找不到 sysupgrade 固件"
else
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
		ok "镜像内 /etc/uci-defaults/99_ss01_defaults 存在（首启会启用服务）"
	else
		bad "镜像内没有 99_wifi_default"
	fi
fi

if [ "$FAIL" -ne 0 ]; then
	echo "::error::SS01 产物校验失败（$FAIL 项）"
	exit 1
fi
say "SS01 产物校验通过：全量 kmod 离线包 + 恢复出厂/无线两处修复均已进镜像"
