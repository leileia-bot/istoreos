#!/bin/bash
# SS01-FIX / 02：全量内核特性 + 全量 kmod 打开
#
# 做法：只往 .config 追加「上游自己声明的」开关（config/Config-kernel.in 里的
# CONFIG_KERNEL_*），再把 tmp/.packageinfo 里本架构可编的 kmod 逐个写成 =m，
# 最后 make defconfig 收敛。不碰任何源码文件，上游同步不会冲突。
#
# 为什么不用 CONFIG_ALL_KMODS：它是 build 系统给 buildbot 用的「默认值」开关
# （config/Config-build.in:42 "Select all kernel module packages by default"），
# 在 iStoreOS 25.12 这条线上实测 defconfig 后 =m 数量为 0，不生效。
# 所以这里显式枚举——结果可核对，不依赖隐藏行为。
set -uo pipefail

CFG=.config
INFO=tmp/.packageinfo
[ -f "$CFG" ] || { echo "::error::找不到 .config，02 必须在「生成 seed 配置」之后运行"; exit 1; }
[ -f "$INFO" ] || { echo "::error::找不到 $INFO，02 必须在「更新/安装 Feeds」之后运行"; exit 1; }

cp -f "$CFG" ".config.ss01-bak"

# ---- 1. 内建内核特性（=y）---------------------------------------------------
# 注意：VETH / NF_TABLES / IP_VS 这些是 kmod 包提供的模块，不能写成 =y，
# 交给下面的 kmod 枚举编成 =m。
cat >> "$CFG" <<'EOF'

# ==== SS01-FIX: 容器 / eBPF 代理所需内建内核特性 ====
CONFIG_KERNEL_CGROUPS=y
CONFIG_KERNEL_CGROUP_FREEZER=y
CONFIG_KERNEL_CGROUP_DEVICE=y
CONFIG_KERNEL_CGROUP_PIDS=y
CONFIG_KERNEL_CGROUP_BPF=y
CONFIG_KERNEL_CGROUP_SCHED=y
CONFIG_KERNEL_FAIR_GROUP_SCHED=y
CONFIG_KERNEL_CFS_BANDWIDTH=y
CONFIG_KERNEL_CPUSETS=y
CONFIG_KERNEL_PROC_PID_CPUSET=y
CONFIG_KERNEL_CGROUP_CPUACCT=y
CONFIG_KERNEL_MEMCG=y
CONFIG_KERNEL_MEMCG_KMEM=y
CONFIG_KERNEL_BLK_CGROUP=y
CONFIG_KERNEL_CGROUP_NET_CLASSID=y
CONFIG_KERNEL_CGROUP_NET_PRIO=y
CONFIG_KERNEL_NAMESPACES=y
CONFIG_KERNEL_UTS_NS=y
CONFIG_KERNEL_IPC_NS=y
CONFIG_KERNEL_USER_NS=y
CONFIG_KERNEL_PID_NS=y
CONFIG_KERNEL_NET_NS=y
CONFIG_KERNEL_POSIX_MQUEUE=y
CONFIG_KERNEL_SECCOMP=y
CONFIG_KERNEL_SECCOMP_FILTER=y
# BTF 的依赖链：kernel 侧 DEBUG_INFO_BTF depends on DEBUG_INFO && !DEBUG_INFO_REDUCED，
# 而 iStoreOS 的 KERNEL_DEBUG_INFO_REDUCED 默认 y —— 不显式关掉，BTF 会在 defconfig
# 时被静默丢弃（顶层写 =y 也没用）。这里把依赖链补齐。
CONFIG_KERNEL_DEBUG_INFO=y
CONFIG_KERNEL_DEBUG_INFO_REDUCED=n
CONFIG_KERNEL_DEBUG_INFO_BTF=y
CONFIG_KERNEL_DEBUG_INFO_BTF_MODULES=y
CONFIG_KERNEL_MODULE_ALLOW_BTF_MISMATCH=y
CONFIG_KERNEL_BPF_EVENTS=y
CONFIG_KERNEL_KPROBES=y
CONFIG_KERNEL_KPROBE_EVENTS=y
CONFIG_KERNEL_PERF_EVENTS=y
EOF

