#!/usr/bin/env python3
# SS01-FIX / 03：全量 kmod 覆盖率核对
#
# 目的不是「再选一遍」，而是把 CONFIG_ALL_KMODS 的真实效果量出来：
#   · tmp/.packageinfo 里本架构能编的 kmod 有多少个；
#   · .config 里真正被选中（=m / =y）的有多少个；
#   · 差额是谁（通常是 arch 不支持或依赖不满足被 defconfig 丢掉的，属正常）；
#   · 容器 / eBPF 代理那套硬依赖一个都不能缺，缺了直接让 CI 失败。
import re
import sys
from pathlib import Path

CFG = Path(".config")
INFO = Path("tmp/.packageinfo")

# docker / containerd / daed / honk 真正吃的 kmod，缺一不可
CRITICAL = [
    "kmod-veth", "kmod-br-netfilter", "kmod-nf-ipvs", "kmod-nft-core",
    "kmod-nft-nat", "kmod-nft-compat", "kmod-nft-offload", "kmod-nf-nat",
    "kmod-nf-conntrack", "kmod-nf-flow", "kmod-ipt-core", "kmod-ipt-nat",
    "kmod-ipt-conntrack", "kmod-ipt-extra", "kmod-ipt-physdev",
    "kmod-nf-log", "kmod-nf-reject", "kmod-nf-reject6", "kmod-nf-ipt",
    "kmod-nf-ipt6", "kmod-fs-btrfs", "kmod-fs-overlay", "kmod-fs-ext4",
    "kmod-tun", "kmod-inet-diag", "kmod-nft-socket", "kmod-nft-tproxy",
    "kmod-sched-core", "kmod-sched-bpf", "kmod-xdp-sockets-diag",
    "kmod-crypto-hash", "kmod-lib-zstd", "kmod-udptunnel4", "kmod-udptunnel6",
]


def parse_cfg():
    y, m = set(), set()
    for line in CFG.read_text(errors="ignore").splitlines():
        mm = re.match(r"^CONFIG_PACKAGE_(kmod-[A-Za-z0-9._+-]+)=([ym])$", line)
        if not mm:
            continue
        (m if mm.group(2) == "m" else y).add(mm.group(1))
    return y, m


def parse_info():
    names = []
    if not INFO.exists():
        return names
    for block in INFO.read_text(errors="ignore").split("\n\n"):
        mm = re.search(r"^Package: (kmod-[A-Za-z0-9._+-]+)$", block, re.M)
        if mm:
            names.append(mm.group(1))
    return names


def main():
    if not CFG.exists():
        print("::error::找不到 .config", file=sys.stderr)
        return 1

    y, m = parse_cfg()
    sel = y | m
    avail = sorted(set(parse_info()))

    print(f"== 全量 kmod 覆盖率 ==")
    print(f"  .config 选中：=y {len(y)} 个 / =m {len(m)} 个（合计 {len(sel)}）")

    rc = 0
    if avail:
        missing = [n for n in avail if n not in sel]
        print(f"  本架构可编：{len(avail)} 个；未选中 {len(missing)} 个")
        if missing:
            print("  未选中明细（前 25 个，多为 arch 不支持或依赖不满足，属预期）：")
            for n in missing[:25]:
                print(f"    - {n}")

    miss_crit = [n for n in CRITICAL if n not in sel]
    if miss_crit:
        print("  容器/代理硬依赖缺失：")
        for n in miss_crit:
            print(f"    MISS {n}")
        rc = 1
    else:
        print(f"  容器/代理硬依赖 {len(CRITICAL)} 项全部选中")

    # ALL_KMODS 是否真的生效：数量级太低说明开关没吃到
    if len(sel) < 200:
        print(f"  FAIL 选中数量只有 {len(sel)}，CONFIG_ALL_KMODS 没有生效")
        rc = 1

    if rc:
        print("::error::全量 kmod 校验失败", file=sys.stderr)
    else:
        print("全量 kmod 校验通过")
    return rc


if __name__ == "__main__":
    sys.exit(main())
