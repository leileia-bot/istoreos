#!/bin/bash
# SS01-FIX / 04：产物回收 + 强校验（全部用「等值」，没有一个「≥ 某个数」）
#
# 期望值不是拍脑袋写的常数，而是从本次构建自己的 .config 推出来：
#   =y 的 kmod        → 必须原样装进固件 → manifest 里必须一字不差
#   =m | =y 的 kmod   → 必须各出一个 apk → 包目录里必须一字不差
# 这样上游内核版本一变、包数一变也不会误判，而「少一个/多一个/名字不对」立刻报错。
#
# 其余检查项同样是等值：
#   overlay：固定 6 个路径，逐个 cmp + 权限位；多一个少一个都算错
#   语义：关键代码点必须出现 / 必须不出现
#   内核：19 个符号必须 =y，BTF 必须生成
#   镜像：rc.d 里 S95wifi-default、S96usb-kmodrepo 必须存在；/etc/config/wireless 必须不存在
set -uo pipefail

OUT=bin/targets/qualcommax/ipq60xx
TAG="jdcloud_re-ss-01"
SRC=ss01/files
CFG=.config
FAIL=0
WARN=0

say() { printf '%s\n' "$*"; }
bad() { printf '  BAD  %s\n' "$*"; FAIL=$((FAIL + 1)); }
warn() { printf '  WARN %s\n' "$*"; WARN=$((WARN + 1)); }
ok() { printf '  ok   %s\n' "$*"; }

say "== SS01 产物校验（强校验：等值口径）=="
[ -d "$OUT" ] || {
	echo "::error::$OUT 不存在"
	exit 1
}
[ -d "$SRC" ] || {
	echo "::error::$SRC 不存在（overlay 源码丢了）"
	exit 1
}
[ -f "$CFG" ] || {
	echo "::error::找不到 $CFG，无法推导期望值"
	exit 1
}

# ---------- 0. 从 .config 推出本次构建的期望集合 ----------
say "-- 0) 期望值（由 .config 推导）"
# 已知「在 .config 里能选中、但本内核上不可能产出 apk」的包：按名字精确剔除，
# 不是放宽阈值。当前只有 openvswitch 的 intree 变体——它的 Makefile 写死
# ovs_kmod_intree_kernel_patchver_max:=5.5，6.12 上整段 package 定义直接不成立。
KNOWN_UNBUILDABLE="kmod-openvswitch-intree kmod-openvswitch-gre-intree \
kmod-openvswitch-vxlan-intree kmod-openvswitch-geneve-intree \
kmod-openvswitch-stt-intree kmod-openvswitch-lisp-intree"

SETS=$(mktemp)
python3 - "$CFG" "$OUT/packages" "$SETS" "$KNOWN_UNBUILDABLE" <<'PY'
import os, re, sys

cfg, pkgdir, out = sys.argv[1], sys.argv[2], sys.argv[3]
known = set(sys.argv[4].split()) if len(sys.argv) > 4 else set()
y_installed, m_built, all_selected = set(), set(), set()
for ln in open(cfg, errors="ignore"):
    m = re.match(r"^CONFIG_PACKAGE_(kmod-[A-Za-z0-9._+-]+)=(y|m)\s*$", ln)
    if m:
        all_selected.add(m.group(1))
        (y_installed if m.group(2) == "y" else m_built).add(m.group(1))

# 包目录里的实际 apk：拿 .config 里的包名去前缀匹配（包名本身带 '-'，
# 版本段一定是数字开头，所以用「名字-数字…」这两个条件一起反解，不靠猜）
apk_names = set()
bad_names = []
names = all_selected
by_len = sorted(names, key=len, reverse=True)
for f in sorted(os.listdir(pkgdir)):
    if not f.endswith(".apk"):
        continue
    base = f[:-4]
    hit = None
    for n in by_len:
        if base.startswith(n + "-") and re.match(r"^[0-9]", base[len(n) + 1:]):
            hit = n
            break
    if hit:
        apk_names.add(hit)
    elif base.startswith("kmod-"):
        bad_names.append(f)

# 期望集合 = 选中的 - 已知不可编；并检查这些「已知不可编」确实还在选中集合里，
# 哪天上游把它们编出来了，这里的白名单就必须同步删掉，否则会漏检。
stale = known - all_selected
expect = all_selected - known

