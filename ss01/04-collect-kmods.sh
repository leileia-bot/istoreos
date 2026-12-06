#!/bin/bash
# SS01-FIX / 04：产物回收 + 加固校验
#
# 校验原则：不认「文件存在」，只认「字节相同 + 权限相同 + 语义关键点还在」。
#   1) 全量 kmod 离线包：数量、zip CRC、packages.adb 索引、版本与镜像内核一致
#   2) overlay：ss01/files 里每个文件与镜像内逐字节 cmp + 权限位比对
#   3) 语义断言：两处修复的关键代码点必须在（防「文件名对、内容是旧版」）
#   4) 内核特性：读 Kbuild 真正编译用的 .config，不是顶层 .config
#   5) manifest：全量 kmod 真的进了包列表
set -uo pipefail

OUT=bin/targets/qualcommax/ipq60xx
TAG="jdcloud_re-ss-01"
SRC=ss01/files
FAIL=0
WARN=0

say() { printf '%s\n' "$*"; }
bad() { printf '  BAD  %s\n' "$*"; FAIL=$((FAIL + 1)); }
warn() { printf '  WARN %s\n' "$*"; WARN=$((WARN + 1)); }
ok() { printf '  ok   %s\n' "$*"; }

say "== SS01 产物校验（加固版）=="
[ -d "$OUT" ] || {
	echo "::error::$OUT 不存在"
	exit 1
}
[ -d "$SRC" ] || {
	echo "::error::$SRC 不存在（overlay 源码丢了）"
	exit 1
}