defconfig() {
	if ! make defconfig >/tmp/ss01-defconfig.log 2>&1; then
		tail -30 /tmp/ss01-defconfig.log
		echo "::error::make defconfig 失败"
		exit 1
	fi
}

count_kmod() {
	local m y
	m=$(grep -cE '^CONFIG_PACKAGE_kmod-[A-Za-z0-9._+-]+=m$' "$CFG" || true)
	y=$(grep -cE '^CONFIG_PACKAGE_kmod-[A-Za-z0-9._+-]+=y$' "$CFG" || true)
	echo "${m} ${y}"
}

# 把 packageinfo 里所有 kmod 包名写成 .config 的 =m（已有的不动）
append_kmods() {
	python3 - "$INFO" "$CFG" <<'PY'
import re, sys

info, cfg = sys.argv[1], sys.argv[2]
names = []
for block in open(info, errors="ignore").read().split("\n\n"):
    m = re.search(r"^Package: (kmod-[A-Za-z0-9._+-]+)$", block, re.M)
    if m:
        names.append(m.group(1))

lines = open(cfg, errors="ignore").read().splitlines()
have = set()
for ln in lines:
    m = re.match(r"^CONFIG_PACKAGE_(kmod-[A-Za-z0-9._+-]+)=", ln)
    if m:
        have.add(m.group(1))

todo = sorted(set(names) - have)
with open(cfg, "a") as f:
    f.write("\n# ==== SS01-FIX: 全量 kmod (=m) ====\n")
    for n in todo:
        f.write(f"CONFIG_PACKAGE_{n}=m\n")
print(f"packageinfo 可编 kmod {len(names)} 个，本次写入 {len(todo)} 个")
PY
}

echo "== pass 1：追加内建特性 + 全量 kmod，然后 defconfig =="
append_kmods
defconfig
read -r M Y < <(count_kmod)
echo "== pass 1 结果：=m ${M} 个 / =y ${Y} 个 =="

# 有些 kmod 依赖其它 =m 包才成立，一轮不够；补第二轮（只补缺的，不重复已丢弃的）
if [ "$M" -lt 300 ]; then
	echo "== pass 2：补齐被首轮丢弃的 kmod =="
	append_kmods
	defconfig
	read -r M Y < <(count_kmod)
	echo "== pass 2 结果：=m ${M} 个 / =y ${Y} 个 =="
fi

# ---- 2.5 BTF 前置：kernel Kconfig 里 DEBUG_INFO_BTF depends on PAHOLE_VERSION，
# 宿主没有 pahole 时会被静默关掉（顶层 KERNEL_DEBUG_INFO_BTF=y 仍然成立，极难发现）。
if ! command -v pahole >/dev/null 2>&1; then
	echo "::error::宿主缺 pahole（dwarves），BTF 会被内核 Kconfig 静默关闭"
	exit 1
fi
PAHOLE_VER=$(pahole --version 2>/dev/null | head -1)
echo "  ok   pahole: ${PAHOLE_VER:-未知}"

# ---- 3. 内建特性落地核对（被 defconfig 静默丢掉是最常见的事）-----------------
HARD="CONFIG_KERNEL_CGROUPS CONFIG_KERNEL_NAMESPACES CONFIG_KERNEL_USER_NS \
CONFIG_KERNEL_PID_NS CONFIG_KERNEL_NET_NS CONFIG_KERNEL_SECCOMP_FILTER \
CONFIG_KERNEL_CGROUP_PIDS CONFIG_KERNEL_CGROUP_DEVICE CONFIG_KERNEL_MEMCG \
CONFIG_KERNEL_DEBUG_INFO CONFIG_KERNEL_DEBUG_INFO_BTF"
FAIL=0
echo "== 内建特性落地情况 =="
for s in $HARD; do
	if grep -qx "${s}=y" "$CFG"; then
		printf '  ok    %s=y\n' "$s"
	else
		printf '  MISS  %s\n' "$s"
		FAIL=$((FAIL+1))
	fi
done

if [ "$FAIL" -ne 0 ]; then
	echo "::error::内核特性有 $FAIL 项没落地（备份：.config.ss01-bak）"
	exit 1
fi
echo "全量内核特性 + 全量 kmod 已写入（=m ${M} / =y ${Y}）"