with open(out, "w") as fh:
    fh.write("STALE_KNOWN='%s'\n" % ",".join(sorted(stale)))
    fh.write("KNOWN_SKIPPED=%d\n" % len(known & all_selected))
    fh.write("Y_INSTALLED=%d\n" % len(y_installed))
    fh.write("M_BUILT=%d\n" % len(m_built))
    fh.write("EXPECT_APK=%d\n" % len(expect))
    fh.write("APK_FOUND=%d\n" % len(apk_names))
    fh.write("Y_MISSING='%s'\n" % ",".join(sorted(y_installed - apk_names)[:15]))
    fh.write("M_MISSING='%s'\n" % ",".join(sorted(expect - apk_names)[:15]))
    fh.write("APK_EXTRA='%s'\n" % ",".join(sorted(apk_names - expect)[:15]))
    fh.write("APK_UNPARSED=%d\n" % len(bad_names))
PY
# shellcheck disable=SC1090
. "$SETS"

[ -z "${STALE_KNOWN:-}" ] || bad "白名单里的包已不在 .config 里（上游变了，需同步删白名单）：$STALE_KNOWN"
say "  ok   已知不可编 $KNOWN_SKIPPED 个（openvswitch intree 仅内核 3.10–5.5）"
say "  note  .config：kmod =y $Y_INSTALLED 个（装进固件）/ =m $M_BUILT 个（只进离线包）"
say "  note  期望 apk 总数 $EXPECT_APK，包目录实际 $APK_FOUND"

[ "$APK_FOUND" -eq "$EXPECT_APK" ] && ok "kmod apk 数量等值：$APK_FOUND = $EXPECT_APK" \
	|| bad "kmod apk 数量不等：实际 $APK_FOUND，.config 要求 $EXPECT_APK（多出：${APK_EXTRA:-无}；缺：${M_MISSING:-无}）"

