#!/bin/bash
# SS01-FIX / 01：把 ss01/files 铺进 buildroot 的 files/ 覆盖目录 + 自检
#
# 为什么不用仓库根目录的 files/：上游 .gitignore 第 16 行是 `/files`，
# 那是 OpenWrt 给本地调试留的忽略项，直接放会被 git 忽略、推不上去。
# 所以源码放 ss01/files/（受版本管理），构建时再复制到 TOPDIR/files —— 
# buildroot 会执行 `prepare_rootfs($(TARGET_DIR),$(TOPDIR)/files)`
# 把整棵覆盖进镜像，同名文件直接盖掉上游。
#
# 这一步在「检出代码」之后、「生成 seed 配置」之前跑，只做复制 + 检查，
# 让问题在编译前暴露，而不是等 90 分钟编完才发现脚本没进镜像。
set -u

FAIL=0
say() { printf '%s\n' "$*"; }
bad() { printf '  BAD  %s\n' "$*"; FAIL=$((FAIL+1)); }
ok()  { printf '  ok   %s\n' "$*"; }

say "== SS01 overlay 铺装 + 自检 =="

SRC=ss01/files
[ -d "$SRC" ] || { bad "缺少 $SRC/ 目录"; exit 1; }

mkdir -p files
cp -a "$SRC"/. files/
ok "已复制 $SRC → files/（buildroot 的 TOPDIR/files 覆盖目录）"


check_script() {
	local f="$1" need_shebang="$2"
	[ -f "$f" ] || { bad "$f 不存在"; return; }
	[ -x "$f" ] || bad "$f 没有可执行位（git 里 mode 必须是 100755）"
	head -1 "$f" | grep -qE '^#!' || bad "$f 缺 shebang"
	[ -n "$need_shebang" ] && ! head -1 "$f" | grep -qF "$need_shebang" && bad "$f shebang 应为 $need_shebang"
	sh -n "$f" 2>/dev/null || bad "$f 语法检查未通过"
	ok "$f"
}

check_script files/sbin/firstboot "/bin/sh"
check_script files/etc/init.d/wifi-default "/etc/rc.common"
check_script files/etc/uci-defaults/99_ss01_defaults "/bin/sh"

# 关键内容粘性检查：防止以后有人把修复逻辑删掉却没人发现
grep -q '/overlay/.reset' files/sbin/firstboot || bad "firstboot 里没有 /overlay/.reset 逻辑"
grep -q "ssid=\|WIFI_SSID_PREFIX" files/etc/init.d/wifi-default || bad "wifi-default 里没有 SSID 默认值逻辑"

# 确认 buildroot 真的会拷 files/（上游机制，不是我们假设）
if [ -f package/Makefile ] && grep -q 'TOPDIR)/files' package/Makefile; then
	ok "package/Makefile 会执行 prepare_rootfs(..., \$(TOPDIR)/files)"
else
	bad "package/Makefile 里没找到 TOPDIR/files 的 prepare_rootfs 调用，overlay 不会进镜像"
fi

# 别把 overlay 目标路径写错：镜像里 firstboot 就在 /sbin/
[ -e package/base-files/files/sbin/firstboot ] && \
	say "  note 上游 /sbin/firstboot 存在，本 overlay 会覆盖它（预期行为）"

if [ "$FAIL" -ne 0 ]; then
	echo "::error::SS01 overlay 自检失败（$FAIL 项）"
	exit 1
fi
say "overlay 自检通过：3 个脚本就位，将覆盖镜像内 /sbin/firstboot 并新增无线默认值"