# ---------- 1. 全量 kmod 离线包 ----------
say "-- 1) kmod 离线包"
PKGDIR="$OUT/packages"
if ! ls "$PKGDIR"/*.apk >/dev/null 2>&1; then
	bad "没有 $PKGDIR/*.apk（apk 打包目录为空）"
else
	COUNT=$(ls "$PKGDIR"/*.apk | wc -l)
	KMOD=$(ls "$PKGDIR"/kmod-*.apk 2>/dev/null | wc -l)
	ZIP="$OUT/kmod-full.zip"
	rm -f "$ZIP"
	(cd "$OUT" && zip -q -r kmod-full.zip packages)
	ok "离线包：$COUNT 个 apk（kmod-* $KMOD 个）→ $ZIP（$(du -h "$ZIP" | cut -f1)）"
	[ "$KMOD" -ge 1000 ] || bad "kmod 只有 $KMOD 个，未达全量（本架构可编约 1500）"

	# zip 自身完整性：CRC 走一遍
	if unzip -tq "$ZIP" >/tmp/ss01-zip.log 2>&1; then
		ok "zip CRC 完整性通过"
	else
		bad "kmod-full.zip CRC 校验失败：$(tail -2 /tmp/ss01-zip.log | tr '\n' ' ')"
	fi

	# 索引：apk v3 的 packages.adb 是二进制 ADB 格式（不是文本，别按行数查），
	# 只校验存在 + 体积合理 + zip 内 apk 条目数与目录一致
	if unzip -l "$ZIP" packages/packages.adb >/dev/null 2>&1; then
		IDXSZ=$(unzip -l "$ZIP" packages/packages.adb | awk '/packages.adb/{print $1}')
		[ "${IDXSZ:-0}" -gt 10000 ] || bad "packages.adb 只有 ${IDXSZ:-0} 字节，索引明显不完整"
		inzip=$(unzip -l "$ZIP" 'packages/*.apk' | grep -c '\.apk$' || true)
		[ "$inzip" -eq "$COUNT" ] || bad "zip 内 apk 条目 $inzip ≠ 目录 $COUNT"
		ok "packages.adb ${IDXSZ} 字节，zip 内 $inzip 个 apk 与目录一致"
	else
		bad "离线包缺 packages/packages.adb（apk 不认本地目录）"
	fi

	# 关键包在位（容器 / 代理 / 文件系统 / eBPF 几条主线）
	for c in kmod-veth kmod-nft-core kmod-nft-tproxy kmod-fs-btrfs kmod-nf-ipvs kmod-sched-bpf; do
		ls "$PKGDIR/$c"-*.apk >/dev/null 2>&1 || bad "离线包缺 $c"
	done

	# 版本核对：apk 版本形如 <内核版本>.<pkgver>-rN（如 6.12.112.6.18.55-r3），
	# 所以只要求「内核版本前缀」一致——.ko 的 vermagic 只认内核版本。
	KVERBASE=$(ls "$PKGDIR"/kmod-*.apk | head -1 | sed -E 's/^.*-([0-9]+\.[0-9]+\.[0-9]+)(\..*|-r[0-9]+)\.apk$/\1/')
	if [ -n "$KVERBASE" ]; then
		BADVER=$(ls "$PKGDIR"/kmod-*.apk | grep -cvE -- "-${KVERBASE}(\.|-r[0-9])" || true)
		[ "$BADVER" -eq 0 ] || bad "$BADVER 个 kmod apk 内核版本前缀不是 $KVERBASE"
		ok "kmod apk 内核版本前缀统一：$KVERBASE"
	fi
fi

# ---------- 2. overlay 逐字节比对 ----------
say "-- 2) overlay 一致性（cmp + 权限）"
SQ=$(ls "$OUT"/*"$TAG"*squashfs-sysupgrade.bin 2>/dev/null | head -1)
[ -n "$SQ" ] || bad "找不到 sysupgrade 固件"
MAP=$(ls "$OUT"/*"$TAG"*.manifest 2>/dev/null | head -1)

PATHS=$(cd "$SRC" && find . -type f | sed 's|^\./||' | sort)
NFILE=$(printf '%s\n' "$PATHS" | grep -c . || true)
[ "$NFILE" -ge 6 ] || bad "overlay 源码只有 $NFILE 个文件，少于预期 6 个"
say "  note  overlay 源码 $NFILE 个文件"

if [ -n "$SQ" ]; then
	# sysupgrade.bin 前段是 kernel，squashfs 在后面：先试 offset 0，失败按 hsqs 定位再截取
	WORK=$(mktemp -d)
	IMG="$SQ"
	if ! unsquashfs -s "$IMG" >/dev/null 2>&1; then
		OFF=$(grep -abo 'hsqs' "$IMG" | head -1 | cut -d: -f1)
		if [ -n "$OFF" ]; then
			tail -c +$((OFF + 1)) "$IMG" >"$WORK/root.sqsh"
			IMG="$WORK/root.sqsh"
			say "  note  squashfs 偏移 $OFF"
		else
			bad "固件里找不到 squashfs 魔数"
			IMG=""
		fi
	fi

	if [ -n "$IMG" ] && unsquashfs -s "$IMG" >/dev/null 2>&1; then
		if unsquashfs -no-progress -d "$WORK/x" "$IMG" $PATHS >/tmp/ss01-extract.log 2>&1; then
			MISS=0
			DIFF=0
			PERM=0
			for p in $PATHS; do
				if [ ! -e "$WORK/x/$p" ]; then
					bad "镜像里没有 /$p"
					MISS=$((MISS + 1))
					continue
				fi
				cmp -s "$SRC/$p" "$WORK/x/$p" || {
					bad "/$p 内容与源码不一致（镜像里是旧版）"
					DIFF=$((DIFF + 1))
					continue
				}
				a=$(stat -c %a "$SRC/$p")
				b=$(stat -c %a "$WORK/x/$p")
				[ "$a" = "$b" ] || {
					bad "/$p 权限 $b ≠ 源码 $a"
					PERM=$((PERM + 1))
				}
			done
			[ $((MISS + DIFF + PERM)) -eq 0 ] && ok "$NFILE 个文件逐字节一致、权限一致"
		else
			bad "unsquashfs 抽取失败：$(tail -2 /tmp/ss01-extract.log | tr '\n' ' ')"
		fi

		# 镜像内模块树 sanity（和实装 kmod 同量级，防止整棵模块树丢失）
		KO=$(unsquashfs -lls "$IMG" 2>/dev/null | grep -c '/lib/modules/.*\.ko$' || true)
		[ "${KO:-0}" -ge 150 ] && ok "镜像内模块树 $KO 个 .ko" || bad "镜像内只有 ${KO:-0} 个 .ko，模块树异常"

		# 镜像内内核版本 vs 离线包版本：装错版本直接 insmod 失败
		IMGVER=$(unsquashfs -lls "$IMG" 2>/dev/null | sed -n 's|.*/lib/modules/\([0-9][^/ ]*\)/.*|\1|p' | head -1)
		if [ -n "$IMGVER" ] && [ -n "${KVERBASE:-}" ]; then
			[ "$IMGVER" = "$KVERBASE" ] && ok "镜像内核 $IMGVER 与离线包 $KVERBASE 严格一致" ||
				bad "镜像内核 $IMGVER 与离线包 $KVERBASE 不一致（装上去全废）"
		fi
	else
		bad "读不出 squashfs 文件系统"
	fi
	rm -rf "$WORK"
fi

# ---------- 3. 语义断言（防旧版内容混进来） ----------
say "-- 3) 修复语义断言"
assert_has() {
	if grep -q -- "$2" "$1"; then
		ok "$3"
	else
		bad "$3（$1 缺「$2」）"
	fi
}
assert_code_not() { # 只看代码行，注释里提到旧做法是允许的（本文件注释就写了一堆）
	if grep -v -E '^[[:space:]]*#' "$1" | grep -q -- "$2"; then
		bad "$3（$1 代码里仍含「$2」）"
	else
		ok "$3"
	fi
}

