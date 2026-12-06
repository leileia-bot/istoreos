#!/usr/bin/env python3
"""SS01：从 .config 推导 kmod 期望集合，输出 shell 可 source 的变量。

被 04（产物校验）和 05（编译前预检）共用，保证两边口径一致。

期望值来源：本次构建自己的 .config —— 上游内核版本/包数怎么变都自洽。
唯一的减法是一份「具名」白名单（不是阈值）：openvswitch 的 intree 变体
在 net/openvswitch/Makefile 里写死 ovs_kmod_intree_kernel_patchver_max:=5.5，
6.12 上整段 package 定义不成立，永远不会有 apk。
白名单带过期检查：名字从 .config 消失就报 STALE_KNOWN，逼着同步删。

用法：expect-kmods.py <config> <packages 目录或 -> <输出文件>
"""
import os
import re
import sys

KNOWN_UNBUILDABLE = {
    "kmod-openvswitch-intree",
    "kmod-openvswitch-gre-intree",
    "kmod-openvswitch-vxlan-intree",
    "kmod-openvswitch-geneve-intree",
    "kmod-openvswitch-stt-intree",
    "kmod-openvswitch-lisp-intree",
}


def main():
    cfg, pkgdir, out = sys.argv[1], sys.argv[2], sys.argv[3]

    y_installed, m_built, all_selected = set(), set(), set()
    for ln in open(cfg, errors="ignore"):
        m = re.match(r"^CONFIG_PACKAGE_(kmod-[A-Za-z0-9._+-]+)=(y|m)\s*$", ln)
        if m:
            all_selected.add(m.group(1))
            (y_installed if m.group(2) == "y" else m_built).add(m.group(1))

    # 期望集合 = 选中的 − 白名单；白名单里已不在选中的项要报出来（过期）
    stale = KNOWN_UNBUILDABLE - all_selected
    expect = all_selected - KNOWN_UNBUILDABLE

    # 实际 apk：用 .config 里的包名做前缀匹配（包名自带 '-'，版本段必然以数字开头）
    apk_names = set()
    unparsed = 0
    if pkgdir != "-" and os.path.isdir(pkgdir):
        by_len = sorted(all_selected, key=len, reverse=True)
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
                unparsed += 1

    vals = {
        "STALE_KNOWN": ",".join(sorted(stale)),
        "KNOWN_SKIPPED": len(KNOWN_UNBUILDABLE & all_selected),
        "Y_INSTALLED": len(y_installed),
        "M_BUILT": len(m_built),
        "EXPECT_APK": len(expect),
        "APK_FOUND": len(apk_names) if pkgdir != "-" else -1,
        "APK_UNPARSED": unparsed,
        "Y_MISSING": ",".join(sorted(y_installed - apk_names)[:15]),
        "M_MISSING": ",".join(sorted(expect - apk_names)[:15]),
        "APK_EXTRA": ",".join(sorted(apk_names - expect)[:15]),
    }
    with open(out, "w") as fh:
        for k, v in vals.items():
            fh.write("%s='%s'\n" % (k, v))


if __name__ == "__main__":
    main()
