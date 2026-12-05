#!/bin/bash
# SS01-FIX / 02：全量内核特性 + 全量 kmod 打开
# 做法：只往 .config 追加「上游自己声明的」开关（config/Config-kernel.in 里的
# CONFIG_KERNEL_*，以及 build 系统的 CONFIG_ALL_KMODS），不碰任何源码文件，
# 上游同步不会冲突。追加后立刻 make defconfig，让依赖关系正常收敛。
set -uo pipefail

CFG=.config
[ -f "$CFG" ] || { echo "::error::找不到 .config，02 必须在「生成 seed 配置」之后运行"; exit 1; }

BACKUP=".config.ss01-bak"
cp -f "$CFG" "$BACKUP"

# ---- 要打开的开关 -----------------------------------------------------------
# CONFIG_ALL_KMODS：build 系统的「Select all kernel module packages by default」
#   → package/kernel/linux/modules/*.mk 里 DEFAULT:=m 全部生效 = 全量 kmod。
# CONFIG_KERNEL_*：容器 / 沙箱 / eBPF 代理（daed、honk、docker）所需的**内建**特性。
#   注意这里只写 =y 的内建项；VETH / NF_TABLES / IP_VS 这类是以 kmod 包形式
#   提供的模块，交给上面那条 CONFIG_ALL_KMODS 编成 =m，不能在这写成 =y。
cat >> "$CFG" <<'EOF'

# ==== SS01-FIX: 全量 kmod ====
CONFIG_ALL_KMODS=y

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
CONFIG_KERNEL_DEBUG_INFO_BTF=y
CONFIG_KERNEL_DEBUG_INFO_BTF_MODULES=y
CONFIG_KERNEL_BPF_EVENTS=y
CONFIG_KERNEL_KPROBES=y
CONFIG_KERNEL_KPROBE_EVENTS=y
CONFIG_KERNEL_PERF_EVENTS=y
EOF

echo "== 追加完成，开始 make defconfig 收敛 =="
if ! make defconfig >/tmp/ss01-defconfig.log 2>&1; then
	tail -40 /tmp/ss01-defconfig.log
	echo "::error::make defconfig 失败"
	exit 1
fi

# ---- 收敛结果核对：内建特性被静默丢掉是最容易发生的事 ------------------------
HARD="CONFIG_KERNEL_CGROUPS CONFIG_KERNEL_NAMESPACES CONFIG_KERNEL_USER_NS \
CONFIG_KERNEL_PID_NS CONFIG_KERNEL_NET_NS CONFIG_KERNEL_SECCOMP_FILTER \
CONFIG_KERNEL_CGROUP_PIDS CONFIG_KERNEL_CGROUP_DEVICE CONFIG_KERNEL_MEMCG"

echo "== defconfig 后内核开关落地情况 =="
FAIL=0
for s in $HARD; do
	if grep -qx "${s}=y" "$CFG"; then
		printf '  ok    %s=y\n' "$s"
	else
		printf '  MISS  %s（被 defconfig 丢弃）\n' "$s"
		FAIL=$((FAIL+1))
	fi
done

if ! grep -qx 'CONFIG_ALL_KMODS=y' "$CFG"; then
	printf '  MISS  CONFIG_ALL_KMODS=y（全量 kmod 没打开）\n'
	FAIL=$((FAIL+1))
else
	printf '  ok    CONFIG_ALL_KMODS=y\n'
fi

KMOD_M=$(grep -cE '^CONFIG_PACKAGE_kmod-[A-Za-z0-9._+-]+=m$' "$CFG" || true)
KMOD_Y=$(grep -cE '^CONFIG_PACKAGE_kmod-[A-Za-z0-9._+-]+=y$' "$CFG" || true)
echo "== 全量 kmod 选中统计：=m ${KMOD_M} 个，=y ${KMOD_Y} 个 =="

if [ "$FAIL" -ne 0 ]; then
	echo "::error::内核特性有 $FAIL 项没落地，见上（.config 备份在 $BACKUP）"
	exit 1
fi

echo "全量内核特性 + 全量 kmod 已就位"
