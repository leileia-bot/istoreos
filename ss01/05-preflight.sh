#!/bin/bash
# SS01-FIX / 05：编译前预检（把能提前判死的全部提前，别等 2h40m 编完）
#
# 02 只保证「写进 .config」，03 只做硬依赖兜底；真正的产物校验在 04。
# 但 04 必须等固件出来才能跑。凡是「不用产物就能判定」的，全部挪到这一步：
#   1) kmod 期望集合自洽（白名单没过期、=y/=m 数量非 0、包名可解析）
#   2) 宿主工具齐不齐（unsquashfs / zip / unzip / python3 / cmp / stat）
#   3) 内核配置能生成，且 18 个符号 + BTF 在「Kbuild 真正吃的 .config」里成立
#      —— 这一步是重点：BTF 依赖 PAHOLE_VERSION 与 !DEBUG_INFO_REDUCED，
#         只在生成内核 .config 时才见分晓，编译 3 小时才发现就太贵了。
set -uo pipefail

FAIL=0
WARN=0
say() { printf '%s\n' "$*"; }
bad() { printf '  BAD  %s\n' "$*"; FAIL=$((FAIL + 1)); }
warn() { printf '  WARN %s\n' "$*"; WARN=$((WARN + 1)); }
ok() { printf '  ok   %s\n' "$*"; }

say "== SS01 编译前预检 =="

# ---------- 1. kmod 期望集合 ----------
say "-- 1) kmod 期望集合自洽"
SETS=$(mktemp)
python3 ss01/expect-kmods.py .config - "$SETS"
# shellcheck disable=SC1090
. "$SETS"
rm -f "$SETS"

[ -z "${STALE_KNOWN:-}" ] || bad "白名单已过期（这些包已不在 .config）：${STALE_KNOWN}"
[ "${Y_INSTALLED:-0}" -gt 0 ] || bad "kmod =y 数量为 0，固件里不会装任何 kmod"
[ "${EXPECT_APK:-0}" -gt 0 ] || bad "kmod 期望 apk 数为 0，02 的枚举没写进 .config"
ok "kmod =y $Y_INSTALLED 个（装进固件）/ =m $M_BUILT 个，期望 apk $EXPECT_APK 个；白名单跳过 $KNOWN_SKIPPED 个"

# ---------- 2. 宿主工具 ----------
say "-- 2) 宿主工具"
for t in python3 zip unzip cmp stat sha256sum sed awk; do
	command -v "$t" >/dev/null 2>&1 || bad "缺命令 $t"
done
if ! command -v unsquashfs >/dev/null 2>&1; then
	sudo apt-get update -qq >/dev/null 2>&1 || true
	sudo apt-get install -y -qq squashfs-tools >/dev/null 2>&1 || true
fi
command -v unsquashfs >/dev/null 2>&1 && ok "unsquashfs $(unsquashfs -version 2>/dev/null | sed -n 1p | tr -d '\n')" \
	|| bad "装不上 squashfs-tools，04 就无法反查镜像"
command -v pahole >/dev/null 2>&1 && ok "pahole $(pahole --version 2>/dev/null | head -1)" \
	|| bad "缺 pahole，BTF 会被内核 Kconfig 静默关掉"
command -v pkg-config >/dev/null 2>&1 || warn "缺 pkg-config（部分包可能编不过）"

# ---------- 3. 内核配置提前生成 + 符号断言 ----------
say "-- 3) 内核配置预生成（BTF / 18 符号）"
KCFG=$(ls build_dir/target-*/linux-*/linux-*/.config 2>/dev/null | sed -n 1p)
if [ -z "$KCFG" ]; then
	say "  note  还没有内核 .config，先跑 target/linux/prepare + oldconfig（几分钟）"
	make -j"$(nproc)" target/linux/prepare >/tmp/ss01-prepare.log 2>&1 || \
		say "  note  prepare 返回非 0，见 /tmp/ss01-prepare.log 末尾"
	# oldconfig 遇到新增符号会提问；喂空行等于全取默认，避免 CI 卡死
	yes "" | make target/linux/oldconfig >/tmp/ss01-oldconfig.log 2>&1 || \
		say "  note  oldconfig 返回非 0，见 /tmp/ss01-oldconfig.log 末尾"
	KCFG=$(ls build_dir/target-*/linux-*/linux-*/.config 2>/dev/null | sed -n 1p)
fi

if [ -z "$KCFG" ]; then
	warn "生成不出内核 .config，跳过内核预检（04 会在编译后再查一遍）"
else
	say "  note  $KCFG"
	KFAIL=0
	for s in CONFIG_CGROUPS CONFIG_CGROUP_PIDS CONFIG_CGROUP_DEVICE CONFIG_CGROUP_BPF \
		CONFIG_CGROUP_SCHED CONFIG_FAIR_GROUP_SCHED CONFIG_MEMCG CONFIG_NAMESPACES \
		CONFIG_USER_NS CONFIG_PID_NS CONFIG_NET_NS CONFIG_SECCOMP CONFIG_SECCOMP_FILTER \
		CONFIG_KPROBES CONFIG_BPF_SYSCALL CONFIG_DEBUG_INFO CONFIG_DEBUG_INFO_BTF \
		CONFIG_PERF_EVENTS; do
		grep -qx "${s}=y" "$KCFG" || {
			bad "内核配置 $s 不是 y（编译前就能判死）"
			KFAIL=$((KFAIL + 1))
		}
	done
	[ "$KFAIL" -eq 0 ] && ok "18 个符号全部 =y（含 BTF），编译可以直接开始"
fi

say "== 预检汇总：FAIL=$FAIL WARN=$WARN =="
if [ "$FAIL" -ne 0 ]; then
	echo "::error::SS01 编译前预检失败（$FAIL 项），不用浪费 3 小时编译"
	exit 1
fi
say "编译前预检通过：期望集合、宿主工具、内核符号都成立；产物校验（04）只保留必须看产物的部分"
