#!/bin/sh
# SS01-FIX: U 盘 kmod 离线仓扫描
#
# 用途：把 U 盘（或任意已挂载盘）里 `kmods/` 目录下的 *.apk 登记成本地 apk 源，
# 这样在路由器上直接 `apk add <包名>` 就能装全量 kmod 离线包里的东西，
# 不用把包拷进 overlay，也不用手写路径。
#
# 目录约定（任选其一，按顺序命中第一个）：
#   /mnt/*/kmods/*.apk
#   /overlay/kmodrepo/packages/*.apk      （手动解压 kmod-full.zip 的位置）
#
# 关键约束：apk 只要有一个源更新失败，`apk update` 就返回非 0，
# 而市面上 .run 安装脚本基本第一步就是 apk update。
# 所以这里登记后立刻验证，验证不过就把源撤掉再 update 一次，绝不留坏源。

LIST=/etc/apk/repositories.d/50-usb-kmods.list
CANDS="/overlay/kmodrepo/packages"

find_repo() {
	local d
	# 先看手动解压位
	for d in $CANDS; do
		[ -d "$d" ] && ls "$d"/*.apk >/dev/null 2>&1 && { echo "$d"; return 0; }
	done
	# 再扫挂载点
	for d in /mnt/*; do
		[ -d "$d/kmods" ] || continue
		ls "$d/kmods"/*.apk >/dev/null 2>&1 && { echo "$d/kmods"; return 0; }
	done
	return 1
}

drop_repo() {
	[ -f "$LIST" ] || return 0
	rm -f "$LIST"
	apk update >/dev/null 2>&1
	logger -t usb-kmodrepo "已撤销本地 kmod 源"
}

repo=$(find_repo) || { drop_repo; exit 0; }

# 已经是这个源就不重复 update
if [ -f "$LIST" ] && [ "$(cat "$LIST" 2>/dev/null)" = "$repo" ]; then
	exit 0
fi

echo "$repo" > "$LIST"
if apk update >/dev/null 2>&1; then
	N=$(ls "$repo"/*.apk 2>/dev/null | wc -l)
	logger -t usb-kmodrepo "本地 kmod 源已启用：$repo（$N 个包）"
	echo "kmodrepo ready: $repo ($N apk)" >&2
	exit 0
fi

rm -f "$LIST"
apk update >/dev/null 2>&1
logger -t usb-kmodrepo "本地源无法使用，已撤销：$repo"
exit 1