assert_has "$SRC/sbin/firstboot" '/overlay/.reset' "恢复出厂：写 /overlay/.reset 标记"
assert_has "$SRC/sbin/firstboot" 'mountpoint -q /overlay' "恢复出厂：先判 /overlay 是否真挂载"
assert_code_not "$SRC/sbin/firstboot" 'df -k /' "恢复出厂：运行时不再用 df -k / 反推偏移（旧 bug）"
assert_has "$SRC/etc/init.d/wifi-default" 'START=95' "无线：START=95"
assert_has "$SRC/etc/init.d/wifi-default" 'wifi config' "无线：缺 wireless 时自动生成配置"
assert_has "$SRC/etc/init.d/wifi-default" "country='CN'" "无线：默认国家码 CN"
assert_has "$SRC/etc/init.d/wifi-default" "disabled='0'" "无线：把 radio 打开（disabled=0）"
assert_has "$SRC/etc/init.d/wifi-default" '.wifi-default-done' "无线：一次性标记，避免每次开机改配置"
assert_has "$SRC/etc/uci-defaults/99_ss01_defaults" '/etc/init.d/wifi-default enable' "首启：启用 wifi-default"
assert_has "$SRC/etc/uci-defaults/99_ss01_defaults" '/etc/init.d/usb-kmodrepo enable' "首启：启用 usb-kmodrepo"
assert_has "$SRC/etc/uci-defaults/99_ss01_defaults" '/etc/init.d/wifi-default start' "首启：rcS 列表已展开，需显式 start 一次"
assert_has "$SRC/usr/libexec/kmodrepo-scan.sh" '50-usb-kmods.list' "U 盘源：写 repositories.d 列表"
assert_has "$SRC/usr/libexec/kmodrepo-scan.sh" 'apk update' "U 盘源：登记后立刻 apk update 验证"
assert_has "$SRC/etc/init.d/usb-kmodrepo" 'START=96' "U 盘源：START=96 开机兜底"
assert_has "$SRC/etc/hotplug.d/block/90-usb-kmodrepo" 'kmodrepo-scan' "U 盘源：block 热插拔触发重扫"

# ---------- 4. 内核特性：读 Kbuild 真正用的 .config ----------
say "-- 4) 内核特性落地（编译侧实证）"
KCFG=$(ls build_dir/target-*/linux-*/linux-*/.config 2>/dev/null | head -1)
if [ -z "$KCFG" ]; then
	warn "找不到 build_dir 里的内核 .config，跳过（不影响产物）"
else
	say "  note  $KCFG"
	KFAIL=0
	for s in CONFIG_CGROUPS CONFIG_CGROUP_PIDS CONFIG_CGROUP_DEVICE CONFIG_CGROUP_BPF \
		CONFIG_CGROUP_SCHED CONFIG_FAIR_GROUP_SCHED CONFIG_MEMCG CONFIG_NAMESPACES \
		CONFIG_USER_NS CONFIG_PID_NS CONFIG_NET_NS CONFIG_SECCOMP CONFIG_SECCOMP_FILTER \
		CONFIG_KPROBES CONFIG_BPF_SYSCALL CONFIG_PERF_EVENTS; do
		grep -qx "${s}=y" "$KCFG" || {
			bad "编译用内核配置缺 $s=y"
			KFAIL=$((KFAIL + 1))
		}
	done
	# BTF 单独判：它在 kernel Kconfig 里 depends on PAHOLE_VERSION，宿主没有 pahole
	# 就会被静默关掉（顶层 KERNEL_DEBUG_INFO_BTF=y 照样成立，所以极易漏）
	if grep -qx 'CONFIG_DEBUG_INFO_BTF=y' "$KCFG"; then
		ok "BTF 已生成（eBPF CO-RE / 容器场景可用）"
	else
		bad "编译用内核配置没有 CONFIG_DEBUG_INFO_BTF=y（宿主缺 pahole，见 02 的前置检查）"
	fi
	[ "$KFAIL" -eq 0 ] && ok "17 项容器/eBPF 内核特性全部在编译配置里生效"
fi

# ---------- 5. manifest ----------
say "-- 5) manifest 包列表"
# 注意：manifest 反映「镜像里实际安装的包」，而 =m 编出来的 1116 个 kmod 是
# 离线包里的存货、默认不装进固件。两者不是一回事，阈值不能混用。
if [ -n "$MAP" ]; then
	MK=$(grep -c '^kmod-' "$MAP" || true)
	TOT=$(wc -l <"$MAP")
	[ "$MK" -ge 50 ] || bad "manifest 里 kmod 只有 $MK 个（镜像内装得太少，疑似 kmod 被整体丢弃）"
	[ "$TOT" -ge 300 ] || bad "manifest 总包只有 $TOT 个，镜像不完整"
	ok "manifest：总包 $TOT 个，其中 kmod $MK 个（镜像内实装）"
	grep -q '^base-files ' "$MAP" || bad "manifest 缺 base-files"
	grep -q '^kernel ' "$MAP" || bad "manifest 缺 kernel"
else
	warn "没有 manifest，跳过"
fi

# ---------- 汇总 ----------
say "== 汇总：FAIL=$FAIL WARN=$WARN =="
if [ "$FAIL" -ne 0 ]; then
	echo "::error::SS01 产物校验失败（$FAIL 项硬失败）"
	exit 1
fi
say "SS01 校验通过：overlay 逐字节一致、两处修复语义在位、内核特性编译侧生效、全量 kmod 包完整"