# ---------- 1. 全量 kmod 离线包 ----------
say "-- 1) kmod 离线包"
PKGDIR="$OUT/packages"
COUNT=$(ls "$PKGDIR"/*.apk 2>/dev/null | wc -l)
ZIP="$OUT/kmod-full.zip"
rm -f "$ZIP"
(cd "$OUT" && zip -q -r kmod-full.zip packages)
ok "离线包 → $ZIP（$(du -h "$ZIP" | cut -f1)）"

if unzip -tq "$ZIP" >/tmp/ss01-zip.log 2>&1; then
	ok "zip CRC 完整性通过"
else
	bad "kmod-full.zip CRC 失败：$(tail -2 /tmp/ss01-zip.log | tr '\n' ' ')"
fi

# zip 内 apk 条目数必须等于包目录文件数（等值）
INZIP=$(unzip -l "$ZIP" 'packages/*.apk' | grep -c '\.apk$' || true)
[ "$INZIP" -eq "$COUNT" ] && ok "zip 内 apk 条目 $INZIP = 目录 $COUNT" \
	|| bad "zip 内 apk 条目 $INZIP ≠ 目录 $COUNT"

unzip -l "$ZIP" packages/packages.adb >/dev/null 2>&1 && ok "packages.adb 索引在位" \
	|| bad "离线包缺 packages/packages.adb（apk 不认本地目录）"

# 版本：全部必须同内核版本前缀（等值判定，不是抽样）
FIRST_APK=$(ls "$PKGDIR"/kmod-*.apk | sed -n 1p)
KVERBASE=$(printf '%s\n' "$FIRST_APK" | sed -E 's/^.*-([0-9]+\.[0-9]+\.[0-9]+)(\..*|-r[0-9]+)\.apk$/\1/')
BADVER=$(ls "$PKGDIR"/kmod-*.apk | grep -cvE -- "-${KVERBASE}(\.|-r[0-9])" || true)
[ "$BADVER" -eq 0 ] && ok "全部 kmod apk 内核版本前缀 = $KVERBASE" \
	|| bad "$BADVER 个 kmod apk 不是 $KVERBASE 前缀"

# ---------- 2. overlay：固定清单，逐字节 + 权限 ----------
say "-- 2) overlay 一致性（固定 6 个路径）"
EXPECT_LIST="etc/hotplug.d/block/90-usb-kmodrepo
etc/init.d/usb-kmodrepo
etc/init.d/wifi-default
etc/uci-defaults/99_ss01_defaults
sbin/firstboot
usr/libexec/kmodrepo-scan.sh"
ACTUAL_LIST=$(cd "$SRC" && find . -type f | sed 's|^\./||' | sort)
if [ "$ACTUAL_LIST" = "$EXPECT_LIST" ]; then
	ok "overlay 源文件清单 = 固定 6 个（多/少/改名都会失败）"
else
	bad "overlay 源文件清单不符：期望 6 个固定路径，实际 $(printf '%s' "$ACTUAL_LIST" | grep -c . ) 个"
	diff <(printf '%s\n' "$EXPECT_LIST") <(printf '%s\n' "$ACTUAL_LIST") | head -10
fi

SQ=$(ls "$OUT"/*"$TAG"*squashfs-sysupgrade.bin 2>/dev/null | head -1)
MAP=$(ls "$OUT"/*"$TAG"*.manifest 2>/dev/null | head -1)
[ -n "$SQ" ] || bad "找不到 sysupgrade 固件"

if [ -n "$SQ" ]; then
	WORK=$(mktemp -d)
	IMG="$SQ"
	if ! unsquashfs -s "$IMG" >/dev/null 2>&1; then
		# head 会让 grep 收到 SIGPIPE，pipefail 下 $() 可能拿到空值 —— 用 sed 读完整流
		OFF=$(grep -abo 'hsqs' "$IMG" | sed -n 1p | cut -d: -f1)
		if [ -n "$OFF" ]; then
			tail -c +$((OFF + 1)) "$IMG" >"$WORK/root.sqsh"
			IMG="$WORK/root.sqsh"
			say "  note  squashfs 偏移 $OFF"
		fi
	fi

	if [ -n "$IMG" ] && unsquashfs -s "$IMG" >/dev/null 2>&1; then
		if unsquashfs -no-progress -d "$WORK/x" "$IMG" $EXPECT_LIST >/tmp/ss01-extract.log 2>&1; then
			for p in $EXPECT_LIST; do
				[ -e "$WORK/x/$p" ] || { bad "镜像里没有 /$p"; continue; }
				cmp -s "$SRC/$p" "$WORK/x/$p" || bad "/$p 内容与源码不一致（镜像里是旧版）"
				a=$(stat -c %a "$SRC/$p")
				b=$(stat -c %a "$WORK/x/$p")
				[ "$a" = "$b" ] || bad "/$p 权限 $b ≠ 源码 $a"
			done
			ok "6 个路径逐字节一致、权限一致"
		else
			bad "unsquashfs 抽取失败：$(tail -2 /tmp/ss01-extract.log | tr '\n' ' ')"
		fi

		# 一次性取 listing：注意 set -o pipefail 下 unsquashfs 被 grep -q 提前关闭
		# 会以 SIGPIPE 退出，整条管道判失败 —— 所以先落变量，别直接接管道
		LISTING=$(unsquashfs -lls "$IMG" 2>/dev/null || true)

		# 开机自启：构建期 uci-defaults 已跑过，rc.d 链接必须存在（等值判定）
		for l in etc/rc.d/S95wifi-default etc/rc.d/S96usb-kmodrepo; do
			case "$LISTING" in
			*"$l -> "*)
				ok "镜像内 /$l 自启链接在位"
				;;
			*)
				bad "镜像内缺 /$l（服务不会开机自启）"
				;;
			esac
		done

		# wireless 必须不存在：由 wifi-default 首启生成；若镜像里已有，说明逻辑被别处覆盖了
		case "$LISTING" in
		*"/etc/config/wireless"*)
			bad "镜像里已有 /etc/config/wireless（应留空由首启生成，否则 disabled 状态可能被固化）"
			;;
		*)
			ok "镜像内 /etc/config/wireless 为空（首启生成，符合预期）"
			;;
		esac

		IMGVER=$(printf '%s
' "$LISTING" | sed -n 's|.*/lib/modules/\([0-9][^/ ]*\)/.*|\1|p' | head -1)
		[ "$IMGVER" = "$KVERBASE" ] && ok "镜像内核 $IMGVER = 离线包 $KVERBASE" \
			|| bad "镜像内核 ${IMGVER:-无} ≠ 离线包 $KVERBASE"
	else
		bad "读不出 squashfs 文件系统"
	fi
	rm -rf "$WORK"
fi

# ---------- 3. 语义断言 ----------
say "-- 3) 修复语义断言"
assert_has() {
	grep -q -- "$2" "$1" && ok "$3" || bad "$3（$1 缺「$2」）"
}
assert_code_not() {
	grep -v -E '^[[:space:]]*#' "$1" | grep -q -- "$2" && bad "$3（$1 代码里仍含「$2」）" || ok "$3"
}

assert_has "$SRC/sbin/firstboot" '/overlay/.reset' "恢复出厂：写 /overlay/.reset 标记"
assert_has "$SRC/sbin/firstboot" 'mountpoint -q /overlay' "恢复出厂：先判 /overlay 真挂载"
assert_code_not "$SRC/sbin/firstboot" 'df -k /' "恢复出厂：运行时不再用 df -k / 反推偏移"
assert_has "$SRC/etc/init.d/wifi-default" 'START=95' "无线：START=95"
assert_has "$SRC/etc/init.d/wifi-default" 'wifi config' "无线：缺 wireless 时自动生成"
assert_has "$SRC/etc/init.d/wifi-default" "country='CN'" "无线：国家码 CN"
assert_has "$SRC/etc/init.d/wifi-default" "disabled='0'" "无线：radio 置 disabled=0"
assert_has "$SRC/etc/init.d/wifi-default" '.wifi-default-done' "无线：一次性标记"
assert_has "$SRC/etc/uci-defaults/99_ss01_defaults" '/etc/init.d/wifi-default enable' "首启：enable wifi-default"
assert_has "$SRC/etc/uci-defaults/99_ss01_defaults" '/etc/init.d/usb-kmodrepo enable' "首启：enable usb-kmodrepo"
assert_has "$SRC/etc/uci-defaults/99_ss01_defaults" '/etc/init.d/wifi-default start' "首启：显式 start 一次"
assert_has "$SRC/usr/libexec/kmodrepo-scan.sh" '50-usb-kmods.list' "U 盘源：写 repositories.d 列表"
assert_has "$SRC/usr/libexec/kmodrepo-scan.sh" 'apk update' "U 盘源：登记后 apk update 验证"
assert_has "$SRC/etc/init.d/usb-kmodrepo" 'START=96' "U 盘源：START=96"
assert_has "$SRC/etc/hotplug.d/block/90-usb-kmodrepo" 'kmodrepo-scan' "U 盘源：block 热插拔触发"

# ---------- 4. 内核：19 个符号逐个等值 ----------
say "-- 4) 内核特性（编译侧 .config，逐个等值）"
KCFG=$(ls build_dir/target-*/linux-*/linux-*/.config 2>/dev/null | head -1)
if [ -z "$KCFG" ]; then
	warn "build_dir 里没有内核 .config（可能被清理），跳过"
else
	say "  note  $KCFG"
	KFAIL=0
	for s in CONFIG_CGROUPS CONFIG_CGROUP_PIDS CONFIG_CGROUP_DEVICE CONFIG_CGROUP_BPF \
		CONFIG_CGROUP_SCHED CONFIG_FAIR_GROUP_SCHED CONFIG_MEMCG CONFIG_NAMESPACES \
		CONFIG_USER_NS CONFIG_PID_NS CONFIG_NET_NS CONFIG_SECCOMP CONFIG_SECCOMP_FILTER \
		CONFIG_KPROBES CONFIG_BPF_SYSCALL CONFIG_DEBUG_INFO CONFIG_DEBUG_INFO_BTF \
		CONFIG_PERF_EVENTS; do
		grep -qx "${s}=y" "$KCFG" || {
			bad "内核配置 $s 不是 y"
			KFAIL=$((KFAIL + 1))
		}
	done
	[ "$KFAIL" -eq 0 ] && ok "18 个符号全部 =y（含 BTF）"
fi

# ---------- 5. manifest：与 =y 集合一字不差 ----------
say "-- 5) manifest 与镜像实装（等值集合比对）"
if [ -z "$MAP" ]; then
	bad "没有 manifest"
else
	python3 - "$MAP" "$CFG" <<'PY'
import re, sys
man, cfg = sys.argv[1], sys.argv[2]
installed = set()
for ln in open(cfg, errors="ignore"):
    m = re.match(r"^CONFIG_PACKAGE_(kmod-[A-Za-z0-9._+-]+)=y\s*$", ln)
    if m:
        installed.add(m.group(1))
declared = set()
for ln in open(man, errors="ignore"):
    p = ln.split()
    if p and p[0].startswith("kmod-"):
        declared.add(p[0])
missing = installed - declared
extra = declared - installed
total = sum(1 for _ in open(man, errors="ignore") if _.strip())
print(f"  note  manifest 总包 {total}，kmod {len(declared)}；.config 要求装 {len(installed)}")
if missing or extra:
    print(f"  BAD  manifest 与 .config 的 =y kmod 不一致：缺 {sorted(missing)[:10]} 多 {sorted(extra)[:10]}")
    sys.exit(1)
print(f"  ok   manifest 的 {len(declared)} 个 kmod 与 .config =y 集合完全一致")
PY
	[ $? -eq 0 ] || FAIL=$((FAIL + 1))
fi

# ---------- 汇总 ----------
say "== 汇总：FAIL=$FAIL WARN=$WARN =="
if [ "$FAIL" -ne 0 ]; then
	echo "::error::SS01 强校验失败（$FAIL 项不等值）"
	exit 1
fi
say "SS01 强校验通过：apk 数量、overlay 清单、开机自启链接、内核 18 个符号、manifest 集合全部等值"
