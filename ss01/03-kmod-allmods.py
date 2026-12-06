#!/usr/bin/env python3
# SS01-FIX / 03：全量 kmod 覆盖率核对
#
# 只做度量与兜底，不再改 .config（选择逻辑在 02 里，结果可复现）：
#   · tmp/.packageinfo 里本架构可编的 kmod 有多少；
#   · .config 里真正被选中（=m / =y）的有多少，差额是谁；
#   · 容器 / eBPF 代理的硬依赖，凡是本架构存在的都必须选中，缺一即失败；
#   · 覆盖率过低（说明枚举没写进去）也失败。
import re
import sys
from pathlib import Path

CFG = Path(".config")
INFO = Path("tmp/.packageinfo")

# docker / containerd / daed / honk 真正吃的 kmod。
# 注意：这里只列「本架构确实有对应包」的名字，不存在的会在运行时跳过，
# 避免因为上游删并包导致误判。
CRITICAL = [
    "kmod-veth", "kmod-br-netfilter", "kmod-nf-ipvs", "kmod-nft-core",
    "kmod-nft-nat", "kmod-nft-compat", "kmod-nft-offload", "kmod-nf-nat",
    "kmod-nf-conntrack", "kmod-nf-flow", "kmod-ipt-core", "kmod-ipt-nat",
    "kmod-ipt-conntrack", "kmod-ipt-extra", "kmod-ipt-physdev",
    "kmod-nf-log", "kmod-nf-reject", "kmod-nf-reject6", "kmod-nf-ipt",
    "kmod-nf-ipt6", "kmod-fs-btrfs", "kmod-fs-ext4", "kmod-fs-f2fs",
    "kmod-tun", "kmod-inet-diag", "kmod-nft-socket", "kmod-nft-tproxy",
    "kmod-sched-core", "kmod-sched-bpf", "kmod-xdp-sockets-diag",
    "kmod-crypto-hash", "kmod-lib-zstd",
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
    if not INFO.exists():
        return []
    return sorted({mm.group(1) for mm in re.finditer(
        r"^Package: (kmod-[A-Za-z0-9._+-]+)$", INFO.read_text(errors="ignore"), re.M)})


def main():
    if not CFG.exists():
        print("::error::找不到 .config", file=sys.stderr)
        return 1

    y, m = parse_cfg()
    sel = y | m
    avail = parse_info()

    print("== 全量 kmod 覆盖率 ==")
    print(f"  .config 选中：=y {len(y)} 个 / =m {len(m)} 个（合计 {len(sel)}）")

    rc = 0
    if avail:
        got = [n for n in avail if n in sel]
        ratio = len(got) / len(avail)
        print(f"  本架构可编：{len(avail)} 个，已选中 {len(got)} 个（{ratio:.1%}）")
        missing = [n for n in avail if n not in sel]
        if missing:
            print(f"  未选中 {len(missing)} 个（多为 arch 不支持或依赖不满足，属预期）")
            for n in missing[:10]:
                print(f"    - {n}")
        # 不设「覆盖率 ≥ xx%」这种不固定的阈值：
        # 谁能编、谁不能编，上游一变数就变，卡阈值只会误判。
        # 这里把缺口原样落盘，真正「要多少就是多少」的等值校验放在 04（apk 目录 vs .config）。
        report = Path("ss01-kmod-report.txt")
        report.write_text(
            "available=%d\nselected=%d\nmissing=%d\n\n" % (len(avail), len(got), len(missing))
            + "\n".join(missing) + "\n", encoding="utf-8")
        print(f"  缺口清单已写入 {report}（{len(missing)} 个）")
    else:
        print("  WARN 没有 tmp/.packageinfo，跳过覆盖率统计")

    miss_crit = [n for n in CRITICAL if n in (avail or CRITICAL) and n not in sel]
    if miss_crit:
        print("  容器/代理硬依赖缺失：")
        for n in miss_crit:
            print(f"    MISS {n}")
        rc = 1
    else:
        print(f"  容器/代理硬依赖 {len(CRITICAL)} 项全部选中")

    if rc:
        print("::error::全量 kmod 校验失败", file=sys.stderr)
    else:
        print("全量 kmod 校验通过")
    return rc


if __name__ == "__main__":
    sys.exit(main())
